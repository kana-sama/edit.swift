import AppKit

/// A workspace result can be read and displayed without replacing the editable buffer.
@MainActor
final class ControlSymbolPreview {
    let url: URL
    let scroll: NSScrollView
    let editor: EditorTextView
    let source: Source
    private var syntax: SyntaxHighlighting?

    struct Source: Sendable {
        let text: String
        let index: LSPTextIndex

        init(_ text: String) {
            self.text = text
            index = LSPTextIndex(text)
        }

        func selection(_ location: LSPRange, named name: String) -> NSRange? {
            guard let range = index.nsRange(location, clampingColumns: false) else { return nil }
            let source = text as NSString
            if range.length > 0 {
                // WorkspaceSymbol may describe the declaration instead of just its identifier.
                let named = source.range(of: name, options: .literal, range: range)
                return named.location == NSNotFound ? range : named
            }
            let nameRange = NSRange(location: range.location, length: name.utf16.count)
            if nameRange.upperBound <= source.length, source.substring(with: nameRange) == name { return nameRange }
            return index.diagnosticDisplayRange(range, on: location.start.line)
        }
    }

    init(url: URL, source: Source, in document: DocumentWindow, app: Edit, prepared: SyntaxSnapshot?) {
        self.url = url
        self.source = source
        (scroll, editor) = EditorTextView.scrollingEditor(in: document.scrollView.frame)
        editor.setFontSize(document.editor.sourceFaces.regular.pointSize, preservingViewport: false)
        editor.setWordWrap(app.fileWordWrap.isEnabled(for: url))
        let language = app.syntaxOverrides.language(for: url) ?? SyntaxLanguage.detected(at: url)
        editor.syntaxLanguage = language
        editor.setIndentation(Indentation.detect(in: source.text as NSString, language: language), preservingViewport: false)
        editor.isEditable = false
        editor.allowsUndo = false
        editor.string = source.text
        if app.workspaceHighlighting.isEnabled(.treeSitter, in: document.folderURL), language != .plainText {
            let highlighting = SyntaxHighlighting(editor: editor)
            if let prepared { highlighting.install(prepared) }
            else { highlighting.update(language: language, immediate: true, treeSitter: true, session: nil) }
            syntax = highlighting
        }
    }

    func reveal(_ range: NSRange) {
        editor.setCaretSelections([range], record: false)
        editor.revealNavigationSelection(range)
    }
}
