import AppKit
import Carbon

@MainActor
final class PlaydatePreviewView: NSView, NSOpenSavePanelDelegate {
    static let caseColor = NSColor(srgbRed: 1, green: 0.77, blue: 0.18, alpha: 1)
    static let bezelColor = NSColor(srgbRed: 38 / 255, green: 36 / 255, blue: 32 / 255, alpha: 1)
    private static let bezelWidth: CGFloat = 5
    private static let bezelRadius: CGFloat = 5
    private static let lcdLight: [UInt8] = [214, 212, 204]
    static let lcdColor = NSColor(srgbRed: CGFloat(lcdLight[0]) / 255, green: CGFloat(lcdLight[1]) / 255,
                                  blue: CGFloat(lcdLight[2]) / 255, alpha: 1)
    static let framebufferColorSpace = CGColorSpace(indexedBaseSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    last: 1, colorTable: [49, 47, 42] + lcdLight)!
    static let scalingPreference = "playdate.preview.integerScaling"
    private static let scalingChanged = Notification.Name("Edit.Playdate.IntegerScalingChanged")
    static var integerScaling: Bool {
        get { UserDefaults.standard.object(forKey: scalingPreference) as? Bool ?? true }
        set {
            guard newValue != integerScaling else { return }
            UserDefaults.standard.set(newValue, forKey: scalingPreference)
            NotificationCenter.default.post(name: scalingChanged, object: nil)
        }
    }

    var onGameChange: ((URL?) -> Void)?
    var onGameTitleChange: (() -> Void)?
    var onButton: ((PlaydateDeviceButton, Bool) -> Void)?
    var onRestart: (() -> Void)?
    var projectDirectory: URL?
    var gamePath: String? { selectedGame?.path }
    var gameTitle: String {
        guard let selectedGame else { return "No Game Selected" }
        if let projectDirectory, let relative = DocumentWindow.worktreePathSuffix(from: projectDirectory, to: selectedGame),
           !relative.isEmpty { return relative }
        return (selectedGame.path as NSString).abbreviatingWithTildeInPath
    }

    let log: PlaydateLogView
    private let housing = NSView()
    private let bezel = NSView()
    private let lcd = LCDView()
    private let indicator = NSImageView()
    private let statusBadge = NSView()
    private let status = NSTextField(labelWithString: "")
    private var held = Set<PlaydateDeviceButton>()
    private var usesIntegerScaling = PlaydatePreviewView.integerScaling
    private var selectedGame: URL?
    private var openPanel: NSOpenPanel?
    private var deviceStatus: PlaydateStatus?
    private var ready = false
    private(set) var canRestart = false

    override var acceptsFirstResponder: Bool { true }

    func focusControls() { window?.makeFirstResponder(self) }

    init(storage: NSTextStorage) {
        log = PlaydateLogView(storage: storage)
        super.init(frame: .zero)
        identifier = .init("Edit.Playdate.Preview")
        wantsLayer = true
        clipsToBounds = true
        housing.wantsLayer = true
        housing.layer?.backgroundColor = Self.caseColor.cgColor
        addSubview(housing)
        addSubview(log)
        bezel.wantsLayer = true
        bezel.layer?.backgroundColor = Self.bezelColor.cgColor
        bezel.layer?.cornerRadius = Self.bezelRadius
        addSubview(bezel)
        focusRingType = .none
        lcd.identifier = .init("Edit.Playdate.LCD")
        lcd.onClick = { [weak self] in self?.focusControls() }
        lcd.setAccessibilityElement(true)
        lcd.setAccessibilityRole(.image)
        lcd.toolTip = "Arrow keys · A → B · S → A · Esc → Menu"
        lcd.setAccessibilityHelp(lcd.toolTip)
        lcd.setAccessibilityLabel("Playdate display")
        addSubview(lcd)

        indicator.identifier = .init("Edit.Playdate.Activity")
        indicator.imageScaling = .scaleProportionallyDown
        indicator.symbolConfiguration = .init(pointSize: 18, weight: .medium)
        indicator.contentTintColor = .white
        indicator.setAccessibilityElement(false)
        let badgeColor = NSColor(white: 0.10, alpha: 0.88).cgColor
        for badge in [indicator, statusBadge] {
            badge.wantsLayer = true
            badge.layer?.backgroundColor = badgeColor
            badge.layer?.cornerRadius = 5
            badge.isHidden = true
            addSubview(badge)
        }
        status.identifier = .init("Edit.Playdate.Status")
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .white
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 1
        statusBadge.addSubview(status)
        NotificationCenter.default.addObserver(self, selector: #selector(scalingDidChange),
                                               name: Self.scalingChanged, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateIndicatorMotion),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func scalingDidChange() {
        usesIntegerScaling = Self.integerScaling
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let backing = window?.backingScaleFactor ?? 2
        let inset = 4 + Self.bezelWidth
        let fit = max(0, min((bounds.width - 2 * inset) / 400, (bounds.height - 2 * inset) / 240)) * backing
        let scale = (usesIntegerScaling && fit >= 1 ? floor(fit) : fit) / backing
        let size = NSSize(width: 400 * scale, height: 240 * scale)
        let spare = bounds.height - size.height - 2 * inset
        let logHeight = spare >= 24 ? floor(spare * backing) / backing : 0
        let (console, device) = bounds.divided(atDistance: logHeight, from: .minYEdge)
        housing.frame = device
        if console.isEmpty && !log.isHidden {
            log.didHide()
            if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: log) { focusControls() }
        }
        log.isHidden = console.isEmpty
        log.frame = console
        let screen = CGRect(x: ((bounds.midX - size.width / 2) * backing).rounded() / backing,
                            y: ((device.midY - size.height / 2) * backing).rounded() / backing,
                            width: size.width, height: size.height)
        if lcd.frame != screen {
            lcd.frame = screen
            bezel.frame = screen.isEmpty ? .zero : screen.insetBy(dx: -Self.bezelWidth, dy: -Self.bezelWidth)
        }
        let side = min(32, screen.width, screen.height)
        indicator.frame = NSRect(x: screen.midX - side / 2, y: screen.midY - side / 2, width: side, height: side)
        let text = status.frame(forAlignmentRect: NSRect(origin: .zero, size: status.intrinsicContentSize)).size
        let width = min(text.width + 10, max(0, bounds.width - 8))
        let height = min(text.height + 4, max(0, bounds.height - 8))
        statusBadge.frame = NSRect(x: bounds.maxX - width - 4, y: device.minY + 4, width: width, height: height)
        status.frame = statusBadge.bounds.insetBy(dx: min(5, width / 2), dy: min(2, height / 2))
    }

    func showFrame(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lcd.pixels.contents = image
        CATransaction.commit()
    }

    func setStatus(_ value: PlaydateStatus, ready: Bool, canRestart: Bool) {
        if self.ready && !ready { releaseButtons() }
        self.ready = ready
        self.canRestart = canRestart
        guard deviceStatus != value else { return }
        deviceStatus = value
        status.stringValue = value.message
        status.toolTip = value.message
        let symbol: String?
        switch value.activity {
        case .ready: symbol = nil
        case .disconnected: symbol = "cable.connector.slash"
        case .connecting: symbol = "cable.connector"
        case .uploading: symbol = "arrow.up.to.line"
        case .downloading: symbol = "arrow.down.to.line"
        case .starting: symbol = "play.fill"
        case .warning: symbol = "exclamationmark.triangle"
        }
        indicator.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        indicator.isHidden = symbol == nil
        statusBadge.isHidden = symbol == nil
        updateIndicatorMotion()
        needsLayout = true
    }

    @objc private func updateIndicatorMotion() {
        let moving: Bool
        switch deviceStatus?.activity {
        case .connecting, .uploading, .downloading, .starting: moving = true
        default: moving = false
        }
        let key = "playdate.activity"
        guard moving, window != nil, !isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            indicator.layer?.removeAnimation(forKey: key)
            return
        }
        guard indicator.layer?.animation(forKey: key) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.52
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        indicator.layer?.add(pulse, forKey: key)
    }

    func setGame(_ url: URL?) {
        guard url != selectedGame else { return }
        selectedGame = url
        onGameTitleChange?()
    }

    func makeGamePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.prompt = "Choose Game"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        // A PDX can be a Finder package or an ordinary directory depending on SDK registration.
        panel.delegate = self
        panel.directoryURL = selectedGame?.deletingLastPathComponent() ?? projectDirectory
        return panel
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guard let flags = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              flags.isDirectory == true else { return false }
        return url.pathExtension.lowercased() == "pdx" || flags.isPackage != true
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard url.pathExtension.lowercased() == "pdx",
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw PlaydateBuildError("Choose a compiled .pdx game.")
        }
    }

    @objc func chooseGame() {
        guard let window, openPanel == nil, window.attachedSheet == nil else { return }
        let panel = makeGamePanel()
        openPanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            openPanel = nil
            if response == .OK, let url = panel.url {
                onGameChange?(url.standardizedFileURL)
                focusControls()
            }
        }
    }

    @objc func restartGame() {
        guard canRestart else { return }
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
        guard window?.firstResponder === self, ready, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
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

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        releaseButtons()
        return true
    }

    override func viewDidHide() {
        super.viewDidHide()
        releaseButtons()
        updateIndicatorMotion()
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateIndicatorMotion()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateIndicatorMotion()
    }

    private final class LCDView: NSView {
        let pixels = CALayer()
        var onClick: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            pixels.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
            pixels.magnificationFilter = .nearest
            pixels.minificationFilter = .nearest
            pixels.backgroundColor = lcdColor.cgColor
            layer?.addSublayer(pixels)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            // CALayer's autoresizing mask rounds each fractional resize and the error accumulates.
            pixels.frame = bounds
        }

        override func mouseDown(with event: NSEvent) { onClick?() }
    }
}

@MainActor
final class PlaydateLogView: NSView {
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
        super.init(frame: .zero)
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
        let follow = logs.frame.isEmpty ? followWhenShown : followsOutput
        logs.frame = bounds
        if follow && !bounds.isEmpty { transcript.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
        placeholder.frame = NSRect(x: 10, y: max(0, bounds.maxY - 22), width: max(0, bounds.width - 20), height: 18)
    }

    var followsOutput: Bool {
        logs.frame.isEmpty ? followWhenShown : logs.documentVisibleRect.maxY >= transcript.bounds.maxY - 2 && transcript.selectedRange().length == 0
    }

    func didAppend(follow: Bool) {
        placeholder.isHidden = storage.length > 0
        if follow && !bounds.isEmpty { transcript.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
    }

    func didHide() { followWhenShown = followsOutput }

    func didShow() { didAppend(follow: followWhenShown) }

}
