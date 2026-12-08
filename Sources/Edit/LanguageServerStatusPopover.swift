import AppKit

@MainActor
final class LanguageServerStatusPopover: NSObject, NSPopoverDelegate {
    fileprivate static let cardWidth: CGFloat = 266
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
    private let grid = ServerCardStack()
    private let scroll = NSScrollView()
    enum EditorAction: Equatable { case hotSwap, restart }

    private lazy var editCard = EditUsageCard { [weak self] action in
        guard let self, editorActionsEnabled() else { return }
        close()
        performEditorAction(action)
    }
    private lazy var terminalCard = TerminalUsageCard { [weak self] in
        self?.stopTerminalSessions()
    }
    private let editorActionsEnabled: () -> Bool
    private let performEditorAction: (EditorAction) -> Void
    private let terminalStopEnabled: () -> Bool
    private let stopTerminals: () -> Void
    private let perform: (LanguageServer, LanguageServerCommand) -> Void
    private var cards: [LanguageServer: ServerPopoverCard] = [:]
    private var visibleServers: [LanguageServer] = []
    private var statuses: [ServerStatus] = []
    private let monitor: ProcessUsageMonitor
    private var observation: ProcessUsageMonitor.Observation?
    private var preparingOpen: Task<Void, Never>?

    struct ServerStatus {
        let server: LanguageServer
        let state: LanguageServerSession.State
        let progress: [LSPWorkDoneActivity]
        let enabled: Set<LanguageServerCommand>
        var processIdentifier: @MainActor () -> pid_t? = { nil }
    }

    init(popover: NSPopover = NSPopover(), monitor: ProcessUsageMonitor = ProcessUsageMonitor(),
         editorActionsEnabled: @escaping () -> Bool = { false }, performEditorAction: @escaping (EditorAction) -> Void = { _ in },
         terminalStopEnabled: @escaping () -> Bool = { false }, stopTerminals: @escaping () -> Void = {},
         perform: @escaping (LanguageServer, LanguageServerCommand) -> Void) {
        self.popover = popover
        self.monitor = monitor
        self.editorActionsEnabled = editorActionsEnabled
        self.performEditorAction = performEditorAction
        self.terminalStopEnabled = terminalStopEnabled
        self.stopTerminals = stopTerminals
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
        button.setAccessibilityLabel("Process Usage and Language Servers")
        button.toolTip = "Process Usage and Language Servers"

        grid.orientation = .vertical
        grid.alignment = .width
        grid.spacing = 6
        grid.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        let controller = NSViewController()
        controller.view = scroll
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
        arrangeCards()
    }

    func update(_ statuses: [ServerStatus]) {
        self.statuses = statuses
        statusButton.indicator = Indicator(states: statuses.map(\.state), hasProgress: statuses.contains { !$0.progress.isEmpty })
        let servers = statuses.map(\.server)
        let descriptions = statuses.map { status in
            let server = status.server
            let card = cards[server] ?? ServerPopoverCard(server: server, perform: perform)
            cards[server] = card
            return card.update(status)
        }
        let summary = (["Process Usage and Language Servers"] + descriptions).joined(separator: ", ")
        button.setAccessibilityLabel(summary)
        button.toolTip = summary

        if servers != visibleServers {
            for key in visibleServers where !servers.contains(key) { cards.removeValue(forKey: key) }
            visibleServers = servers
            arrangeCards()
            if popover.isShown { sizeContent() }
        }
        if popover.isShown { displayReadings() }
    }

    private var orderedCards: [ProcessCard] { [editCard, terminalCard] + visibleServers.compactMap { cards[$0] } }

    private func arrangeCards() {
        for row in grid.arrangedSubviews {
            if let row = row as? NSStackView {
                for card in row.arrangedSubviews {
                    row.removeArrangedSubview(card)
                    card.removeFromSuperview()
                }
            }
            grid.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let cards: [NSView] = orderedCards
        for start in stride(from: 0, to: cards.count, by: 2) {
            var views = Array(cards[start..<min(start + 2, cards.count)])
            if views.count == 1 {
                let spacer = NSView()
                spacer.widthAnchor.constraint(equalToConstant: Self.cardWidth).isActive = true
                views.append(spacer)
            }
            let row = NSStackView(views: views)
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            grid.addArrangedSubview(row)
        }
    }

    private func sizeContent() {
        let size = grid.fittingSize
        // The same cards fit compact displays through AppKit's overlay scroller.
        let heightLimit = button.window?.screen.map { $0.visibleFrame.height - 40 } ?? size.height
        let visible = NSSize(width: size.width, height: min(size.height, heightLimit))
        grid.setFrameSize(size)
        grid.layoutSubtreeIfNeeded()
        scroll.hasVerticalScroller = size.height > visible.height
        scroll.setFrameSize(visible)
        popover.contentSize = visible
    }

    @objc private func toggle(_ sender: NSButton) {
        if popover.isShown || preparingOpen != nil {
            close()
            return
        }
        guard sender.window != nil, !sender.isHiddenOrHasHiddenAncestor else { return }
        let livePIDs = statuses.compactMap { $0.processIdentifier() }
        if monitor.hasReadings(for: livePIDs) {
            present(from: sender)
        } else {
            let wasKey = sender.window?.isKeyWindow == true
            preparingOpen = Task { [weak self, weak sender, monitor] in
                await monitor.prepareReadings(for: livePIDs)
                guard !Task.isCancelled, let self, let sender else { return }
                preparingOpen = nil
                guard !wasKey || sender.window?.isKeyWindow == true else { return }
                present(from: sender)
            }
        }
    }

    private func present(from sender: NSButton) {
        guard sender.window != nil, !sender.isHiddenOrHasHiddenAncestor else { return }
        editCard.setActionsEnabled(editorActionsEnabled())
        displayReadings()
        sizeContent()
        scroll.contentView.scroll(to: .zero)
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        if popover.isShown {
            observation = monitor.observe { [weak self] in self?.displayReadings() }
        }
    }

    func close() {
        preparingOpen?.cancel()
        preparingOpen = nil
        observation = nil
        if popover.isShown { popover.close() }
    }

    func popoverDidClose(_ notification: Notification) { observation = nil }

    private func stopTerminalSessions() {
        if terminalStopEnabled() { stopTerminals() }
        terminalCard.primary.isEnabled = terminalStopEnabled()
    }

    private func displayReadings() {
        terminalCard.primary.isEnabled = terminalStopEnabled()
        let readings = monitor.readings
        let servers = statuses.map { (server: $0.server, pid: $0.processIdentifier()) }
        let visibleGroups = Set([.edit, .terminals] + servers.compactMap { $0.pid.map(ProcessUsageGroup.languageServer) })
        let totalMemory = visibleGroups.reduce(UInt64(0)) { $0 + (readings[$1]?.memoryBytes ?? 0) }
        let sampleTime = monitor.sampleTime
        editCard.usage.update(readings[.edit], totalMemory: totalMemory, pid: monitor.root, sampleTime: sampleTime)
        terminalCard.usage.update(readings[.terminals], totalMemory: totalMemory, pid: monitor.root, sampleTime: sampleTime)
        for (server, pid) in servers {
            let usage = pid.flatMap { readings[.languageServer($0)] }
            cards[server]?.usage.update(usage, totalMemory: totalMemory, pid: pid, sampleTime: sampleTime)
        }
    }

#if EDIT_AGENT_CHECKS
    var contentForCheck: NSView {
        sizeContent()
        return scroll
    }
    var isObservingForCheck: Bool { observation != nil }
    var cardGridForCheck: NSStackView { grid }
    var cardsForCheck: [NSView] { orderedCards }
#endif
}

private final class ServerCardStack: NSStackView {
    override var isFlipped: Bool { true }
}

@MainActor
private enum LanguageServerLogo {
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
        logos[.odin] = load("odin.png")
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
private class ProcessCard: NSView {
    let usage = ProcessUsageView()
    lazy var primary = CardActionButton()
    lazy var secondary = CardActionButton()

    init(id: String, title: String, icon: NSImage?, status: NSView? = nil, hasSecondaryAction: Bool = true) {
        super.init(frame: .zero)
        identifier = .init("Edit.LanguageServer.card.\(id)")
        setAccessibilityRole(.group)
        setAccessibilityElement(true)
        setAccessibilityLabel(title)

        let name = NSTextField(labelWithString: title)
        name.identifier = .init("Edit.LanguageServer.name")
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let logo = NSImageView()
        logo.identifier = .init("Edit.LanguageServer.logo")
        logo.image = icon
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.contentTintColor = .secondaryLabelColor
        logo.setAccessibilityElement(false)

        let labels = NSStackView(views: [name] + (status.map { [$0] } ?? []))
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        let inset: CGFloat = 12
        for view in [usage, logo, labels, primary] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: LanguageServerStatusPopover.cardWidth),
            heightAnchor.constraint(equalToConstant: 90),
            logo.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            logo.centerYAnchor.constraint(equalTo: usage.centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: 22),
            logo.heightAnchor.constraint(equalTo: logo.widthAnchor),
            labels.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: usage.readingsLeadingAnchor, constant: -8),
            labels.centerYAnchor.constraint(equalTo: usage.centerYAnchor),
            usage.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            usage.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            usage.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            primary.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            primary.topAnchor.constraint(equalTo: usage.bottomAnchor, constant: 6),
            primary.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
        ])
        if hasSecondaryAction {
            secondary.translatesAutoresizingMaskIntoConstraints = false
            addSubview(secondary)
            NSLayoutConstraint.activate([
                secondary.leadingAnchor.constraint(equalTo: primary.trailingAnchor, constant: 7),
                secondary.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                secondary.widthAnchor.constraint(equalTo: primary.widthAnchor),
                secondary.topAnchor.constraint(equalTo: primary.topAnchor),
                secondary.bottomAnchor.constraint(equalTo: primary.bottomAnchor),
            ])
        } else {
            primary.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset).isActive = true
        }
        if let status { status.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true }
    }

    required init?(coder: NSCoder) { nil }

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

private final class EditUsageCard: ProcessCard {
    private let perform: (LanguageServerStatusPopover.EditorAction) -> Void

    init(perform: @escaping (LanguageServerStatusPopover.EditorAction) -> Void) {
        self.perform = perform
        super.init(id: "edit", title: "Edit", icon: NSApp.applicationIconImage)
        primary.configure(id: "hot-swap", target: self, action: #selector(hotSwap(_:)))
        primary.display(title: "Hot Swap", symbol: "arrow.triangle.2.circlepath", help: "Hot Swap Edit",
                        accessibilityLabel: "Hot Swap Edit")
        secondary.configure(id: "restart", target: self, action: #selector(restart(_:)))
        secondary.display(title: "Restart", symbol: "arrow.clockwise", help: "Restart Edit",
                          accessibilityLabel: "Restart Edit")
    }

    required init?(coder: NSCoder) { nil }

    func setActionsEnabled(_ enabled: Bool) {
        primary.isEnabled = enabled
        secondary.isEnabled = enabled
    }

    @objc private func hotSwap(_ sender: NSButton) { perform(.hotSwap) }
    @objc private func restart(_ sender: NSButton) { perform(.restart) }
}

private final class TerminalUsageCard: ProcessCard {
    private let stop: () -> Void

    init(stop: @escaping () -> Void) {
        self.stop = stop
        super.init(id: "terminals", title: "Terminals",
                   icon: NSImage(systemSymbolName: "terminal", accessibilityDescription: nil), hasSecondaryAction: false)
        primary.configure(id: "stop-terminals", target: self, action: #selector(stopSessions(_:)))
        primary.display(title: "Stop", symbol: "stop", help: "Stop terminal sessions in all Edit windows",
                        accessibilityLabel: "Stop All Terminal Sessions")
        primary.isEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    @objc private func stopSessions(_ sender: NSButton) { stop() }
}

private final class ServerPopoverCard: ProcessCard {
    private let server: LanguageServer
    private let detail: NSTextField
    private let dot: NSImageView
    private var toggleCommand: LanguageServerCommand = .start
    private let perform: (LanguageServer, LanguageServerCommand) -> Void

    init(server: LanguageServer, perform: @escaping (LanguageServer, LanguageServerCommand) -> Void) {
        self.server = server
        self.perform = perform
        let detail = NSTextField(labelWithString: "")
        self.detail = detail
        detail.identifier = .init("Edit.LanguageServer.detail")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let dot = NSImageView()
        self.dot = dot
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dot.imageScaling = .scaleProportionallyUpOrDown
        dot.setAccessibilityElement(false)
        let status = NSStackView(views: [dot, detail])
        status.spacing = 6
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalTo: dot.widthAnchor),
        ])
        let icon = LanguageServerLogo.image(for: server) ?? NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
        super.init(id: server.executable, title: server.name, icon: icon, status: status)
        primary.configure(id: "restart", target: self, action: #selector(performRestart(_:)))
        primary.display(.restart, server: server)
        secondary.configure(id: "toggle", target: self, action: #selector(performToggle(_:)))
        secondary.display(.start, server: server)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ status: LanguageServerStatusPopover.ServerStatus) -> String {
        let state = status.state
        usage.clearIfProcessChanged(to: status.processIdentifier())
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
        toolTip = statusDescription
        detail.toolTip = statusDescription
        detail.setAccessibilityLabel(statusDescription)
        switch state {
        case .ready: dot.contentTintColor = work.isEmpty ? .systemGreen : .systemYellow
        case .starting, .stopping: dot.contentTintColor = .systemYellow
        default: dot.contentTintColor = .systemRed
        }
        let command: LanguageServerCommand = [.starting, .ready, .stopping].contains(state) ? .stop : .start
        if command != toggleCommand {
            toggleCommand = command
            secondary.display(command, server: server)
        }
        secondary.isEnabled = status.enabled.contains(command)
        primary.isEnabled = status.enabled.contains(.restart)
        return "\(server.name) \(statusDescription)"
    }

    @objc private func performToggle(_ sender: NSButton) { perform(server, toggleCommand) }
    @objc private func performRestart(_ sender: NSButton) { perform(server, .restart) }


}

@MainActor
private final class CardActionButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    func configure(id: String, target: AnyObject, action: Selector) {
        identifier = .init("Edit.LanguageServer.\(id)")
        self.target = target
        self.action = action
        isBordered = false
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 12, weight: .medium)
    }

    func display(_ command: LanguageServerCommand, server: LanguageServer) {
        let title = command.rawValue.capitalized
        let symbol: String = switch command {
        case .start: "play"
        case .stop: "stop"
        case .restart: "arrow.clockwise"
        }
        display(title: title, symbol: symbol, help: command.title, accessibilityLabel: "\(title) \(server.name)")
    }

    func display(title: String, symbol: String, help: String, accessibilityLabel: String) {
        self.title = title
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        toolTip = help
        setAccessibilityLabel(accessibilityLabel)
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
