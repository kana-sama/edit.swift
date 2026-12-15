import AppKit

@MainActor
final class SyntaxHighlighting: NSObject, @MainActor NSTextContentStorageDelegate {
    private static let odinQuotes = CharacterSet(charactersIn: "\"'`")
    private static let solidityQuotes = CharacterSet(charactersIn: "\"'")
    private static let odinImportSeparators = CharacterSet(charactersIn: ":/")
    private static let solidityCompoundOperators: Set<String> = [
        "++", "--", "**", "&&", "||", "<<", ">>", ":=", "==", "!=", "<=", ">=",
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=",
    ]
    private static let bareWordSeparators = Set(" \t\n\r\u{0B}\u{0C}!%&()*+,-./:;<=>?[]^{|}~".utf16)
    // The native tree currently takes a contiguous UTF-16 snapshot. Defer that copy for large buffers.
    private static let foregroundSyntaxSnapshotLimit = 256 * 1_024

    private struct SemanticRequest: Equatable {
        let session: ObjectIdentifier
        let generation: Int
        let language: SyntaxLanguage
        let revision: Int
        let refresh: Int
    }

    private weak var editor: EditorTextView?
    private var treeSpans: [SyntaxSpan] = []
    private var semanticSpans: [SyntaxSpan] = []
    private var bracketSpans: [SyntaxSpan] = []
    // Ranged paint queries replace the color cache, but retain known layout styles.
    private var treeKeywords = IndexSet()
    // Font weight belongs to the laid-out paragraphs. A viewport token cache miss
    // does not change the weight of text outside that query.
    private var paragraphKeywords = IndexSet()
    private var treeSpansAreStale = false
    private var semanticSpansAreStale = false
    private var treeSitterEnabled = true
    private var treeLanguage: SyntaxLanguage?
    private var hasRenderingColors = false
    private var editedRenderingColorRange: NSRange?
    private var editedKeywordLayout = IndexSet()
    private var wordDeletions: Set<NSRange> = []
    private var task: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var activity: NSTitlebarAccessoryViewController?
    private var generation = 0
    private var syntaxCoveredRange: NSRange?
    private var syntaxRequestedRange: NSRange?
    private var scrollQuery: (range: NSRange, spans: [SyntaxSpan]?)?
    private var semanticRequest: SemanticRequest?
    private var lastSemanticColors: (request: SemanticRequest, spans: [SyntaxSpan])?
    private var semanticTask: Task<Void, Never>?
    private var semanticPreviewTask: Task<Void, Never>?
    private var semanticExpiry: Task<Void, Never>?
    private var semanticProviderExpiry: Task<Void, Never>?
#if EDIT_AGENT_CHECKS
    var usesLSPForCheck: Bool { !semanticSpans.isEmpty }
    var treeSpansForCheck: [SyntaxSpan] { treeSpans }
    var semanticSpansForCheck: [SyntaxSpan] { semanticSpans }
    var needsFullSemanticTokensForCheck: Bool { lastSemanticColors == nil }
    var syntaxCoveredRangeForCheck: NSRange? { syntaxCoveredRange }
    private(set) var zigImmediateUpdatesForCheck = 0
    var beforeInstallTreeTokensForCheck: (() async -> Void)?
    var beforeInstallSemanticTokensForCheck: (() async -> Void)?
    var expireForegroundParseForCheck = false

    func displaySemanticForCheck(_ spans: [SyntaxSpan]) { displaySemantic(spans) }
#endif

    init(editor: EditorTextView) {
        self.editor = editor
        super.init()
        editor.syntaxHighlighting = self
        (editor.textLayoutManager?.textContentManager as? NSTextContentStorage)?.delegate = self
        editor.textLayoutManager?.renderingAttributesValidator = { [weak self] manager, fragment in
            self?.paint(fragment.rangeInElement, using: manager)
        }
    }

    deinit {
        semanticPreviewTask?.cancel()
        semanticTask?.cancel()
        semanticExpiry?.cancel()
        semanticProviderExpiry?.cancel()
    }

    func update(language: SyntaxLanguage, immediate: Bool, treeSitter: Bool, session: LanguageServerSession?) {
        if let editor { editor.syntaxAnalysis.cancelIfChanged(to: editor.string, language: language) }
        if treeSitterEnabled != treeSitter {
            setTreeSitterEnabled(treeSitter, language: language)
        } else if treeSitter {
            updateTreeSitter(language: language)
        }
        updateSemanticSource(session, language: language, immediate: immediate)
    }

    func setTreeSitterEnabled(_ enabled: Bool, language: SyntaxLanguage) {
        guard enabled != treeSitterEnabled else { return }
        treeSitterEnabled = enabled
        if enabled {
            updateTreeSitter(language: language)
        } else {
            resetSyntaxCoverage()
            displayTree([])
        }
    }

    func updateSemanticSource(_ session: LanguageServerSession?, language: SyntaxLanguage, immediate: Bool = true) {
        guard let session else {
            if semanticRequest != nil {
                cancelSemanticTokens()
                displaySemantic([])
            }
            return
        }
        let request = SemanticRequest(session: ObjectIdentifier(session), generation: session.generation, language: language,
                                      revision: session.revision, refresh: session.semanticTokensRefresh)
        let previous = semanticRequest
        guard request != previous else { return }
        semanticRequest = request
        semanticPreviewTask?.cancel()
        semanticPreviewTask = nil
        semanticTask?.cancel()

        if let cached = lastSemanticColors, cached.request == request {
            semanticTask = nil
            installSemanticColors(cached.spans, request: request)
            return
        }
        lastSemanticColors = nil
        if let previous, (previous.session, previous.generation, previous.language) !=
            (request.session, request.generation, request.language) {
            semanticExpiry?.cancel()
            semanticExpiry = nil
            if request.language == .zig, previous.language == .zig, previous.session != request.session, !semanticSpans.isEmpty {
                // A file replacement clears the spans separately. A provider handoff for the same
                // buffer can keep its colors until the alternate answer arrives.
                if semanticProviderExpiry == nil {
                    semanticProviderExpiry = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(750))
                        guard !Task.isCancelled, let self else { return }
                        semanticProviderExpiry = nil
                        displaySemantic([])
                    }
                }
            } else {
                semanticProviderExpiry?.cancel()
                semanticProviderExpiry = nil
                displaySemantic([])
            }
        } else if semanticExpiry == nil, semanticSpans.contains(where: \.provisional) {
            // Only a token whose text changed has a speculative color. Keep the rest until replacement.
            semanticExpiry = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                self.semanticExpiry = nil
                guard let first = self.semanticSpans.first(where: \.provisional),
                      let last = self.semanticSpans.last(where: \.provisional) else { return }
                self.updateLayers(in: NSUnionRange(first.range, last.range)) {
                    self.semanticSpans.removeAll(where: \.provisional)
                }
            }
        }

        if previous == nil, immediate, session.canPreviewSemanticTokens,
           let visible = visibleRange(), let length = editor?.textStorage?.length,
           visible.length > 0, visible.length <= length / 4 {
            semanticPreviewTask = Task { [weak self, weak session] in
                guard let session, !Task.isCancelled else { return }
                let spans = try? await session.semanticTokens(visibleRange: visible)
                guard !Task.isCancelled, let self, self.semanticRequest == request else { return }
                self.semanticPreviewTask = nil
                if let spans, !spans.isEmpty { self.displaySemantic(spans, in: visible) }
            }
        }

        semanticTask = Task { [weak self, weak session] in
            if !immediate { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, let session else { return }
            let spans = try? await session.semanticTokens()
#if EDIT_AGENT_CHECKS
            if spans != nil { await self?.beforeInstallSemanticTokensForCheck?() }
#endif
            guard !Task.isCancelled, self?.semanticRequest == request else { return }
            guard let spans else {
                self?.semanticTask = nil
                return
            }
            self?.installSemanticColors(spans, request: request)
            // The first Swift response can be syntactic while SourceKit loads build settings.
            if immediate && language == .swift && !spans.contains(where: {
                $0.color == .type || $0.color == .function || $0.color == .property || $0.color == .plain
            }) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, self?.semanticRequest == request else { return }
                let settled = try? await session.semanticTokens()
                guard !Task.isCancelled, self?.semanticRequest == request else { return }
                if let settled { self?.installSemanticColors(settled, request: request) }
            }
            self?.semanticTask = nil
        }
    }

    private func installSemanticColors(_ spans: [SyntaxSpan], request: SemanticRequest) {
        lastSemanticColors = (request, spans)
        semanticPreviewTask?.cancel()
        semanticPreviewTask = nil
        semanticExpiry?.cancel()
        semanticExpiry = nil
        semanticProviderExpiry?.cancel()
        semanticProviderExpiry = nil
        displaySemantic(spans)
    }

    private func cancelSemanticTokens() {
        semanticPreviewTask?.cancel()
        semanticPreviewTask = nil
        semanticTask?.cancel()
        semanticTask = nil
        semanticRequest = nil
        semanticExpiry?.cancel()
        semanticExpiry = nil
        semanticProviderExpiry?.cancel()
        semanticProviderExpiry = nil
    }

    private func updateTreeSitter(language: SyntaxLanguage) {
        if treeLanguage != language {
            resetSyntaxCoverage()
            treeLanguage = language
            displayTree([])
        }
        refreshSyntaxViewport()
    }

    private func syntaxRange(around visible: NSRange, in text: NSString) -> NSRange {
        let start = max(0, visible.location - 512)
        let end = min(text.length, visible.upperBound + 512)
        return text.lineRange(for: NSRange(location: start, length: end - start))
    }

    func prepareScrolledViewportColors() {
        guard treeSitterEnabled, let language = treeLanguage, let editor, editor.syntaxLanguage == language,
              let text = editor.textStorage?.mutableString, let manager = editor.textLayoutManager,
              let viewport = manager.textViewportLayoutController.viewportRange, !viewport.isEmpty,
              let syntaxCoveredRange else { return }
        let visible = NSIntersectionRange(editor.charRange(viewport, in: manager),
                                          NSRange(location: 0, length: text.length))
        guard visible.length > 0, NSIntersectionRange(syntaxCoveredRange, visible) != visible,
              scrollQuery.map({ NSIntersectionRange($0.range, visible) }) != visible,
              let tree = editor.syntaxAnalysis.currentTree(language: language, length: text.length) else { return }

        // A scroll can expose rows before the deferred viewport update runs.
        // Query the existing tree within the frame budget and apply paint without relayout.
        let range = syntaxRange(around: visible, in: text)
        let spans = tree.highlights(in: range, deadline: .now + .milliseconds(4))
        scrollQuery = (range, spans)
        guard spans != nil else { return }
        // Prepared rows outside the viewport may still carry their previous foreground.
        if let target = editor.textRange(range, in: manager) {
            manager.removeRenderingAttribute(.foregroundColor, for: target)
        }
        paint(viewport, using: manager)
        invalidateVisibleViews(editor)
    }

    func refreshSyntaxViewport() {
        guard treeSitterEnabled, let language = treeLanguage, SyntaxEngine.supportsIncremental(language),
              let editor, editor.syntaxLanguage == language, let text = editor.textStorage?.mutableString else { return }
        let document = NSRange(location: 0, length: text.length)
        let visible = NSIntersectionRange(visibleRange() ?? NSRange(location: 0, length: min(4_096, text.length)), document)
        guard visible.length > 0,
              syntaxCoveredRange.map({ NSIntersectionRange($0, visible) }) != visible,
              syntaxRequestedRange.map({ NSIntersectionRange($0, visible) }) != visible else { return }

        cancelPending()
        let range = syntaxRange(around: visible, in: text)
        syntaxRequestedRange = range
        let request = generation
        let source = editor.string
        let prepared = scrollQuery?.range == range ? scrollQuery?.spans : nil
        task = Task { [weak self, weak editor] in
            defer {
                if let self, self.generation == request {
                    self.task = nil
                    self.syntaxRequestedRange = nil
                    self.stopProgress()
                }
            }
            let spans: [SyntaxSpan]?
            if let prepared {
                spans = prepared
            } else {
                guard let editor, let tree = await editor.syntaxAnalysis.tree(in: source, language: language),
                      !Task.isCancelled else { return }
                let work = Task.detached(priority: .userInitiated) { tree.highlights(in: range) }
                spans = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            }
#if EDIT_AGENT_CHECKS
            if spans != nil { await self?.beforeInstallTreeTokensForCheck?() }
#endif
            guard let self, !Task.isCancelled, self.generation == request, let spans else { return }
            if let viewport = self.visibleRange().map({ NSIntersectionRange($0, document) }), viewport.length > 0,
               NSIntersectionRange(range, viewport) != viewport {
                // Later scrolling can return to the installed range without requesting another query.
                self.syntaxRequestedRange = nil
                self.refreshSyntaxViewport()
                return
            }
            self.syntaxCoveredRange = range
            if self.scrollQuery?.range == range { self.scrollQuery = nil }
            // Refresh the installed viewport. Scrolling will request its own slice of this tree.
            self.displayTree(spans, in: range)
        }
        if treeSpans.isEmpty {
            progressTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled, self.generation == request else { return }
                self.showProgress()
            }
        }
    }

    func prepareForBufferReplacement() {
        cancelSemanticTokens()
        lastSemanticColors = nil
        resetSyntaxCoverage()
        editor?.syntaxAnalysis.cancel()
        treeLanguage = nil
        editedKeywordLayout = []
        treeKeywords = []
        paragraphKeywords = []
        treeSpans = []
        semanticSpans = []
        bracketSpans = []
        clearColors()
    }

    func install(_ snapshot: SyntaxSnapshot) {
        cancelSemanticTokens()
        lastSemanticColors = nil
        resetSyntaxCoverage()
        treeSitterEnabled = true
        treeLanguage = snapshot.language
        syntaxCoveredRange = snapshot.tree.map { NSRange(location: 0, length: $0.length) }
        semanticSpans = []
        bracketSpans = snapshot.bracketIndex?.colors ?? []
        displayTree(snapshot.analysis.spans, in: snapshot.coveredRange)
        if snapshot.coversDocument, let editor {
            if let index = snapshot.bracketIndex { editor.bracketNavigation.install(index) }
            editor.syntaxAnalysis.install(snapshot.analysis, in: editor.string, language: snapshot.language, tree: snapshot.tree)
            if SyntaxEngine.supportsIncremental(snapshot.language) { refreshSyntaxViewport() }
        } else {
            updateTreeSitter(language: snapshot.language)
        }
    }

    func cancel(clearingColors: Bool = true) {
        cancelSemanticTokens()
        lastSemanticColors = nil
        resetSyntaxCoverage()
        editor?.syntaxAnalysis.cancel()
        if clearingColors {
            updateLayers {
                treeSpans = []
                semanticSpans = []
                bracketSpans = []
                treeKeywords = []
            }
        }
    }

    private func resetSyntaxCoverage() {
        cancelPending()
        syntaxCoveredRange = nil
        scrollQuery = nil
    }

    private func cancelPending() {
        generation &+= 1
        task?.cancel()
        task = nil
        syntaxRequestedRange = nil
        stopProgress()
    }

    private func displayTree(_ spans: [SyntaxSpan], in range: NSRange? = nil) {
        updateLayers(in: range) {
            treeSpansAreStale = false
            if semanticSpansAreStale { discardOverriddenColors(in: &semanticSpans, replacing: treeSpans, with: spans) }
            treeSpans = spans
            updateTreeKeywordWeights(in: range)
        }
    }

    private func displaySemantic(_ spans: [SyntaxSpan], in range: NSRange? = nil) {
        updateLayers(in: range) {
            semanticSpansAreStale = false
            if treeSpansAreStale {
                let removed = discardOverriddenColors(in: &treeSpans, replacing: semanticSpans, with: spans)
                treeKeywords.subtract(removed)
            }
            semanticSpans = spans
        }
    }

    @discardableResult
    private func discardOverriddenColors(in cached: inout [SyntaxSpan], replacing previous: [SyntaxSpan],
                                         with fresh: [SyntaxSpan]) -> IndexSet {
        var removedKeywords = IndexSet()
        cached.removeAll { token in
            guard !token.isOdinImportPath else { return false }
            let discarded = spans(overlapping: token.range, from: fresh).contains { current in
                if token.provisional { return true }
                guard token.color != current.color, token.range != current.range else { return false }
                // A semantic name can sit inside a string, e.g. fmt in "core:fmt".
                // Keep that nesting only if the returning layer still has the same token.
                let (outer, inner) = token.range.length > current.range.length ? (token, current) : (current, token)
                guard outer.color == .string, outer.start <= inner.start, inner.end <= outer.end else { return true }
                return !spans(overlapping: current.range, from: previous).contains {
                    !$0.provisional && $0.range == current.range && $0.color == current.color
                }
            }
            if discarded && token.isKeyword { removedKeywords.insert(integersIn: token.start..<token.end) }
            return discarded
        }
        return removedKeywords
    }

    func displayBrackets(_ spans: [SyntaxSpan]) {
        guard !bracketSpans.isEmpty || !spans.isEmpty else { return }
        bracketSpans = spans
        refreshColors()
    }

    private func updateLayers(in range: NSRange? = nil, _ update: () -> Void) {
        update()
        editor?.invalidateDisplayParagraphs(containing: updateKeywordWeights(in: range))
        if hasRenderingColors || !treeSpans.isEmpty || !semanticSpans.isEmpty || !bracketSpans.isEmpty {
            refreshColors()
        }
    }

    private func updateKeywordWeights(in range: NSRange?) -> IndexSet {
        guard let range else {
            let previous = paragraphKeywords
            paragraphKeywords = keywords(in: NSRange(location: 0, length: editor?.textStorage?.length ?? 0))
            return previous.symmetricDifference(paragraphKeywords)
        }
        let offsets = range.location..<range.upperBound
        var previous = IndexSet()
        for run in paragraphKeywords.rangeView(of: offsets) { previous.insert(integersIn: run) }
        let current = keywords(in: range)
        let changed = previous.symmetricDifference(current)
        if !changed.isEmpty {
            paragraphKeywords.remove(integersIn: offsets)
            for run in current.rangeView { paragraphKeywords.insert(integersIn: run) }
        }
        return changed
    }

    private func updateTreeKeywordWeights(in range: NSRange?) {
        let covered = range ?? NSRange(location: 0, length: editor?.textStorage?.length ?? 0)
        if range == nil { treeKeywords = [] }
        else { treeKeywords.remove(integersIn: covered.location..<covered.upperBound) }
        for span in spans(overlapping: covered, from: treeSpans) where span.isKeyword {
            treeKeywords.insert(integersIn: max(covered.location, span.start)..<min(covered.upperBound, span.end))
        }
    }

    private func keywords(in range: NSRange) -> IndexSet {
        var keywords = IndexSet()
        for run in treeKeywords.rangeView(of: range.location..<range.upperBound) {
            keywords.insert(integersIn: run)
        }
        for span in spans(overlapping: range, from: semanticSpans) {
            let overlap = max(range.location, span.start)..<min(range.upperBound, span.end)
            if span.isKeyword {
                keywords.insert(integersIn: overlap)
            } else if !keywords.isEmpty {
                keywords.remove(integersIn: overlap)
            }
        }
        return keywords
    }

    func textContentStorage(_ storage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        let keywordRanges = paragraphKeywords.rangeView(of: range.location..<range.upperBound)
        guard let editor, let backing = storage.textStorage else { return nil }
        guard !keywordRanges.isEmpty else { return nil }
        // TextKit uses font attributes during layout. Style the displayed paragraph without editing the buffer.
        let paragraph = NSMutableAttributedString(attributedString: backing.attributedSubstring(from: range))
        let faces = editor.sourceFaces
        let source = paragraph.mutableString
        let fallback = faces.fallbackCharacters
        for run in keywordRanges {
            let target = NSRange(location: run.lowerBound - range.location, length: run.count)
            let clusters = source.rangeOfComposedCharacterSequences(for: target)
            if clusters == target, source.rangeOfCharacter(from: fallback, range: target).location == NSNotFound {
                paragraph.addAttribute(.font, value: faces.bold, range: target)
                continue
            }
            // Keep a composed character on the original font when it needs fallback
            // or the syntax range covers only part of it.
            source.enumerateSubstrings(in: clusters, options: [.byComposedCharacterSequences, .substringNotRequired]) {
                _, cluster, _, _ in
                if NSIntersectionRange(cluster, target) == cluster,
                   source.rangeOfCharacter(from: fallback, range: cluster).location == NSNotFound {
                    paragraph.addAttribute(.font, value: faces.bold, range: cluster)
                }
            }
        }
        return NSTextParagraph(attributedString: paragraph)
    }

    func refreshEditedKeywordLayout() {
        let changed = editedKeywordLayout
        editedKeywordLayout = []
        editor?.invalidateDisplayParagraphs(containing: changed)
    }

    func refreshColors() {
        guard let editor, let manager = editor.textLayoutManager else { return }
        clearColors()
        let visible = manager.textViewportLayoutController.viewportRange
        if let visible {
            paint(visible, using: manager)
        } else {
            manager.invalidateRenderingAttributes(for: manager.documentRange)
        }

        // NSTextView can back each visible text fragment with a separate view.
        // An invalidation of the editor alone does not dirty those views.
        invalidateVisibleViews(editor)
    }

    private func invalidateVisibleViews(_ view: NSView) {
        let rect = view.visibleRect
        guard !rect.isEmpty else { return }
        view.setNeedsDisplay(rect)
        for child in view.subviews { invalidateVisibleViews(child) }
    }

    func prepareForDeletions(in ranges: [NSRange]) {
        wordDeletions.removeAll(keepingCapacity: true)
        guard !ranges.isEmpty, !treeSpans.isEmpty || !semanticSpans.isEmpty,
              let text = editor?.textStorage?.mutableString else { return }
        // Check the removed characters while they can still tell us whether this was part of a word.
        for range in ranges where range.location != NSNotFound && range.length > 0 && range.upperBound <= text.length {
            if Self.isWord(range, in: text, language: editor?.syntaxLanguage) {
                wordDeletions.insert(range)
            }
        }
    }

    func storageDidEdit(_ storage: NSTextStorage, replacements: [EditorTextEdit]?) -> NSRange? {
        defer { wordDeletions.removeAll(keepingCapacity: true) }
        if let scrollQuery, let fresh = scrollQuery.spans {
            // A keystroke can arrive after the scroll frame but before its deferred update.
            // Carry the colors from that frame through the edit in the old coordinates.
            var affected = scrollQuery.range
            if let first = fresh.first, let last = fresh.last {
                affected = NSUnionRange(affected, NSRange(first.start..<last.end))
            }
            let previous = spans(overlapping: affected, from: treeSpans)
            treeSpans.replaceSubrange(previous.startIndex..<previous.endIndex, with: fresh)
        }
        lastSemanticColors = nil
        treeSpansAreStale = true
        semanticSpansAreStale = true
        if let treeLanguage, SyntaxEngine.supportsIncremental(treeLanguage) {
            resetSyntaxCoverage()
        }
        let edit = storage.editedRange
        let delta = storage.changeInLength
        let replacedLength = edit.length - delta
        guard edit.location != NSNotFound, edit.location <= storage.length,
              edit.length <= storage.length - edit.location, replacedLength >= 0 else {
            treeSpans = []
            semanticSpans = []
            bracketSpans = []
            treeKeywords = []
            paragraphKeywords = []
            return NSRange(location: 0, length: storage.length)
        }

        let edits = replacements?.map { EditorTextChange(range: $0.range, delta: $0.lengthChange) }
            ?? [EditorTextChange(range: NSRange(location: edit.location, length: replacedLength), delta: delta)]
        // All replacement offsets refer to the old text. Move surviving styles once
        // per replacement, starting at the end so earlier offsets remain valid.
        for edit in edits.reversed() {
            editedKeywordLayout.remove(integersIn: edit.range.location..<edit.range.upperBound)
            editedKeywordLayout.shift(startingAt: edit.range.upperBound, by: edit.delta)
            treeKeywords.remove(integersIn: edit.range.location..<edit.range.upperBound)
            treeKeywords.shift(startingAt: edit.range.upperBound, by: edit.delta)
            paragraphKeywords.remove(integersIn: edit.range.location..<edit.range.upperBound)
            paragraphKeywords.shift(startingAt: edit.range.upperBound, by: edit.delta)
        }
        var invalidated = invalidatedColorRange(after: edits, lengthChange: delta)
        let firstEditRange = treeLanguage.flatMap { SyntaxEngine.supportsIncremental($0) ? edit : nil }
        if let visible = visibleRange() ?? firstEditRange {
            let typingText = editor?.hasMarkedText() == false && editor?.isRenamingSymbol == false
                ? storage.mutableString : nil
            // Retain the same margin that the background query will replace. Dropping it
            // on each keystroke makes unchanged keywords look like new font changes.
            let viewport = NSIntersectionRange(visible, NSRange(location: 0, length: storage.length))
            let coverage = syntaxRange(around: viewport, in: storage.mutableString)
            // The cached spans still use pre-edit offsets.
            let previousCoverage = NSRange(location: coverage.location, length: coverage.length + max(0, -delta))
            let previousTree = treeSpans
            semanticSpans = remappedSpans(semanticSpans, in: previousCoverage, after: edits, typingText: typingText)
            if storage.length > BracketMatching.colorizationLimit && !bracketSpans.isEmpty {
                bracketSpans = []
                invalidated = viewport
            } else {
                bracketSpans = remappedSpans(bracketSpans, in: previousCoverage, after: edits, typingText: nil,
                                             delimiters: true)
            }
            let updated: NSRange?
            if let typingText, treeLanguage == .zig, edits.count == 1 {
                treeSpans = remappedSpans(previousTree, in: previousCoverage, after: edits, typingText: typingText)
                updated = refreshZigEdit(edit, in: typingText) ?? refreshZigString(edit, in: typingText)
                    ?? refreshZigWord(after: edits[0], previous: previousTree, in: typingText)
                if updated == nil {
                    treeSpans = carryPreviousColors(previousTree, after: edits, language: .zig, in: typingText)
                }
            } else {
                // A query against an edited, unparsed tree can lose a capture when a
                // text predicate changes, or put the inserted prefix outside its token.
                // Keep the old classification until the current grammar can replace it.
                if treeSitterEnabled, let language = treeLanguage, editor?.syntaxLanguage == language {
                    treeSpans = carryPreviousColors(previousTree, after: edits, language: language, in: storage.mutableString)
                }
                updated = typingText.flatMap { text in
                    refreshEditedViewport(edit, visible: coverage, in: text)
                        ?? (edits.count == 1 ? refreshOdinQuote(edit, in: text) : nil)
                }
            }
            let changedCoverage = updated.map { NSUnionRange(coverage, $0) } ?? coverage
            updateTreeKeywordWeights(in: changedCoverage)
            let changed = updateKeywordWeights(in: changedCoverage)
            if !treeSpansAreStale { editedKeywordLayout.formUnion(changed) }
            if let updated {
                invalidated = invalidated.map { NSUnionRange($0, updated) } ?? updated
            }
        } else {
            treeSpans = []
            semanticSpans = []
            bracketSpans = []
        }
        return invalidated
    }

    private func refreshEditedViewport(_ edit: NSRange, visible: NSRange, in text: NSString) -> NSRange? {
#if EDIT_AGENT_CHECKS
        if expireForegroundParseForCheck { return nil }
#endif
        guard treeSitterEnabled, let language = treeLanguage, SyntaxEngine.supportsIncremental(language),
              let editor, editor.syntaxLanguage == language, text.length > 0,
              text.length <= Self.foregroundSyntaxSnapshotLimit else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(6)
        let document = NSRange(location: 0, length: text.length)
        let range = text.lineRange(for: NSUnionRange(NSIntersectionRange(visible, document), edit))
        let source = editor.string
        let tree = editor.syntaxAnalysis.treeForEdit(in: source, language: language, length: text.length, deadline: deadline)
        guard let fresh = tree?.highlights(in: range, deadline: deadline) else { return nil }

        // All edited viewport colors come from the current tree, including tokens that span lines.
        // Retire a cached semantic color if it competes with the new syntax at the edit.
        let start = max(0, edit.location - 1)
        let touched = NSRange(location: start, length: min(edit.upperBound + 1, text.length) - start)
        let affected = Array(spans(overlapping: touched, from: treeSpans)) + spans(overlapping: touched, from: fresh)
        semanticSpans.removeAll { cached in
            if language == .odin, cached.provisional {
                // A carried syntax range can still cover both sides of a split identifier.
                // Only the fresh parse can classify either fragment independently of OLS.
                return !spans(overlapping: cached.range, from: fresh).isEmpty
            }
            return affected.contains { NSIntersectionRange(cached.range, $0.range).length > 0 }
        }
        treeSpans = fresh
        treeSpansAreStale = false
        return range
    }

    private func refreshOdinQuote(_ edit: NSRange, in text: NSString) -> NSRange? {
        guard treeSitterEnabled, treeLanguage == .odin, editor?.syntaxLanguage == .odin,
              edit.location < text.length else { return nil }
        let line = LineEditing.line(at: edit.location, in: text).contentRange
        guard line.length <= 2_048, edit.upperBound <= line.upperBound,
              text.rangeOfCharacter(from: Self.odinQuotes, options: [], range: line).location != NSNotFound else { return nil }

        // Keep preceding lines for constructs such as proc followed by a comment and its convention.
        let lowerBound = max(0, line.upperBound - 2_048)
        var start = lowerBound == 0 ? 0 : text.lineRange(for: NSRange(location: lowerBound - 1, length: 1)).upperBound
        guard start <= line.location else { return nil }
        if let crossing = spans(overlapping: NSRange(location: start, length: 1), from: treeSpans).first,
           crossing.start < start {
            // A bounded parse must start outside a multiline comment or literal.
            guard crossing.end <= edit.location else { return nil }
            start = crossing.end
        }
        let fragment = NSRange(location: start, length: line.upperBound - start)
        let deadline = ContinuousClock.now + .milliseconds(4)
        guard let tree = SyntaxEngine.Tree(source: text.substring(with: fragment), language: .odin, previous: nil,
                                           deadline: deadline),
              let spans = tree.highlights(in: NSRange(location: 0, length: fragment.length), deadline: deadline),
              let literal = spans.first(where: {
                  ($0.color == .string || $0.color == .control) && $0.start <= edit.location - start
                      && $0.end >= max(edit.location - start + 1, edit.upperBound - start)
                      && Self.odinQuotes.contains(Unicode.Scalar(text.character(at: start + $0.start)) ?? " ")
              }) else { return nil }
        let fresh = SyntaxSpan(start: start + literal.start, end: start + literal.end, color: literal.color,
                               isKeyword: literal.isKeyword, isOdinImportPath: literal.isOdinImportPath)
        let old = self.spans(overlapping: fresh.range, from: treeSpans)
        guard old.allSatisfy({ $0.start >= fresh.start && $0.end <= fresh.end }) else { return nil }
        treeSpans.replaceSubrange(old.startIndex..<old.endIndex, with: [fresh])
        return fresh.range
    }

    private func carryPreviousColors(_ previous: [SyntaxSpan], after edits: [EditorTextChange],
                                     language: SyntaxLanguage, in text: NSString) -> [SyntaxSpan] {
        // Work in the old coordinates. Only an actual continuation at a shared
        // boundary may take the inserted glyphs from the adjacent token.
        var scan = 0
        var shift = 0
        var result: [SyntaxSpan] = []
        for span in previous {
            let tokenLanguage = span.embeddedLanguage ?? language
            var leadingLength = 0
            while scan < edits.count, edits[scan].range.upperBound <= span.start {
                let edit = edits[scan]
                leadingLength = edit.range.upperBound == span.start ? edit.replacementLength : 0
                shift += edit.delta
                scan += 1
            }
            var start = span.start + shift
            var end = span.end + shift
            var localShift = shift
            var changed = false
            for edit in edits[scan...] {
                if edit.range.location > span.end { break }
                let editStart = edit.range.location + localShift
                let replacementEnd = editStart + edit.replacementLength
                if edit.range.location == span.end {
                    if edit.range.length == 0 {
                        end = Self.continuationEnd(for: span.color, language: tokenLanguage, start: start,
                                                   at: editStart, limit: replacementEnd, in: text)
                    }
                    break
                }
                changed = true
                if edit.range.location <= span.start {
                    start = replacementEnd
                    leadingLength = edit.replacementLength
                }
                if edit.range.upperBound <= span.end {
                    end += edit.delta
                } else {
                    end = edit.range.location <= span.start ? replacementEnd
                        : Self.continuationEnd(for: span.color, language: tokenLanguage, start: start,
                                               at: editStart, limit: replacementEnd, in: text)
                    break
                }
                localShift += edit.delta
            }
            if start < end {
                if leadingLength > 0 {
                    let lower = max(start - leadingLength, result.last?.end ?? 0)
                    start = Self.continuationStart(for: span.color, language: tokenLanguage, from: lower, to: start, in: text)
                }
                result.append(SyntaxSpan(start: start, end: end, color: span.color,
                                         isKeyword: span.isKeyword,
                                         provisional: span.provisional || changed || end - start != span.range.length,
                                         embeddedLanguage: span.embeddedLanguage, isOdinImportPath: span.isOdinImportPath))
            }
        }
        return result
    }

    private static let nameCharacters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        .union(CharacterSet(charactersIn: "_"))

    // These characters extend an existing capture while its grammar is busy.
    // The next successful parse decides what the resulting token means.
    private static func continuationCharacters(for color: SyntaxColor, language: SyntaxLanguage) -> CharacterSet {
        if color == .number { return CharacterSet(charactersIn: "0123456789abcdefABCDEFboxBOXpP_.") }
        var characters = nameCharacters
        switch language {
        case .clojure: characters.insert(charactersIn: "-+*!?=$%&<>./:")
        case .makefile, .shell: characters.insert(charactersIn: "-./")
        case .ruby where color == .function: characters.insert(charactersIn: "!?")
        case .css, .html, .toml, .yaml: characters.insert(charactersIn: "-")
        case .javascript, .javascriptJSX, .typescript, .tsx:
            characters.insert(charactersIn: "$")
            if color == .markup || color == .attribute { characters.insert(charactersIn: "-") }
        default: break
        }
        return characters
    }

    private static func continuationStart(for color: SyntaxColor, language: SyntaxLanguage, from lower: Int,
                                          to start: Int, in text: NSString) -> Int {
        guard lower < start, start < text.length else { return start }
        if language == .solidity {
            return isSolidityTokenPrefix(from: lower, to: start, color: color, in: text) ? lower : start
        }
        guard color != .comment, color != .string else { return start }
        let stop = continuationCharacters(for: color, language: language).inverted
        let next = text.rangeOfComposedCharacterSequence(at: start)
        guard text.rangeOfCharacter(from: stop, options: [], range: next).location == NSNotFound else { return start }
        let boundary = text.rangeOfCharacter(from: stop, options: .backwards, range: NSRange(location: lower, length: start - lower))
        return boundary.location == NSNotFound ? lower : boundary.upperBound
    }

    private static func continuationEnd(for color: SyntaxColor, language: SyntaxLanguage, start: Int,
                                        at boundary: Int, limit: Int, in text: NSString) -> Int {
        guard start < boundary, boundary < limit else { return boundary }
        let inserted = NSRange(location: boundary, length: limit - boundary)
        if color == .comment {
            let head = text.substring(with: NSRange(location: start, length: min(4, boundary - start)))
            let closing = head.hasPrefix("/*") ? "*/" : head.hasPrefix("<!--") ? "-->" : nil
            if let closing {
                let width = closing.utf16.count
                let search = max(start + (closing == "*/" ? 2 : 4), boundary - width)
                if search < limit {
                    let close = text.range(of: closing, options: .literal, range: NSRange(location: search, length: limit - search))
                    if close.location != NSNotFound { return max(boundary, close.upperBound) }
                }
                return limit
            }
            let newline = text.rangeOfCharacter(from: .newlines, range: inserted)
            return newline.location == NSNotFound ? limit : newline.location
        }
        let first = text.character(at: start)
        if color == .markup, language == .markdown {
            // ATX headings extend through the end of their line, including punctuation.
            let line = text.lineRange(for: NSRange(location: start, length: 0))
            let head = text.substring(with: NSRange(location: line.location, length: min(4, boundary - line.location)))
            if head.drop(while: { $0 == " " }).first == "#" {
                let newline = text.rangeOfCharacter(from: .newlines, range: inserted)
                return newline.location == NSNotFound ? limit : newline.location
            }
        }
        if color == .number {
            let digits = continuationCharacters(for: color, language: language)
            var end = boundary
            while end < limit {
                let unit = text.character(at: end)
                if unit == 43 || unit == 45 {
                    // A sign after a decimal or hexadecimal exponent belongs to the literal.
                    let exponent = text.character(at: end - 1)
                    guard exponent == 101 || exponent == 69 || exponent == 112 || exponent == 80 else { break }
                } else if Unicode.Scalar(unit).map(digits.contains) != true {
                    break
                }
                end += 1
            }
            return end
        }
        if language == .solidity {
            return solidityContinuationEnd(color: color, start: start, at: boundary, limit: limit, in: text)
        }
        if color == .string && (first == 34 || first == 39 || first == 96) {
            return quotedContinuationEnd(opening: start, quote: first, appended: inserted, in: text)
        }
        if color == .string, language == .html {
            // HTML captures the attribute's value without its surrounding quotes.
            let quote = start > 0 ? text.character(at: start - 1) : 0
            if quote == 34 || quote == 39 {
                let delimiter = quote == 34 ? "\"" : "'"
                let closing = text.range(of: delimiter, options: .literal, range: inserted)
                return closing.location == NSNotFound ? limit : closing.location
            }
            let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`=<>"))
            let closing = text.rangeOfCharacter(from: separators, range: inserted)
            return closing.location == NSNotFound ? limit : closing.location
        }
        let stop = continuationCharacters(for: color, language: language).inverted
        let previous = text.rangeOfComposedCharacterSequence(at: boundary - 1)
        guard text.rangeOfCharacter(from: stop, options: [], range: previous).location == NSNotFound else { return boundary }
        let separator = text.rangeOfCharacter(from: stop, options: [], range: inserted)
        return separator.location == NSNotFound ? limit : separator.location
    }

    private static func isSolidityTokenPrefix(from start: Int, to end: Int, color: SyntaxColor, in text: NSString) -> Bool {
        let next = text.character(at: end)
        switch color {
        case .number, .string:
            guard (48...57).contains(next) else { return false }
            return (start..<end).allSatisfy { (48...57).contains(text.character(at: $0)) }
                || (end == start + 1 && text.character(at: start) == 46)
        case .keyword, .control, .type, .function, .property:
            if color == .keyword, end == start + 1, !isSolidityIdentifierUnit(next) {
                return solidityCompoundOperators.contains(text.substring(with: NSRange(location: start, length: 2)))
            }
            return isSolidityIdentifierUnit(next) && (start..<end).allSatisfy { isSolidityIdentifierUnit(text.character(at: $0)) }
        default:
            return false
        }
    }

    private static func isSolidityIdentifierUnit(_ unit: UInt16) -> Bool { isWord(unit) || unit == 36 }

    private static func solidityContinuationEnd(color: SyntaxColor, start: Int, at boundary: Int, limit: Int,
                                                 in text: NSString) -> Int {
        guard start < boundary, boundary < limit else { return boundary }
        let inserted = NSRange(location: boundary, length: limit - boundary)
        if color == .string, !(48...57).contains(text.character(at: start)) {
            // Solidity accepts literal prefixes such as unicode immediately before the quote.
            let opening = text.rangeOfCharacter(from: solidityQuotes,
                                                range: NSRange(location: start, length: min(16, boundary - start)))
            if opening.location != NSNotFound {
                return quotedContinuationEnd(opening: opening.location, quote: text.character(at: opening.location),
                                             appended: inserted, in: text)
            }
            let quote = text.character(at: boundary)
            guard quote == 34 || quote == 39 else { return boundary }
            let rest = NSRange(location: boundary + 1, length: limit - boundary - 1)
            return quotedContinuationEnd(opening: boundary, quote: quote, appended: rest, in: text)
        }

        let previous = text.character(at: boundary - 1)
        var end = boundary
        while end < limit {
            let next = text.character(at: end)
            let continues: Bool
            if color == .number || color == .string {
                continues = isSolidityIdentifierUnit(next) || next == 46
            } else if isSolidityIdentifierUnit(previous) {
                continues = isSolidityIdentifierUnit(next)
            } else {
                // Repeated operators and a compound assignment keep the operator color.
                continues = next == previous || next == 61
            }
            if !continues { break }
            end += 1
        }
        return end
    }

    private static func quotedContinuationEnd(opening: Int, quote: UInt16, appended: NSRange, in text: NSString) -> Int {
        let boundary = appended.location
        var end = boundary
        // A trailing backslash can escape a closing quote or the first appended character.
        var escapes = 0
        let lastWasQuote = text.character(at: boundary - 1) == quote
        var offset = boundary - (lastWasQuote ? 2 : 1)
        while offset > opening, text.character(at: offset) == 92 {
            escapes += 1
            offset -= 1
        }
        if lastWasQuote, opening < boundary - 1, escapes.isMultiple(of: 2) { return boundary }
        var escaped = !lastWasQuote && !escapes.isMultiple(of: 2)
        while end < appended.upperBound {
            let unit = text.character(at: end)
            if !escaped {
                if unit == quote { return end + 1 }
                if let scalar = Unicode.Scalar(unit), CharacterSet.newlines.contains(scalar) { return end }
            } else if unit == 13, end + 1 < appended.upperBound, text.character(at: end + 1) == 10 {
                end += 1
            }
            escaped = !escaped && unit == 92
            end += 1
        }
        return end
    }

    private func refreshZigEdit(_ edit: NSRange, in text: NSString) -> NSRange? {
#if EDIT_AGENT_CHECKS
        if expireForegroundParseForCheck { return nil }
#endif
        guard treeSitterEnabled, treeLanguage == .zig, let editor, editor.syntaxLanguage == .zig,
              text.length > 0, SyntaxEngine.supportsIncremental(.zig) else { return nil }
        let line = LineEditing.line(at: edit.location, in: text).contentRange
        guard edit.upperBound <= line.upperBound, line.length <= 2_048 else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(2)
        guard let tree = editor.syntaxAnalysis.treeForEdit(in: editor.string, language: .zig, length: text.length,
                                                          deadline: deadline),
              let fresh = tree.highlights(in: line, deadline: deadline) else { return nil }
        let previous = spans(overlapping: line, from: treeSpans)
        guard previous.allSatisfy({ $0.start >= line.location && $0.end <= line.upperBound }),
              fresh.allSatisfy({ $0.start >= line.location && $0.end <= line.upperBound }) else { return nil }

        let start = max(0, edit.location - 1)
        let touched = NSRange(location: start, length: min(edit.upperBound + 1, text.length) - start)
        let affectedSyntax = Array(spans(overlapping: touched, from: treeSpans)) + spans(overlapping: touched, from: fresh)
        semanticSpans.removeAll { cached in
            affectedSyntax.contains { NSIntersectionRange(cached.range, $0.range).length > 0 }
        }
        treeSpans.replaceSubrange(previous.startIndex..<previous.endIndex, with: fresh)
#if EDIT_AGENT_CHECKS
        zigImmediateUpdatesForCheck += 1
#endif
        return line
    }

    private func refreshZigString(_ edit: NSRange, in text: NSString) -> NSRange? {
        guard treeSitterEnabled, treeLanguage == .zig, editor?.syntaxLanguage == .zig else { return nil }
        let line = LineEditing.line(at: edit.location, in: text).contentRange
        // Ordinary Zig strings and their escapes have only line-local lexical context. Classify
        // the first quote and its body even while the whole-buffer parse is busy or over budget.
        guard edit.upperBound <= line.upperBound, line.length <= 2_048,
              text.range(of: "\"", options: .literal, range: line).location != NSNotFound,
              let analysis = SyntaxEngine.analysis(in: text.substring(with: line), language: .zig,
                                                   includesBrackets: false) else { return nil }
        let start = max(line.location, edit.location - 1) - line.location
        let end = min(line.upperBound, edit.upperBound + 1) - line.location
        let touched = NSRange(location: start, length: end - start)
        guard let span = analysis.spans.first(where: { $0.color == .string && NSIntersectionRange($0.range, touched).length > 0 }) else {
            return nil
        }
        let fresh = SyntaxSpan(start: span.start + line.location, end: span.end + line.location, color: .string)
        let old = spans(overlapping: fresh.range, from: treeSpans)
        guard old.allSatisfy({ $0.start >= fresh.start && $0.end <= fresh.end }) else { return nil }
        treeSpans.replaceSubrange(old.startIndex..<old.endIndex, with: [fresh])
        semanticSpans.removeAll { NSIntersectionRange($0.range, fresh.range).length > 0 }
        return fresh.range
    }

    private func refreshZigWord(after edit: EditorTextChange, previous: [SyntaxSpan], in text: NSString) -> NSRange? {
        guard let color = classifyZigWord(after: edit, previous: previous, in: text) else { return nil }
        let cached = spans(overlapping: color.range, from: treeSpans)
        guard cached.isEmpty || cached.first?.range == color.range else { return nil }
        treeSpans.replaceSubrange(cached.startIndex..<cached.endIndex, with: [color])
        semanticSpans.removeAll { NSIntersectionRange($0.range, color.range).length > 0 }
        return color.range
    }

    private func classifyZigWord(after edit: EditorTextChange, previous: [SyntaxSpan], in text: NSString) -> SyntaxSpan? {
        guard treeSitterEnabled, treeLanguage == .zig, editor?.syntaxLanguage == .zig else { return nil }
        let word: SyntaxSpan
        if edit.range.length == 0 && edit.delta > 0 {
            // A new word can be classified locally when it starts an explicit error tag.
            word = SyntaxSpan(start: edit.range.location, end: edit.range.location + edit.delta, color: .type)
        } else {
            let deletion = edit.range
            guard edit.replacementLength == 0, wordDeletions.contains(deletion),
                  let previous = spans(overlapping: deletion, from: previous).first,
                  deletion.location >= previous.start, deletion.upperBound <= previous.end else { return nil }
            // The control color also paints labels whose syntax can depend on another line.
            word = SyntaxSpan(start: previous.start, end: previous.end - deletion.length, color: previous.color)
        }
        let wasKeyword = word.color == .keyword
        let errorPrefix = "error."
        let prefixStart = word.start - errorPrefix.utf16.count
        let isErrorTag = word.color == .type && prefixStart >= 0
            && (prefixStart == 0 || Self.bareWordSeparators.contains(text.character(at: prefixStart - 1)))
            && text.substring(with: NSRange(location: prefixStart, length: errorPrefix.utf16.count)) == errorPrefix
        guard (wasKeyword || isErrorTag), word.start < word.end else { return nil }

        let line = LineEditing.line(at: word.start, in: text)
        // Restrict the synchronous parse to one short line and roles with enough context on that line.
        guard line.contentRange.length <= 2_048, word.end <= line.contentEnd,
              colorAfterBoundaryEdit(to: word, appended: 0, in: text) != nil,
              let result = SyntaxEngine.analysis(in: text.substring(with: line.contentRange), language: .zig,
                                                 includesBrackets: false) else { return nil }

        let localRange = NSRange(location: word.start - line.start, length: word.range.length)
        let local = spans(overlapping: localRange, from: result.spans)
        if let span = local.first {
            guard local.count == 1, span.range == localRange else { return nil }
            if isErrorTag {
                guard span.color == .type else { return nil }
            } else {
                guard span.color == .keyword || span.color == .control else { return nil }
            }
            return SyntaxSpan(start: word.start, end: word.end, color: span.color, isKeyword: span.isKeyword)
        }
        guard wasKeyword else { return nil }
        return SyntaxSpan(start: word.start, end: word.end, color: .plain)
    }

    private func invalidatedColorRange(after edits: [EditorTextChange], lengthChange: Int) -> NSRange? {
        var invalidated: NSRange?
        for edit in edits {
            // Include the neighbors of both boundaries. Deleting a separator can join two tokens.
            let start = max(0, edit.range.location - 1)
            let touching = NSRange(location: start, length: edit.range.upperBound + 1 - start)
            let local = spans(overlapping: touching, from: treeSpans)
            let semantic = spans(overlapping: touching, from: semanticSpans)
            for layer in [local, semantic] {
                guard let first = layer.first, let last = layer.last else { continue }
                let wholeTokens = NSRange(location: first.start, length: last.end - first.start)
                invalidated = invalidated.map { NSUnionRange($0, wholeTokens) } ?? wholeTokens
            }
        }
        guard let invalidated, let first = edits.first, let last = edits.last else { return nil }
        // Rebase the union once. Individual discarded ranges can contain several edits.
        let start = min(invalidated.location, first.range.location)
        let end = max(invalidated.upperBound, last.range.upperBound) + lengthChange
        return NSRange(location: start, length: end - start)
    }

    private func remappedSpans(_ spans: [SyntaxSpan], in visible: NSRange,
                               after edits: [EditorTextChange], typingText: NSString?, delimiters: Bool = false) -> [SyntaxSpan] {
        let editsOdinIdentifiers = editor?.syntaxLanguage == .odin
        var mapped: [SyntaxSpan] = []
        var editIndex = 0
        var offset = 0
        spanLoop: for span in self.spans(overlapping: visible, from: spans) {
            let keepsEditedWord = editsOdinIdentifiers && Self.isWordColor(span.color)
            var editedAtStart = false
            var insertedPrefix = 0
            while editIndex < edits.count, edits[editIndex].range.upperBound <= span.start {
                let edit = edits[editIndex]
                editedAtStart = edit.range.upperBound == span.start
                insertedPrefix = editedAtStart && edit.range.length == 0 ? edit.delta : 0
                offset += edit.delta
                editIndex += 1
            }
            var nextIndex = editIndex
            var lengthChange = 0
            while nextIndex < edits.count, edits[nextIndex].range.location < span.end {
                let edit = edits[nextIndex]
                guard typingText != nil, edit.range.upperBound <= span.end,
                      keepsEditedWord || (edit.delta == -edit.range.length && wordDeletions.contains(edit.range))
                else { continue spanLoop }
                lengthChange += edit.delta
                nextIndex += 1
            }
            let editedInside = nextIndex != editIndex
            let next = nextIndex < edits.count ? edits[nextIndex] : nil
            let shifted = SyntaxSpan(start: span.start + offset, end: span.end + offset + lengthChange,
                                     color: span.color, isKeyword: span.isKeyword, provisional: span.provisional || editedInside,
                                     embeddedLanguage: span.embeddedLanguage)
            let editedAtEnd = next?.range.location == span.end
            // Adjacent text cannot extend a delimiter. An edit inside it already discarded the span.
            if delimiters || (!editedInside && !editedAtStart && !editedAtEnd) {
                mapped.append(shifted)
            } else if let typingText {
                let appended = if let next, editedAtEnd, next.range.length == 0 { next.delta } else { 0 }
                if keepsEditedWord {
                    if let carried = Self.odinWordColor(afterEditing: shifted, prepended: insertedPrefix,
                                                       appended: appended, in: typingText) {
                        mapped.append(carried)
                    } else if nextIndex == editIndex + 1 {
                        let split = edits[editIndex]
                        let gap = NSRange(location: split.range.location + offset, length: split.range.length + split.delta)
                        Self.carryOdinSplit(shifted, across: gap, in: typingText, into: &mapped)
                    }
                } else if let carried = colorAfterBoundaryEdit(to: shifted, appended: appended, in: typingText) {
                    mapped.append(carried)
                }
            }
        }
        return mapped
    }

    private static func isLetter(_ unit: UInt16) -> Bool { (65...90).contains(unit) || (97...122).contains(unit) || unit == 95 }
    private static func isWord(_ unit: UInt16) -> Bool { isLetter(unit) || (48...57).contains(unit) }

    // Odin admits Unicode letters and underscore, and decimal digits after the first letter.
    private static let odinIdentifierStart = CharacterSet.letters.subtracting(.nonBaseCharacters)
        .union(CharacterSet(charactersIn: "_"))
    private static let odinIdentifierCharacters = odinIdentifierStart.union(.decimalDigits)
    private static let odinIdentifierSeparators = odinIdentifierCharacters.inverted
    private static let odinNonWhitespace = CharacterSet.whitespacesAndNewlines.inverted

    private static func isWord(_ range: NSRange, in text: NSString, language: SyntaxLanguage?) -> Bool {
        if language == .odin {
            return text.rangeOfCharacter(from: odinIdentifierSeparators, options: [], range: range)
                .location == NSNotFound
        }
        return (range.location..<range.upperBound).allSatisfy { isWord(text.character(at: $0)) }
    }

    private static func isWordColor(_ color: SyntaxColor) -> Bool {
        switch color {
        case .plain, .keyword, .control, .type, .function, .property: true
        default: false
        }
    }

    private static func odinWordColor(afterEditing span: SyntaxSpan, prepended: Int, appended: Int,
                                      in text: NSString) -> SyntaxSpan? {
        guard span.start >= prepended, span.start < span.end, span.end + appended <= text.length else { return nil }
        // Only text inserted at a boundary can grow the name past that boundary.
        // If removing a separator joined two names, neither old token can color the join.
        let prefix = NSRange(location: span.start - prepended, length: prepended)
        let suffix = NSRange(location: span.end, length: appended)
        let before = text.rangeOfCharacter(from: odinIdentifierSeparators, options: .backwards, range: prefix)
        let after = text.rangeOfCharacter(from: odinIdentifierSeparators, options: [], range: suffix)
        let start = before.location == NSNotFound ? prefix.location : before.upperBound
        let end = after.location == NSNotFound ? suffix.upperBound : after.location
        let word = NSRange(start..<end)
        func isBoundary(at offset: Int) -> Bool {
            guard offset >= 0, offset < text.length else { return true }
            let adjacent = text.rangeOfComposedCharacterSequence(at: offset)
            return text.rangeOfCharacter(from: odinIdentifierCharacters, options: [], range: adjacent)
                .location == NSNotFound
        }
        guard isBoundary(at: start - 1), isBoundary(at: end),
              text.rangeOfCharacter(from: odinIdentifierStart, options: [], range: word).location == start,
              isWord(word, in: text, language: .odin) else { return nil }
        return SyntaxSpan(start: start, end: end, color: span.color, isKeyword: span.isKeyword,
                          provisional: span.provisional || word != span.range, embeddedLanguage: span.embeddedLanguage)
    }

    private static func carryOdinSplit(_ span: SyntaxSpan, across gap: NSRange, in text: NSString,
                                       into mapped: inout [SyntaxSpan]) {
        guard gap.length > 0, span.start < gap.location, gap.upperBound < span.end, span.end <= text.length,
              text.rangeOfCharacter(from: odinNonWhitespace, options: [], range: gap).location == NSNotFound else { return }
        // Whitespace can split a word into two independently valid identifiers. Keep the
        // previous color provisionally on each valid fragment, leaving the gap unstyled.
        for range in [span.start..<gap.location, gap.upperBound..<span.end] {
            let fragment = SyntaxSpan(start: range.lowerBound, end: range.upperBound, color: span.color,
                                      isKeyword: span.isKeyword, provisional: true, embeddedLanguage: span.embeddedLanguage)
            if let carried = odinWordColor(afterEditing: fragment, prepended: 0, appended: 0, in: text) {
                mapped.append(carried)
            }
        }
    }

    private func colorAfterBoundaryEdit(to span: SyntaxSpan, appended: Int, in text: NSString) -> SyntaxSpan? {
        guard Self.isWordColor(span.color), let language = editor?.syntaxLanguage else { return nil }
        switch language {
        case .c, .cpp, .go, .javascript, .javascriptJSX, .lua, .objectiveC, .objectiveCPP, .python, .rust,
             .solidity, .swift, .typescript, .tsx, .zig: break
        default: return nil
        }
        guard span.start >= 0, span.start < span.end, span.end + appended <= text.length else { return nil }

        func isWordBoundary(at offset: Int) -> Bool {
            guard offset >= 0, offset < text.length else { return true }
            return Self.bareWordSeparators.contains(text.character(at: offset))
        }

        guard Self.isLetter(text.character(at: span.start)), isWordBoundary(at: span.start - 1),
              Self.isWord(span.range, in: text, language: language) else { return nil }
        if isWordBoundary(at: span.end) { return span }
        // If deleting a separator joins words, the old ranges are no longer tokens.
        // When typing an identifier continuation, carry its color on the new whole range.
        let end = span.end + appended
        guard appended > 0, isWordBoundary(at: end),
              Self.isWord(NSRange(span.end..<end), in: text, language: language) else { return nil }
        return SyntaxSpan(start: span.start, end: end, color: span.color, isKeyword: span.isKeyword, provisional: true,
                          embeddedLanguage: span.embeddedLanguage)
    }

    func invalidateEditedColors(in affected: NSRange) {
        let range = NSIntersectionRange(affected, NSRange(location: 0, length: editor?.textStorage?.length ?? 0))
        guard range.length > 0 else { return }
        editedRenderingColorRange = editedRenderingColorRange.map { NSUnionRange($0, range) } ?? range
    }

    func refreshEditedRenderingColors() {
        guard let edited = editedRenderingColorRange, let editor, let storage = editor.textStorage,
              let manager = editor.textLayoutManager else { return }
        editedRenderingColorRange = nil
        let range = NSIntersectionRange(edited, NSRange(location: 0, length: storage.length))
        if range.length > 0, let target = editor.textRange(range, in: manager) {
            manager.invalidateRenderingAttributes(for: target)
            paint(target, using: manager)
            editor.setNeedsDisplay(editor.visibleRect)
        }
    }

    private func visibleRange() -> NSRange? {
        guard let editor, let manager = editor.textLayoutManager,
              let visible = manager.textViewportLayoutController.viewportRange else { return nil }
        return editor.charRange(visible, in: manager)
    }

    func prepareForDrawing(_ fragment: NSTextLayoutFragment, using manager: NSTextLayoutManager) {
        refreshEditedRenderingColors()
        let range = fragment.rangeInElement
        if hasRenderingColors, editor?.syntaxLanguage != .plainText {
            // TextKit keeps the colors of fragments that survive a scroll and skips
            // invalidated runs during enumeration. Only repaint incomplete fragments.
            var covered = range.location
            manager.enumerateRenderingAttributes(from: covered, reverse: false) { _, attributes, run in
                guard run.location.compare(covered) != .orderedDescending,
                      attributes[.foregroundColor] is NSColor else { return false }
                covered = run.endLocation
                return covered.compare(range.endLocation) == .orderedAscending
            }
            if covered.compare(range.endLocation) != .orderedAscending { return }
        }
        paint(range, using: manager)
    }

    private func clearColors() {
        editedRenderingColorRange = nil
        guard hasRenderingColors else { return }
        hasRenderingColors = false
        if let manager = editor?.textLayoutManager {
            manager.removeRenderingAttribute(.foregroundColor, for: manager.documentRange)
        }
    }

    private func paint(_ range: NSTextRange, using manager: NSTextLayoutManager) {
        let link = editor?.languageDefinitionLinkRange
        let origin = manager.documentRange.location
        let start = manager.offset(from: origin, to: range.location)
        let end = start + manager.offset(from: range.location, to: range.endLocation)
        guard start < end else { return }

        let visible = NSRange(location: start, length: end - start)
        // An already rendered fragment can retain the previous foreground. A
        // plain run has an explicit color even when both highlighting layers are off.
        if editor?.syntaxLanguage != .plainText {
            manager.addRenderingAttribute(.foregroundColor, value: NSColor.textColor, for: range)
            hasRenderingColors = true
        }
        func paintColor(_ color: NSColor, in span: NSRange) {
            guard let from = manager.location(range.location, offsetBy: span.location - start),
                  let to = manager.location(from, offsetBy: span.length),
                  let target = NSTextRange(location: from, end: to) else { return }
            manager.addRenderingAttribute(.foregroundColor, value: color, for: target)
            hasRenderingColors = true
        }
        let local = treeSpans(in: visible)
        let semantic = spans(overlapping: visible, from: semanticSpans)
        for span in Array(local) + semantic where !span.isOdinImportPath {
            paintColor(span.color.nativeColor, in: NSIntersectionRange(visible, span.range))
        }
        // OLS colors the final path component as the package name. Split the
        // current literal here so an old or pending OLS result cannot recolor it.
        if let text = editor?.textStorage?.mutableString {
            for literal in local where literal.isOdinImportPath {
                paintColor(SyntaxColor.string.nativeColor, in: NSIntersectionRange(visible, literal.range))
                if let name = Self.odinImportName(in: literal.range, text: text) {
                    let visibleName = NSIntersectionRange(visible, name)
                    if visibleName.length > 0 { paintColor(SyntaxColor.type.nativeColor, in: visibleName) }
                }
            }
        }
        for span in spans(overlapping: visible, from: bracketSpans) {
            paintColor(span.color.nativeColor, in: NSIntersectionRange(visible, span.range))
        }
        for (range, color) in editor?.jjConflictDecorations?.foregrounds(in: visible) ?? [] {
            paintColor(color, in: range)
        }
        if let link {
            let linked = NSIntersectionRange(visible, link)
            if linked.length > 0 { paintColor(.linkColor, in: linked) }
        }
    }

    private static func odinImportName(in literal: NSRange, text: NSString) -> NSRange? {
        guard literal.length > 1, literal.upperBound <= text.length else { return nil }
        let quote = text.character(at: literal.location)
        guard quote == 34 || quote == 96 else { return nil }
        let start = literal.location + 1
        var end = literal.upperBound
        // Multiline literals cannot name a package.
        if literal.length >= 3, text.character(at: start) == quote, text.character(at: start + 1) == quote { return nil }
        if text.character(at: end - 1) == quote {
            var escapeStart = end - 1
            while quote == 34, escapeStart > start, text.character(at: escapeStart - 1) == 92 { escapeStart -= 1 }
            if (end - 1 - escapeStart).isMultiple(of: 2) { end -= 1 }
        }
        let path = NSRange(location: start, length: end - start)
        let separator = text.rangeOfCharacter(from: odinImportSeparators, options: .backwards, range: path)
        let nameStart = separator.location == NSNotFound ? start : separator.upperBound
        return nameStart < end ? NSRange(location: nameStart, length: end - nameStart) : nil
    }

    func overlapsSemanticString(_ range: NSRange) -> Bool {
        !semanticSpansAreStale && spans(overlapping: range, from: semanticSpans).contains { $0.color == .string }
    }

    func isInCommentOrString(at offset: Int) -> Bool {
        guard offset >= 0 else { return false }
        let range = NSRange(location: offset, length: 1)
        return treeSpans(in: range).contains { $0.color == .comment || $0.color == .string }
            || spans(overlapping: range, from: semanticSpans).contains { $0.color == .comment || $0.color == .string }
    }

    private func treeSpans(in range: NSRange) -> ArraySlice<SyntaxSpan> {
        if let scrollQuery, let prepared = scrollQuery.spans, NSIntersectionRange(scrollQuery.range, range) == range {
            return spans(overlapping: range, from: prepared)
        }
        return spans(overlapping: range, from: treeSpans)
    }

    private func spans(overlapping range: NSRange, from spans: [SyntaxSpan]) -> ArraySlice<SyntaxSpan> {
        guard range.length > 0 else { return [] }
        var low = 0
        var high = spans.count
        while low < high {
            let middle = low + (high - low) / 2
            if spans[middle].end <= range.location { low = middle + 1 }
            else { high = middle }
        }
        var end = low
        while end < spans.count && spans[end].start < NSMaxRange(range) { end += 1 }
        return spans[low..<end]
    }

    private func showProgress() {
        guard let window = editor?.window, window.isVisible, activity == nil else { return }
        let controller = NSTitlebarAccessoryViewController()
        let indicator = NSView(frame: NSRect(x: 0, y: 0, width: 28, height: 24))
        let bounds = NSRect(x: 4, y: 4, width: 16, height: 16)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let icon = NSImageView(frame: bounds)
            icon.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
            indicator.addSubview(icon)
        } else {
            let spinner = NSProgressIndicator(frame: bounds)
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            indicator.addSubview(spinner)
        }
        indicator.setAccessibilityElement(true)
        indicator.setAccessibilityLabel("Highlighting syntax")
        controller.view = indicator
        controller.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(controller)
        activity = controller
    }

    private func stopProgress() {
        progressTask?.cancel()
        progressTask = nil
        activity?.removeFromParent()
        activity = nil
    }
}

extension SyntaxColor {
    private static let colors = Dictionary(uniqueKeysWithValues: allCases.filter { $0 != .plain }.map { ($0, $0.makeNativeColor()) })

    var nativeColor: NSColor { Self.colors[self] ?? .textColor }

    var appearanceRGB: (dark: UInt32, light: UInt32) {
        switch self {
        case .plain: (0xFFFFFF, 0x000000)
        case .keyword: (0x569CD6, 0x0000FF)
        case .proofPlaceholder: (0xF44747, 0xCD3131)
        case .control: (0xC586C0, 0xAF00DB)
        case .type: (0x4EC9B0, 0x226E84)
        case .function: (0xDCDCAA, 0x795E26)
        case .string: (0xCE9178, 0xA31515)
        case .number: (0xB5CEA8, 0x08764D)
        case .comment: (0x6E9D59, 0x007800)
        case .property: (0x9CDCFE, 0x001080)
        case .markup: (0x569CD6, 0x800000)
        case .attribute: (0x9CDCFE, 0xC00000)
        case .bracket1: (0xFFD700, 0x0431FA)
        case .bracket2: (0xDA70D6, 0x319331)
        case .bracket3: (0x179FFF, 0x7B3814)
        case .unexpectedBracket: (0xFF1212, 0xFF1212)
        }
    }

    private func makeNativeColor() -> NSColor {
        let pair = appearanceRGB
        return NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua,
                                                     .darkAqua, .aqua])
            let dark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let contrast = match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua
            var rgb = dark ? pair.dark : pair.light
            if contrast && self == .unexpectedBracket { rgb = dark ? 0xFF3232 : 0xB5200D }
            if contrast && dark && self == .bracket3 { rgb = 0x87CEFA }
            return NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255,
                alpha: self == .unexpectedBracket && !contrast ? 0.8 : 1
            )
        }
    }
}
