import AppKit

@MainActor
enum LeanInlineOutputCheck {
    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { "Lean inline output: " + detail }
    }

    static func run(in document: DocumentWindow, source: String) async throws {
        let editor = document.editor
        let check = (source as NSString).range(of: "#check 42")
        let eval = (source as NSString).range(of: "#eval 2 + 3")
        if document.leanInfoview.model.isPresented { document.toggleLeanInfoview() }
        let deadline = ContinuousClock.now + .seconds(15)
        while !editor.leanInlineOutputs.contains(where: { $0.sourceLine == eval && $0.message == "5" }) {
            guard ContinuousClock.now < deadline else { throw Failure(detail: "wait for the current #eval result") }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard editor.leanInlineOutputs.contains(where: { $0.sourceLine == check && $0.message == "42 : Nat" }),
              !document.leanInfoview.model.isPresented, editor.string == source else {
            throw Failure(detail: "show both results outside the buffer with the Infoview closed")
        }
        document.window.layoutIfNeeded()
        editor.scrollRangeToVisible(eval)
        try checkPaint(on: eval, in: document)
        editor.increaseTextSize(nil)
        editor.setWordWrap(true)
        try checkPaint(on: eval, in: document)
        editor.setWordWrap(false)
        editor.resetTextSize(nil)

        editor.insertText("\n", replacementRange: NSRange(location: eval.location, length: 0))
        let shifted = NSRange(location: eval.location + 1, length: eval.length)
        guard editor.leanInlineOutputs.contains(where: { $0.sourceLine == shifted && $0.message == "5" }) else {
            throw Failure(detail: "carry a complete command and its output to the next line")
        }
        editor.insertText("4", replacementRange: NSRange(location: shifted.upperBound - 1, length: 1))
        guard !editor.leanInlineOutputs.contains(where: { $0.message == "5" }) else {
            throw Failure(detail: "remove the old result immediately when a command argument changes")
        }
        let updated = ContinuousClock.now + .seconds(15)
        while !editor.leanInlineOutputs.contains(where: { $0.sourceLine == shifted && $0.message == "6" }) {
            guard ContinuousClock.now < updated else { throw Failure(detail: "replace the result after unsaved editing") }
            try await Task.sleep(for: .milliseconds(25))
        }
        document.languageFeatures.perform(.stop)
        guard editor.leanInlineOutputs.isEmpty else { throw Failure(detail: "clear outputs on Stop LSP") }
    }

    private static func checkPaint(on sourceLine: NSRange, in document: DocumentWindow) throws {
        let editor = document.editor
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let row = editor.laidOutLineBounds(at: sourceLine.upperBound) else { throw Failure(detail: "lay out the command") }
        let gap = ("0000" as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
        let area = NSRect(x: row.maxX + gap, y: row.minY, width: gap, height: row.height)
        let hover = editor.diagnosticHover(at: NSPoint(x: area.minX + 2, y: row.midY))
        guard hover?.entries == [DiagnosticEntry(text: "5", severity: .information)],
              try LSPDiagnosticsCheck.hasPixels(in: [area], document: document, matching: {
                  $0.blueComponent > $0.redComponent + 0.25 && $0.greenComponent > $0.redComponent + 0.15
              }) else { throw Failure(detail: "draw the blue value beside its source and expose its full text") }
    }
}
