import AppKit

@MainActor
final class LanguageServerStatusPopover: NSObject, NSPopoverDelegate {
    enum Indicator: Equatable {
        case ready, stopped, partial, busy

        init?(states: [LanguageServerSession.State], hasProgress: Bool) {
            guard !states.isEmpty else { return nil }
            if hasProgress || states.contains(.starting) || states.contains(.stopping) { self = .busy }
            else if states.allSatisfy({ $0 == .ready }) { self = .ready }
            else if states.contains(.ready) { self = .partial }
            else { self = .stopped }
        }

        var color: NSColor? {
            switch self {
            case .ready: .systemGreen
            case .stopped: .systemRed
            case .partial: .systemYellow
            case .busy: nil
            }
        }
    }

    private let statusButton = StatusButton()
    var button: NSButton { statusButton }
    var indicator: Indicator? { statusButton.indicator }
    private let popover: NSPopover
    private let stack = NSStackView()
    private let perform: (LanguageServer, LanguageServerCommand) -> Void
    private let selectZigServer: (LanguageServer) -> Void
    private var cards: [LanguageServer: ServerPopoverCard] = [:]
    private var visibleServers: [LanguageServer] = []

    struct ServerStatus {
        let server: LanguageServer
        let state: LanguageServerSession.State
        let progress: [LSPWorkDoneActivity]
        let enabled: Set<LanguageServerCommand>
    }

    init(popover: NSPopover = NSPopover(), perform: @escaping (LanguageServer, LanguageServerCommand) -> Void,
         selectZigServer: @escaping (LanguageServer) -> Void) {
        self.popover = popover
        self.selectZigServer = selectZigServer
        self.perform = perform
        super.init()

        button.identifier = .init("Edit.LanguageServer.Status")
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.title = ""
        button.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(toggle(_:))
        button.isHidden = true

        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
    }

    func update(_ statuses: [ServerStatus]) {
        if statuses.isEmpty { close() }
        button.isHidden = statuses.isEmpty
        statusButton.indicator = Indicator(states: statuses.map(\.state), hasProgress: statuses.contains { !$0.progress.isEmpty })
        // Both Zig providers occupy the same card, including while its controls have focus.
        let servers = statuses.map { $0.server.handles(.zig) ? .zls : $0.server }
        let descriptions = zip(servers, statuses).map { key, status in
            let card = cards[key] ?? ServerPopoverCard(server: status.server, selectZigServer: selectZigServer, perform: perform)
            cards[key] = card
            return card.update(status)
        }
        let summary = (["Language Servers"] + descriptions).joined(separator: ", ")
        button.setAccessibilityLabel(summary)
        button.toolTip = summary

        guard servers != visibleServers else { return }
        for key in visibleServers where !servers.contains(key) {
            if let card = cards.removeValue(forKey: key) {
                stack.removeArrangedSubview(card)
                card.removeFromSuperview()
            }
        }
        for (index, key) in servers.enumerated() {
            guard let card = cards[key], stack.arrangedSubviews.firstIndex(of: card) != index else { continue }
            if card.superview === stack { stack.removeArrangedSubview(card) }
            stack.insertArrangedSubview(card, at: index)
        }
        visibleServers = servers
        if popover.isShown { sizeContent() }
    }

    private func sizeContent() {
        let size = stack.fittingSize
        // AppKit reads the content view's current frame when it first presents the popover.
        stack.setFrameSize(size)
        stack.layoutSubtreeIfNeeded()
        popover.contentSize = size
    }

    @objc private func toggle(_ sender: NSButton) {
        if popover.isShown {
            close()
            return
        }
        guard sender.window != nil, !sender.isHiddenOrHasHiddenAncestor else { return }
        sizeContent()
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    func close() {
        if popover.isShown { popover.close() }
    }

    func popoverDidClose(_ notification: Notification) {
        cards[.zls]?.hideChooser(restoreFocus: false)
    }

#if EDIT_AGENT_CHECKS
    var contentForCheck: NSView {
        sizeContent()
        return stack
    }
#endif
}

@MainActor
enum LanguageServerLogo {
    static func image(for server: LanguageServer) -> NSImage? { logos[server] }

    private static let logos: [LanguageServer: NSImage] = {
        let folder = "LanguageServerLogos"
        let bundled = Bundle.main.resourceURL?.appending(path: folder, directoryHint: .isDirectory)
        let directory: URL?
        #if SWIFT_PACKAGE
        if let bundled, FileManager.default.fileExists(atPath: bundled.path) {
            directory = bundled
        } else {
            directory = Bundle.module.resourceURL?.appending(path: folder, directoryHint: .isDirectory)
        }
        #else
        directory = bundled
        #endif
        guard let directory else { return [:] }
        func load(_ name: String) -> NSImage? {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            guard let image = NSImage(contentsOf: file), image.size.width > 0, image.size.height > 0 else { return nil }
            return image
        }
        var logos: [LanguageServer: NSImage] = [:]
        logos[.zls] = load("zls.svg")
        logos[.zigAnalyzer] = load("zig-analyzer.svg")
        if let swiftlang = load("swiftlang.png"), let clangd = load("clangd.svg") {
            let height: CGFloat = 16
            let spacing: CGFloat = 4
            let swiftWidth = height * swiftlang.size.width / swiftlang.size.height
            let clangWidth = height * clangd.size.width / clangd.size.height
            let size = NSSize(width: swiftWidth + spacing + clangWidth, height: height)
            logos[.sourceKit] = NSImage(size: size, flipped: false) { rect in
                let scale = rect.height / height
                swiftlang.draw(in: NSRect(x: rect.minX, y: rect.minY, width: swiftWidth * scale, height: rect.height))
                clangd.draw(in: NSRect(x: rect.minX + (swiftWidth + spacing) * scale, y: rect.minY,
                                      width: clangWidth * scale, height: rect.height))
                return true
            }
        }
        return logos
    }()
}

@MainActor
private final class ServerPopoverCard: NSView {
    private var server: LanguageServer
    private let overview = NSView()
    private let logo = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let dot = NSImageView()
    private let restart = CardActionButton()
    private let toggle = CardActionButton()
    private var disclosure: NSButton?
    private var chooser: ZigServerChooser?
    private var toggleCommand: LanguageServerCommand = .start
    private let perform: (LanguageServer, LanguageServerCommand) -> Void

    init(server: LanguageServer, selectZigServer: @escaping (LanguageServer) -> Void,
         perform: @escaping (LanguageServer, LanguageServerCommand) -> Void) {
        self.server = server
        self.perform = perform
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
        widthAnchor.constraint(equalToConstant: 266).isActive = true
        heightAnchor.constraint(equalToConstant: 112).isActive = true
        inset(overview)
        configureOverview()
        if server.handles(.zig) {
            let picker = ZigServerChooser(onBack: { [weak self] in self?.hideChooser() }, onSelect: { [weak self] chosen in
                guard let self else { return }
                hideChooser()
                if chosen != self.server { selectZigServer(chosen) }
            })
            picker.isHidden = true
            inset(picker)
            chooser = picker
        }
    }

    required init?(coder: NSCoder) { nil }

    private func inset(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    private func configureOverview() {
        logo.identifier = .init("Edit.LanguageServer.logo")
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.contentTintColor = .secondaryLabelColor
        logo.setAccessibilityElement(false)
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        detail.identifier = .init("Edit.LanguageServer.detail")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        for label in [name, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.imageScaling = .scaleProportionallyUpOrDown
        dot.setAccessibilityElement(false)
        let header = NSView()
        let statusLine = NSStackView(views: [dot, detail])
        statusLine.spacing = 6
        let labels = NSStackView(views: [name, statusLine])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        for view in [logo, labels] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        var labelsEnd = header.trailingAnchor
        if server.handles(.zig) {
            let arrow = NSImageView()
            arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
            arrow.contentTintColor = .tertiaryLabelColor
            arrow.setAccessibilityElement(false)
            arrow.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(arrow)
            let button = NSButton(title: "", target: self, action: #selector(showChooser(_:)))
            button.identifier = .init("Edit.LanguageServer.zigServer")
            button.isBordered = false
            button.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(button)
            disclosure = button
            labelsEnd = arrow.leadingAnchor
            NSLayoutConstraint.activate([
                arrow.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                arrow.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                arrow.widthAnchor.constraint(equalToConstant: 13),
                button.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                button.topAnchor.constraint(equalTo: header.topAnchor),
                button.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            ])
        }
        restart.configure(.restart, server: server, target: self, action: #selector(performRestart(_:)))
        toggle.configure(.start, server: server, target: self, action: #selector(performToggle(_:)))
        for view in [header, restart, toggle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            overview.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: overview.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: overview.trailingAnchor),
            header.topAnchor.constraint(equalTo: overview.topAnchor),
            header.bottomAnchor.constraint(equalTo: restart.topAnchor, constant: -14),
            logo.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            logo.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: 22),
            logo.heightAnchor.constraint(equalTo: logo.widthAnchor),
            labels.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(equalTo: labelsEnd, constant: -4),
            labels.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            statusLine.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalTo: dot.widthAnchor),
            restart.leadingAnchor.constraint(equalTo: overview.leadingAnchor),
            restart.bottomAnchor.constraint(equalTo: overview.bottomAnchor),
            restart.heightAnchor.constraint(equalToConstant: 29),
            toggle.leadingAnchor.constraint(equalTo: restart.trailingAnchor, constant: 7),
            toggle.widthAnchor.constraint(equalTo: restart.widthAnchor, multiplier: 1 / 1.15),
            toggle.trailingAnchor.constraint(equalTo: overview.trailingAnchor),
            toggle.topAnchor.constraint(equalTo: restart.topAnchor),
            toggle.bottomAnchor.constraint(equalTo: restart.bottomAnchor),
        ])
    }

    func update(_ status: LanguageServerStatusPopover.ServerStatus) -> String {
        let changed = server != status.server
        server = status.server
        if changed || name.stringValue.isEmpty {
            name.stringValue = server.name
            logo.image = LanguageServerLogo.image(for: server) ?? NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
            setAccessibilityLabel(server.name)
            disclosure?.setAccessibilityLabel("Choose Zig language server, currently \(server.name)")
            if let chooser, !chooser.isHidden { chooser.select(server) }
        }
        let state = status.state
        let work = status.progress.map { activity in
            activity.title + (activity.percentage.map { " (\($0)%)" } ?? "")
        }
        let activity = work.count > 1 ? "\(work.count) operations in progress" : work.first ?? state.title
        detail.stringValue = state == .starting ? state.title : activity
        let descriptions = zip(work, status.progress).map { title, activity in
            guard let message = activity.message, !message.isEmpty else { return title }
            return "\(title) — \(message)"
        }
        let statusDescription = descriptions.isEmpty
            ? state.failureReason ?? state.title
            : ([state.title] + descriptions).joined(separator: ", ")
        overview.toolTip = statusDescription
        detail.toolTip = statusDescription
        detail.setAccessibilityLabel(statusDescription)
        disclosure?.toolTip = "Choose Zig language server · \(statusDescription)"
        switch state {
        case .ready: dot.contentTintColor = work.isEmpty ? .systemGreen : .systemYellow
        case .starting, .stopping: dot.contentTintColor = .systemYellow
        default: dot.contentTintColor = .systemRed
        }
        let command: LanguageServerCommand = [.starting, .ready, .stopping].contains(state) ? .stop : .start
        if command != toggleCommand || changed {
            toggleCommand = command
            toggle.display(command, server: server)
        }
        if changed { restart.display(.restart, server: server) }
        toggle.isEnabled = status.enabled.contains(command)
        restart.isEnabled = status.enabled.contains(.restart)
        return "\(server.name) \(statusDescription)"
    }

    @objc private func showChooser(_ sender: NSButton) {
        guard let chooser else { return }
        chooser.select(server)
        overview.isHidden = true
        chooser.isHidden = false
        chooser.focusSelection()
    }

    func hideChooser(restoreFocus: Bool = true) {
        guard let chooser, !chooser.isHidden else { return }
        chooser.isHidden = true
        overview.isHidden = false
        if restoreFocus { window?.makeFirstResponder(disclosure) }
    }

    @objc private func performToggle(_ sender: NSButton) { perform(server, toggleCommand) }
    @objc private func performRestart(_ sender: NSButton) { perform(server, .restart) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.6 : 0.12).setStroke()
        path.stroke()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }
}

@MainActor
private final class CardActionButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    func configure(_ command: LanguageServerCommand, server: LanguageServer, target: AnyObject, action: Selector) {
        identifier = .init(command == .restart ? "Edit.LanguageServer.restart" : "Edit.LanguageServer.toggle")
        self.target = target
        self.action = action
        isBordered = false
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 12, weight: .medium)
        display(command, server: server)
    }

    func display(_ command: LanguageServerCommand, server: LanguageServer) {
        title = command.rawValue.capitalized
        let symbol: String = switch command {
        case .start: "play"
        case .stop: "stop"
        case .restart: "arrow.clockwise"
        }
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        toolTip = command.title
        setAccessibilityLabel("\(title) \(server.name)")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        super.draw(dirtyRect)
    }
}

@MainActor
private final class StatusButton: NSButton {
    var indicator: LanguageServerStatusPopover.Indicator? {
        didSet {
            guard indicator != oldValue else { return }
            let busy = indicator == .busy
            let animated = busy && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let symbol = busy ? "hourglass" : "server.rack"
            image = animated ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if animated {
                spinner.startAnimation(nil)
            } else if oldValue == .busy {
                spinner.stopAnimation(nil)
            }
            needsDisplay = true
        }
    }

    private lazy var spinner: StatusSpinner = {
        let spinner = StatusSpinner()
        spinner.identifier = .init("Edit.LanguageServer.progress")
        spinner.style = .spinning
        spinner.isIndeterminate = true
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 14),
            spinner.heightAnchor.constraint(equalTo: spinner.widthAnchor),
        ])
        return spinner
    }()

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: max(29, size.width), height: max(21, size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let fill = indicator?.color else { return }
        let dot = NSBezierPath(ovalIn: NSRect(x: bounds.midX + 4, y: bounds.midY - 8, width: 6, height: 6))
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = fill.withAlphaComponent(0.72)
        glow.shadowOffset = .zero
        glow.shadowBlurRadius = 3
        glow.set()
        fill.setFill()
        dot.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor
private final class StatusSpinner: NSProgressIndicator {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
