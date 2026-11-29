import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
final class PlaydateDevicePanelView: NSView, NSTextFieldDelegate {
    var onGameChange: ((URL?) -> Void)?
    var onButton: ((PlaydateDeviceButton, Bool) -> Void)?
    var onRestart: (() -> Void)?
    var dock: TerminalDock = .below {
        didSet { needsLayout = true }
    }
    var projectDirectory: URL?

    private let scroller = NSScrollView()
    private let body = FlippedView()
    private let path = NSTextField()
    private let browse = NSButton()
    private let restart = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let lcd = LCDView()
    private let logs = NSScrollView()
    private let transcript = NSTextView()
    private let divider = NSBox()
    private let emptyLog = NSTextField(labelWithString: "Device logs")
    private var held = Set<PlaydateDeviceButton>()
    private var selectedGame: URL?
    private var openPanel: NSOpenPanel?
    private var deviceStatus = ""
    private var ready = false
    private var invalidPath = false

    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Playdate.Panel")
        focusRingType = .exterior
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.scrollerStyle = .overlay
        scroller.automaticallyAdjustsContentInsets = false
        scroller.documentView = body
        addSubview(scroller)

        path.placeholderString = "Path to .pdx"
        path.setAccessibilityLabel("Playdate game path")
        path.lineBreakMode = .byTruncatingMiddle
        path.delegate = self
        path.target = self
        path.action = #selector(submitPath)
        path.bezelStyle = .roundedBezel
        path.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        browse.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Choose Playdate Game")
        browse.imagePosition = .imageOnly
        browse.bezelStyle = .accessoryBarAction
        browse.toolTip = "Choose Playdate Game…"
        browse.target = self
        browse.action = #selector(chooseGame)
        restart.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Restart Game")
        restart.imagePosition = .imageOnly
        restart.bezelStyle = .accessoryBarAction
        restart.setAccessibilityLabel("Restart Game")
        restart.toolTip = "Restart the installed game"
        restart.isEnabled = false
        restart.target = self
        restart.action = #selector(restartGame)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 2

        lcd.identifier = .init("Edit.Playdate.LCD")
        lcd.onClick = { [weak self] in self?.focusControls() }
        lcd.setAccessibilityElement(true)
        lcd.setAccessibilityRole(.image)
        lcd.toolTip = "Arrow keys · A → B · S → A · Esc → Menu"
        lcd.setAccessibilityHelp(lcd.toolTip)
        lcd.setAccessibilityLabel("Playdate display")
        divider.boxType = .separator

        logs.hasVerticalScroller = true
        logs.autohidesScrollers = true
        logs.drawsBackground = false
        logs.automaticallyAdjustsContentInsets = false
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.isRichText = false
        transcript.drawsBackground = false
        transcript.isVerticallyResizable = true
        transcript.isHorizontallyResizable = false
        transcript.autoresizingMask = [.width]
        transcript.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        transcript.textContainer?.widthTracksTextView = true
        transcript.textContainerInset = NSSize(width: 5, height: 5)
        transcript.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        transcript.setAccessibilityLabel("Playdate device logs")
        logs.documentView = transcript
        emptyLog.textColor = .tertiaryLabelColor
        emptyLog.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for view in [lcd, path, browse, restart, status, divider, logs, emptyLog] { body.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        scroller.frame = bounds
        let width = scroller.contentSize.width
        guard width > 0 else { return }
        let height = max(scroller.contentSize.height, dock == .below ? 100 : 200)
        body.frame.size = NSSize(width: width, height: height)
        let inset: CGFloat = 10
        let backing = window?.backingScaleFactor ?? 2
        func displaySize(width: CGFloat, height: CGFloat) -> NSSize {
            let fit = max(0, min(width / 400, height / 240)) * backing
            let scale = (fit >= 1 ? floor(fit) : fit) / backing
            return NSSize(width: 400 * scale, height: 240 * scale)
        }

        let pathBox: CGRect
        let display: NSSize
        let center: CGPoint
        if dock == .below {
            display = displaySize(width: width * 0.55 - 2 * inset, height: height - 2 * inset)
            center = CGPoint(x: inset + display.width / 2, y: height / 2)
            let split = display.width + 2 * inset
            pathBox = CGRect(x: split + inset, y: 6, width: max(0, width - split - 2 * inset), height: 25)
            divider.frame = CGRect(x: split, y: 0, width: 1, height: height)
            logs.frame = CGRect(x: split + 1, y: 61, width: max(0, width - split - 1), height: height - 61)
        } else {
            pathBox = CGRect(x: inset, y: 6, width: max(0, width - 2 * inset), height: 25)
            display = displaySize(width: pathBox.width, height: height - 116)
            center = CGPoint(x: width / 2, y: 60 + display.height / 2)
            let split = 60 + display.height + inset
            divider.frame = CGRect(x: 0, y: split, width: width, height: 1)
            logs.frame = CGRect(x: 0, y: split + 1, width: width, height: height - split - 1)
        }
        restart.frame = CGRect(x: pathBox.maxX - 27, y: pathBox.minY, width: 27, height: pathBox.height)
        browse.frame = restart.frame.offsetBy(dx: -30, dy: 0)
        path.frame = CGRect(x: pathBox.minX, y: pathBox.minY, width: max(0, browse.frame.minX - pathBox.minX - 3), height: pathBox.height)
        status.frame = CGRect(x: pathBox.minX + 2, y: pathBox.maxY + 2, width: max(0, pathBox.width - 4), height: 27)
        lcd.frame = CGRect(x: ((center.x - display.width / 2) * backing).rounded() / backing,
                           y: ((center.y - display.height / 2) * backing).rounded() / backing,
                           width: display.width, height: display.height)
        emptyLog.frame = CGRect(x: logs.frame.minX + inset, y: logs.frame.minY + 5,
                                width: max(0, logs.frame.width - 2 * inset), height: 16)
    }

    func showFrame(_ bits: Data?) {
        var image: CGImage?
        if let bits {
            guard bits.count == 12_000, let source = CGDataProvider(data: bits as CFData),
                  let frame = CGImage(width: 400, height: 240, bitsPerComponent: 1, bitsPerPixel: 1,
                                      bytesPerRow: 50, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: [], provider: source, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent) else { return }
            image = frame
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lcd.pixels.contents = image
        CATransaction.commit()
    }

    func appendLog(_ text: String) {
        guard !text.isEmpty, let storage = transcript.textStorage else { return }
        let follow = transcript.visibleRect.maxY >= transcript.bounds.maxY - 2 && transcript.selectedRange().length == 0
        storage.beginEditing()
        storage.append(NSAttributedString(string: text.hasSuffix("\n") ? text : text + "\n", attributes: [
            .font: transcript.font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ]))
        if storage.length > 131_072 {
            let source = storage.string as NSString
            let cutoff = source.lineRange(for: NSRange(location: storage.length - 98_304, length: 0)).location
            let trim = cutoff >= storage.length - 131_072 ? cutoff
                : NSMaxRange(source.rangeOfComposedCharacterSequence(at: storage.length - 98_304))
            storage.deleteCharacters(in: NSRange(location: 0, length: trim))
        }
        storage.endEditing()
        emptyLog.isHidden = true
        if follow { transcript.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
    }

    func clearLog() {
        transcript.string = ""
        emptyLog.isHidden = false
    }

    func setStatus(_ text: String, ready: Bool, canRestart: Bool) {
        deviceStatus = text
        if self.ready && !ready { releaseButtons() }
        self.ready = ready
        restart.isEnabled = canRestart
        updateStatus()
    }

    private func updateStatus() {
        status.stringValue = invalidPath ? "Choose a .pdx game or enter its path." : deviceStatus
        status.toolTip = status.stringValue
    }

    func setGame(_ url: URL?) {
        selectedGame = url
        path.stringValue = url?.path ?? ""
        path.toolTip = url?.path
        invalidPath = false
        updateStatus()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if let movement = notification.userInfo?["NSTextMovement"] as? Int,
           movement == NSTextMovement.cancel.rawValue {
            setGame(selectedGame)
        } else {
            commitPath()
        }
    }

    @objc private func submitPath() {
        if commitPath() { focusControls() }
    }

    @discardableResult
    private func commitPath() -> Bool {
        let value = path.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (value as NSString).expandingTildeInPath
        let url = value.isEmpty ? nil : URL(fileURLWithPath: expanded, relativeTo: projectDirectory).standardizedFileURL
        return acceptGame(url)
    }

    @discardableResult
    private func acceptGame(_ url: URL?) -> Bool {
        if let url, url.pathExtension.lowercased() != "pdx" {
            invalidPath = true
            updateStatus()
            return false
        }
        let changed = url?.path != selectedGame?.path
        setGame(url)
        if changed { onGameChange?(url) }
        return true
    }

    @objc private func chooseGame() {
        guard let window, openPanel == nil else { return }
        let panel = NSOpenPanel()
        panel.prompt = "Choose Game"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        if let type = UTType(filenameExtension: "pdx") { panel.allowedContentTypes = [type] }
        panel.directoryURL = selectedGame?.deletingLastPathComponent() ?? projectDirectory
        openPanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            openPanel = nil
            if response == .OK, let url = panel.url, acceptGame(url.standardizedFileURL) { focusControls() }
        }
    }

    @objc private func restartGame() {
        focusControls()
        onRestart?()
    }

    func focusControls() { window?.makeFirstResponder(self) }
    override func mouseDown(with event: NSEvent) { focusControls() }

    private func mappedKey(_ code: UInt16) -> PlaydateDeviceButton? {
        switch Int(code) {
        case kVK_UpArrow: .up
        case kVK_DownArrow: .down
        case kVK_LeftArrow: .left
        case kVK_RightArrow: .right
        case kVK_ANSI_A: .b
        case kVK_ANSI_S: .a
        case kVK_Escape: .menu
        default: nil
        }
    }

    override func keyDown(with event: NSEvent) {
        guard ready, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let key = mappedKey(event.keyCode) else { super.keyDown(with: event); return }
        if !event.isARepeat, held.insert(key).inserted { onButton?(key, true) }
    }

    override func keyUp(with event: NSEvent) {
        guard let key = mappedKey(event.keyCode), held.remove(key) != nil else { super.keyUp(with: event); return }
        onButton?(key, false)
    }

    @objc func releaseButtons() {
        let pressed = held
        held.removeAll()
        for key in pressed { onButton?(key, false) }
    }

    override var focusRingMaskBounds: NSRect { convert(lcd.bounds, from: lcd) }
    override func drawFocusRingMask() { focusRingMaskBounds.fill() }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        releaseButtons()
        return true
    }

    override func viewDidHide() {
        super.viewDidHide()
        releaseButtons()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            releaseButtons()
            openPanel?.cancel(nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(releaseButtons),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class LCDView: NSView {
        let pixels = CALayer()
        var onClick: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            pixels.magnificationFilter = .nearest
            pixels.minificationFilter = .nearest
            pixels.backgroundColor = NSColor.black.cgColor
            pixels.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            pixels.frame = bounds
            layer?.addSublayer(pixels)
        }

        required init?(coder: NSCoder) { nil }
        override func mouseDown(with event: NSEvent) { onClick?() }
    }
}
