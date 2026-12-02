import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
class PlaydateDevicePanelView: NSView {
    enum Kind { case preview, log }
    let kind: Kind

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    func focusControls() { window?.makeFirstResponder(self) }
}

@MainActor
final class PlaydatePreviewView: PlaydateDevicePanelView, NSTextFieldDelegate {
    var onGameChange: ((URL?) -> Void)?
    var onButton: ((PlaydateDeviceButton, Bool) -> Void)?
    var onRestart: (() -> Void)?
    var projectDirectory: URL?

    private let scroller = NSScrollView()
    private let body = FlippedView()
    private let path = NSTextField()
    private let browse = NSButton()
    private let restart = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let lcd = LCDView()
    private var held = Set<PlaydateDeviceButton>()
    private var selectedGame: URL?
    private var openPanel: NSOpenPanel?
    private var deviceStatus = ""
    private var ready = false
    private var invalidPath = false

    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(kind: .preview)
        identifier = .init("Edit.Playdate.Preview")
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
        status.identifier = .init("Edit.Playdate.Status")
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 1

        lcd.identifier = .init("Edit.Playdate.LCD")
        lcd.onClick = { [weak self] in self?.focusControls() }
        lcd.setAccessibilityElement(true)
        lcd.setAccessibilityRole(.image)
        lcd.toolTip = "Arrow keys · A → B · S → A · Esc → Menu"
        lcd.setAccessibilityHelp(lcd.toolTip)
        lcd.setAccessibilityLabel("Playdate display")
        for view in [lcd, path, browse, restart, status] { body.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        scroller.frame = bounds
        let width = scroller.contentSize.width
        guard width > 0 else { return }
        let height = max(scroller.contentSize.height, 60)
        body.frame.size = NSSize(width: width, height: height)
        let inset: CGFloat = 6
        let backing = window?.backingScaleFactor ?? 2
        let controlsHeight: CGFloat = status.stringValue.isEmpty ? 24 : 44
        func displaySize(in area: NSSize) -> NSSize {
            let fit = max(0, min(area.width / 400, area.height / 240)) * backing
            let scale = (fit >= 1 ? floor(fit) : fit) / backing
            return NSSize(width: 400 * scale, height: 240 * scale)
        }
        let stacked = displaySize(in: NSSize(width: width - 2 * inset, height: height - controlsHeight - 3 * inset))
        let beside = displaySize(in: NSSize(width: width - 170 - 3 * inset, height: height - 2 * inset))
        let pathBox: NSRect
        let display: NSSize
        let center: NSPoint
        if beside.width > stacked.width {
            display = beside
            center = NSPoint(x: inset + display.width / 2, y: height / 2)
            let left = 2 * inset + display.width
            pathBox = NSRect(x: left, y: (height - controlsHeight) / 2, width: width - left - inset, height: 24)
        } else {
            display = stacked
            pathBox = NSRect(x: inset, y: inset, width: max(0, width - 2 * inset), height: 24)
            center = NSPoint(x: width / 2, y: (height + controlsHeight + inset) / 2)
        }
        restart.frame = CGRect(x: pathBox.maxX - 27, y: pathBox.minY, width: 27, height: pathBox.height)
        browse.frame = restart.frame.offsetBy(dx: -30, dy: 0)
        path.frame = CGRect(x: pathBox.minX, y: pathBox.minY, width: max(0, browse.frame.minX - pathBox.minX - 3), height: pathBox.height)
        status.frame = CGRect(x: pathBox.minX + 2, y: pathBox.maxY + 2, width: max(0, pathBox.width - 4), height: 18)
        lcd.frame = CGRect(x: ((center.x - display.width / 2) * backing).rounded() / backing,
                           y: ((center.y - display.height / 2) * backing).rounded() / backing,
                           width: display.width, height: display.height)
    }

    func showFrame(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lcd.pixels.contents = image
        CATransaction.commit()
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
        needsLayout = true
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

@MainActor
final class PlaydateLogView: PlaydateDevicePanelView {
    private let logs = NSScrollView()
    private let transcript: NSTextView
    private let manager = NSLayoutManager()
    private let storage: NSTextStorage
    private let placeholder = NSTextField(labelWithString: "Device logs")
    private var followWhenShown = true

    init(storage: NSTextStorage) {
        self.storage = storage
        let container = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        transcript = NSTextView(frame: .zero, textContainer: container)
        super.init(kind: .log)
        identifier = .init("Edit.Playdate.Log")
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
        transcript.textContainerInset = NSSize(width: 5, height: 5)
        transcript.setAccessibilityLabel("Playdate device logs")
        logs.documentView = transcript
        placeholder.textColor = .tertiaryLabelColor
        placeholder.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        placeholder.isHidden = storage.length > 0
        addSubview(logs)
        addSubview(placeholder)
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { storage.removeLayoutManager(manager) }

    override func layout() {
        super.layout()
        logs.frame = bounds
        placeholder.frame = NSRect(x: 10, y: max(0, bounds.maxY - 22), width: max(0, bounds.width - 20), height: 18)
    }

    var followsOutput: Bool {
        logs.documentVisibleRect.maxY >= transcript.bounds.maxY - 2 && transcript.selectedRange().length == 0
    }

    func didAppend(follow: Bool) {
        placeholder.isHidden = storage.length > 0
        if follow { transcript.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
    }

    func didHide() { followWhenShown = followsOutput }

    func didShow() { didAppend(follow: followWhenShown) }

    override func focusControls() { window?.makeFirstResponder(transcript) }
}
