import AppKit

@MainActor
final class OccurrenceHighlighting {
    struct Session: Sendable {
        let query: String

        fileprivate var search: OccurrenceSearch.Query {
            OccurrenceSearch.Query(text: query, caseSensitive: true, wholeWord: false)
        }
    }

    private weak var editor: EditorTextView?
    private var language = SyntaxLanguage.plainText
    private var findOptions = FindOptions()
    private var activeFindQuery: String?
    private var semanticWordSource: LanguageServer?
    private var occurrenceSession: Session?
    private var textSnapshot: String?
    private var wordQueryRange: NSRange?
    private var wordTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var wordGeneration = 0
    private var selectionGeneration = 0
    private var wordRects: [NSRect] = []
    private var selectionRects: [NSRect] = []
    private var layingOut = false
    private(set) var wordRanges: [NSRange] = []
    private(set) var selectionRanges: [NSRange] = []
    var semanticWordHighlights: ((Int) async -> [NSRange])?

    init(editor: EditorTextView) {
        self.editor = editor
    }

    deinit {
        wordTask?.cancel()
        selectionTask?.cancel()
    }

    func selectionChanged(occurrenceSession: Session? = nil) {
        self.occurrenceSession = occurrenceSession
        guard let input = input() else {
            reset()
            return
        }
        refreshWords(input)
        refreshSelection(input)
    }

    func contentChanged() {
        occurrenceSession = nil
        textSnapshot = nil
        clearWords()
        selectionRanges = []
        refreshSelection(input(), after: .milliseconds(300))
        layout()
    }

    func reset() {
        occurrenceSession = nil
        textSnapshot = nil
        clearWords()
        cancelSelectionQuery()
        selectionRanges = []
        layout()
    }

    func focusChanged(_ focused: Bool) {
        refreshWords(focused ? input() : nil)
    }

    func update(language: SyntaxLanguage) {
        guard self.language != language else { return }
        self.language = language
        clearWords()
        let selection = input()
        refreshWords(selection)
        refreshSelection(selection)
        layout()
    }

    func setSemanticWordSource(_ source: LanguageServer?) {
        guard semanticWordSource != source else { return }
        semanticWordSource = source
        clearWords()
        refreshWords(input())
        layout()
    }

    func updateFind(options: FindOptions, activeQuery: String?) {
        guard options != findOptions || activeQuery != activeFindQuery else { return }
        findOptions = options
        activeFindQuery = activeQuery
        refreshSelection(input())
    }

    private func input() -> OccurrenceSearch.Input? {
        guard let editor, !editor.hasMarkedText() else { return nil }
        let selections = editor.focusedSelectionGroups ?? editor.caretSelections.map { [$0] }
        guard let primary = selections.last?.first, primary.location != NSNotFound else { return nil }
        let text = textSnapshot ?? editor.string
        textSnapshot = text
        return OccurrenceSearch.Input(text: text, scopes: editor.focusRanges,
                                      selections: selections, activeEnd: editor.activeEnd(of: primary))
    }

    private func clearWords() {
        wordGeneration &+= 1
        wordTask?.cancel()
        wordTask = nil
        wordQueryRange = nil
        wordRanges = []
    }

    private func cancelSelectionQuery() {
        selectionGeneration &+= 1
        selectionTask?.cancel()
        selectionTask = nil
    }

    private func refreshWords(_ input: OccurrenceSearch.Input?) {
        guard editor?.hasBufferFocus == true, let input else {
            clearWords()
            layout()
            return
        }
        let language = self.language
        let provider = semanticWordSource == nil ? nil : semanticWordHighlights
        let queryRange = provider == nil ? input.wordRange(language: language) : input.symbolRange(language: language)
        guard let word = queryRange else {
            clearWords()
            layout()
            return
        }
        // Changing the selection within an identifier only changes the literal search.
        if word == wordQueryRange, wordTask != nil || !wordRanges.isEmpty { return }
        if wordRanges.contains(word) { return }

        let hadHighlights = !wordRanges.isEmpty
        clearWords()
        wordQueryRange = word
        if hadHighlights { layout() }
        let generation = wordGeneration
        if let provider {
            wordTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                let activeEnd = input.activeEnd ?? word.location
                let offset = NSLocationInRange(activeEnd, word) ? activeEnd : word.location
                let ranges = await provider(offset).filter { range in
                    range.length > 0 && (input.scopes?.contains {
                        $0.location <= range.location && range.upperBound <= $0.upperBound
                    } ?? true)
                }
                guard !Task.isCancelled else { return }
                self?.applyWords(Array(Set(ranges).sorted { $0.location < $1.location }.prefix(999)), generation: generation)
            }
            return
        }
        wordTask = Task.detached(priority: .userInitiated) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            let ranges = input.wordMatches(for: word, language: language)
            if !Task.isCancelled { await self?.applyWords(ranges, generation: generation) }
        }
    }

    private func refreshSelection(_ input: OccurrenceSearch.Input?, after delay: Duration = .zero) {
        cancelSelectionQuery()
        guard let input, let primary = input.selections.last, primary.count == 1,
              let selection = primary.first, selection.length > 0 else {
            selectionRanges = []
            layout()
            return
        }
        let generation = selectionGeneration
        let language = self.language
        let options = findOptions
        let activeQuery = activeFindQuery
        let session = occurrenceSession?.search
        selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            let ranges = input.selectionMatches(options: options, activeFindQuery: activeQuery, session: session, language: language)
            if !Task.isCancelled { await self?.applySelection(ranges, generation: generation) }
        }
    }

    private func applyWords(_ ranges: [NSRange], generation: Int) {
        guard generation == wordGeneration, editor?.hasBufferFocus == true else { return }
        wordTask = nil
        wordRanges = ranges
        layout()
    }

    private func applySelection(_ ranges: [NSRange], generation: Int) {
        guard generation == selectionGeneration else { return }
        selectionTask = nil
        selectionRanges = ranges
        layout()
    }

    func layout() {
        guard let editor, !layingOut else { return }
        layingOut = true
        defer { layingOut = false }
        setRects(words: editor.matchHighlightRects(for: wordRanges),
                 selections: editor.matchHighlightRects(for: selectionRanges), in: editor)
    }

    private func setRects(words: [NSRect], selections: [NSRect], in editor: EditorTextView) {
        guard wordRects != words || selectionRects != selections else { return }
        let previous = (wordRects + selectionRects).reduce(NSRect.null) { $0.union($1) }
        let next = (words + selections).reduce(NSRect.null) { $0.union($1) }
        wordRects = words
        selectionRects = selections
        if !previous.isNull { editor.setNeedsDisplay(previous) }
        if !next.isNull && next != previous { editor.setNeedsDisplay(next) }
    }

    func draw(in dirtyRect: NSRect) {
        if editor?.hasBufferFocus == true, !wordRects.isEmpty {
            NSColor.labelColor.withAlphaComponent(0.17).setFill()
            for rect in wordRects where rect.intersects(dirtyRect) { rect.intersection(dirtyRect).fill() }
        }
        if !selectionRects.isEmpty {
            NSColor.selectedTextBackgroundColor.withAlphaComponent(0.44).setFill()
            for rect in selectionRects where rect.intersects(dirtyRect) { rect.intersection(dirtyRect).fill() }
        }
    }
}
