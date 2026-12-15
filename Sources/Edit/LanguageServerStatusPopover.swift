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

    private let statusButton = StatusButton(symbol: "server.rack")
    var button: NSButton { statusButton }
    var indicator: Indicator? { statusButton.indicator }
    private let popover: NSPopover
    private var dismissal: UUID?
    private var dismissalMonitor: Any?
    private let grid = ServerCardStack()
    private var fittedGridSize: NSSize?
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
    private let notices = NSStackView()
    private var messages: [String] = []
    private var checks: [LanguageServerRelease: Task<Void, Never>] = [:]
    private var updates: [LanguageServerRelease: String] = [:]
    private var dismissed = Set<String>()
    private let monitor: ProcessUsageMonitor
    private var observation: ProcessUsageMonitor.Observation?

    struct ServerStatus {
        let server: LanguageServer
        let state: LanguageServerSession.State
        let progress: [LSPWorkDoneActivity]
        let enabled: Set<LanguageServerCommand>
        var release: LanguageServerRelease?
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
        button.target = self
        button.action = #selector(toggle(_:))
        button.setAccessibilityLabel("Process Usage and Language Servers")
        button.toolTip = "Process Usage and Language Servers"

        notices.orientation = .vertical
        notices.alignment = .width
        notices.spacing = 4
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
        popover.behavior = .applicationDefined
        popover.delegate = self
        arrangeCards()
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidResignActive),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
    }

    isolated deinit {
        if let dismissalMonitor { NSEvent.removeMonitor(dismissalMonitor) }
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
        refreshNotices()
        if popover.isShown { displayReadings() }
    }

    private var orderedCards: [ProcessCard] { [editCard, terminalCard] + visibleServers.compactMap { cards[$0] } }

    private func arrangeCards() {
        fittedGridSize = nil
        notices.removeFromSuperview()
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
        let cards = orderedCards
        for start in stride(from: 0, to: cards.count, by: 2) {
            var views: [NSView] = Array(cards[start..<min(start + 2, cards.count)])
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
        if !messages.isEmpty { grid.addArrangedSubview(notices) }
        for card in cards.dropFirst() {
            card.usage.readingsWidthAnchor.constraint(equalTo: editCard.usage.readingsWidthAnchor).isActive = true
        }
    }

    private func sizeContent() {
        // Readings change inside fixed-size cards. Notices invalidate the fitted height.
        let size = fittedGridSize ?? grid.fittingSize
        if fittedGridSize == nil || grid.frame.size != size {
            grid.setFrameSize(size)
            grid.layoutSubtreeIfNeeded()
            fittedGridSize = size
        }
        // The same cards fit compact displays through AppKit's overlay scroller.
        let heightLimit = button.window?.screen.map { $0.visibleFrame.height - 40 } ?? size.height
        let visible = NSSize(width: size.width, height: min(size.height, heightLimit))
        let scrolls = size.height > visible.height
        if scroll.hasVerticalScroller != scrolls { scroll.hasVerticalScroller = scrolls }
        if scroll.frame.size != visible { scroll.setFrameSize(visible) }
        if popover.contentSize != visible { popover.contentSize = visible }
    }

    @objc private func toggle(_ sender: NSButton) {
        if popover.isShown {
            if dismissal != nil, let window = scroll.window {
                dismissal = nil
                window.ignoresMouseEvents = false
                animateOpacity(of: window, to: 1)
            } else {
                dismiss()
            }
            return
        }
        guard sender.window != nil, !sender.isHiddenOrHasHiddenAncestor else { return }
        editCard.setActionsEnabled(editorActionsEnabled())
        displayReadings()
        sizeContent()
        scroll.contentView.scroll(to: .zero)
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        if popover.isShown {
            refreshNotices()
            observation = monitor.observe { [weak self] in self?.displayReadings() }
            dismissalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) {
                [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return event }
                    dismiss()
                    return nil
                }
                if let window = scroll.window, event.window === window { return event }
                if event.type == .leftMouseDown, let window = button.window, event.window === window,
                   button.bounds.intersection(button.visibleRect).contains(button.convert(event.locationInWindow, from: nil)) { return event }
                dismiss()
                return event
            }
        }
    }

    @objc private func applicationDidResignActive() { dismiss() }

    private func dismiss() {
        guard popover.isShown, dismissal == nil else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let window = scroll.window else {
            close()
            return
        }
        let id = UUID()
        dismissal = id
        window.ignoresMouseEvents = true
        // Keep the native window attached during the fade so the button can reverse it.
        animateOpacity(of: window, to: 0) { [weak self] in
            guard let self, dismissal == id else { return }
            close()
        }
    }

    private func animateOpacity(of window: NSWindow, to opacity: CGFloat,
                                completion: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            window.animator().alphaValue = opacity
        } completionHandler: {
            Task { @MainActor in completion?() }
        }
    }

    func close() {
        if popover.isShown {
            let window = scroll.window
            popover.animates = false
            popover.close()
            window?.alphaValue = 1
        }
    }

    func popoverWillClose(_ notification: Notification) {
        if dismissal != nil {
            scroll.window?.ignoresMouseEvents = false
        }
        dismissal = nil
    }

    func popoverDidClose(_ notification: Notification) {
        observation = nil
        for task in checks.values { task.cancel() }
        checks.removeAll()
        updates.removeAll()
        refreshNotices()
        if let dismissalMonitor { NSEvent.removeMonitor(dismissalMonitor) }
        dismissalMonitor = nil
    }

    private func refreshNotices() {
        let releases = Set(statuses.compactMap(\.release))
        for (release, task) in checks where !releases.contains(release) {
            task.cancel()
            checks.removeValue(forKey: release)
            updates.removeValue(forKey: release)
        }
        if popover.isShown {
            for release in releases where checks[release] == nil {
                checks[release] = Task { [weak self] in
                    guard !Task.isCancelled else { return }
#if EDIT_AGENT_CHECKS
                    let location = await self?.checkReleaseForTesting?(release)
#else
                    let location = await release.latestRelease()
#endif
                    guard let location, !Task.isCancelled else { return }
                    let local = await release.installedVersion()
                    guard let self, !Task.isCancelled else { return }
                    updates[release] = release.notice(at: location, installed: local)
                    refreshNotices()
                }
            }
        }
        let rows: [(String, Bool)] = statuses.compactMap { status in
            if case .notInstalled(let reason) = status.state { return (reason, false) }
            guard let release = status.release, let text = updates[release] else { return nil }
            return dismissed.contains(text) ? nil : (text, true)
        }
        let strings = rows.map { $0.0 }
        guard messages != strings else { return }
        messages = strings
        notices.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (text, update) in rows {
            let icon = NSImageView(image: NSImage(systemSymbolName: update ? "arrow.up.circle" : "exclamationmark.triangle",
                                                   accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = update ? .controlAccentColor : .systemOrange
            let label = NSTextField(wrappingLabelWithString: text)
            label.identifier = .init("Edit.LanguageServer.notice")
            label.font = .systemFont(ofSize: 12)
            if update, let space = text.firstIndex(of: " ") {
                let line = NSMutableAttributedString(string: text, attributes: [.font: MonospaceFont.regular.at(12)])
                line.addAttribute(.font, value: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                  range: NSRange(text.startIndex..<space, in: text))
                label.attributedStringValue = line
                label.toolTip = "Local version → Latest upstream release"
            }
            label.preferredMaxLayoutWidth = Self.cardWidth * 2 - 62
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.init(1), for: .horizontal)
            icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let row = NSStackView(views: [icon, label])
            row.alignment = .centerY
            row.distribution = .fill
            row.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
            row.spacing = 6
            if update {
                let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss Update") ?? NSImage(),
                                     target: self, action: #selector(dismissUpdate(_:)))
                close.identifier = .init("Edit.LanguageServer.dismissUpdate")
                close.bezelStyle = .accessoryBarAction
                close.showsBorderOnlyWhileMouseInside = true
                close.widthAnchor.constraint(equalToConstant: 22).isActive = true
                close.controlSize = .small
                close.toolTip = "Dismiss Update"
                close.tag = notices.arrangedSubviews.count
                row.addArrangedSubview(close)
            }
            notices.addArrangedSubview(row)
        }
        if rows.isEmpty {
            notices.removeFromSuperview()
        } else if notices.superview == nil {
            grid.addArrangedSubview(notices)
        }
        fittedGridSize = nil
        if popover.isShown { sizeContent() }
    }

    @objc private func dismissUpdate(_ sender: NSButton) {
        guard messages.indices.contains(sender.tag) else { return }
        dismissed.insert(messages[sender.tag])
        refreshNotices()
    }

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
        let history = monitor.history
        editCard.usage.update(history[.edit] ?? [], totalMemory: totalMemory)
        terminalCard.usage.update(history[.terminals] ?? [], totalMemory: totalMemory)
        for (server, pid) in servers {
            let samples = pid.flatMap { history[.languageServer($0)] }
            cards[server]?.usage.update(samples ?? [], totalMemory: totalMemory, pid: pid)
        }
    }

#if EDIT_AGENT_CHECKS
    var checkReleaseForTesting: ((LanguageServerRelease) async -> URL?)?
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
private final class StatusButton: HeaderIconButton {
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
