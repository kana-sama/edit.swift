import AppKit

@MainActor
enum OccurrenceCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ detail: String) { errorDescription = "Occurrence highlights: \(detail)" }
    }

    static func run(in app: Edit) async throws {
        try await checkFocusedWords()
        let document = app.makeDocument()
        defer { document.window.close() }
        let editor = document.editor
        let source = "foo foo Foo food foo_bar\nf.o fxo f.o"
        let state = editor.occurrenceHighlighting
        editor.string = source
        editor.didChangeText()
        document.window.layoutIfNeeded()
        editor.setCaretSelections(ranges([0]))
        try await waitFor("selected-text highlights using Edit's Find defaults in an inactive window") {
            state.wordRanges.isEmpty && state.selectionRanges == ranges([4, 12, 17])
        }
        document.findSettings.options.caseSensitive = false
        try await waitFor("selected text using Match Case off") { state.selectionRanges == ranges([4, 8, 12, 17]) }
        document.findSettings.options.wholeWord = true
        try await waitFor("selected text using Whole Word") { state.selectionRanges == ranges([4, 8]) }

        document.performFind(.findInSidebar)
        document.findSettings.query = "foo"
        try await waitFor("the active literal Find query to take precedence") { state.selectionRanges.isEmpty }
        document.toggleSidebarFocus(.scratches)
        try await waitFor("selection matches when Find is no longer visible") { state.selectionRanges == ranges([4, 8]) }
        document.performFind(.toggleSidebar)
        document.findSettings.options.wholeWord = false
        document.findSettings.options.regularExpression = true
        let literal = (source as NSString).range(of: "f.o")
        let lastLiteral = (source as NSString).range(of: "f.o", options: .backwards)
        editor.setCaretSelections([literal])
        try await waitFor("literal matches while Regex is enabled") {
            state.selectionRanges == [lastLiteral] && state.wordRanges.isEmpty
        }

        editor.setCaretSelections(ranges([0, 4]))
        try await waitFor("same-string multicaret selects exclude both active ranges") {
            state.selectionRanges == ranges([8, 12, 17])
        }
        editor.setCaretSelections([NSRange(location: 0, length: 3), NSRange(location: 13, length: 3)])
        try await waitFor("different selections suppress literal matching") { state.selectionRanges.isEmpty }
    }

    private static func checkFocusedWords() async throws {
        let bounds = NSRect(x: 0, y: 0, width: 400, height: 220)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        window.contentView = scroll
        defer { window.close() }
        window.makeFirstResponder(editor)
        let state = editor.occurrenceHighlighting
        editor.string = "foo foo Foo food foo_bar"
        editor.didChangeText()
        window.layoutIfNeeded()

        editor.setCaretSelections([NSRange(location: 1, length: 0)])
        try await waitFor("the whole words beside a single caret") {
            state.wordRanges == ranges([0, 4]) && state.selectionRanges.isEmpty
        }
        editor.setCaretSelections(ranges([0]))
        guard state.wordRanges == ranges([0, 4]) else {
            throw Failure("Selecting within the current word must keep its highlights on the first frame.")
        }
        try await waitFor("both word and selected-text highlights in a focused editor") {
            state.wordRanges == ranges([0, 4]) && state.selectionRanges == ranges([4, 12, 17])
        }
        window.makeFirstResponder(nil)
        guard state.wordRanges.isEmpty, editor.selectedRange() == ranges([0])[0],
              state.selectionRanges == ranges([4, 12, 17]) else {
            throw Failure("Leaving the editor must clear word highlights and retain the selection and its matches.")
        }
        window.makeFirstResponder(editor)
        editor.setCaretSelections([NSRange(location: 1, length: 0)])
        try await waitFor("word highlighting resumes on editor focus") { state.wordRanges == ranges([0, 4]) }
        window.simulatedKeyStatus = false
        editor.setCaretSelections([NSRange(location: 5, length: 0)])
        try await Task.sleep(for: .milliseconds(90))
        guard state.wordRanges.isEmpty else { throw Failure("A background selection brought back word highlights.") }
        window.simulatedKeyStatus = true
        try await waitFor("word highlighting resumes when the editor window becomes key") { state.wordRanges == ranges([0, 4]) }
        try checkNativeDrawing(in: window, editor: editor, clip: scroll.contentView)
        editor.insertText("x", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(90))
        guard state.wordRanges.isEmpty, state.selectionRanges.isEmpty, !window.isVisible,
              !NSApplication.shared.isActive else {
            throw Failure("Typing left stale matches or activated the verification window.")
        }

        let row = "foo ...\n"
        editor.string = String(repeating: row, count: 240)
        editor.didChangeText()
        editor.setCaretSelections([NSRange(location: 1, length: 0)])
        try await waitFor("whole-word matches throughout the scrolling fixture") { state.wordRanges.count == 240 }
        for index in [200, 4] {
            let match = NSRange(location: index * row.utf16.count, length: 3)
            editor.scrollRangeToVisible(match)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            guard let rect = editor.highlightRects(for: [match]).first else { throw Failure("Lay out the scrolled word.") }
            func pixel(at x: CGFloat) -> NSColor? {
                let sample = NSRect(x: x, y: ceil(rect.minY) + 1, width: 1, height: 1)
                guard let bitmap = editor.bitmapImageRepForCachingDisplay(in: sample) else { return nil }
                editor.cacheDisplay(in: sample, to: bitmap)
                return bitmap.colorAt(x: 0, y: 0)
            }
            guard let marked = pixel(at: rect.minX + 1), let plain = pixel(at: rect.maxX + 1), marked != plain else {
                throw Failure("Missing word background in the first scroll frame on line \(index).")
            }
        }
    }

    private static func checkNativeDrawing(in window: NSWindow, editor: EditorTextView, clip: NSClipView) throws {
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        editor.occurrenceHighlighting.layout()
        guard let marked = clip.bitmapImageRepForCachingDisplay(in: clip.bounds),
              let cleared = clip.bitmapImageRepForCachingDisplay(in: clip.bounds) else {
            throw Failure("Could not capture the quiet editor.")
        }
        clip.cacheDisplay(in: clip.bounds, to: marked)
        editor.occurrenceHighlighting.reset()
        clip.cacheDisplay(in: clip.bounds, to: cleared)
        guard marked.tiffRepresentation != cleared.tiffRepresentation else {
            throw Failure("Word highlights did not change the rendered viewport.")
        }
        editor.occurrenceHighlighting.selectionChanged()
    }

    private static func ranges(_ starts: [Int]) -> [NSRange] {
        starts.map { NSRange(location: $0, length: 3) }
    }

    private static func waitFor(_ detail: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out checking \(detail).") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
