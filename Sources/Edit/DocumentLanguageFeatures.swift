import AppKit

enum LanguageServerCommand: String, CaseIterable {
    case start, stop, restart

    var title: String {
        switch self {
        case .start: "Start LSP"
        case .stop: "Stop LSP"
        case .restart: "Restart LSP"
        }
    }
}

@MainActor
final class DocumentLanguageFeatures: NSObject, NSUserInterfaceValidations {
    private struct Query {
        let url: URL
        let text: String
        let server: LanguageServer
        let generation: Int
        let revision: Int
        let openGeneration: UInt64
    }

    private enum SymbolNavigation {
        case definition, definitionLink, references

        var failureMessage: String {
            switch self {
            case .definition, .definitionLink: "Could not navigate to symbol"
            case .references: "Could not find references"
            }
        }
    }

    private struct SymbolMenuTarget {
        let hit: EditorLanguageInteraction.Hit
        let query: Query
    }

    private unowned let document: DocumentWindow
    private unowned let app: Edit
    private let sessions: [LanguageServerSession]
    var languageServerProcessIDs: [pid_t] { sessions.compactMap(\.processIdentifier) }
    var workspaceSessions: [LanguageServerSession] {
        let candidates = sessions.filter(\.supportsWorkspaceSymbols)
        let zig = candidates.first { $0.server.handles(.zig) }
        return candidates.filter { !$0.server.handles(.zig) || $0 === zig }
    }
    var highlightingSession: LanguageServerSession? {
        guard !isClosed, document.isHighlightingEnabled(.lsp), document.editor.conflictEdits.isEmpty,
              sourceURL != nil, sourceURL == document.fileURL,
              sourceLanguage == document.resolvedSyntaxLanguage else { return nil }
        return sourceSession(supporting: \.supportsSemanticTokens)
    }
    var renameSession: LanguageServerSession? { sourceSession(supporting: \.supportsRename) }
    var documentSymbolSession: LanguageServerSession? { sourceSession(supporting: \.supportsDocumentSymbols) }
    var formattingSession: LanguageServerSession? {
        if sourceLanguage == .zig, let zls = session(for: .zls), zls.supportsFormatting { return zls }
        return sourceSession(supporting: \.supportsFormatting)
    }

    var session: LanguageServerSession {
        sourceSessions.first(where: \.isServerReady) ?? sourceSessions.first ??
            workspaceSessions.first ?? sessions.first(where: \.isEligible) ?? sessions[0]
    }

    func session(for server: LanguageServer) -> LanguageServerSession? {
        sessions.first { $0.server == server }
    }

    private var sourceSessions: [LanguageServerSession] {
        guard let sourceLanguage else { return [] }
        return sessions.filter { $0.server.handles(sourceLanguage) }
    }

    private func sourceSession(supporting capability: KeyPath<LanguageServerSession, Bool>) -> LanguageServerSession? {
        sourceSessions.first { $0[keyPath: capability] }
    }

    private lazy var symbolRename = DocumentSymbolRename(document: document, app: app)
    private lazy var status = LanguageServerStatusPopover(
        monitor: app.processUsage,
        editorActionsEnabled: { [weak app] in app?.canRunEditorActions == true },
        performEditorAction: { [weak app] action in
            switch action {
            case .hotSwap: app?.hotSwapEdit(nil)
            case .restart: app?.restartEdit(nil)
            }
        },
        terminalStopEnabled: { [weak app] in app?.canStopTerminalSessions == true },
        stopTerminals: { [weak app] in app?.stopTerminalSessions() },
        perform: { [weak self] server, command in self?.perform(command, for: server) }
    )
    var statusButton: NSButton { status.button }
#if EDIT_AGENT_CHECKS
    var statusPopoverForCheck: NSView? { status.contentForCheck }
    var statusIndicatorForCheck: LanguageServerStatusPopover.Indicator? { status.indicator }
    var serversStoppedForCheck: Bool { sessions.allSatisfy { $0.state == .stopped } }
    var definitionMenuForCheck: NSMenu?
#endif
    private var sourceURL: URL?
    private var sourceLanguage: SyntaxLanguage?
    private var sourceFolder: URL?
    private var searchesParentProjects = false
    private var isUpdatingSessions = false
    private var navigationTask: Task<Void, Never>?
    private var navigationID: UInt64 = 0
    private var referenceTask: Task<Void, Never>?
    private var referenceID: UInt64 = 0
    private var isClosed = false
    private struct InlayRequest: Equatable {
        let server: LanguageServer
        let generation: Int
        let revision: Int
    }
    private var inlayRequest: InlayRequest?
    private var inlayTask: Task<Void, Never>?
    private var inlayExpiry: Task<Void, Never>?
    private(set) var pathsWithErrors: Set<String> = []
#if EDIT_AGENT_CHECKS
    var beforeApplyZLSHoverForCheck: (() async -> Void)?
    var beforeApplyInlayHintsForCheck: (() async -> Void)?
#endif

    init(document: DocumentWindow, app: Edit) {
        self.document = document
        self.app = app
        sessions = LanguageServer.defaultServers.map {
            LanguageServerSession(server: $0, workspacePreferences: app.workspaceLanguageServers)
        }
        super.init()
    }

    func connectEditor() {
        for session in sessions {
            session.onStateChange = { [weak self] in self?.stateChanged() }
            session.onProgressChange = { [weak self] in self?.updateServerStatus() }
            session.onDiagnosticsChange = { [weak self] in self?.updateDiagnostics() }
            session.onSemanticTokensRefresh = { [weak self, weak session] in
                guard let self, let session, self.highlightingSession === session else { return }
                self.document.updateLSPHighlighting(immediate: false)
            }
            session.onInlayHintsRefresh = { [weak self, weak session] in
                guard let self, let session, inlayProvider === session else { return }
                updateInlayHints(refresh: true)
            }
        }
        document.editor.languageProbe = { [weak self] offset, word in await self?.probe(at: offset, word: word) }
        document.editor.languageHover = { [weak self] offset, word, showPrimary in
            guard let self, document.editor.languageAssistance?.isPresenting != true else { return nil }
            return await hover(at: offset, word: word, showPrimary: showPrimary)
        }
        document.editor.languageFollowLink = { [weak self] offset, word in self?.followLink(at: offset, word: word) }
        document.editor.languageFollowHoverLink = { [weak self] location, word in self?.followHoverLink(location, from: word) }
        document.editor.languageContextItems = { [weak self] hit in self?.contextItems(at: hit) ?? [] }
        document.editor.onRenameSymbol = { [weak self] in self?.symbolRename.start() ?? false }
        document.editor.onCancelSymbolRename = { [weak self] in self?.symbolRename.cancel() ?? false }
        document.editor.onSubmitSymbolRename = { [weak self] in self?.symbolRename.submit() }
        document.editor.occurrenceHighlighting.semanticWordHighlights = { [weak self] offset in
            await self?.documentHighlights(at: offset) ?? []
        }
        document.editor.languageAssistance = EditorLanguageAssistance(editor: document.editor, context: { [weak self] operation in
            guard let self else { return nil }
            let provider = switch operation {
            case .completion: sourceSession(supporting: \.supportsCompletion)
            case .signatureHelp: sourceSession(supporting: \.supportsSignatureHelp)
            case .formatting: formattingSession
            }
            return assistanceContext(for: provider)
        }, completionMetadata: { [weak self] in
            guard let self, sourceLanguage == .zig, let zls = session(for: .zls), zls.supportsCompletion else { return nil }
            return assistanceContext(for: zls)
        })
    }

    private func assistanceContext(for session: LanguageServerSession?) -> EditorLanguageAssistance.Context? {
        guard let session, editableSourceURL != nil, document.editor.isEditable,
              document.editor.jjInlineDiff?.projectedEditRange == nil else { return nil }
        return .init(session: session, revision: session.revision, generation: session.generation,
                     opening: document.openRequestGeneration)
    }

    func updateDocument() {
        guard !isClosed, !app.isQuitting else { return }
        let language = document.resolvedSyntaxLanguage
        let url = document.hasEditableTextDocument && sessions.contains(where: { $0.server.handles(language) })
            ? document.fileURL : nil
        let sourceLanguage = url == nil ? nil : language
        let folder = document.folderURL ?? document.displayedFileURL?.deletingLastPathComponent()
        let inferRoot = document.folderURL == nil
        guard sourceURL != url || self.sourceLanguage != sourceLanguage || sourceFolder != folder
            || searchesParentProjects != inferRoot else {
            documentTextChanged()
            document.updateLSPHighlighting()
            updateInlayHints()
            return
        }
        symbolRename.cancel()
        resetInlayHints()
        document.editor.languageAssistance?.contextChanged()
        sourceURL = url
        self.sourceLanguage = sourceLanguage
        sourceFolder = folder
        searchesParentProjects = inferRoot
        cancelLookup()
        document.editor.invalidateLanguageInteraction()
        let text = url == nil ? "" : document.textWithConflictPrefixes
        // A session can notify synchronously. Route the new document only after every session has it.
        isUpdatingSessions = true
        for session in sessions {
            let handlesSource = url != nil && session.server.handles(language)
            session.setDocument(url: handlesSource ? url : nil,
                                language: handlesSource ? sourceLanguage : nil,
                                folder: folder, searchesParentProjects: inferRoot, text: text)
        }
        isUpdatingSessions = false
        document.editor.setDiagnostics([])
        stateChanged()
    }

    func documentTextChanged() {
        guard sourceURL != nil, !isClosed else { return }
        let text = document.textWithConflictPrefixes
        var changed = false
        for session in sourceSessions {
            let revision = session.revision
            session.updateText(text)
            changed = changed || session.revision != revision
        }
        document.editor.finishDiagnosticEdit(revisionChanged: changed)
        if changed {
            updateInlayHints()
            document.editor.languageBufferChanged()
            updateDiagnostics()
            symbolRename.cancel()
            cancelLookup()
            document.editor.invalidateLanguageInteraction()
        }
    }

    func documentDidSave(_ url: URL, text: String) {
        guard !isClosed, sourceURL == url else { return }
        let provider = sourceSession(supporting: \.supportsDidSave)
        provider?.didSave(url, text: text)
        if provider?.server == .zigAnalyzer, url.lastPathComponent == "build.zig" {
            // ZLS invalidates its module graph on didSave, independently of the diagnostics provider.
            session(for: .zls)?.didSave(url, text: text)
        }
    }

    func workspaceSymbols(query: String) async throws -> [LSPSymbol] {
        let results = await withTaskGroup(of: (Int, Result<[LSPSymbol], Error>).self) { group in
            for (index, session) in workspaceSessions.enumerated() {
                group.addTask { (index, await self.workspaceSymbolResult(in: session, query: query)) }
            }
            var results: [(Int, Result<[LSPSymbol], Error>)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        var matches: [[LSPSymbol]] = []
        var firstError: Error?
        for result in results {
            switch result {
            case .success(let symbols): matches.append(symbols)
            case .failure(let error): if firstError == nil { firstError = error }
            }
        }
        if matches.isEmpty, let firstError { throw firstError }
        return matches.flatMap { $0 }
    }

    private func workspaceSymbolResult(in session: LanguageServerSession, query: String) async -> Result<[LSPSymbol], Error> {
        do { return .success(try await session.workspaceSymbols(query: query)) }
        catch { return .failure(error) }
    }

    func close() {
        isClosed = true
        document.editor.quickFixLens.update(from: nil)
        resetInlayHints()
        document.editor.languageAssistance?.contextChanged()
        symbolRename.cancel()
        navigationID &+= 1
        cancelLookup()
        referenceTask?.cancel()
        status.close()
        document.editor.languageInteractionEnabled = false
        for session in sessions {
            session.onStateChange = nil
            session.onProgressChange = nil
            session.onSemanticTokensRefresh = nil
            session.onInlayHintsRefresh = nil
            session.onDiagnosticsChange = nil
            session.close()
        }
        updateWorktreeDiagnostics()
    }

    private func stateChanged() {
        guard !isUpdatingSessions else { return }
        document.updateLSPHighlighting()
        updateInlayHints()
        updateDiagnostics()
        symbolRename.cancelIfProviderUnavailable()
        if sourceSession(supporting: \.isServerReady) == nil {
            document.editor.languageAssistance?.contextChanged()
        } else {
            document.editor.languageAssistance?.providerStateChanged()
        }
        if !document.editor.languageInteractionEnabled { cancelLookup() }
        document.editor.occurrenceHighlighting.setSemanticWordSource(
            sourceSession(supporting: \.supportsDocumentHighlight)?.server)
        updateServerStatus()
        app.languageServerStateDidChange(in: document)
    }

    private var inlayProvider: LanguageServerSession? {
        guard !isClosed, !app.isQuitting, document.areInlayHintsEnabled,
              sourceURL != nil, sourceURL == document.fileURL,
              sourceLanguage == document.resolvedSyntaxLanguage, document.editor.conflictEdits.isEmpty
        else { return nil }
        return sourceSession(supporting: \.supportsInlayHints)
    }

    func resetInlayHints(replacingBuffer: Bool = false) {
        inlayTask?.cancel()
        inlayTask = nil
        inlayExpiry?.cancel()
        inlayExpiry = nil
        inlayRequest = nil
        document.editor.inlayHints.install([], replacingBuffer: replacingBuffer)
    }

    func updateInlayHints(refresh: Bool = false) {
        guard let provider = inlayProvider else {
            if inlayRequest != nil { resetInlayHints() }
            return
        }
        let request = InlayRequest(server: provider.server, generation: provider.generation, revision: provider.revision)
        let previous = inlayRequest
        guard refresh || previous != request else { return }
        if previous?.server != request.server || previous?.generation != request.generation { resetInlayHints() }
        inlayRequest = request
        inlayTask?.cancel()
        if inlayExpiry == nil, !document.editor.inlayHints.isEmpty {
            inlayExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                self?.inlayExpiry = nil
                self?.document.editor.inlayHints.install([])
            }
        }
        inlayTask = Task { [weak self, weak provider] in
            do {
                if previous != nil || refresh { try await Task.sleep(for: .milliseconds(120)) }
                guard let provider, let analysis = self?.document.editor.syntaxAnalysis else { return }
                let hints = try await provider.inlayHints(analysis: analysis)
#if EDIT_AGENT_CHECKS
                await self?.beforeApplyInlayHintsForCheck?()
#endif
                guard !Task.isCancelled, let self, inlayRequest == request, inlayProvider === provider else { return }
                inlayExpiry?.cancel()
                inlayExpiry = nil
                document.editor.inlayHints.install(hints)
            } catch {}
        }
    }

    private func updateDiagnostics() {
        let isCurrent = sourceURL != nil && sourceURL == document.fileURL
            && sourceLanguage == document.resolvedSyntaxLanguage && document.editor.conflictEdits.isEmpty
        let provider = isCurrent ? sourceSession(supporting: \.isServerReady) : nil
        if let provider {
            if let errors = provider.diagnostics {
                document.editor.setDiagnostics(errors, leanOutputs: provider.leanInlineOutputs)
            }
        } else {
            document.editor.setDiagnostics([])
        }
        document.editor.quickFixLens.update(from: provider)
        document.editor.languageInteractionEnabled = sourceURL != nil && (sourceSessions.contains {
            $0.supportsDefinition || $0.supportsHover || $0.supportsReferences || $0.supportsRename
        } || document.editor.hasDiagnosticDecorations)
        updateWorktreeDiagnostics()
        document.leanInfoview.refresh()
    }

    private func updateWorktreeDiagnostics() {
        let zig = sessions.first { $0.server.handles(.zig) && $0.isServerReady }
        let paths = sessions.reduce(into: Set<String>()) { paths, session in
            if !session.server.handles(.zig) || session === zig { paths.formUnion(session.pathsWithErrors) }
        }
        guard paths != pathsWithErrors else { return }
        pathsWithErrors = paths
        app.worktreeDiagnosticsDidChange()
    }

    private func updateServerStatus() {
        status.update(sessions.filter(\.isEligible).map { session in
            .init(server: session.server, state: session.state, progress: session.progress,
                  enabled: Set(LanguageServerCommand.allCases.filter { canPerform($0, in: session) }),
                  processIdentifier: { [weak session] in session?.processIdentifier })
        })
    }

    func canPerform(_ command: LanguageServerCommand) -> Bool {
        commandSession(for: command) != nil
    }

    private func commandSession(for command: LanguageServerCommand) -> LanguageServerSession? {
        let preferred = session
        if canPerform(command, in: preferred) { return preferred }
        guard preferred.server.handles(.zig) else { return nil }
        return sessions.first { $0.server.handles(.zig) && canPerform(command, in: $0) }
    }

    private func canPerform(_ command: LanguageServerCommand, in session: LanguageServerSession) -> Bool {
        guard !isClosed, !app.isQuitting, document.window.attachedSheet == nil else { return false }
        switch command {
        case .start: return session.canStart
        case .stop: return session.canStop
        case .restart: return session.canRestart
        }
    }

    func perform(_ command: LanguageServerCommand) {
        guard let target = commandSession(for: command) else { return }
        perform(command, for: target.server)
    }

    func perform(_ command: LanguageServerCommand, for server: LanguageServer) {
        guard let target = session(for: server), canPerform(command, in: target) else { return }
        if command != .start, sourceSessions.contains(where: { $0 === target }) {
            if target === sourceSession(supporting: \.supportsDefinition) || target === sourceSession(supporting: \.supportsReferences) {
                navigationID &+= 1
                cancelLookup()
            }
            document.editor.invalidateLanguageInteraction()
        }
        switch command {
        case .start: target.start()
        case .stop: target.stop()
        case .restart: target.restart()
        }
        for peer in app.documents where peer !== document {
            let features = peer.languageFeatures
            guard !features.isClosed else { continue }
            features.session(for: server)?.workspacePreferenceDidChange()
        }
    }

    @objc func performControlCommand(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String, let command = LanguageServerCommand(rawValue: name) else { return }
        perform(command)
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let choice = (item as? NSMenuItem)?.representedObject as? DefinitionChoice {
            return item.action == #selector(openDefinition(_:)) && isCurrent(choice.query) && editableSourceURL != nil
        }
        if let target = (item as? NSMenuItem)?.representedObject as? SymbolMenuTarget {
            guard isCurrent(target.query), query() != nil else { return false }
            switch item.action {
            case #selector(goToDefinition(_:)): return sourceSession(supporting: \.supportsDefinition) != nil
            case #selector(findSymbolReferences(_:)): return sourceSession(supporting: \.supportsReferences) != nil
            case #selector(renameContextSymbol(_:)): return symbolRename.canStart
            default: return false
            }
        }
        guard let name = (item as? NSMenuItem)?.representedObject as? String,
              let command = LanguageServerCommand(rawValue: name) else { return false }
        return canPerform(command)
    }

    private func contextItems(at hit: EditorLanguageInteraction.Hit) -> [NSMenuItem] {
        guard let query = query() else { return [] }
        let target = SymbolMenuTarget(hit: hit, query: query)
        var items: [NSMenuItem] = []
        if sourceSession(supporting: \.supportsDefinition) != nil {
            items.append(symbolMenuItem("Go to Definition", action: #selector(goToDefinition(_:)), target: target))
        }
        if sourceSession(supporting: \.supportsReferences) != nil {
            items.append(symbolMenuItem("Find References", action: #selector(findSymbolReferences(_:)), target: target))
        }
        if symbolRename.canStart {
            if !items.isEmpty { items.append(.separator()) }
            items.append(symbolMenuItem("Rename…", action: #selector(renameContextSymbol(_:)), target: target))
        }
        return items
    }

    private func symbolMenuItem(_ title: String, action: Selector, target: SymbolMenuTarget) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = target
        return item
    }

    @objc private func goToDefinition(_ item: NSMenuItem) {
        guard validateUserInterfaceItem(item), let target = item.representedObject as? SymbolMenuTarget else { return }
        navigateSymbol(.definition, at: target.hit.offset, word: target.hit.word, query: target.query)
    }

    @objc private func findSymbolReferences(_ item: NSMenuItem) {
        guard validateUserInterfaceItem(item), let target = item.representedObject as? SymbolMenuTarget else { return }
        navigateSymbol(.references, at: target.hit.offset, word: target.hit.word, query: target.query)
    }

    @objc private func renameContextSymbol(_ item: NSMenuItem) {
        guard validateUserInterfaceItem(item), let target = item.representedObject as? SymbolMenuTarget,
              document.window.makeFirstResponder(document.editor) else { return }
        _ = symbolRename.start(at: target.hit)
    }

    private var editableSourceURL: URL? {
        guard let url = sourceURL, !isClosed, !app.isQuitting, document.window.attachedSheet == nil,
              document.hasEditableTextDocument, document.editor.conflictEdits.isEmpty,
              !document.editor.hasMarkedText(), document.editor.renameRange == nil else { return nil }
        return url
    }

    private func query() -> Query? {
        query(for: session)
    }

    private func query(for session: LanguageServerSession) -> Query? {
        guard let url = editableSourceURL else { return nil }
        return Query(url: url, text: document.editor.string, server: session.server,
                     generation: session.generation, revision: session.revision,
                     openGeneration: document.openRequestGeneration)
    }

    private func isCurrent(_ query: Query) -> Bool {
        guard let provider = session(for: query.server), provider.isServerReady else { return false }
        return !Task.isCancelled && !isClosed && !app.isQuitting && sourceURL == query.url &&
            provider.generation == query.generation && provider.revision == query.revision &&
            document.openRequestGeneration == query.openGeneration
    }

    private func isCurrentLocation(_ location: LSPLocation, at offset: Int, word: NSRange, in query: Query) -> Bool {
        guard location.url.standardizedFileURL == query.url.standardizedFileURL,
              let range = location.range.nsRange(in: query.text) else { return false }
        return range.length == 0 ? NSLocationInRange(range.location, word) : NSLocationInRange(offset, range)
    }

    func probe(at offset: Int, word: NSRange) async -> NSRange? {
        guard let provider = sourceSession(supporting: \.supportsDefinition), let query = query(for: provider),
              let matches = try? await definitionsUnderPointer(at: offset, in: query), isCurrent(query), let first = matches.first,
              matches.count > 1 || !isCurrentLocation(first, at: offset, word: word, in: query)
                || sourceSession(supporting: \.supportsReferences) != nil else { return nil }
        guard let origin = first.originRange?.nsRange(in: query.text) else { return word }
        if query.server == .lean, LeanIdentifier.identifier(in: (query.text as NSString).substring(with: word)) == nil {
            // Lean can give an entire application as the source of a notation link.
            return NSIntersectionRange(word, origin)
        }
        return origin
    }

    private func definitionsUnderPointer(at offset: Int, in query: Query) async throws -> [LSPLocation] {
        guard let provider = session(for: query.server) else { throw LSPFailure.unavailable }
        let leading = try await provider.definition(at: offset)
        guard query.server == .lean, isCurrent(query) else { return leading }
        func coversGlyph(_ location: LSPLocation) -> Bool {
            guard let range = location.originRange?.nsRange(in: query.text) else { return false }
            return NSLocationInRange(offset, range)
        }
        let matches = leading.filter { $0.originRange == nil || coversGlyph($0) }
        let text = query.text as NSString
        guard matches.isEmpty, offset < text.length else { return matches }
        // A Lean position is between characters. At the start of a postfix
        // operator, Lean can still answer for the identifier which ends there.
        let trailing = text.rangeOfComposedCharacterSequence(at: offset).upperBound
        return try await provider.definition(at: trailing).filter(coversGlyph)
    }

    func hover(at offset: Int, word: NSRange,
               showPrimary: (@MainActor (EditorLanguageHover) async -> Void)? = nil) async -> EditorLanguageHover? {
        guard let provider = sourceSession(supporting: \.supportsHover), let query = query(for: provider) else { return nil }
        let zls = provider.server == .zigAnalyzer ? session(for: .zls).flatMap { $0.supportsHover ? $0 : nil } : nil
        let zlsQuery = zls.flatMap { self.query(for: $0) }
        async let supplement = supplementalZLSHover(from: zls, query: zlsQuery, at: offset)
        guard let result = try? await provider.hover(at: offset),
              isCurrent(query) else { return nil }
        let range = result.range?.nsRange(in: query.text)
        // OLS sometimes returns the package declaration range for an import hover.
        let anchor = range.flatMap { query.server == .odin && !NSLocationInRange(offset, $0) ? nil : $0 }
        let documentation = if query.server == .solidity, result.isMarkdown, result.content.hasPrefix("```solidity\n") {
            await solidityHoverDocumentation(at: offset, word: word, query: query)
        } else {
            nil as SolarHover.Documentation?
        }
        guard isCurrent(query) else { return nil }
        var hover = EditorLanguageHover(text: result.content, isMarkdown: result.isMarkdown, range: anchor ?? word,
                                        server: query.server, solidityDocumentation: documentation)
        if let showPrimary, zlsQuery.map(isCurrent) == true {
            hover.awaitsZLSSupplement = true
            await showPrimary(hover)
            hover.awaitsZLSSupplement = false
        }
        let zlsHover = await supplement
        guard isCurrent(query) else { return nil }
        if let zlsHover, let zlsQuery, isCurrent(zlsQuery), !zlsHover.types.isEmpty || !zlsHover.references.isEmpty {
            hover.zlsSupplement = zlsHover
        }
        return hover
    }

    private func supplementalZLSHover(from provider: LanguageServerSession?, query: Query?, at offset: Int) async -> ZLSHover? {
        guard let provider, let query, let response = try? await provider.hover(at: offset),
              isCurrent(query), response.isMarkdown else { return nil }
#if EDIT_AGENT_CHECKS
        await beforeApplyZLSHoverForCheck?()
#endif
        guard isCurrent(query) else { return nil }
        if let range = response.range {
            guard let anchor = range.nsRange(in: query.text), NSLocationInRange(offset, anchor) else { return nil }
        }
        return ZLSHover(markdown: response.content)
    }

    private func solidityHoverDocumentation(at offset: Int, word: NSRange, query: Query) async -> SolarHover.Documentation? {
        let text = query.text as NSString
        guard word.location >= 0, word.length > 0, word.upperBound <= text.length,
              let locations = try? await session(for: query.server)?.definition(at: offset), locations.count == 1,
              let definition = locations.first, definition.url.pathExtension == "sol", isCurrent(query) else { return nil }
        let symbol = text.substring(with: word)
        let localSource = definition.url.standardizedFileURL == query.url.standardizedFileURL ? query.text : nil
        let task = Task.detached(priority: .userInitiated) { () -> SolarHover.Documentation? in
            guard !Task.isCancelled,
                  let source = localSource ?? (try? FileBuffer.read(definition.url).text) else { return nil }
            return SolarHover.documentation(in: source, at: definition.range, symbol: symbol)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func documentHighlights(at offset: Int) async -> [NSRange] {
        guard let provider = sourceSession(supporting: \.supportsDocumentHighlight), let query = query(for: provider),
              let ranges = try? await provider.documentHighlights(at: offset), isCurrent(query) else { return [] }
        return ranges
    }

    private func followHoverLink(_ location: LSPLocation, from word: NSRange) {
        guard sourceSession(supporting: \.supportsHover) != nil, query() != nil else { return }
        let origin = document.navigationLocation(at: NSRange(location: word.location, length: 0))
        navigate(location, source: word, origin: origin)
    }

    func followLink(at offset: Int, word: NSRange) {
        guard let provider = sourceSession(supporting: \.supportsDefinition), let query = query(for: provider) else { return }
        navigateSymbol(.definitionLink, at: offset, word: word, query: query)
    }

    private func navigateSymbol(_ command: SymbolNavigation, at offset: Int, word: NSRange, query: Query) {
        let origin = document.navigationLocation(at: NSRange(location: offset, length: 0))
        cancelLookup()
        navigationID &+= 1
        let id = navigationID
        navigationTask = Task { [weak self] in
            guard let self else { return }
            defer { if navigationID == id { navigationTask = nil } }
            do {
                if command == .references {
                    try await findReferences(at: offset, word: word, query: query, id: id, navigationOrigin: origin)
                    return
                }
                guard isCurrent(query), let provider = sourceSession(supporting: \.supportsDefinition),
                      let query = self.query(for: provider) else { return }
                let locations = try await definitionsUnderPointer(at: offset, in: query)
                guard isCurrent(query) else { return }
                switch locations.count {
                case 0:
                    document.editor.invalidateLanguageInteraction()
                    if command == .definition { document.editor.showLanguageFeedback("No definition found", at: word) }
                case 1 where command == .definitionLink && isCurrentLocation(locations[0], at: offset, word: word, in: query):
                    if sourceSession(supporting: \.supportsReferences) != nil {
                        try await findReferences(at: offset, word: word, query: query, id: id, navigationOrigin: origin)
                    }
                case 1:
                    navigationTask = nil
                    await open(locations[0], id: id, source: word, navigationOrigin: origin)
                default:
                    chooseDefinition(locations, at: word, query: query, navigationOrigin: origin)
                }
            } catch {
                if isCurrent(query) { document.editor.showLanguageFeedback(command.failureMessage, at: word) }
            }
        }
    }

    private func findReferences(at offset: Int, word: NSRange, query: Query, id: UInt64,
                                navigationOrigin: NavigationHistory.Location?) async throws {
        guard isCurrent(query), let provider = sourceSession(supporting: \.supportsReferences),
              let query = self.query(for: provider) else { return }
        var locations = try await provider.references(at: offset, includeDeclaration: true)
        guard isCurrent(query) else { return }
        if locations.count == 2, let uses = try? await provider.references(at: offset, includeDeclaration: false), uses.count == 1 {
            locations = uses
        }
        guard isCurrent(query) else { return }
        let matches = locations
        switch matches.count {
        case 0:
            document.editor.showLanguageFeedback("No references found", at: word)
        case 1:
            navigationTask = nil
            await open(matches[0], id: id, source: word, navigationOrigin: navigationOrigin)
        default:
            guard let origin = LSPPosition.at(utf16Offset: offset, in: query.text),
                  let wordInText = Range(word, in: query.text) else { return }
            let symbol = String(query.text[wordInText])
            let preparation = Task.detached(priority: .userInitiated) {
                Self.referenceRows(matches, symbol: symbol, sourceURL: query.url, sourceText: query.text)
            }
            let results = await withTaskCancellationHandler {
                await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            guard isCurrent(query) else { return }
            if results.isEmpty {
                document.editor.showLanguageFeedback("No references found", at: word)
                return
            }
            if results.count == 1 {
                navigationTask = nil
                await open(matches[results[0].index], id: id, source: word, navigationOrigin: navigationOrigin)
                return
            }
            if let navigationOrigin { app.recordNavigation(navigationOrigin, in: document, reason: .selection) }
            document.sidebar.showReferences(symbol: symbol, originURL: query.url,
                                            originLine: origin.line, originColumn: origin.character,
                                            results: results, preview: { [weak self] row, retained in
                self?.selectReference(matches[row.index], in: retained.map { matches[$0] }, symbol: symbol, activate: false)
            }, activate: { [weak self] row, retained in
                self?.selectReference(matches[row.index], in: retained.map { matches[$0] }, symbol: symbol, activate: true)
            }, didHide: { [weak self] in
                self?.clearReferencePreview()
            })
        }
    }

    private func selectReference(_ location: LSPLocation, in matches: [LSPLocation], symbol: String, activate: Bool) {
        referenceTask?.cancel()
        referenceID &+= 1
        let id = referenceID
        referenceTask = Task { [weak self] in
            guard let self else { return }
            defer { if referenceID == id { referenceTask = nil } }
            let target = location.url.standardizedFileURL
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && !isClosed && !app.isQuitting && referenceID == id &&
                    document.isSidebarVisible && document.sidebarMode == .references
            }
            guard isCurrent() else { return }
            if target != document.fileURL?.standardizedFileURL {
                guard (try? await app.openFile(target, in: document, focusEditor: false, filesOnly: true, shouldOpen: isCurrent)) != nil else { return }
            }
            guard isCurrent(), document.hasEditableTextDocument, document.editor.conflictEdits.isEmpty else { return }
            let snapshot = document.editor.string
            let index = LSPTextIndex(snapshot)
            let text = snapshot as NSString
            guard let range = Self.referenceMatch(location.range, symbol: symbol, index: index, text: text) else { return }
            if activate {
                commitNavigation(to: range, origin: nil)
            } else {
                document.editor.scrollRangeToVisible(range)
            }
            let ranges = matches.filter { $0.url.standardizedFileURL == target }
                .compactMap { Self.referenceMatch($0.range, symbol: symbol, index: index, text: text) }
                .sorted { $0.location < $1.location }
            document.resultDecorations.update(snapshot: snapshot, ranges: ranges, selected: range, preview: nil)
        }
    }

    private func clearReferencePreview() {
        referenceID &+= 1
        referenceTask?.cancel()
        referenceTask = nil
        document.resultDecorations.update(snapshot: "", ranges: [], selected: nil, preview: nil)
    }

    private nonisolated static func referenceMatch(_ range: LSPRange, symbol: String,
                                                   index: LSPTextIndex, text: NSString) -> NSRange? {
        guard let match = index.nsRange(range) else { return nil }
        // SourceKit-LSP can return point locations from its index.
        guard match.length == 0 else { return match }
        let candidate = NSRange(location: match.location, length: symbol.utf16.count)
        if candidate.upperBound <= text.length, text.substring(with: candidate).utf8.elementsEqual(symbol.utf8) {
            return candidate
        }
        return match
    }

    private nonisolated static func referenceRows(_ locations: [LSPLocation], symbol: String,
                                                  sourceURL: URL, sourceText: String) -> [ReferenceResult] {
        struct Source {
            let text: NSString
            let index: LSPTextIndex

            init(_ text: String) {
                self.text = text as NSString
                index = LSPTextIndex(text)
            }
        }
        let origin = sourceURL.standardizedFileURL
        var sources = [origin: Source(sourceText)]
        var unreadable: Set<URL> = []
        return locations.enumerated().compactMap { offset, location in
            let url = location.url.standardizedFileURL
            guard !Task.isCancelled, !unreadable.contains(url) else { return nil }
            if sources[url] == nil {
                guard let file = try? FileBuffer.read(url) else {
                    unreadable.insert(url)
                    return nil
                }
                sources[url] = Source(file.text)
            }
            guard let source = sources[url],
                  let match = referenceMatch(location.range, symbol: symbol, index: source.index, text: source.text) else { return nil }
            var start = 0
            var end = 0
            source.text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: match.location, length: 0))
            let excerpt = source.text.substring(with: NSRange(location: start, length: end - start))
            let highlight = NSRange(location: match.location - start, length: max(0, min(end, NSMaxRange(match)) - match.location))
            return ReferenceResult(index: offset, url: url, line: location.range.start.line,
                                   column: location.range.start.character, excerpt: excerpt, match: highlight)
        }
    }

    private struct DefinitionChoice {
        let location: LSPLocation
        let origin: NavigationHistory.Location?
        let query: Query
    }

    private func chooseDefinition(_ locations: [LSPLocation], at word: NSRange, query: Query,
                                  navigationOrigin: NavigationHistory.Location?) {
        guard let window = document.editor.window else { return }
        let menu = NSMenu(title: "Peek Definition")
        for location in locations {
            let title = "\(location.url.lastPathComponent):\(location.range.start.line + 1):\(location.range.start.character + 1)"
            let item = NSMenuItem(title: title, action: #selector(openDefinition(_:)), keyEquivalent: "")
            item.toolTip = location.url.path
            item.target = self
            item.representedObject = DefinitionChoice(location: location, origin: navigationOrigin, query: query)
            menu.addItem(item)
        }
#if EDIT_AGENT_CHECKS
        if app.isAgentCheck {
            definitionMenuForCheck = menu
            return
        }
#endif
        let screen = document.editor.firstRect(forCharacterRange: word, actualRange: nil)
        let point = document.editor.convert(window.convertPoint(fromScreen: NSPoint(x: screen.minX, y: screen.minY)), from: nil)
        menu.popUp(positioning: nil, at: point, in: document.editor)
    }

    @objc private func openDefinition(_ item: NSMenuItem) {
        guard validateUserInterfaceItem(item), let choice = item.representedObject as? DefinitionChoice else { return }
        navigate(choice.location, source: nil, origin: choice.origin)
    }

    private func navigate(_ location: LSPLocation, source: NSRange?, origin: NavigationHistory.Location?) {
        cancelLookup()
        navigationID &+= 1
        let id = navigationID
        let generation = document.openRequestGeneration
        Task { [weak self] in
            guard let self, document.openRequestGeneration == generation else { return }
            await open(location, id: id, source: source, navigationOrigin: origin)
        }
    }

    private func open(_ location: LSPLocation, id: UInt64, source: NSRange?, navigationOrigin: NavigationHistory.Location?) async {
        guard navigationID == id, !isClosed, !app.isQuitting else { return }
        let target = location.url.standardizedFileURL
        if target != document.fileURL?.standardizedFileURL {
            do {
                try await app.openFile(target, in: document, focusEditor: false,
                                       filePosition: .symbol(location.range, from: navigationOrigin), filesOnly: true) { [weak self] in
                    self?.navigationID == id && self?.isClosed == false
                }
            } catch {
                if let source, navigationID == id { document.editor.showLanguageFeedback("Could not open location", at: source) }
            }
            return
        }
        guard navigationID == id, document.hasEditableTextDocument, document.editor.conflictEdits.isEmpty,
              let range = location.range.nsRange(in: document.editor.string) else { return }
        commitNavigation(to: range, origin: navigationOrigin)
    }

    private func commitNavigation(to range: NSRange, origin: NavigationHistory.Location?) {
        let caret = NSRange(location: range.location, length: 0)
        document.navigate(to: caret, from: origin)
    }

    private func cancelLookup() {
        navigationTask?.cancel()
        navigationTask = nil
    }
}
