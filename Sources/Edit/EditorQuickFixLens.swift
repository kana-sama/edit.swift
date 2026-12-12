import AppKit

@MainActor
final class EditorQuickFixLens: NSObject {
    private unowned let editor: EditorTextView
    private weak var session: LanguageServerSession?
    private var report: LSPDocumentErrors?
    private var generation = 0
    private var ends: [Int] = []
    private var fixes: [Int: [LSPQuickFix]] = [:]
    private final class Indicator: NSButton {
        var removal: Task<Void, Never>?
    }

    private var buttons: [Int: Indicator] = [:]
    private var request: Task<Void, Never>?
    static let removalDelay: Duration = .milliseconds(250)
#if EDIT_AGENT_CHECKS
    var presentMenuForCheck: ((NSMenu) -> Void)?
    var beforeInstallingChoicesForCheck: (() async -> Void)?
#endif

    init(editor: EditorTextView) { self.editor = editor }

    func update(from provider: LanguageServerSession?) {
        let incoming = provider?.quickFixReport
        guard session !== provider || generation != (provider?.generation ?? 0) || report?.id != incoming?.id else { return }
        let newSession = session !== provider || generation != (provider?.generation ?? 0)
        let changed = newSession || report?.revision != incoming?.revision || report?.quickFixes != incoming?.quickFixes
        session = provider
        generation = provider?.generation ?? 0
        report = incoming
        guard changed else { return }
        request?.cancel()
        request = nil
        fixes.removeAll()
        ends = incoming?.quickFixes.keys.sorted() ?? []
        for button in buttons.values {
            if newSession {
                remove(button)
            } else {
                button.isEnabled = false
                button.toolTip = nil
            }
        }
        editor.requestLineRefresh()
    }

    var hasVisibleIndicator: Bool { !buttons.isEmpty }
    func hasIndicator(at end: Int) -> Bool { buttons[end] != nil }

    func losesIndicator(in errors: [LSPError]) -> Bool {
        guard !buttons.isEmpty else { return false }
        let rows = Set(errors.lazy.filter { $0.message.contains { !$0.isWhitespace } }.map(\.lineEnd))
        return buttons.keys.contains { !rows.contains($0) }
    }

    func moveIndicators(to rowEnds: [Int: Int]) {
        guard !buttons.isEmpty else { return }
        let previous = buttons
        buttons.removeAll(keepingCapacity: true)
        for (end, button) in previous {
            guard let next = rowEnds[end], buttons[next] == nil else {
                button.removal?.cancel()
                button.removeFromSuperview()
                continue
            }
            button.tag = next
            button.isEnabled = false
            button.toolTip = nil
            buttons[next] = button
        }
    }

    private var canApply: Bool {
        guard let session, let report, session.generation == generation, session.quickFixReport?.id == report.id,
              editor.isEditable, editor.focusRanges == nil, editor.conflictEdits.isEmpty,
              editor.renameRange == nil, !editor.hasMarkedText(), !editor.diagnosticsArePending else { return false }
        return true
    }

    func layout() {
        guard !buttons.isEmpty || !ends.isEmpty else { return }
        let acceptsFixes = editor.isEditable && editor.focusRanges == nil && editor.conflictEdits.isEmpty
        let viewport = acceptsFixes ? editor.diagnosticViewport : nil
        var pending: Int?
        // Resolve only visible rows; inactive indicators follow the same diagnostic geometry.
        let available = canApply
        var visibleEnds = Set(buttons.keys)
        if available, let viewport {
            var lo = 0, hi = ends.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if ends[mid] < viewport.location { lo = mid + 1 } else { hi = mid }
            }
            for end in ends[lo...] {
                guard end <= viewport.upperBound else { break }
                visibleEnds.insert(end)
            }
        }
        for end in visibleEnds.sorted() {
            guard let viewport, end >= viewport.location, end <= viewport.upperBound,
                  let message = editor.diagnosticMessageFrame(at: end),
                  message.maxY >= editor.visibleRect.minY, message.minY <= editor.visibleRect.maxY else {
                if let button = buttons[end] { remove(button) }
                continue
            }
            let choices = available ? fixes[end] : nil
            let hasContext = report?.quickFixes[end] != nil
            if available, hasContext, choices == nil, pending == nil { pending = end }
            let button: Indicator
            if let existing = buttons[end] {
                button = existing
            } else if choices?.isEmpty == false {
                button = makeButton(at: end)
            } else { continue }
            let width = min(16, editor.diagnosticGap)
            button.frame = NSRect(x: floor(message.minX - width), y: message.minY, width: width, height: message.height)
            button.isEnabled = choices?.isEmpty == false
            if button.toolTip == nil, let choices, !choices.isEmpty {
                button.toolTip = choices.map(\.title).joined(separator: "\n")
            }
            if choices?.isEmpty == true || (report != nil && !hasContext) {
                if button.removal == nil {
                    button.removal = Task { [weak self, weak button] in
                        do { try await Task.sleep(for: Self.removalDelay) } catch { return }
                        guard let self, let button, self.buttons[button.tag] === button else { return }
                        self.remove(button)
                    }
                }
            } else {
                button.removal?.cancel()
                button.removal = nil
            }
        }
        guard request == nil, let end = pending, let context = report?.quickFixes[end], let session else { return }
        request = Task { [weak self, weak session] in
            guard let session else { return }
            let result = try? await session.quickFixes(for: context)
#if EDIT_AGENT_CHECKS
            await self?.beforeInstallingChoicesForCheck?()
#endif
            guard !Task.isCancelled, let self else { return }
            self.request = nil
            self.fixes[end] = result ?? []
            self.layout()
        }
    }

    private func makeButton(at end: Int) -> Indicator {
        let button = Indicator(frame: .zero)
        button.identifier = .init("Edit.QuickFix")
        button.setAccessibilityLabel("Quick Fix")
        button.target = self
        button.action = #selector(activate(_:))
        button.tag = end
        button.isBordered = false
        button.refusesFirstResponder = true
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .medium))
        button.contentTintColor = .secondaryLabelColor
        (button.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        editor.addSubview(button)
        buttons[end] = button
        return button
    }

    private func remove(_ button: Indicator) {
        button.removal?.cancel()
        button.removeFromSuperview()
        buttons.removeValue(forKey: button.tag)
    }

    @objc private func activate(_ sender: NSButton) {
        let end = sender.tag
        guard canApply, buttons[end] === sender, let choices = fixes[end], !choices.isEmpty else { return }
        let menu = NSMenu()
        let revision = report?.id
        // Menu tracking can deliver a new diagnostic publication or a document change.
        for choice in choices {
            let item = menu.addItem(withTitle: choice.title, action: #selector(selectChoice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuChoice(reportID: revision, fix: choice)
        }
#if EDIT_AGENT_CHECKS
        if let presentMenuForCheck { presentMenuForCheck(menu); return }
#endif
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    private struct MenuChoice { let reportID: UUID?; let fix: LSPQuickFix }

    @objc private func selectChoice(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? MenuChoice, choice.reportID == report?.id, canApply else { return }
        apply(choice.fix)
    }

    private func apply(_ fix: LSPQuickFix) {
        let selections = MultiCaretEditing.mapped(editor.caretSelections, after: fix.edits)
        editor.applyMultiEdits(fix.edits, selections: selections, actionName: "Quick Fix", revealSelection: false)
    }
}
