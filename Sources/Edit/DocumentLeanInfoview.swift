import Foundation

@MainActor
final class DocumentLeanInfoview {
    private struct Query: Equatable {
        let url: URL
        let revision: Int
        let generation: Int
        let offset: Int
    }

    private unowned let document: DocumentWindow
    let model: LeanInfoviewModel
    private var source: URL?
    private var query: Query?
    private var result: LeanInfo?
    private var request: Task<Void, Never>?
    private var pendingIndicator: Task<Void, Never>?
#if EDIT_AGENT_CHECKS
    var beforeDisplayForCheck: (() async -> Void)?
#endif

    init(document: DocumentWindow, preferences: LeanGoalPreferences) {
        model = LeanInfoviewModel(preferences: preferences)
        self.document = document
        model.onVisibilityChange = { [weak self] in self?.refresh() }
        model.onRevealPosition = { [weak self] position in
            guard let self, query == currentQuery(), result != nil,
                  let range = LSPRange(start: position, end: position).nsRange(in: document.editor.sourceString) else { return }
            document.navigate(to: range, from: document.navigationLocation)
        }
        model.onRevealMessage = { [weak self] message in
            guard let self, let query, query == currentQuery(), result != nil,
                  let range = message.range.nsRange(in: document.editor.sourceString) else { return }
            document.navigate(to: range, from: document.navigationLocation)
        }
    }

    func close() {
        cancel()
        model.onVisibilityChange = nil
        model.onRevealMessage = nil
        model.onRevealPosition = nil
    }

    private func cancel() {
        request?.cancel()
        request = nil
        pendingIndicator?.cancel()
        pendingIndicator = nil
        query = nil
        result = nil
    }

    private func currentQuery() -> Query? {
        let session = document.languageFeatures.session
        let editor = document.editor
        guard document.hasEditableTextDocument, document.resolvedSyntaxLanguage == .lean,
              let url = document.fileURL, editor.conflictEdits.isEmpty, !editor.isRenamingSymbol,
              !editor.hasMarkedText(), session.supportsLeanInfo else { return nil }
        let offset = editor.activeEnd(of: editor.caretSelections.last ?? editor.selectedRange())
        return Query(url: url, revision: session.revision, generation: session.generation, offset: offset)
    }

    func refresh() {
        let lean = document.hasEditableTextDocument && document.resolvedSyntaxLanguage == .lean
        let url = lean ? document.fileURL : nil
        if source != url {
            cancel()
            source = url
            model.reset()
        }
        model.sourceRevision = document.languageFeatures.session.revision
        guard model.isPresented else { cancel(); return }
        guard lean else {
            cancel()
            model.display(.idle)
            return
        }
        guard let url else {
            cancel()
            model.display(.status("Save the Lean file to see its proof state."))
            return
        }
        let session = document.languageFeatures.session
        guard let next = currentQuery() else {
            cancel()
            let status = session.supportsLeanInfo ? "Waiting for the source position…" : "Lean server · " + (session.failureReason ?? session.state.title)
            model.display(.status(status))
            return
        }
        if next == query {
            if let result { display(result, for: next) }
            return
        }
        let hadResult = result != nil
        request?.cancel()
        result = nil
        query = next
        model.setLocationsCurrent(false)
        // Repeated caret moves keep the first deadline for expiring a stale proof.
        if hadResult && pendingIndicator == nil {
            pendingIndicator = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard let self else { return }
                pendingIndicator = nil
                model.display(.status("Checking " + url.lastPathComponent + "…"))
            }
        } else if pendingIndicator == nil {
            model.display(.status("Checking " + url.lastPathComponent + "…"))
        }
        request = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(45))
                let info = try await session.leanInfo(at: next.offset)
#if EDIT_AGENT_CHECKS
                if let hold = self?.beforeDisplayForCheck { await hold() }
#endif
                guard !Task.isCancelled, let self, query == next, currentQuery() == next else { return }
                pendingIndicator?.cancel()
                pendingIndicator = nil
                result = info
                request = nil
                display(info, for: next)
            } catch {
                guard !Task.isCancelled, let self, query == next, currentQuery() == next else { return }
                pendingIndicator?.cancel()
                pendingIndicator = nil
                request = nil
                model.display(.status(error.localizedDescription))
            }
        }
    }

    private func display(_ info: LeanInfo, for query: Query) {
        let pos = info.position
        model.fileName = query.url.lastPathComponent
        model.sourcePosition = pos
        model.display(.result(location: "\(query.url.lastPathComponent):\(pos.line + 1):\(pos.character)",
                              goals: info.goals, expectedType: info.expectedType,
                              messages: document.languageFeatures.session.leanMessages, line: pos.line))
    }
}
