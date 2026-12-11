import AppKit

@MainActor
final class EditorQuickFixLens: NSObject {
    private unowned let editor: EditorTextView
    private weak var session: LanguageServerSession?
    private var report: LSPDocumentErrors?
    private var generation = 0
    private var ends: [Int] = []
    private var fixes: [Int: [LSPQuickFix]] = [:]
    private var buttons: [Int: NSButton] = [:]
    private var buttonWidth: CGFloat = 0
    private var request: Task<Void, Never>?
    private static let gap: CGFloat = 8
#if EDIT_AGENT_CHECKS
    var presentMenuForCheck: ((NSMenu) -> Void)?
#endif

    init(editor: EditorTextView) { self.editor = editor }

    func update(from provider: LanguageServerSession?) {
        let incoming = provider?.quickFixReport
        guard session !== provider || generation != (provider?.generation ?? 0) || report?.id != incoming?.id else { return }
        let changed = session !== provider || generation != (provider?.generation ?? 0) ||
            report?.revision != incoming?.revision || report?.quickFixes != incoming?.quickFixes
        session = provider
        generation = provider?.generation ?? 0
        report = incoming
        guard changed else { return }
        request?.cancel()
        request = nil
        let hadButtons = !buttons.isEmpty || fixes.values.contains { !$0.isEmpty }
        for button in buttons.values { button.removeFromSuperview() }
        buttons.removeAll()
        fixes.removeAll()
        ends = incoming?.quickFixes.keys.sorted() ?? []
        if hadButtons { editor.updateDiagnosticWidth() }
        editor.requestLineRefresh()
    }

    private var canApply: Bool {
        guard let session, let report, session.generation == generation, session.quickFixReport?.id == report.id,
              editor.isEditable, editor.focusRanges == nil, editor.conflictEdits.isEmpty,
              editor.renameRange == nil, !editor.hasMarkedText(), !editor.diagnosticsArePending else { return false }
        return true
    }

    func layout() {
        guard !ends.isEmpty else { return }
        let visible = canApply ? editor.diagnosticViewport : nil
        var displayed: Set<Int> = []
        var pending: Int?
        if let visible {
            var lo = 0, hi = ends.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if ends[mid] < visible.location { lo = mid + 1 } else { hi = mid }
            }
            for end in ends[lo...] {
                guard end <= visible.upperBound else { break }
                guard editor.diagnosticMessagesByLineEnd[end] != nil, let row = editor.diagnosticRowMetrics(at: end),
                      row.bounds.maxY >= editor.visibleRect.minY, row.bounds.minY <= editor.visibleRect.maxY else { continue }
                guard let choices = fixes[end] else {
                    if pending == nil { pending = end }
                    continue
                }
                guard !choices.isEmpty else { continue }
                let button = buttons[end] ?? makeButton(at: end, choices: choices)
                let x = max(row.bounds.maxX, editor.testCodeLens?.trailingEdge(on: row.bounds) ?? 0) + Self.gap
                let size = button.fittingSize
                button.frame = NSRect(x: ceil(x), y: floor(row.bounds.midY - size.height / 2),
                                      width: ceil(size.width), height: size.height)
                button.isHidden = editor.wrapsWords && button.frame.maxX > editor.bounds.maxX
                displayed.insert(end)
            }
        }
        for end in buttons.keys where !displayed.contains(end) { buttons.removeValue(forKey: end)?.removeFromSuperview() }
        guard request == nil, let end = pending, let context = report?.quickFixes[end], let session else { return }
        request = Task { [weak self, weak session] in
            guard let session else { return }
            let result = try? await session.quickFixes(for: context)
            guard !Task.isCancelled, let self else { return }
            self.request = nil
            self.fixes[end] = result ?? []
            self.layout()
            if result?.isEmpty == false {
                self.editor.refreshTextForeground(redraw: true)
            }
        }
    }

    private func makeButton(at end: Int, choices: [LSPQuickFix]) -> NSButton {
        let button = NSButton(title: "Quick Fix ▾", target: self, action: #selector(activate(_:)))
        button.identifier = .init("Edit.QuickFix")
        button.tag = end
        button.bezelStyle = .inline
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.toolTip = choices.map(\.title).joined(separator: "\n")
        buttonWidth = ceil(button.fittingSize.width)
        editor.includeQuickFixWidth(at: end)
        editor.addSubview(button)
        buttons[end] = button
        return button
    }

    func trailingEdge(at end: Int) -> CGFloat {
        guard let button = buttons[end], !button.isHidden else { return 0 }
        return button.frame.maxX
    }

    func extraWidth(at end: Int) -> CGFloat {
        guard let choices = fixes[end], !choices.isEmpty else { return 0 }
        return Self.gap + buttonWidth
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
