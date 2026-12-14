import AppKit

@MainActor
final class EditorLanguageAssistance {
    struct Context: Equatable, Sendable {
        enum Operation { case completion, signatureHelp, formatting }

        let session: LanguageServerSession
        let revision: Int
        let generation: Int
        let opening: UInt64

        static func == (left: Self, right: Self) -> Bool {
            left.session === right.session && left.revision == right.revision &&
                left.generation == right.generation && left.opening == right.opening
        }
    }

    private struct Completion {
        let context: Context
        let caret: Int
        let range: NSRange
        let items: [Candidate]
        let isIncomplete: Bool
        var selected: Int
        var manuallySelected = false
        let path: ImportPath?
        var supplemental: [String: [LSPCompletionItem]] = [:]
        var resolved: [Int: LSPCompletionItem] = [:]

        var preferredRow: EditorCompletionChoices.Item? { manuallySelected ? items[selected].row : nil }

        var rows: [EditorCompletionChoices.Item] {
            return items.enumerated().map { index, candidate in
                guard case .server(let item) = candidate else { return candidate.row }
                guard let path else {
                    let detail = type(for: item, resolvedDetail: resolved[index]?.detail) ?? item.detail
                    return .init(label: item.label, detail: detail, detailIsCode: true)
                }
                let label: String
                let detail: String?
                switch item.kind {
                case 9:
                    label = item.label
                    detail = metadata(for: item)?.detail ?? item.detail
                case 17, 19:
                    label = item.label.split(separator: "/").last.map(String.init) ?? item.label
                    let name = item.textEdit?.newText ?? item.label
                    detail = context.session.server == .zls ? path.directory + name : name
                default:
                    label = item.label
                    detail = nil
                }
                return .init(label: label, detail: detail)
            }
        }

        func type(for item: LSPCompletionItem, resolvedDetail: String? = nil) -> String? {
            let server = context.session.server
            guard server.handles(.zig), EditorLanguageAssistance.hasZigType(item) else { return nil }
            func usable(_ value: String?) -> String? {
                guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty, value != item.label else { return nil }
                return value
            }
            let supplementary = metadata(for: item)
            return usable(supplementary?.detail) ?? usable(supplementary?.labelDetails?.description)
                ?? usable(resolvedDetail) ?? usable(item.detail) ?? (server == .zls ? usable(item.labelDetails?.description) : nil)
        }

        func metadata(for item: LSPCompletionItem) -> LSPCompletionItem? {
            guard item.additionalTextEdits?.isEmpty != false, let byName = supplemental[item.label] else { return nil }
            let matching = byName.filter { candidate in
                if candidate.kind == item.kind { return true }
                // The analyzer can express extended kinds using their nearest base kind.
                switch (item.kind, candidate.kind) {
                case (2, 3), (3, 2), (6, 21), (7, 21), (7, 22), (7, 25), (13, 20): return true
                case (2, 22), (3, 22): return candidate.detail?.hasPrefix("fn ") == true
                default: return false
                }
            }
            return matching.count == 1 ? matching.first : nil
        }
    }

    private struct ImportPath {
        let full: NSRange
        let component: NSRange
        let directory: String

        func prefix(for server: LanguageServer) -> NSRange { server == .zls ? component : full }
    }

    private enum Candidate {
        case server(LSPCompletionItem)
        case word(DocumentWord)

        var label: String {
            switch self {
            case .server(let item): item.label
            case .word(let word): word.name
            }
        }

        var filterText: String {
            if case .server(let item) = self, let filterText = item.filterText { return filterText }
            return label
        }

        var sortText: String? {
            if case .server(let item) = self { return item.sortText }
            return nil
        }

        var row: EditorCompletionChoices.Item {
            let detail = switch self {
            case .server(let item): item.detail
            case .word: "In this file"
            }
            return .init(label: label, detail: detail)
        }
    }

    private struct DocumentWord: Sendable {
        let name: String
        let line: String
    }

    private struct Signature {
        let label: String
        let parameter: NSRange?
        let documentation: LSPMarkup?
    }

    private weak var editor: EditorTextView?
    private let context: (Context.Operation) -> Context?
    private let completionMetadata: () -> Context?
    private var completion: Completion?
    private var completionNotice: Context?
    private var signature: Signature?
    private var completionTask: Task<Void, Never>?
    private var signatureTask: Task<Void, Never>?
    private var completionExpiry: Task<Void, Never>?
    private var completionStart: Int?
    private var completionIsAutomatic = false
    private var returnReadyAt: ContinuousClock.Instant?
    private var signatureContext: Context?
    private var signatureResponse: LSPSignatureHelp?
    private var pendingSignatureTrigger: LSPSignatureContext.Trigger?
    private var signatureRequestStarted = false
    private var documentationTask: Task<Void, Never>?
    private var formatTask: Task<Void, Never>?
    private var trackedCaret: Int?
    private var lastBufferEdit: ContinuousClock.Instant?
    private lazy var choices = EditorCompletionChoices { [weak self] row in self?.accept(row) }
    private lazy var signaturePopup = EditorAssistancePopup(prefersAbove: true)
    private static let staleInterval: Duration = .milliseconds(300)
    private static let returnDelay: Duration = .milliseconds(200)
    private static let identifiers = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        .union(CharacterSet(charactersIn: "_$"))

    init(editor: EditorTextView, context: @escaping (Context.Operation) -> Context?,
         completionMetadata: @escaping () -> Context?) {
        self.editor = editor
        self.context = context
        self.completionMetadata = completionMetadata
    }

    var isPresenting: Bool { completion != nil || completionNotice != nil || signature != nil }
    var isTrackingInput: Bool { isPresenting || completionTask != nil || signatureTask != nil }
    var canComplete: Bool { caret != nil && offersCompletion }
    var canShowSignature: Bool { caret != nil && offersSignatureHelp }
    var offersCompletion: Bool { context(.completion)?.session.supportsCompletion == true }
    var offersSignatureHelp: Bool { context(.signatureHelp)?.session.supportsSignatureHelp == true }
    var canFormat: Bool { editor?.focusRanges == nil && context(.formatting)?.session.supportsFormatting == true }

    private var caret: Int? {
        guard let editor, editor.window?.firstResponder === editor, !editor.hasSecondarySelections else { return nil }
        let selection = editor.selectedRange()
        return selection.length == 0 && selection.location != NSNotFound ? selection.location : nil
    }

    func complete() { requestCompletion(trigger: nil, automatic: false) }
    func showSignature() { requestSignature(.invoked) }

    func typed(_ character: String?) {
        guard let editor, let caret else {
            dismiss()
            return
        }
        let text = editor.string as NSString
        let completionServer = context(.completion)?.session
        let path = completionServer.flatMap { $0.server.handles(.zig) ? Self.importPath(in: text, before: caret) : nil }
        let prefix = path.flatMap { path in completionServer.map { path.prefix(for: $0.server) } }
            ?? Self.prefix(in: text, endingAt: caret)
        let typedIdentifier = character.map(Self.isIdentifier) == true
        let active = completionStart == (path?.full.location ?? prefix.location) && (prefix.length > 0 || path != nil)
        let quick = path == nil && typedIdentifier && Self.isQuickSuggestionPosition(prefix, in: text) &&
            editor.syntaxHighlighting?.isInCommentOrString(at: caret - 1) != true
        if let character, completionServer?.completionTriggers.contains(character) == true, path != nil {
            requestCompletion(trigger: character, automatic: true)
        } else if active, character == nil || typedIdentifier || path != nil {
            requestCompletion(trigger: nil, automatic: completionIsAutomatic)
        } else if quick {
            requestCompletion(trigger: nil, automatic: true, quick: true)
        } else if let character, completionServer?.completionTriggers.contains(character) == true {
            requestCompletion(trigger: character, automatic: true)
        } else {
            closeCompletion()
        }
        if let character, let server = context(.signatureHelp)?.session, server.signatureTriggers.contains(character) ||
            (hasActiveSignature && server.signatureRetriggers.contains(character)) {
            requestSignature(.character(character))
        } else if hasActiveSignature {
            requestSignature(.contentChange)
        }
    }

    private var hasActiveSignature: Bool { signature != nil || signatureTask != nil }

    func selectionChanged(fromKeyboard: Bool) {
        guard caret != trackedCaret else { return }
        guard let editor, let caret else { dismiss(); return }
        let text = editor.string as NSString
        let server = context(.completion)?.session.server
        let path = server.flatMap { $0.handles(.zig) ? Self.importPath(in: text, before: caret) : nil }
        let prefix = path.flatMap { path in server.map { path.prefix(for: $0) } } ?? Self.prefix(in: text, endingAt: caret)
        if fromKeyboard, prefix.length > 0 || path != nil, (path?.full.location ?? prefix.location) == completionStart {
            requestCompletion(trigger: nil, automatic: completionIsAutomatic)
        } else {
            closeCompletion()
        }
        if hasActiveSignature { requestSignature(.contentChange) }
    }

    func contextChanged() {
        dismiss()
        formatTask?.cancel()
        lastBufferEdit = nil
    }

    func providerStateChanged() {
        if let state = completion?.context ?? completionNotice,
           !hasSameProvider(state, for: .completion) { closeCompletion() }
        if let signatureContext, !hasSameProvider(signatureContext, for: .signatureHelp) { closeSignature() }
    }

    func bufferChanged(whileTyping: Bool) {
        lastBufferEdit = .now
        guard !whileTyping else { return }
        closeCompletion()
        formatTask?.cancel()
        if hasActiveSignature { requestSignature(.contentChange) }
    }

    @discardableResult
    func dismiss() -> Bool {
        let hadAssistance = isTrackingInput
        closeSignature()
        closeCompletion()
        trackedCaret = nil
        return hadAssistance
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              var completion, isCurrent(completion.context, for: .completion, caret: completion.caret) else { return false }
        switch event.keyCode {
        case 125, 126:
            returnReadyAt = nil
            let direction = event.keyCode == 125 ? 1 : -1
            let selection = min(max(0, completion.selected + direction), completion.items.count - 1)
            completion.manuallySelected = true
            completion.selected = selection
            self.completion = completion
            choices.select(completion.selected)
            updateCompletionDocumentation()
        case 36, 76:
            if let returnReadyAt, ContinuousClock.now < returnReadyAt {
                closeCompletion()
                return false
            }
            accept(completion.selected)
        case 48:
            accept(completion.selected)
        default:
            return false
        }
        return true
    }

    func viewportChanged() {
        guard isPresenting, let editor, let caret,
              let owner = editor.window, let anchor = Self.anchor(for: caret, in: editor) else {
            if isPresenting {
                choices.close()
                returnReadyAt = nil
                signaturePopup.close()
            }
            return
        }
        if completion != nil || completionNotice != nil {
            let wasVisible = choices.frame != nil
            choices.show(anchor, in: owner, appearance: editor.effectiveAppearance)
            if completion != nil, !wasVisible, choices.frame != nil, completionIsAutomatic {
                returnReadyAt = .now + Self.returnDelay
            }
        }
        if signature != nil, let signatureView {
            signaturePopup.show(signatureView, anchoredAt: anchor, in: owner, appearance: editor.effectiveAppearance,
                                avoiding: choices.frame)
        }
    }

    private func requestCompletion(trigger: String?, automatic: Bool, quick: Bool = false) {
        guard let state = context(.completion), state.session.supportsCompletion, let editor, let caret else { return }
        trackedCaret = caret
        let source = editor.string
        let text = source as NSString
        let path = state.session.server.handles(.zig) ? Self.importPath(in: text, before: caret) : nil
        let range = path?.prefix(for: state.session.server) ?? Self.prefix(in: text, endingAt: caret)
        let prefix = text.substring(with: range)
        let offersDocumentWords = path == nil && range.length >= 2 && Self.isBarePrefix(at: range.location, in: text)
        let enumReceiver = state.session.server == .solidity ? Self.memberReceiver(before: range.location, in: text) : nil
        let previous = completion.flatMap { previous in
            (previous.path != nil) == (path != nil) && previous.range.location == range.location && previous.context.session === state.session
                && previous.context.opening == state.opening && previous.context.generation == state.generation ? previous : nil
        }
        let incomplete = trigger == nil && previous?.isIncomplete == true
        completionTask?.cancel()
        documentationTask?.cancel()
        let previousRow = previous.map { $0.items[$0.selected].row }
        if let previous, previous.context != state {
            let matches = Self.orderedItems(previous.items, prefix: prefix)
            if matches.isEmpty {
                clearCompletion()
            } else {
                let preferred = previous.preferredRow.flatMap { choice in matches.firstIndex { $0.row == choice } }
                let selected = preferred ?? 0
                let resolved = matches[selected].row == previousRow ? previous.resolved[previous.selected] : nil
                completion = Completion(context: previous.context, caret: previous.caret, range: previous.range, items: matches,
                                        isIncomplete: previous.isIncomplete, selected: selected, manuallySelected: preferred != nil,
                                        path: previous.path, supplemental: previous.supplemental,
                                        resolved: resolved.map { [selected: $0] } ?? [:])
                if matches[selected].row != previousRow { updateCompletionDocumentation(resolve: false) }
                if let completion { choices.update(completion.rows, selected: selected, pending: true, pathCompletion: path != nil) }
                if completionExpiry == nil {
                    completionExpiry = Task { [weak self] in
                        do { try await Task.sleep(for: Self.staleInterval) } catch { return }
                        self?.clearCompletion()
                    }
                }
            }
        } else if previous == nil {
            clearCompletion()
        }
        completionIsAutomatic = automatic
        if !automatic { returnReadyAt = nil }
        let start = path?.full.location ?? range.location
        completionStart = quick ? nil : start
        let metadataState = state.session.server == .zigAnalyzer ? completionMetadata() : nil
        completionTask = Task { [weak self, weak editor] in
            guard let self else { return }
            defer { if !Task.isCancelled { completionTask = nil } }
            if quick {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                guard isCurrent(state, for: .completion, caret: caret) else { return }
                completionStart = start
            }
            async let supplementary = Self.requestMetadata(metadataState, at: caret, trigger: trigger)
            let result = try? await state.session.completion(at: caret, trigger: trigger, retriggering: incomplete)
#if EDIT_AGENT_CHECKS
            if let beforeApply = editor?.beforeApplyCompletionForCheck { await beforeApply() }
#endif
            guard !Task.isCancelled, isCurrent(state, for: .completion, caret: caret) else { return }
            var items = (result?.items ?? []).compactMap { item -> Candidate? in
                // Named Zig modules are complete import strings.
                if path?.directory.isEmpty == false, item.kind == 9 { return nil }
                return .server(item)
            }
            if (enumReceiver != nil || offersDocumentWords),
               !items.contains(where: { Self.matchRank(for: $0.filterText, prefix: prefix) < 2 }) {
                // Solar can lose the current source's semantic index on an incomplete statement.
                // Recover with fresh text replacements from the buffer, independent of diagnostics or stale edits.
                let words = if let enumReceiver {
                    await Self.enumMembers(in: source, receiver: enumReceiver)
                } else {
                    await Self.documentWords(matching: prefix, excluding: range, in: source)
                }
                guard isCurrent(state, for: .completion, caret: caret), !Task.isCancelled else { return }
                let labels = Set(items.map(\.filterText))
                items += words.filter { !labels.contains($0.name) }.map(Candidate.word)
            }
            items = Self.orderedItems(items, prefix: prefix)
            guard !items.isEmpty else {
                completionStart = nil
                clearCompletion()
                if trigger == ".", path == nil, result?.items.isEmpty == true, result?.isIncomplete == false,
                   let editor, editor.syntaxLanguage == .zig {
                    await showErrorUnionNotice(in: text, at: caret, context: state, editor: editor)
                }
                return
            }
            let preferredRow = completion?.preferredRow ?? previous?.preferredRow
            let preferred = preferredRow.flatMap { choice in items.firstIndex { $0.row == choice } }
            let selected = preferred ?? 0
            completionExpiry?.cancel()
            completionExpiry = nil
            let current = Completion(context: state, caret: caret, range: range, items: items,
                                     isIncomplete: result?.isIncomplete == true, selected: selected,
                                     manuallySelected: preferred != nil, path: path)
            completion = current
            choices.update(current.rows, selected: selected, pending: false, pathCompletion: path != nil)
            updateCompletionDocumentation()
            editor?.invalidateLanguageInteraction()
            viewportChanged()
            // The primary list can be used while the other server is still computing display metadata.
            guard let metadataState, let supplement = await supplementary, !Task.isCancelled,
                  completionMetadata() == metadataState, isCurrent(state, for: .completion, caret: caret),
                  var current = completion, current.context == state, current.caret == caret else { return }
            current.supplemental = Dictionary(grouping: supplement.items, by: \.label)
            completion = current
            choices.update(current.rows, selected: current.selected, pending: false, pathCompletion: path != nil)
            if path != nil {
                viewportChanged()
            } else if case .server(let item) = current.items[current.selected], Self.hasZigType(item),
                      let details = current.metadata(for: item), details.detail != nil || details.labelDetails?.description != nil {
                showCompletionDocumentation()
            }
        }
    }

    private func showErrorUnionNotice(in source: NSString, at caret: Int, context: Context, editor: EditorTextView) async {
        let end = Self.skipZigSpace(before: caret - 1, in: source)
        guard end > 0, editor.syntaxHighlighting?.isInCommentOrString(at: end - 1) != true else { return }
        let code: String
        if source.character(at: end - 1) == 41 {
            guard let name = Self.zigCallee(beforeClosing: end - 1, in: source, editor: editor),
                  let reply = try? await context.session.signatureHelp(at: end - 1),
                  let signature = reply.signatures.first, reply.signatures.count == 1,
                  Self.returnsZigErrorUnion(signature.label, named: name) else { return }
            code = signature.label
        } else {
            guard let receiver = Self.memberReceiver(before: caret, in: source),
                  let binding = await Self.zigErrorUnionBinding(receiver, in: source, session: context.session) else { return }
            code = binding
        }
#if EDIT_AGENT_CHECKS
        if let beforeApplyCompletionNoticeForCheck { await beforeApplyCompletionNoticeForCheck() }
#endif
        guard !Task.isCancelled, isCurrent(context, for: .completion, caret: caret) else { return }
        let documentation = EditorHoverContent(
            text: "Handle the error with `try`, `catch`, or `if` before accessing members.", isMarkdown: true
        )
        completionNotice = context
        choices.showNotice(EditorHoverContent(completionType: code, documentation: documentation))
        editor.invalidateLanguageInteraction()
        viewportChanged()
    }

    private static func zigErrorUnionBinding(_ receiver: NSRange, in source: NSString,
                                            session: LanguageServerSession) async -> String? {
        let name = source.substring(with: receiver)
        guard name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil,
              let hover = try? await session.hover(at: receiver.location), hover.isMarkdown else { return nil }
        let type: String?
        switch session.server {
        case .zigAnalyzer:
            type = ZigAnalyzerHover.bindingType(in: hover.content, named: name)
        case .zls:
            let parsed = ZLSHover(markdown: hover.content)
            type = if let parsed, parsed.types.count == 1, !parsed.hasMoreTypes { parsed.types.first } else { nil }
        default:
            return nil
        }
        guard let type, type.prefixMatch(of: /(?:error\{[^}]*\}|anyerror)?!\s*\S/) != nil else { return nil }
        return "\(name): \(type)"
    }

    private static func zigCallee(beforeClosing closing: Int, in source: NSString, editor: EditorTextView) -> String? {
        // Skip nested arguments and ignore delimiters inside comments and literals.
        let delimiters = CharacterSet(charactersIn: "()")
        var end = closing
        var depth = 1
        while end > 0 {
            let delimiter = source.rangeOfCharacter(from: delimiters, options: .backwards, range: NSRange(0..<end))
            guard delimiter.location != NSNotFound else { return nil }
            end = delimiter.location
            if editor.syntaxHighlighting?.isInCommentOrString(at: end) == true { continue }
            depth += source.character(at: end) == 41 ? 1 : -1
            if depth == 0 {
                let name = prefix(in: source, endingAt: skipZigSpace(before: end, in: source))
                return name.length > 0 ? source.substring(with: name) : nil
            }
        }
        return nil
    }

    private static func skipZigSpace(before offset: Int, in source: NSString) -> Int {
        var end = offset
        while end > 0, [9, 10, 13, 32].contains(source.character(at: end - 1)) { end -= 1 }
        return end
    }

    private static func returnsZigErrorUnion(_ signature: String, named name: String) -> Bool {
        guard let head = signature.prefixMatch(of: /fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/),
              head.1 == name else { return false }
        let opening = signature[..<head.range.upperBound].utf16.count - 1
        let brackets = BracketMatching(text: signature, language: .zig, ignoredRanges: nil)
        guard let parameters = brackets.pair(at: opening), parameters.opening.location == opening else { return false }
        let type = (signature as NSString).substring(from: parameters.closing.upperBound)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // The signature can name the error set, for example Error![]T.
        return type.prefixMatch(of: /(?:error\{[^}]*\}|[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)?\s*!\s*\S/) != nil
    }

    private static func requestMetadata(_ state: Context?, at caret: Int, trigger: String?) async -> LSPCompletionList? {
        guard let state else { return nil }
        let compatibleTrigger = trigger.flatMap { state.session.completionTriggers.contains($0) ? $0 : nil }
        return try? await state.session.completion(at: caret, trigger: compatibleTrigger)
    }

    private func requestSignature(_ trigger: LSPSignatureContext.Trigger) {
        guard let state = context(.signatureHelp), state.session.supportsSignatureHelp, let caret else { closeSignature(); return }
        if let signatureContext, !hasSameProvider(signatureContext, for: .signatureHelp) { closeSignature() }
        signatureContext = state
        trackedCaret = caret
        let active = signatureResponse != nil || signatureRequestStarted
        let debounced: Bool
        switch trigger {
        case .contentChange:
            if pendingSignatureTrigger == nil { pendingSignatureTrigger = trigger }
            debounced = true
        case .character:
            pendingSignatureTrigger = trigger
            debounced = true
        case .invoked:
            pendingSignatureTrigger = trigger
            debounced = false
        }
        let analyzingEdit = state.session.server == .solidity &&
            (lastBufferEdit.map { $0.duration(to: .now) < .seconds(1) } == true || debounced)
        signatureTask?.cancel()
        signatureTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    signatureTask = nil
                    signatureRequestStarted = false
                }
            }
            if debounced {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            guard isCurrent(state, for: .signatureHelp, caret: caret), let trigger = pendingSignatureTrigger else { return }
            pendingSignatureTrigger = nil
            signatureRequestStarted = true
            let request = LSPSignatureContext(trigger: trigger, isRetrigger: active, activeSignatureHelp: signatureResponse)
            var result: LSPSignatureHelp?
            do {
                result = try await state.session.signatureHelp(at: caret, context: request)
                if analyzingEdit {
                    // Solar returns null while its debounced source analysis is pending.
                    for delay in [Duration.milliseconds(220), .milliseconds(280), .milliseconds(500)] where result == nil {
                        try await Task.sleep(for: delay)
                        guard isCurrent(state, for: .signatureHelp, caret: caret) else { return }
                        result = try await state.session.signatureHelp(
                            at: caret, context: .init(trigger: .contentChange, isRetrigger: true, activeSignatureHelp: signatureResponse))
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                return
            }
#if EDIT_AGENT_CHECKS
            if let beforeApply = editor?.beforeApplySignatureHelpForCheck { await beforeApply() }
#endif
            guard !Task.isCancelled, isCurrent(state, for: .signatureHelp, caret: caret) else { return }
            guard let result, !result.signatures.isEmpty else {
                clearSignature()
                return
            }
            let index = result.activeSignature ?? 0
            let entry = result.signatures[result.signatures.indices.contains(index) ? index : 0]
            let active = entry.activeParameter ?? result.activeParameter ?? 0
            let value = entry.parameters.flatMap { $0.indices.contains(active) ? $0[active] : nil }
            let parameter = Self.parameterRange(entry, active: active)
            signatureResponse = result
            let signature = Signature(label: entry.label, parameter: parameter,
                                      documentation: value?.documentation ?? entry.documentation)
            self.signature = signature
            signatureView = Self.signatureView(for: signature)
            editor?.invalidateLanguageInteraction()
            viewportChanged()
        }
        viewportChanged()
    }

    private var signatureView: NSView?

    private func updateCompletionDocumentation(resolve: Bool = true) {
        documentationTask?.cancel()
        documentationTask = nil
        showCompletionDocumentation()
        guard resolve, let completion, completion.path == nil,
              completion.resolved[completion.selected] == nil,
              case .server(let item) = completion.items[completion.selected],
              completion.context.session.supportsCompletionResolve else { return }
        let analyzer = completion.context.session.server == .zigAnalyzer
        guard item.documentation == nil || (analyzer && item.detail == nil && Self.hasZigType(item)) else { return }
        documentationTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(70))
                guard let self, !Task.isCancelled, isCurrent(completion.context, for: .completion, caret: completion.caret),
                      self.completion?.selected == completion.selected else { return }
                let item = try await completion.context.session.resolveCompletion(item)
                guard !Task.isCancelled, isCurrent(completion.context, for: .completion, caret: completion.caret),
                      self.completion?.selected == completion.selected else { return }
                guard var current = self.completion else { return }
                current.resolved[completion.selected] = item
                self.completion = current
                if analyzer {
                    choices.update(current.rows, selected: current.selected, pending: false, pathCompletion: false)
                }
                showCompletionDocumentation()
            } catch {
                // The item's original detail remains useful while resolve is unavailable.
            }
        }
    }

    private func showCompletionDocumentation() {
        guard let completion, completion.path == nil else {
            choices.showDocumentation(nil)
            return
        }
        switch completion.items[completion.selected] {
        case .word(let word):
            let language = editor?.syntaxLanguage ?? .plainText
            choices.showDocumentation(EditorHoverContent(code: [word.line], language: language))
        case .server(let item):
            let resolved = completion.resolved[completion.selected]
            let doc = resolved?.documentation ?? item.documentation
            let detail = resolved?.detail ?? item.detail
            let leadingType = completion.type(for: item, resolvedDetail: resolved?.detail)
            let content: EditorHoverContent?
            if let doc, !doc.value.isEmpty {
                content = EditorHoverContent(text: doc.value, isMarkdown: doc.isMarkdown, preservesSoftBreaks: true)
            } else if leadingType == nil, let detail, !detail.isEmpty, detail != item.label {
                content = EditorHoverContent(monospaced: detail)
            } else {
                content = nil
            }
            choices.showDocumentation(leadingType.map { EditorHoverContent(completionType: $0, documentation: content) } ?? content)
        }
    }

    private nonisolated static func hasZigType(_ item: LSPCompletionItem) -> Bool {
        // CompletionItemKind for methods, functions, constructors, fields, variables, classes,
        // properties, enums and their members, constants, structs, and type parameters.
        guard let kind = item.kind else { return false }
        return [2, 3, 4, 5, 6, 7, 10, 13, 20, 21, 22, 25].contains(kind)
    }

    private func accept(_ row: Int) {
        guard let editor, let completion, completion.items.indices.contains(row),
              isCurrent(completion.context, for: .completion, caret: completion.caret) else { return }
        closeCompletion()
        do {
            switch completion.items[row] {
            case .server(let item):
                try insert(item, from: completion, in: editor)
            case .word(let word):
                let replacement = EditorTextEdit(range: completion.range, text: word.name)
                let caret = replacement.result(at: 0).upperBound
                Self.apply([replacement], selections: [NSRange(location: caret, length: 0)], named: "Complete", in: editor)
            }
        } catch {
            editor.showLanguageFeedback(error.localizedDescription, at: completion.range)
        }
    }

    private func insert(_ item: LSPCompletionItem, from completion: Completion, in editor: EditorTextView) throws {
        let text = editor.string
        let index = LSPTextIndex(text)
        let additional = try Self.edits(item.additionalTextEdits ?? [], in: index)
        let edit: EditorTextEdit
        if let serverEdit = item.textEdit {
            let editRange = completion.path == nil ? serverEdit.insertRange : serverEdit.replaceRange
            guard let range = index.nsRange(editRange, clampingColumns: false) else { throw LSPFailure.invalidMessage }
            // OLS deletes the receiver and dot, then inserts at the dot's end even after a typed prefix.
            if completion.context.session.server == .odin, range.length == 0, range.location == completion.range.location,
               additional.count == 1, let removal = additional.first, removal.text.isEmpty,
               removal.range.upperBound == range.location, removal.range.length > 1,
               (text as NSString).character(at: range.location - 1) == 46 {
                let target = NSRange(removal.range.location..<completion.caret)
                let insertion = try Self.odinPostfix(serverEdit.newText, snippet: item.insertTextFormat == 2,
                                                     at: target.location, in: editor)
                editor.applyMultiEdits([EditorTextEdit(range: target, text: insertion.text)],
                                       selections: [insertion.selection], actionName: "Complete")
                return
            }
            guard range.location <= completion.caret, completion.caret <= range.upperBound else {
                throw LSPFailure.invalidMessage
            }
            edit = EditorTextEdit(range: range, text: Self.insertion(serverEdit.newText, for: item, language: editor.syntaxLanguage))
        } else {
            edit = EditorTextEdit(range: completion.range,
                                  text: Self.insertion(item.insertText ?? item.label, for: item, language: editor.syntaxLanguage))
        }
        // Without the snippet capability, a snippet would appear as source code.
        guard item.insertTextFormat != 2 else { throw LSPFailure.invalidMessage }
        let edits = try Self.orderedEdits(additional + [edit])
        let preceding = additional.lazy.filter { $0.range.location < edit.range.location }.reduce(0) { $0 + $1.lengthChange }
        let end = edit.range.location + preceding + edit.text.utf16.count
        Self.apply(edits, selections: [NSRange(location: end, length: 0)], named: "Complete", in: editor)
    }

    // OLS emits postfix snippets even when the client requests plain text. Expand only its
    // block and call templates. The receiver is verbatim Odin and can itself contain '$'.
    private static func odinPostfix(_ template: String, snippet: Bool, at start: Int,
                                    in editor: EditorTextView) throws -> (text: String, selection: NSRange) {
        var before = template
        var after = ""
        if snippet {
            if let block = template.range(of: #"\{\n\t\$0[ \t]*\n\}\z"#, options: .regularExpression) {
                before = String(template[...block.lowerBound])
                if let separator = before.range(of: " in ") {
                    let bindings = before[..<separator.lowerBound].replacingOccurrences(
                        of: #"\$\{[0-9]+:(\w+)\}"#, with: "$1", options: .regularExpression)
                    before = bindings + before[separator.lowerBound...]
                }
                let source = editor.string as NSString
                let line = LineEditing.line(at: start, in: source)
                let indent = source.substring(with: NSRange(line.start..<LineEditing.indentationEnd(in: line, text: source)))
                let settings = editor.indentationSettings
                before += editor.preferredLineEnding + indent + settings.whitespace(to: settings.width)
                after = editor.preferredLineEnding + indent + "}"
            } else if template.hasSuffix("$0)") {
                before = String(template.dropLast(3))
                after = ")"
            } else {
                throw LSPFailure.invalidMessage
            }
        }
        return (before + after, NSRange(location: start + before.utf16.count, length: 0))
    }

    private static func insertion(_ text: String, for item: LSPCompletionItem, language: SyntaxLanguage) -> String {
        // SourceKit strips snippet placeholders in plain-text mode. Leave the arguments to signature help.
        guard language == .swift, item.filterText?.contains(":") == true, text.last == ")",
              let start = text.firstIndex(of: "("), start > text.startIndex else { return text }
        let arguments = text[text.index(after: start)..<text.index(before: text.endIndex)]
        let emptyArguments = arguments.split(separator: ",", omittingEmptySubsequences: false).allSatisfy { argument in
            let argument = argument.trimmingCharacters(in: .whitespaces)
            return argument.isEmpty || (argument.last == ":" && argument.dropLast().allSatisfy { isIdentifier(String($0)) })
        }
        return emptyArguments ? String(text[..<start]) : text
    }

    func format() {
        _ = startFormatting(reportFailure: true)
    }

    func formatForSave() async {
        guard !Task.isCancelled else { return }
        let (finished, completion) = AsyncStream<Void>.makeStream()
        guard let request = startFormatting(reportFailure: false, onFinish: { completion.finish() }) else { return }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            request.cancel()
            completion.finish()
        }
        defer { deadline.cancel() }
        // Save can proceed even if a cancelled formatter is still computing edits off the main actor.
        await withTaskCancellationHandler {
            var iterator = finished.makeAsyncIterator()
            _ = await iterator.next()
        } onCancel: {
            request.cancel()
            completion.finish()
        }
    }

    private func startFormatting(reportFailure: Bool, onFinish: (() -> Void)? = nil) -> Task<Void, Never>? {
        guard canFormat, let state = context(.formatting), let editor else { return nil }
        dismiss()
        let text = editor.string
        formatTask?.cancel()
        let request = Task { [weak self] in
            defer { onFinish?() }
            guard let self, !Task.isCancelled, context(.formatting) == state else { return }
            do {
                let raw = try await state.session.formatting(tabSize: 4, insertSpaces: true)
                let edits = try await Self.formattingEdits(raw, in: text)
#if EDIT_AGENT_CHECKS
                if let beforeFormat = editor.beforeApplyLanguageFormattingForCheck { await beforeFormat() }
#endif
                guard !Task.isCancelled, context(.formatting) == state, canFormat,
                      editor.string.utf8.elementsEqual(text.utf8) else { return }
                editor.applyLanguageFormatting(edits)
            } catch is CancellationError {
                return
            } catch {
                guard reportFailure, context(.formatting) == state, !Task.isCancelled else { return }
                editor.showLanguageFeedback("Could not format the document: \(error.localizedDescription)", at: editor.selectedRange())
            }
        }
        formatTask = request
        return request
    }

    private static func apply(_ edits: [EditorTextEdit], selections: [NSRange], named name: String, in editor: EditorTextView) {
        // The replies arrive between input events. Keep AppKit's event group intact for the next keystroke.
        if editor.applyTypingEdits(edits, selections: selections) { editor.undoManager?.setActionName(name) }
    }

    private func isCurrent(_ state: Context, for operation: Context.Operation, caret: Int) -> Bool {
        context(operation) == state && self.caret == caret
    }

    private func hasSameProvider(_ state: Context, for operation: Context.Operation) -> Bool {
        guard let current = context(operation) else { return false }
        return current.session === state.session && current.generation == state.generation && current.opening == state.opening
    }

    private func clearCompletion() {
        completionExpiry?.cancel()
        completionExpiry = nil
        completion = nil
        completionNotice = nil
        returnReadyAt = nil
        documentationTask?.cancel()
        documentationTask = nil
        choices.showDocumentation(nil)
        choices.close()
        viewportChanged()
    }

    private func closeCompletion() {
        completionTask?.cancel()
        completionTask = nil
        completionStart = nil
        clearCompletion()
    }

    private func clearSignature() {
        signatureContext = nil
        signatureResponse = nil
        signature = nil
        signatureView = nil
        signaturePopup.close()
    }

    private func closeSignature() {
        signatureTask?.cancel()
        signatureTask = nil
        pendingSignatureTrigger = nil
        signatureRequestStarted = false
        clearSignature()
    }

    private static func isIdentifier(_ character: String) -> Bool {
        // Swift 6.4 can invert the result when specializing allSatisfy with a bound CharacterSet method.
        for scalar in character.unicodeScalars where !identifiers.contains(scalar) {
            return false
        }
        return !character.isEmpty
    }

    private static func prefix(in text: NSString, endingAt caret: Int) -> NSRange {
        let caret = min(caret, text.length)
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let separator = text.rangeOfCharacter(from: identifiers.inverted, options: .backwards,
                                              range: NSRange(location: line.location, length: caret - line.location))
        let start = separator.location == NSNotFound ? line.location : separator.upperBound
        return NSRange(location: start, length: caret - start)
    }

    private static func importPath(in text: NSString, before caret: Int) -> ImportPath? {
        guard caret <= text.length else { return nil }
        let line = LineEditing.line(at: caret, in: text)
        var quote: Int?
        var characterLiteral = false
        var index = line.start
        while index < caret {
            let character = text.character(at: index)
            if character == 92, quote != nil || characterLiteral {
                index += 2
                continue
            }
            if character == 34, !characterLiteral { quote = quote == nil ? index : nil }
            if character == 39, quote == nil { characterLiteral.toggle() }
            if quote == nil, !characterLiteral, index + 1 < caret,
               (character == 47 || character == 92), text.character(at: index + 1) == character { return nil }
            index += 1
        }
        guard let quote else { return nil }
        func ignoreWhitespace(before end: Int) -> Int {
            var pos = end
            while pos > 0, [9, 10, 13, 32].contains(text.character(at: pos - 1)) { pos -= 1 }
            return pos
        }
        let opening = ignoreWhitespace(before: quote)
        guard opening > 0, text.character(at: opening - 1) == 40 else { return nil }
        let builtinEnd = ignoreWhitespace(before: opening - 1)
        let builtinLength = "@import".utf16.count
        guard builtinEnd >= builtinLength,
              text.substring(with: NSRange(location: builtinEnd - builtinLength, length: builtinLength)) == "@import" else { return nil }
        let start = quote + 1
        let full = NSRange(start..<caret)
        let slash = text.range(of: "/", options: .backwards, range: full)
        let componentStart = slash.location == NSNotFound ? start : slash.upperBound
        return ImportPath(full: full, component: NSRange(componentStart..<caret),
                          directory: text.substring(with: NSRange(start..<componentStart)))
    }

    private static func isQuickSuggestionPosition(_ prefix: NSRange, in text: NSString) -> Bool {
        guard prefix.length > 0 else { return false }
        let caret = prefix.upperBound
        let line = LineEditing.line(at: caret, in: text)
        let separator = text.rangeOfCharacter(from: identifiers.inverted,
                                              range: NSRange(caret..<line.contentEnd))
        let end = separator.location == NSNotFound ? line.contentEnd : separator.location
        guard end == caret || text.substring(with: prefix).count == 1 else { return false }
        let word = text.substring(with: NSRange(prefix.location..<end))
        return Double(word).map { $0.isNaN } ?? true
    }

    private static func isBarePrefix(at start: Int, in text: NSString) -> Bool {
        guard start > 0 else { return true }
        let previous = text.character(at: start - 1)
        if previous == 58 { return start < 2 || text.character(at: start - 2) != 58 }
        if previous == 62 { return start < 2 || text.character(at: start - 2) != 45 }
        return ![46, 47, 34, 39].contains(previous)
    }

    private static func memberReceiver(before start: Int, in text: NSString) -> NSRange? {
        guard start > 1, text.character(at: start - 1) == 46 else { return nil }
        var end = start - 1
        while end > 0, [32, 9].contains(text.character(at: end - 1)) { end -= 1 }
        let receiver = prefix(in: text, endingAt: end)
        return receiver.length > 0 && isBarePrefix(at: receiver.location, in: text) ? receiver : nil
    }

    private static func orderedItems(_ items: [Candidate], prefix: String) -> [Candidate] {
        let ranked = items.enumerated().compactMap { index, item -> (Int, String, Int, Candidate)? in
            let rank = matchRank(for: item.filterText, prefix: prefix)
            guard rank < 3 else { return nil }
            return (rank, item.sortText ?? item.label, index, item)
        }
        return ranked.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3)
    }

    private static func matchRank(for value: String, prefix: String) -> Int {
        if value.hasPrefix(prefix) { return 0 }
        let value = value.lowercased()
        let prefix = prefix.lowercased()
        if value.hasPrefix(prefix) { return 1 }
        var index = value.startIndex
        for character in prefix {
            guard let match = value[index...].firstIndex(of: character) else { return 3 }
            index = value.index(after: match)
        }
        return 2
    }

    @concurrent private static func documentWords(matching prefix: String, excluding range: NSRange,
                                                  in source: String) async -> [DocumentWord] {
        let text = source as NSString
        guard let words = try? NSRegularExpression(pattern: #"[\p{L}_$][\p{L}\p{M}\p{Nd}_$]*"#) else { return [] }
        let prefix = prefix.lowercased()
        var seen = Set<String>()
        var matches: [DocumentWord] = []
        words.enumerateMatches(in: source, range: NSRange(location: 0, length: text.length)) { result, _, stop in
            guard !Task.isCancelled, matches.count < 80 else { stop.pointee = true; return }
            guard let result, NSIntersectionRange(result.range, range).length == 0 else { return }
            let name = text.substring(with: result.range)
            guard name.lowercased() != prefix, name.lowercased().hasPrefix(prefix), seen.insert(name).inserted else { return }
            let line = text.substring(with: text.lineRange(for: result.range)).trimmingCharacters(in: .whitespacesAndNewlines)
            matches.append(DocumentWord(name: name, line: line))
        }
        return matches
    }

    @concurrent private static func enumMembers(in source: String, receiver: NSRange) async -> [DocumentWord] {
        let text = source as NSString
        return SyntaxEngine.enumMembers(in: source, receiver: receiver).map { member in
            let line = text.substring(with: text.lineRange(for: member)).trimmingCharacters(in: .whitespacesAndNewlines)
            return DocumentWord(name: text.substring(with: member), line: line)
        }
    }

    private static func parameterRange(_ signature: LSPSignatureHelp.Signature, active: Int) -> NSRange? {
        guard let parameters = signature.parameters, parameters.indices.contains(active) else { return nil }
        let label = signature.label as NSString
        switch parameters[active].label {
        case .range(let range):
            return range.location >= 0 && range.location <= label.length && range.length > 0 &&
                range.length <= label.length - range.location ? range : nil
        case .string:
            // Search successive labels in order to distinguish parameters with identical type labels.
            var start = label.range(of: "(").location
            start = start == NSNotFound ? 0 : start + 1
            for (index, parameter) in parameters.prefix(active + 1).enumerated() {
                guard case .string(let name) = parameter.label, !name.isEmpty else { continue }
                let found = label.range(of: name, options: .literal,
                                        range: NSRange(location: start, length: label.length - start))
                guard found.location != NSNotFound else { return nil }
                if index == active { return found }
                start = found.upperBound
            }
            return nil
        }
    }

    private static func anchor(for caret: Int, in editor: EditorTextView) -> NSRect? {
        guard let window = editor.window else { return nil }
        var rect = editor.firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil)
        guard rect.height > 0 else { return nil }
        rect.size.width = 2
        let viewport = editor.convert(editor.visibleRect, to: nil).intersection(window.contentLayoutRect)
        let anchor = rect.intersection(window.convertToScreen(viewport))
        return anchor.isEmpty ? nil : anchor
    }

    private static func signatureView(for signature: Signature) -> NSView {
        let font = MonospaceFont.regular.at(12)
        let label = NSMutableAttributedString(string: signature.label, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        if let parameter = signature.parameter {
            label.addAttributes([.font: MonospaceFont.bold.at(12),
                                 .underlineStyle: NSUnderlineStyle.single.rawValue], range: parameter)
        }
        let width = min(520, max(210, ceil(label.size().width) + 24))
        let textWidth = width - 24
        let code = NSTextField(wrappingLabelWithString: "")
        code.attributedStringValue = label
        code.setAccessibilityLabel(signature.label)
        let height = code.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 140)).height ?? 18
        var contentsHeight = height + 18
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: contentsHeight))
        if let documentation = signature.documentation, !documentation.value.isEmpty {
            let attributed = EditorHoverContent(text: documentation.value, isMarkdown: documentation.isMarkdown)
                .attributedText(maximumWidth: textWidth)
            let text = NSTextField(wrappingLabelWithString: "")
            text.attributedStringValue = attributed
            text.maximumNumberOfLines = 4
            let detailHeight = text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 90)).height ?? 18
            text.frame = NSRect(x: 12, y: 9, width: textWidth, height: min(detailHeight, 76))
            view.addSubview(text)
            contentsHeight += text.frame.height + 6
            view.setFrameSize(NSSize(width: width, height: contentsHeight))
        }
        code.frame = NSRect(x: 12, y: contentsHeight - height - 9, width: textWidth, height: height)
        view.addSubview(code)
        return view
    }

    nonisolated static func edits(_ items: [LSPTextEdit], in index: LSPTextIndex) throws -> [EditorTextEdit] {
        try items.map { item in
            guard let range = index.nsRange(item.range, clampingColumns: false) else { throw LSPFailure.invalidMessage }
            return EditorTextEdit(range: range, text: item.newText)
        }
    }

    nonisolated static func orderedEdits(_ edits: [EditorTextEdit]) throws -> [EditorTextEdit] {
        let edits = edits.sorted { ($0.range.location, $0.range.length) < ($1.range.location, $1.range.length) }
        guard zip(edits, edits.dropFirst()).allSatisfy({ first, second in
            first.range.upperBound <= second.range.location && first.range.location != second.range.location
        }) else { throw LSPFailure.invalidMessage }
        return edits
    }

    @concurrent private static func formattingEdits(_ raw: [LSPTextEdit], in text: String) async throws -> [EditorTextEdit] {
        let edits = try orderedEdits(edits(raw, in: LSPTextIndex(text)))
        let original = text as NSString
        return edits.flatMap { edit -> [EditorTextEdit] in
            let old = original.substring(with: edit.range)
            if old.utf8.elementsEqual(edit.text.utf8) { return [] }
            if let spaces = whitespaceEdits(in: old, replacingWith: edit.text, at: edit.range.location) { return spaces }
            let hunks = JJLineDiff.analyze(base: old, current: edit.text, isConflicted: false, recordedConflict: nil).hunks
            if hunks.isEmpty { return [edit] }
            return hunks.flatMap { hunk in
                let start = edit.range.location + hunk.baseRange.location
                return whitespaceEdits(in: hunk.removedText, replacingWith: hunk.insertedText, at: start)
                    ?? [EditorTextEdit(range: NSRange(location: start, length: hunk.baseRange.length), text: hunk.insertedText)]
            }
        }
    }

    // A formatter can replace whole lines or the whole document for whitespace changes.
    private nonisolated static func whitespaceEdits(in old: String, replacingWith new: String,
                                                    at location: Int) -> [EditorTextEdit]? {
        let old = old as NSString
        let new = new as NSString
        var left = 0
        var right = 0
        var edits: [EditorTextEdit] = []
        while left < old.length || right < new.length {
            let start = left
            let replacementStart = right
            while left < old.length, isHorizontalWhitespace(old.character(at: left)) { left += 1 }
            while right < new.length, isHorizontalWhitespace(new.character(at: right)) { right += 1 }
            let lineEnding = lineEndingLength(in: old, at: left)
            let keepsLineEnding = lineEnding > 0 && lineEnding == lineEndingLength(in: new, at: right)
                && old.character(at: left) == new.character(at: right)
            if !keepsLineEnding {
                while left < old.length, isFormattingWhitespace(old.character(at: left)) { left += 1 }
                while right < new.length, isFormattingWhitespace(new.character(at: right)) { right += 1 }
            }
            let range = NSRange(location: start, length: left - start)
            let replacement = new.substring(with: NSRange(location: replacementStart, length: right - replacementStart))
            if old.substring(with: range) != replacement {
                edits.append(EditorTextEdit(range: NSRange(location: location + start, length: range.length), text: replacement))
            }
            // Keep a caret in deleted trailing whitespace on its side of the line ending.
            if keepsLineEnding {
                left += lineEnding
                right += lineEnding
                continue
            }
            if left == old.length, right == new.length { break }
            guard left < old.length, right < new.length, old.character(at: left) == new.character(at: right) else { return nil }
            left += 1
            right += 1
        }
        return edits
    }

    private nonisolated static func lineEndingLength(in text: NSString, at offset: Int) -> Int {
        guard offset < text.length else { return 0 }
        switch text.character(at: offset) {
        case 10: return 1
        case 13: return offset + 1 < text.length && text.character(at: offset + 1) == 10 ? 2 : 1
        default: return 0
        }
    }

    private nonisolated static func isHorizontalWhitespace(_ code: UInt16) -> Bool {
        code == 32 || code == 9
    }

    private nonisolated static func isFormattingWhitespace(_ code: UInt16) -> Bool {
        isHorizontalWhitespace(code) || code == 10 || code == 13
    }

#if EDIT_AGENT_CHECKS
    var completionRequestForCheck: Task<Void, Never>? { completionTask }
    var beforeApplyCompletionNoticeForCheck: (() async -> Void)?
    var completionNoticeFrameForCheck: NSRect? { completionNotice == nil ? nil : choices.frame }
    var completionNoticeHasSyntaxColorsForCheck: Bool { choices.documentationHasSyntaxColorsForCheck }
    var completionNoticeLayoutForCheck: (content: NSRect, code: NSRect)? { choices.noticeLayoutForCheck }
    var completionLabelsForCheck: [String] { completion?.items.map(\.label) ?? [] }
    var completionPathDetailsForCheck: [String: String] {
        guard let completion, completion.path != nil else { return [:] }
        return Dictionary(zip(completion.items, completion.rows).compactMap { candidate, row in
            row.detail.map { (candidate.label, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }
    var signatureLabelForCheck: String? { signature?.label }
    var signatureParameterForCheck: NSRange? { signature?.parameter }
    var completionFrameForCheck: NSRect? { choices.frame }
    var completionCaretFrameForCheck: NSRect? {
        guard let editor, let caret else { return nil }
        return Self.anchor(for: caret, in: editor)
    }
    var completionDocumentationForCheck: String? { choices.documentationForCheck }
    var completionDocumentationStartsWithCodeForCheck: Bool { choices.documentationStartsWithCodeForCheck }
    var completionDocumentationFrameForCheck: NSRect? { choices.documentationFrameForCheck }
    var completionListFrameForCheck: NSRect? { choices.listFrameForCheck }
    var completionListForCheck: NSTableView? { choices.listForCheck }
    var signatureFrameForCheck: NSRect? { signaturePopup.frame }
#endif
}
