import AppKit

@MainActor
final class BracketNavigation {
    enum Command { case go, select }

    private weak var editor: EditorTextView?
    private var language = SyntaxLanguage.plainText
    private var scope: [NSRange]?
    private var model: BracketMatching?
    private var indexing: Task<Void, Never>?
    private var pending: (selections: [NSRange], commands: [Command])?
    private var highlightedPairs: [Int: BracketMatching.Pair] = [:]
    private var highlightExpiry: Task<Void, Never>?
    private var layingOutHighlights = false
    private(set) var highlightRanges: [NSRange] = []
    private(set) var highlightFrames: [NSRect] = []

#if EDIT_AGENT_CHECKS
    var beforeInstallIndexForCheck: (() async -> Void)?
#endif

    init(editor: EditorTextView) { self.editor = editor }

    deinit {
        indexing?.cancel()
        highlightExpiry?.cancel()
    }

    func setLanguage(_ language: SyntaxLanguage) {
        guard self.language != language else { return }
        self.language = language
        if let editor { editor.syntaxAnalysis.cancelIfChanged(to: editor.string, language: language) }
        reset()
        editor?.syntaxHighlighting?.displayBrackets([])
        editor?.requestLineRefresh()
    }

    func install(_ index: BracketMatching) {
        guard editor?.focusRanges == nil else { return }
        reset()
        scope = nil
        model = index
    }

    func reset() {
        invalidateIndex()
        clearHighlights()
    }

    private func invalidateIndex() {
        indexing?.cancel()
        indexing = nil
        model = nil
        pending = nil
    }

    func clearHighlights() {
        cancelHighlightExpiry()
        highlightedPairs.removeAll()
        highlightRanges = []
        setHighlightFrames([])
    }

    private func cancelHighlightExpiry() {
        highlightExpiry?.cancel()
        highlightExpiry = nil
    }

    func sourceDidEdit(_ changes: [EditorTextChange]) {
        invalidateIndex()
        guard !highlightedPairs.isEmpty else { return }
        let scopeAfterEdit = editor?.focusRanges
        guard !changes.isEmpty, (scope == nil) == (scopeAfterEdit == nil) else {
            clearHighlights()
            return
        }
        scope = scopeAfterEdit

        func rebaseDelimiter(_ range: NSRange) -> NSRange? {
            var offset = 0
            for change in changes {
                if change.range.upperBound <= range.location { offset += change.delta }
                else if change.range.location < range.upperBound { return nil }
                else { break }
            }
            return NSRange(location: range.location + offset, length: range.length)
        }

        func rebaseCaret(_ caret: Int) -> Int {
            var offset = 0
            for change in changes {
                if change.range.location > caret { break }
                if change.range.upperBound >= caret { return change.range.location + offset + change.replacementLength }
                offset += change.delta
            }
            return caret + offset
        }

        var rebased: [Int: BracketMatching.Pair] = [:]
        for (caret, pair) in highlightedPairs {
            guard let opening = rebaseDelimiter(pair.opening), let closing = rebaseDelimiter(pair.closing) else { continue }
            let position = rebaseCaret(caret)
            guard opening.location <= position, position <= closing.upperBound else { continue }
            if let scope, !scope.contains(where: { $0.location <= opening.location && closing.upperBound <= $0.upperBound }) {
                continue
            }
            rebased[position] = .init(opening: opening, closing: closing)
        }
        guard !rebased.isEmpty else {
            clearHighlights()
            return
        }
        highlightedPairs = rebased

        // The next index resolves lexical changes. Later edits cannot extend the deadline
        // for displaying the last complete result.
        if highlightExpiry == nil {
            highlightExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                self?.clearHighlights()
            }
        }
    }

    func refresh() {
        guard let editor else { return }
        updateScope(editor.focusRanges)
        // Pair colors belong to the source, including inactive windows and nonempty selections.
        if language != .plainText, editor.syntaxHighlighting != nil, model == nil,
           let length = editor.textStorage?.length, length > 0, length <= BracketMatching.colorizationLimit {
            indexText(in: editor, immediate: length <= 16 * 1_024)
        }
        let selections = selections(in: editor)
        guard editor.hasBufferFocus, !editor.hasMarkedText(), selections.count <= 100,
              selections.contains(where: { $0.length == 0 }) else {
            clearHighlights()
            return
        }
        let carets = selections.filter { $0.length == 0 }.map(\.location)
        if let model {
            highlightedPairs.removeAll(keepingCapacity: true)
            for caret in carets { highlightedPairs[caret] = model.pair(at: caret) }
        } else {
            let active = Set(carets)
            highlightedPairs = highlightedPairs.filter { active.contains($0.key) }
            if (editor.textStorage?.length ?? 0) > 0 { indexText(in: editor, immediate: false) }
        }
        var ranges: Set<NSRange> = []
        for pair in highlightedPairs.values {
            ranges.insert(pair.opening)
            ranges.insert(pair.closing)
        }
        highlightRanges = MultiCaretEditing.ordered(Array(ranges))
        layoutHighlights()
    }

    func layoutHighlights() {
        guard let editor, !layingOutHighlights else { return }
        layingOutHighlights = true
        defer { layingOutHighlights = false }
        setHighlightFrames(editor.highlightRects(for: highlightRanges))
    }

    func draw(in dirtyRect: NSRect) {
        guard editor?.hasBufferFocus == true, !highlightFrames.isEmpty else { return }
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSColor.labelColor.withAlphaComponent(0.45).setStroke()
        for frame in highlightFrames where frame.intersects(dirtyRect) {
            frame.fill()
            NSBezierPath(rect: frame.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    func run(_ command: Command) {
        guard let editor, editor.canNavigateBrackets else { return }
        updateScope(editor.focusRanges)
        if let model {
            apply(command, using: model, in: editor)
        } else {
            let selections = selections(in: editor)
            if pending?.selections == selections {
                pending?.commands.append(command)
            } else {
                pending = (selections, [command])
            }
            indexText(in: editor, immediate: true)
        }
    }

    func hasUnmatchedCloser(for opening: UInt16, at positions: [Int], in text: NSString) -> Bool {
        guard let editor else { return false }
        if let model, scope == editor.focusRanges {
            return positions.contains { model.hasUnmatchedCloser(for: opening, at: $0) }
        }
        // A small freshly loaded or edited buffer can answer before the background index arrives.
        guard text.length <= 4_096, let start = positions.min(), start < text.length,
              let closing = TypingDelimiters.closingBracket(for: opening, in: language),
              text.range(of: String(decoding: [closing], as: UTF16.self), options: .literal,
                         range: NSRange(start..<text.length)).location != NSNotFound else { return false }
        let source = editor.string
        let context: BracketSyntax.Context
        if language == .plainText {
            context = .empty
        } else {
            let deadline = ContinuousClock.now + .milliseconds(2)
            guard let tree = editor.syntaxAnalysis.treeForEdit(in: source, language: language,
                                                               length: text.length, deadline: deadline),
                  let brackets = tree.bracketContext(deadline: deadline) else { return false }
            context = brackets
        }
        let current = BracketMatching(text: source, language: language, context: context, scope: editor.focusRanges)
        return positions.contains { current.hasUnmatchedCloser(for: opening, at: $0) }
    }

    func openings(for closing: UInt16, at positions: [Int], in text: NSString) -> [Int: Int] {
        guard !positions.isEmpty, let editor else { return [:] }
        let deadline = ContinuousClock.now + .milliseconds(5)
        let current: BracketMatching
        if let model, scope == editor.focusRanges {
            current = model
        } else {
            // Ordinary typing invalidates the index. Analyze small buffers within the key's budget.
            guard text.length <= 16 * 1_024,
                  let context = SyntaxEngine.bracketContext(in: editor.string, language: language, deadline: deadline)
            else { return [:] }
            current = BracketMatching(text: editor.string, language: language, context: context, scope: editor.focusRanges)
        }
        var openings: [Int: Int] = [:]
        for position in positions.sorted() {
            if ContinuousClock.now >= deadline { break }
            openings[position] = current.opening(for: closing, at: position, deadline: deadline)
        }
        return openings
    }

    private func updateScope(_ ranges: [NSRange]?) {
        if scope != ranges {
            scope = ranges
            reset()
        }
    }

    private func indexText(in editor: EditorTextView, immediate: Bool) {
        guard indexing == nil else { return }
        let language = language
        let scope = scope
        indexing = Task { [weak self, weak editor] in
            if !immediate { try? await Task.sleep(for: .milliseconds(50)) }
            guard !Task.isCancelled, let analysis = editor?.syntaxAnalysis, let source = editor?.string else { return }
            let context: BracketSyntax.Context?
            if language == .plainText {
                context = .empty
            } else {
                let job = analysis.request(in: source, language: language)
                context = await job.value
            }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) {
                BracketMatching(text: Task.isCancelled ? "" : source, language: language, context: context,
                                scope: scope, colorization: .document)
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
#if EDIT_AGENT_CHECKS
            await self?.beforeInstallIndexForCheck?()
#endif
            guard !Task.isCancelled, let self, let editor else { return }
            self.indexing = nil
            guard editor.string == source, editor.focusRanges == scope else {
                self.pending = nil
                editor.requestLineRefresh()
                return
            }
            self.model = result
            editor.syntaxHighlighting?.displayBrackets(result.colors)
            self.cancelHighlightExpiry()
            let pending = self.pending
            self.pending = nil
            if let pending, pending.selections == self.selections(in: editor),
               editor.window?.firstResponder === editor, editor.canNavigateBrackets {
                for command in pending.commands { self.apply(command, using: result, in: editor) }
            }
            editor.requestLineRefresh()
        }
    }

    private func selections(in editor: EditorTextView) -> [NSRange] {
        if let scope = editor.focusRanges { return editor.focusedSelections(in: scope).map(\.extent) }
        return editor.caretSelections
    }

    private func apply(_ command: Command, using model: BracketMatching, in editor: EditorTextView) {
        let results = selections(in: editor).compactMap { range -> FocusNavigationSelection? in
            switch command {
            case .go:
                let target = model.jump(from: range.location)
                return FocusNavigationSelection(anchor: target, head: target)
            case .select:
                guard let result = model.selection(from: range.location) else { return nil }
                return FocusNavigationSelection(anchor: result.anchor, head: result.head)
            }
        }
        guard let primary = results.last else { return }
        if let scope = editor.focusRanges {
            editor.setFocusedSelections(results, in: scope)
        } else {
            let ranges = results.map(\.extent)
            var navigation: [NSRange: NSTextSelection] = [:]
            if let manager = editor.textLayoutManager {
                for range in MultiCaretEditing.merged(ranges) {
                    guard let direction = results.last(where: {
                        range.location <= $0.extent.location && $0.extent.upperBound <= range.upperBound
                    }),
                          let textRange = editor.textRange(range, in: manager) else { continue }
                    navigation[range] = NSTextSelection(range: textRange,
                        affinity: direction.head < direction.anchor ? .upstream : .downstream, granularity: .character)
                }
            }
            editor.setCaretSelections(ranges, navigation: navigation,
                                      primaryAffinity: primary.head < primary.anchor ? .upstream : .downstream)
        }
        editor.scrollRangeToVisible(NSRange(location: primary.head, length: 0))
    }

    private func setHighlightFrames(_ frames: [NSRect]) {
        guard frames != highlightFrames else { return }
        let redraw = highlightFrames + frames
        highlightFrames = frames
        guard let editor else { return }
        for frame in redraw { editor.setNeedsDisplay(frame.intersection(editor.visibleRect)) }
    }
}

extension EditorTextView {
    var canNavigateBrackets: Bool { isSelectable && !hasMarkedText() && (textStorage?.length ?? 0) > 0 }

    @objc func goToBracket(_ sender: Any?) { bracketNavigation.run(.go) }
    @objc func selectToBracket(_ sender: Any?) { bracketNavigation.run(.select) }

    func highlightRects(for ranges: [NSRange]) -> [NSRect] {
        textSegmentRects(for: ranges, type: .standard)
    }

    // A TextKit viewport contains complete paragraphs, even when most of a long line is offscreen.
    // A group's native segments enclose its matches, including disjoint runs in bidirectional text.
    func matchHighlightRects(for ranges: [NSRange]) -> [NSRect] {
        guard ranges.count > 1 else { return highlightRects(for: ranges) }
        let visible = visibleRect
        let prepared = preparedContentRect
        let paint = prepared.intersects(visible) ? prepared.union(visible) : visible
        guard !paint.isEmpty, bounds.width > paint.width else { return highlightRects(for: ranges) }
        var result: [NSRect] = []
        func collect(_ matches: ArraySlice<NSRange>) {
            guard let first = matches.first else { return }
            let end = matches.reduce(first.upperBound) { max($0, $1.upperBound) }
            let span = NSRange(location: first.location, length: end - first.location)
            let segments = highlightRects(for: [span])
            guard segments.contains(where: { $0.maxX > paint.minX && $0.minX < paint.maxX }) else { return }
            if matches.count == 1 {
                result.append(contentsOf: segments)
            } else if segments.allSatisfy({ $0.minX >= paint.minX && $0.maxX <= paint.maxX }) {
                result.append(contentsOf: highlightRects(for: Array(matches)))
            } else {
                let middle = matches.startIndex + matches.count / 2
                collect(matches[..<middle])
                collect(matches[middle...])
            }
        }
        collect(ranges[...])
        return result
    }

    func textSegmentRects(for ranges: [NSRange], type: NSTextLayoutManager.SegmentType) -> [NSRect] {
        guard !ranges.isEmpty, let manager = textLayoutManager,
              let viewport = manager.textViewportLayoutController.viewportRange else { return [] }
        let visible = charRange(viewport, in: manager)
        let origin = textContainerOrigin
        var frames: [NSRect] = []
        for range in ranges {
            let intersection = NSIntersectionRange(visible, range)
            guard intersection.length > 0, let segment = textRange(intersection, in: manager) else { continue }
            manager.enumerateTextSegments(in: segment, type: type, options: .rangeNotRequired) { _, frame, _, _ in
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                if !rect.isEmpty && rect != frames.last { frames.append(rect) }
                return true
            }
        }
        return frames
    }
}
