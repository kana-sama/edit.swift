import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
final class PlaydateDevicePanelView: NSView, NSTextFieldDelegate {
    var onGameChange: ((URL?) -> Void)?
    var onButton: ((PlaydateDeviceButton, Bool) -> Void)?
    var projectDirectory: URL?

    private let scroller = NSScrollView()
    private let body = FlippedView()
    private let path = NSTextField()
    private let browse = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let lcd = LCDView()
    private let logs = NSScrollView()
    private let transcript = NSTextView()
    private let divider = NSBox()
    private let emptyLog = NSTextField(labelWithString: "Device logs")
    private var keys: [PlaydateDeviceButton: DeviceKey] = [:]
    private var held: [Input: PlaydateDeviceButton] = [:]
    private var selectedGame: URL?
    private var openPanel: NSOpenPanel?
    private var deviceStatus = ""
    private var ready = false
    private var invalidPath = false

    private enum Input: Hashable {
        case keyboard(UInt16)
        case mouse(PlaydateDeviceButton)
        case accessibility(PlaydateDeviceButton)
    }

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
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 2

        lcd.identifier = .init("Edit.Playdate.LCD")
        lcd.onClick = { [weak self] in self?.focusControls() }
        lcd.setAccessibilityElement(true)
        lcd.setAccessibilityRole(.image)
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
        for view in [lcd, path, browse, status, divider, logs, emptyLog] { body.addSubview(view) }

        let buttons: [(PlaydateDeviceButton, String, String)] = [
            (.up, "↑", "Up"), (.left, "←", "Left"), (.right, "→", "Right"), (.down, "↓", "Down"),
            (.menu, "Menu", "Menu"), (.b, "B", "B"), (.a, "A", "A"),
        ]
        for (key, title, label) in buttons {
            let button = DeviceKey(title: title, target: self, action: #selector(activateKey(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.setAccessibilityLabel(label)
            button.toolTip = key == .menu ? "Menu (Esc)" : label
            button.isEnabled = false
            button.onMouse = { [weak self] down in
                if down { self?.focusControls() }
                self?.input(.mouse(key), key: key, down: down)
            }
            keys[key] = button
            body.addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        scroller.frame = bounds
        let width = scroller.contentSize.width
        guard width > 0 else { return }
        let wide = width >= 440 && bounds.height < 420
        let height = max(scroller.contentSize.height, wide ? 166 : 316)
        let backing = window?.backingScaleFactor ?? 2
        func pixelScale(width: CGFloat, height: CGFloat) -> CGFloat {
            let fit = max(0, min(width / 400, height / 240)) * backing
            return (fit >= 1 ? floor(fit) : fit) / backing
        }
        body.frame.size = NSSize(width: width, height: height)
        let inset: CGFloat = 10
        let logTop: CGFloat
        let controls: CGRect
        let displayBox: CGRect
        let pathBox: CGRect
        if wide {
            logTop = min(height - 34, max(132, floor(height * 0.68)))
            let leftWidth = min(width * 0.48, (logTop - 12) * 5 / 3 + 2 * inset)
            displayBox = CGRect(x: inset, y: 6, width: leftWidth - 2 * inset, height: logTop - 12)
            pathBox = CGRect(x: leftWidth + 6, y: 5, width: width - leftWidth - inset - 6, height: 25)
            controls = CGRect(x: pathBox.minX, y: logTop - 65, width: pathBox.width, height: 60)
        } else {
            pathBox = CGRect(x: inset, y: 6, width: width - 2 * inset, height: 25)
            let displayHeight = pixelScale(width: pathBox.width, height: max(40, height - 182)) * 240
            displayBox = CGRect(x: inset, y: 62, width: pathBox.width, height: displayHeight)
            controls = CGRect(x: inset, y: displayBox.maxY + 4, width: pathBox.width, height: 60)
            logTop = controls.maxY + 6
        }
        browse.frame = CGRect(x: pathBox.maxX - 27, y: pathBox.minY, width: 27, height: pathBox.height)
        path.frame = CGRect(x: pathBox.minX, y: pathBox.minY, width: max(1, pathBox.width - 31), height: pathBox.height)
        status.frame = CGRect(x: pathBox.minX + 2, y: pathBox.maxY + 2, width: pathBox.width - 4, height: 29)
        let scale = pixelScale(width: displayBox.width, height: displayBox.height)
        lcd.frame = CGRect(x: (displayBox.midX * backing - 200 * scale * backing).rounded() / backing,
                           y: (displayBox.midY * backing - 120 * scale * backing).rounded() / backing,
                           width: 400 * scale, height: 240 * scale)

        let groupWidth = min(controls.width, 295)
        let left = floor(controls.minX + (wide ? 0 : (controls.width - groupWidth) / 2))
        let step = min(31, max(18, groupWidth / 9))
        let center = controls.midY
        func place(_ key: PlaydateDeviceButton, x: CGFloat, y: CGFloat, width: CGFloat) {
            keys[key]?.frame = CGRect(x: left + x, y: y - 11, width: width, height: 22)
        }
        place(.up, x: step, y: center - 19, width: step)
        place(.down, x: step, y: center + 19, width: step)
        place(.left, x: 0, y: center, width: step)
        place(.right, x: 2 * step, y: center, width: step)
        place(.menu, x: (groupWidth - 44) / 2, y: center, width: 44)
        place(.b, x: groupWidth - 2 * step - 2, y: center + 6, width: step)
        place(.a, x: groupWidth - step, y: center - 6, width: step)
        divider.frame = CGRect(x: 0, y: logTop, width: width, height: 1)
        logs.frame = CGRect(x: 0, y: logTop + 1, width: width, height: max(0, height - logTop - 1))
        emptyLog.frame = CGRect(x: inset, y: logTop + 6, width: width - 2 * inset, height: 16)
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

    func setStatus(_ text: String, ready: Bool) {
        deviceStatus = text
        if self.ready && !ready { releaseButtons() }
        self.ready = ready
        for button in keys.values { button.isEnabled = ready }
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

    func focusControls() { window?.makeFirstResponder(self) }
    override func mouseDown(with event: NSEvent) { focusControls() }

    private func mappedKey(_ code: UInt16) -> PlaydateDeviceButton? {
        switch Int(code) {
        case kVK_UpArrow: .up
        case kVK_DownArrow: .down
        case kVK_LeftArrow: .left
        case kVK_RightArrow: .right
        case kVK_ANSI_A: .a
        case kVK_ANSI_B: .b
        case kVK_Escape: .menu
        default: nil
        }
    }

    override func keyDown(with event: NSEvent) {
        guard ready, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let key = mappedKey(event.keyCode) else { super.keyDown(with: event); return }
        if !event.isARepeat { input(.keyboard(event.keyCode), key: key, down: true) }
    }

    override func keyUp(with event: NSEvent) {
        guard let key = held[.keyboard(event.keyCode)] else { super.keyUp(with: event); return }
        input(.keyboard(event.keyCode), key: key, down: false)
    }

    @objc private func activateKey(_ sender: NSButton) {
        guard let key = keys.first(where: { $0.value === sender })?.key else { return }
        input(.accessibility(key), key: key, down: true)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            self?.input(.accessibility(key), key: key, down: false)
        }
    }

    private func input(_ source: Input, key: PlaydateDeviceButton, down: Bool) {
        let wasDown = held.values.contains(key)
        if down {
            guard ready else { return }
            held[source] = key
        } else {
            held.removeValue(forKey: source)
        }
        guard wasDown != held.values.contains(key) else { return }
        keys[key]?.highlight(down)
        onButton?(key, down)
    }

    @objc func releaseButtons() {
        let pressed = Set(held.values)
        held.removeAll()
        for key in pressed {
            keys[key]?.highlight(false)
            onButton?(key, false)
        }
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

    private final class DeviceKey: NSButton {
        var onMouse: ((Bool) -> Void)?
        override var acceptsFirstResponder: Bool { false }
        override func mouseDown(with event: NSEvent) { if isEnabled { onMouse?(true) } }
        override func mouseUp(with event: NSEvent) { onMouse?(false) }
    }
}
