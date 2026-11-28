import AppKit
import AVFoundation
import Carbon

@MainActor
final class PlaydateSimulatorWindow: NSObject, NSWindowDelegate {
    private(set) static var current: PlaydateSimulatorWindow?
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 448, height: 364),
                        styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true)
    let controls = PlaydateControls()
    private let display = AVSampleBufferDisplayLayer()
    private let screen = NSView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "Try Again", target: nil, action: nil)
    private let runtime = PlaydateRuntime()
    private lazy var capture = PlaydateCapture(layer: display)
    private var launch: Task<Void, Never>?
    private let testing: Bool

    static func show(relativeTo parent: NSWindow) {
        let controller = current ?? PlaydateSimulatorWindow()
        current = controller
        let panel = controller.panel
        if panel.parent !== parent {
            if let previous = panel.parent {
                NotificationCenter.default.removeObserver(controller, name: NSWindow.willCloseNotification, object: previous)
                previous.removeChildWindow(panel)
            }
            let frame = parent.frame
            panel.setFrameTopLeftPoint(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY + panel.frame.height / 2))
            parent.addChildWindow(panel, ordered: .above)
            NotificationCenter.default.addObserver(controller, selector: #selector(controller.close),
                                                   name: NSWindow.willCloseNotification, object: parent)
        }
        if !controller.testing {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(controller.controls)
            if controller.launch == nil { controller.start() }
        }
    }

    private override init() {
        testing = (NSApp.delegate as? Edit)?.isAgentCheck == true
        super.init()
        panel.title = "Playdate Simulator"
        panel.delegate = self
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.tabbingMode = .disallowed
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        if testing {
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
        }
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        panel.contentView = content
        screen.wantsLayer = true
        display.videoGravity = .resizeAspect
        display.magnificationFilter = .nearest
        display.backgroundColor = NSColor.black.cgColor
        screen.layer = display
        screen.setAccessibilityElement(true)
        screen.setAccessibilityLabel("Playdate display")
        message.alignment = .center
        message.maximumNumberOfLines = 6
        retry.target = self
        retry.action = #selector(start)
        let status = NSStackView(views: [message, retry])
        status.orientation = .vertical
        status.spacing = 10
        for view in [screen, controls, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            screen.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            screen.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            screen.widthAnchor.constraint(equalToConstant: 400),
            screen.heightAnchor.constraint(equalToConstant: 240),
            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            controls.heightAnchor.constraint(equalToConstant: 108),
            status.centerXAnchor.constraint(equalTo: screen.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: screen.centerYAnchor),
            status.widthAnchor.constraint(equalTo: screen.widthAnchor, constant: -32),
            message.widthAnchor.constraint(equalTo: status.widthAnchor)
        ])
        controls.onKey = { [weak self] code, down in self?.runtime.key(code, down: down) }
        runtime.onFailure = { [weak self] reason in self?.failed(reason) }
        statusMessage("Starting Playdate Simulator…")
        NotificationCenter.default.addObserver(self, selector: #selector(quit),
                                               name: NSApplication.willTerminateNotification, object: NSApp)
    }

    @objc private func start() {
        launch?.cancel()
        controls.releaseKeys()
        controls.isReady = false
        capture.stop()
        runtime.stop()
        launch = Task { [weak self] in
            guard let self else { return }
            let sdk: URL
            do {
                sdk = try await Task.detached { try PlaydateSession.installedSDK() }.value
            } catch {
                if !Task.isCancelled { failed(error.localizedDescription) }
                return
            }
            guard !Task.isCancelled else { return }
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                statusMessage("Allow Edit to record the simulator window in System Settings → Privacy & Security → Screen & System Audio Recording. Then reopen Edit.", retryable: true)
                return
            }
            guard PlaydateSourceWindow.hasAccessibilityAccess(prompt: true),
                  CGPreflightPostEventAccess() || CGRequestPostEventAccess() else {
                statusMessage("Allow Edit in System Settings → Privacy & Security → Accessibility to position the simulator window and send button presses. Then try again.", retryable: true)
                return
            }
            statusMessage("Starting Playdate Simulator…")
            do {
                let pid = try await runtime.start(using: sdk)
                try Task.checkCancellation()
                try await capture.start(pid: pid) { [weak self] reason in self?.failed(reason) }
                try Task.checkCancellation()
                statusMessage(nil)
                controls.isReady = true
                panel.makeFirstResponder(controls)
            } catch {
                if !Task.isCancelled { failed(error.localizedDescription) }
            }
        }
    }

    private func statusMessage(_ text: String?, retryable: Bool = false) {
        screen.isHidden = text != nil
        message.stringValue = text ?? ""
        message.isHidden = text == nil
        retry.isHidden = !retryable
    }

    private func failed(_ reason: String) {
        launch?.cancel()
        controls.releaseKeys()
        controls.isReady = false
        capture.stop()
        runtime.stop()
        statusMessage(reason, retryable: true)
    }

    @objc private func close() { panel.close() }

    @objc private func quit() {
        runtime.stop(immediately: true)
        panel.close()
    }

    func windowDidResignKey(_ notification: Notification) { controls.releaseKeys() }

    func windowWillClose(_ notification: Notification) {
        launch?.cancel()
        controls.releaseKeys()
        capture.stop()
        runtime.stop()
        NotificationCenter.default.removeObserver(self)
        panel.parent?.removeChildWindow(panel)
        Self.current = nil
    }
}

@MainActor
final class PlaydateControls: NSView {
    var onKey: ((CGKeyCode, Bool) -> Void)?
    var isReady = true {
        didSet { for button in buttons.values { button.isEnabled = isReady } }
    }
    private var buttons: [CGKeyCode: NSButton] = [:]
    private var held = Set<CGKeyCode>()
    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        let bindings = [
            ("▲", "Up", kVK_UpArrow, -145, -26), ("▼", "Down", kVK_DownArrow, -145, 26),
            ("◀", "Left", kVK_LeftArrow, -178, 0), ("▶", "Right", kVK_RightArrow, -112, 0),
            ("Menu", "Menu", kVK_Escape, 0, 0), ("B", "B", kVK_ANSI_A, 110, 10), ("A", "A", kVK_ANSI_S, 162, -8)
        ]
        for (title, label, key, x, y) in bindings {
            let button = PlaydateButton(title: title, target: self, action: #selector(click(_:)))
            button.tag = key
            button.setAccessibilityLabel(label)
            let shortcut = [kVK_ANSI_S: "S", kVK_ANSI_A: "A", kVK_Escape: "Esc"][key] ?? title
            button.toolTip = "\(label) (\(shortcut))"
            button.bezelStyle = .rounded
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.centerXAnchor.constraint(equalTo: centerXAnchor, constant: CGFloat(x)),
                button.centerYAnchor.constraint(equalTo: centerYAnchor, constant: CGFloat(y)),
                button.widthAnchor.constraint(equalToConstant: label == "Menu" ? 64 : 42)
            ])
            let code = CGKeyCode(key)
            button.onHold = { [weak self] down in self?.setKey(code, down: down) }
            buttons[code] = button
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func click(_ button: PlaydateButton) {
        if button.trackingPress { return }
        let code = CGKeyCode(button.tag)
        guard !held.contains(code) else { return }
        setKey(code, down: true)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(65))
            self?.setKey(code, down: false)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard buttons[event.keyCode] != nil,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        else { super.keyDown(with: event); return }
        if !event.isARepeat { setKey(event.keyCode, down: true) }
    }

    override func keyUp(with event: NSEvent) {
        guard held.contains(event.keyCode) else { super.keyUp(with: event); return }
        setKey(event.keyCode, down: false)
    }

    func releaseKeys() {
        for code in held { setKey(code, down: false) }
    }

    private func setKey(_ code: CGKeyCode, down: Bool) {
        if down {
            guard isReady, held.insert(code).inserted else { return }
        } else {
            guard held.remove(code) != nil else { return }
        }
        buttons[code]?.highlight(down)
        onKey?(code, down)
    }
}

private final class PlaydateButton: NSButton {
    var onHold: ((Bool) -> Void)?
    private(set) var trackingPress = false
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        trackingPress = true
        onHold?(true)
        super.mouseDown(with: event)
        onHold?(false)
        trackingPress = false
    }
}
