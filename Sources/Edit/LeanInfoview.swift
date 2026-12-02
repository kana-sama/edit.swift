import AppKit

private extension LSPPosition {
    var leanCoordinates: String { "\(line + 1):\(character)" }
}

enum LeanInfoviewState: Equatable {
    case idle
    case status(String)
    case result(fileName: String, position: LSPPosition, goals: [LeanGoal]?, expectedType: LeanGoal?, messages: [LeanMessage])
}

/// All frames in one window follow the same editor and share one request for its proof state.
@MainActor
final class LeanInfoviewModel {
    let preferences: LeanGoalPreferences
    var sourceRevision: Int?
    var onRevealPosition: ((LSPPosition) -> Void)?
    var onVisibilityChange: (() -> Void)?
    var onRevealMessage: ((LeanMessage) -> Void)?
    private var views: [TerminalDock: [LeanInfoviewView]] = [:]
    private(set) var state: LeanInfoviewState = .idle
    private(set) var context = 0
    private(set) var locationsCurrent = false
    var isPresented: Bool { views.values.contains { !$0.isEmpty } }

    init(preferences: LeanGoalPreferences = LeanGoalPreferences(defaults: nil)) { self.preferences = preferences }

    func present(_ newViews: [LeanInfoviewView], in dock: TerminalDock) {
        let wasPresented = isPresented
        let previous = views[dock] ?? []
        views[dock] = newViews
        for view in newViews where !previous.contains(view) { view.refresh() }
        if wasPresented != isPresented { onVisibilityChange?() }
    }

    func setLocationsCurrent(_ current: Bool) {
        guard locationsCurrent != current else { return }
        locationsCurrent = current
        for group in views.values { for view in group { view.updateTargets() } }
    }

    func display(_ state: LeanInfoviewState) {
        if case .result = state { setLocationsCurrent(true) } else { setLocationsCurrent(false) }
        self.state = state
        for group in views.values { for view in group { view.refresh() } }
    }

    func reset() {
        context += 1
        state = .idle
        locationsCurrent = false
        for group in views.values { for view in group { view.refresh() } }
    }
}

@MainActor
final class LeanInfoviewView: NSScrollView, NSMenuItemValidation {
    private struct Report: Equatable {
        let state: LeanInfoviewState
        let revision: Int?
    }

    private let contents = LeanReportContents()
    private weak var model: LeanInfoviewModel?
    private var displayed: Report?
    private var live: Report?
    private var pins: [(id: UUID, report: Report)] = []
    private var frozenMessages: Report?
    private var sortByProximity = false
    private var expanded: [String: Bool] = [:]
    private var settings: [LeanGoalSection: LeanGoalDisplaySettings]
    private var context: Int?
    private(set) var pointSize: CGFloat = 13
    private(set) var isPaused = false
    private(set) var revision = 0
    var previewLines: [String] { Array(contents.rows.prefix(5).map(\.visibleText)) }

    init(model: LeanInfoviewModel) {
        self.model = model
        self.settings = [.tactic: model.preferences.saved, .expected: model.preferences.saved]
        super.init(frame: .zero)
        identifier = .init("Edit.Lean.Infoview")
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        setAccessibilityLabel("Lean Infoview")
        documentView = contents
        refresh()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }
    func focus() { window?.makeFirstResponder(self) }

    override func tile() {
        super.tile()
        if documentView === contents { contents.arrange(width: contentSize.width, minHeight: contentSize.height) }
    }

    var canPause: Bool {
        if case .result = displayed?.state { return true }
        return false
    }

    @objc func togglePause() {
        guard canPause else { return }
        isPaused.toggle()
        if !isPaused { displayed = live }
        render()
    }

    @objc func increaseTextSize(_ sender: Any?) { zoom(.increase) }
    @objc func decreaseTextSize(_ sender: Any?) { zoom(.decrease) }
    @objc func resetTextSize(_ sender: Any?) { zoom(.reset) }

    func zoom(_ action: TerminalZoom) {
        let next: CGFloat = switch action {
        case .increase: min(72, pointSize + 1)
        case .decrease: max(6, pointSize - 1)
        case .reset: 13
        }
        guard pointSize != next else { return }
        pointSize = next
        render()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(increaseTextSize(_:)): return pointSize < 72
        case #selector(decreaseTextSize(_:)): return pointSize > 6
        case #selector(resetTextSize(_:)): return pointSize != 13
        default: return true
        }
    }

    func refresh() {
        guard let model else { return }
        if context != model.context {
            context = model.context
            isPaused = false
            live = nil
            pins.removeAll()
            frozenMessages = nil
            expanded.removeAll()
        }
        let report = Report(state: model.state, revision: model.sourceRevision)
        guard live != report else { return }
        live = report
        if !isPaused { displayed = report }
        render()
    }

    func updateTargets() {
        for row in contents.rows {
            for button in row.actions {
                switch button.command {
                case let .goToMessage(message, revision):
                    button.isEnabled = canReveal(message, revision: revision)
                case let .goToPosition(_, revision):
                    button.isEnabled = canReveal(revision: revision)
                default: break
                }
            }
        }
    }

    private func canReveal(revision: Int?) -> Bool {
        guard let model else { return false }
        return model.locationsCurrent && model.sourceRevision == revision
    }

    private func canReveal(_ message: LeanMessage, revision: Int?) -> Bool {
        guard canReveal(revision: revision), case let .result(_, _, _, _, messages) = live?.state else { return false }
        return messages.contains(message)
    }

    private func isOpen(_ id: String, byDefault: Bool = true) -> Bool { expanded[id] ?? byDefault }

    private func render() {
        guard let displayed else { return }
        contents.beginUpdates()
        for pin in pins {
            addReport(pin.report, id: pin.id.uuidString, pin: pin.id)
        }
        addReport(displayed, id: "Current", pin: nil)
        if let report = frozenMessages ?? live, case let .result(_, position, _, _, messages) = report.state {
            let all = messages.filter { !$0.isSilent }
            let id = "AllMessages"
            let sort = sortByProximity ? "Sort by message location" : "Sort by proximity to text cursor"
            let paused = frozenMessages != nil
            let open = addHeader(id, title: "All Messages" + tally(all), depth: 0, gap: 14, initiallyOpen: false, actions: [
                ("arrow.up.arrow.down", sort, .sort),
                (paused ? "play" : "pause", paused ? "Resume All Messages" : "Pause All Messages", .pauseMessages),
            ])
            if open { addMessages(all, report: report, section: id, depth: 1, line: sortByProximity ? position.line : nil) }
        }
        contents.endUpdates(width: contentSize.width, minHeight: contentSize.height)
        updateTargets()
        revision += 1
    }

    private func addReport(_ report: Report, id: String, pin: UUID?) {
        switch report.state {
        case .idle:
            addText(id, text: "Open a Lean file to see its proof state.", depth: 0, gap: 0, subdued: true)
        case let .status(message):
            addText(id, text: message, depth: 0, gap: 0, subdued: true)
        case let .result(fileName, position, goals, expectedType, messages):
            var actions: [LeanRowAction] = []
            if let pin {
                actions.append(("arrow.up.right.square", "Go to pinned location", .goToPosition(position, report.revision)))
                actions.append(("pin.slash", "Unpin position", .unpin(pin)))
            } else {
                actions.append(("pin", "Pin position", .pin))
                actions.append((isPaused ? "play" : "pause", isPaused ? "Resume updating" : "Pause updating", .pause))
            }
            let suffix = pin != nil ? " (pinned)" : isPaused ? " (paused)" : ""
            let title = "\(fileName):\(position.leanCoordinates)\(suffix)"
            guard addHeader(id, title: title, depth: 0, gap: contents.rows.isEmpty ? 0 : 12, actions: actions) else { return }
            if let goals { addGoals(goals, section: .tactic, group: id) }
            if let expectedType { addGoals([expectedType], section: .expected, group: id) }
            let local = messages.filter { $0.covers(line: position.line) }
            if !local.isEmpty {
                let key = id + ".Messages"
                if addHeader(key, title: "Messages" + tally(local), depth: 1, gap: 13) {
                    addMessages(local, report: report, section: key, depth: 2, line: position.line)
                }
            } else if goals == nil && expectedType == nil {
                addText(id + ".Empty", text: "No information at this position.", depth: 2, gap: 5, subdued: true)
            }
        }
    }

    private func addGoals(_ goals: [LeanGoal], section: LeanGoalSection, group: String) {
        let id = group + "." + section.rawValue
        guard let options = settings[section],
              addHeader(id, title: section == .tactic ? "Tactic state" : "Expected type", depth: 1, gap: 4,
                        actions: [("gearshape", "Configure " + (section == .tactic ? "tactic state" : "expected type"), .settings(section))])
        else { return }
        if section == .tactic {
            let count = goals.isEmpty ? "No goals" : "\(goals.count) " + (goals.count == 1 ? "goal" : "goals")
            addText(id + ".Count", text: count, depth: 2, gap: 3, color: .systemBlue)
        }
        for (index, goal) in goals.enumerated() {
            let size = max(6, pointSize - (options.emphasizeFirstGoal && index > 0 ? 2 : 0))
            let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            let output = NSMutableAttributedString()
            func append(_ string: String, _ color: NSColor = .labelColor) {
                output.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]))
            }
            func newLine() { if output.length > 0 { append("\n") } }
            func target() {
                newLine()
                append(goal.prefix, .systemBlue)
                append(goal.target)
            }
            if !options.hideGoalNames, let name = goal.name { append("case " + name, .systemBlue) }
            if options.targetFirst { target() }
            for hypothesis in options.hypotheses(of: goal) {
                newLine()
                if let split = hypothesis.range(of: " : ") {
                    let names = String(hypothesis[..<split.lowerBound])
                    append(names, names.contains("✝") ? .secondaryLabelColor : .systemOrange)
                    append(String(hypothesis[split.lowerBound...]))
                } else { append(hypothesis) }
            }
            if !options.targetFirst { target() }
            let row = contents.row(id + ".Goal.\(index)", depth: 2, gap: index == 0 ? 4 : 9, isTitle: false)
            row.showText(output)
        }
    }

    private func tally(_ messages: [LeanMessage]) -> String {
        var counts = [Int: Int]()
        for message in messages { counts[message.severity, default: 0] += 1 }
        let groups = [(1, "⊗"), (2, "⚠"), (3, "ⓘ"), (4, "◇")].compactMap { severity, glyph in
            counts[severity].map { "\(glyph) \($0)" }
        }
        return groups.isEmpty ? "" : " (" + groups.joined(separator: "  ") + ")"
    }

    private func addMessages(_ messages: [LeanMessage], report: Report, section: String, depth: Int, line: Int?) {
        let sorted = messages.enumerated().sorted { a, b in
            let lhs = a.element.range.start, rhs = b.element.range.start
            if let line, abs(lhs.line - line) != abs(rhs.line - line) { return abs(lhs.line - line) < abs(rhs.line - line) }
            return lhs == rhs ? a.offset < b.offset : lhs < rhs
        }
        for (index, message) in sorted {
            let p = message.range.start
            let id = section + ".\(p.line).\(p.character).\(index)"
            let color: NSColor = switch message.severity {
            case 1: .systemRed
            case 2: .systemOrange
            case 3: .systemGreen
            default: .secondaryLabelColor
            }
            if addHeader(id, title: p.leanCoordinates, depth: depth, gap: 4, color: color,
                         actions: [("arrow.up.right.square", "Go to source location of message", .goToMessage(message, report.revision))]) {
                addText(id + ".Body", text: message.message, depth: depth + 1, gap: 6)
            }
        }
    }

    @discardableResult
    private func addHeader(_ id: String, title: String, depth: Int, gap: CGFloat, color: NSColor = .labelColor,
                           initiallyOpen: Bool = true, actions: [LeanRowAction] = []) -> Bool {
        let open = isOpen(id, byDefault: initiallyOpen)
        let row = contents.row(id, depth: depth, gap: gap, isTitle: true)
        row.showHeader(title: title, open: open, color: color, pointSize: pointSize,
                       command: .disclose(id, !open), actions: actions, target: self)
        return open
    }

    private func addText(_ id: String, text: String, depth: Int, gap: CGFloat, subdued: Bool = false, color: NSColor = .labelColor) {
        let row = contents.row(id, depth: depth, gap: gap, isTitle: false)
        let font: NSFont = subdued ? .systemFont(ofSize: pointSize) : .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        row.showText(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: subdued ? .secondaryLabelColor : color]))
    }

    @objc fileprivate func performRowAction(_ button: LeanReportButton) {
        switch button.command {
        case let .disclose(id, open): expanded[id] = open
        case .pin:
            guard let report = displayed, case .result = report.state else { return }
            if !pins.contains(where: { $0.report == report }) { pins.append((UUID(), report)) }
        case let .unpin(id): pins.removeAll { $0.id == id }
        case .pause: togglePause(); return
        case .sort: sortByProximity.toggle()
        case .pauseMessages: frozenMessages = frozenMessages == nil ? live : nil
        case let .goToPosition(position, revision):
            if canReveal(revision: revision) { model?.onRevealPosition?(position) }
            return
        case let .goToMessage(message, revision):
            if canReveal(message, revision: revision) { model?.onRevealMessage?(message) }
            return
        case let .settings(section):
            let menu = settingsMenu(for: section)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 2), in: button)
            return
        case nil: return
        }
        render()
    }

    fileprivate func settingsMenu(for section: LeanGoalSection) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let settings = settings[section], let model else { return menu }
        let options: [(String, WritableKeyPath<LeanGoalDisplaySettings, Bool>)] = [
            ("Display target before assumptions", \.targetFirst), ("Hide type assumptions", \.hideTypes),
            ("Hide instance assumptions", \.hideInstances), ("Hide inaccessible assumptions", \.hideInaccessible),
            ("Hide let-values", \.hideLetValues), ("Hide goal names", \.hideGoalNames), ("Emphasize first goal", \.emphasizeFirstGoal),
        ]
        for (title, key) in options {
            let item = LeanSettingsItem(title: title) { [weak self] in
                guard let self, var current = self.settings[section] else { return }
                current[keyPath: key].toggle()
                self.settings[section] = current
                self.render()
            }
            item.state = settings[keyPath: key] ? .on : .off
            menu.addItem(item)
        }
        let save = LeanSettingsItem(title: "Save current settings to default settings") { [weak model] in model?.preferences.saved = settings }
        save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        save.isEnabled = model.preferences.saved != settings
        menu.addItem(save)
        return menu
    }
}

fileprivate enum LeanGoalSection: String { case tactic = "Tactic", expected = "Expected" }

fileprivate enum LeanReportCommand {
    case disclose(String, Bool), settings(LeanGoalSection), pin, unpin(UUID), pause, sort, pauseMessages
    case goToMessage(LeanMessage, Int?), goToPosition(LSPPosition, Int?)
}

fileprivate typealias LeanRowAction = (symbol: String, title: String, command: LeanReportCommand)

@MainActor
fileprivate final class LeanReportButton: NSButton {
    var command: LeanReportCommand?

    override func mouseDown(with event: NSEvent) {
        if let info = enclosingScrollView as? LeanInfoviewView,
           (window?.firstResponder as? NSView)?.isDescendant(of: info) != true {
            info.focus()
        }
        super.mouseDown(with: event)
    }
}

@MainActor
private final class LeanSettingsItem: NSMenuItem {
    private let execute: () -> Void
    init(title: String, execute: @escaping () -> Void) {
        self.execute = execute
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("Lean settings menu items are created in code.") }
    @objc private func choose() { execute() }
}

/// Keep matching rows and their responders when Lean publishes another diagnostic at the same position.
@MainActor
private final class LeanReportContents: NSView {
    override var isFlipped: Bool { true }
    private(set) var rows: [LeanReportRow] = []
    private var previous: [String: LeanReportRow] = [:]
    private var updating = false

    override func mouseDown(with event: NSEvent) {
        (enclosingScrollView as? LeanInfoviewView)?.focus()
    }

    func beginUpdates() {
        updating = true
        previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0) })
        rows.removeAll(keepingCapacity: true)
    }

    func row(_ id: String, depth: Int, gap: CGFloat, isTitle: Bool) -> LeanReportRow {
        let row: LeanReportRow
        if let existing = previous[id], existing.isTitle == isTitle {
            previous[id] = nil
            row = existing
        } else {
            row = LeanReportRow(key: id, isTitle: isTitle)
            addSubview(row)
        }
        row.depth = depth
        row.gap = gap
        rows.append(row)
        return row
    }

    func endUpdates(width: CGFloat, minHeight: CGFloat) {
        let focus = window?.firstResponder as? NSView
        if let focus, previous.values.contains(where: { focus === $0 || focus.isDescendant(of: $0) }) {
            window?.makeFirstResponder(enclosingScrollView)
        }
        for removed in previous.values { removed.removeFromSuperview() }
        previous.removeAll()
        updating = false
        arrange(width: width, minHeight: minHeight)
    }

    func arrange(width: CGFloat, minHeight: CGFloat) {
        guard !updating else { return }
        var y: CGFloat = 9
        let left = min(18, max(4, floor(width * 0.05)))
        for row in rows {
            let x = left + CGFloat(row.depth) * 16
            let available = max(0, width - x - left)
            y += row.gap
            let height = row.height(for: available)
            row.frame = NSRect(x: x, y: y, width: available, height: height)
            y += height
        }
        let size = NSSize(width: width, height: max(minHeight, y + 10))
        if frame.size != size { setFrameSize(size) }
    }
}

@MainActor
private final class LeanReportRow: NSView {
    let key: String
    let isTitle: Bool
    var depth = 0
    var gap: CGFloat = 0
    private var pointSize: CGFloat = 13
    private var disclosure: LeanReportButton?
    private var headerTitle: LeanReportButton?
    private var body: NSTextField?
    private(set) var actions: [LeanReportButton] = []
    var visibleText: String { headerTitle?.title ?? body?.stringValue ?? "" }

    init(key: String, isTitle: Bool) {
        self.key = key
        self.isTitle = isTitle
        super.init(frame: .zero)
        if isTitle {
            let button = LeanReportButton()
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .disclosure
            button.title = ""
            button.ignoresMultiClick = false
            button.identifier = .init("Edit.Lean." + key)
            button.setAccessibilityRole(.disclosureTriangle)
            addSubview(button)
            disclosure = button

            // The AppKit disclosure bezel contains only the indicator. Its adjacent title
            // shares the action while leaving a single keyboard and accessibility stop.
            let title = LeanReportButton()
            title.isBordered = false
            title.alignment = .left
            title.cell?.lineBreakMode = .byTruncatingMiddle
            title.refusesFirstResponder = true
            title.setAccessibilityElement(false)
            title.ignoresMultiClick = false
            title.identifier = .init("Edit.Lean." + key + ".Title")
            title.target = button
            title.action = #selector(NSButton.performClick(_:))
            addSubview(title)
            headerTitle = title
        } else {
            let text = NSTextField(wrappingLabelWithString: "")
            text.isSelectable = true
            text.allowsEditingTextAttributes = true
            text.maximumNumberOfLines = 0
            text.lineBreakMode = .byWordWrapping
            text.identifier = .init("Edit.Lean." + key)
            addSubview(text)
            body = text
        }
    }

    required init?(coder: NSCoder) { nil }

    func showText(_ value: NSAttributedString) {
        if body?.attributedStringValue != value { body?.attributedStringValue = value }
    }

    func showHeader(title: String, open: Bool, color: NSColor, pointSize: CGFloat,
                    command: LeanReportCommand, actions: [LeanRowAction], target: LeanInfoviewView) {
        guard let disclosure, let headerTitle else { return }
        self.pointSize = pointSize
        let font = NSFont.systemFont(ofSize: pointSize, weight: depth == 0 ? .semibold : .medium)
        headerTitle.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
        headerTitle.toolTip = title
        disclosure.controlSize = pointSize < 12 ? .small : pointSize > 17 ? .large : .regular
        let state: NSControl.StateValue = open ? .on : .off
        if disclosure.state != state { disclosure.state = state }
        disclosure.setAccessibilityLabel(title)
        disclosure.setAccessibilityExpanded(open)
        configure(disclosure, command: command, target: target)
        while self.actions.count > actions.count { self.actions.removeLast().removeFromSuperview() }
        for (index, action) in actions.enumerated() {
            let button: LeanReportButton
            if self.actions.indices.contains(index) { button = self.actions[index] }
            else {
                button = LeanReportButton()
                button.isBordered = false
                button.bezelStyle = .accessoryBarAction
                button.imagePosition = .imageOnly
                button.contentTintColor = .controlAccentColor
                addSubview(button)
                self.actions.append(button)
            }
            button.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular))
            button.toolTip = action.title
            button.setAccessibilityLabel(action.title)
            button.identifier = .init("Edit.Lean." + key + ".Action.\(index)")
            if case .settings(let section) = action.command { button.menu = target.settingsMenu(for: section) }
            configure(button, command: action.command, target: target)
        }
        needsLayout = true
    }

    private func configure(_ button: LeanReportButton, command: LeanReportCommand, target: LeanInfoviewView) {
        button.command = command
        button.target = target
        button.action = #selector(LeanInfoviewView.performRowAction(_:))
    }

    func height(for width: CGFloat) -> CGFloat {
        if let cell = body?.cell {
            return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)).height)
        }
        return max(ceil(pointSize + 8), disclosure?.fittingSize.height ?? 0)
    }

    override func layout() {
        super.layout()
        body?.frame = bounds
        guard let disclosure, let headerTitle else { return }
        let actionWidth = min(max(20, ceil(pointSize + 10)), bounds.width / CGFloat(actions.count + 1))
        var x = bounds.maxX
        for button in actions.reversed() {
            x -= actionWidth
            button.frame = NSRect(x: x, y: 0, width: actionWidth, height: bounds.height)
        }
        let indicatorWidth = min(disclosure.fittingSize.width + 3, x)
        disclosure.frame = NSRect(x: 0, y: 0, width: indicatorWidth, height: bounds.height)
        headerTitle.frame = NSRect(x: indicatorWidth, y: 0, width: max(0, x - indicatorWidth - 2), height: bounds.height)
    }
}
