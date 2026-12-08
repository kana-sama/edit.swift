import AppKit
import Darwin
import EditHost
import SwiftTerm
import WebKit

@MainActor
enum RestartCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func run(in app: Edit, initial: DocumentWindow, store: SessionStore) async throws {
        let loader = EditorRuntimeLoader.shared
        let root = store.url.deletingLastPathComponent()
        let bundle = root.appending(path: "Edit Agent.app", directoryHint: .isDirectory)
        guard Bundle.main.bundleIdentifier == "dev.edit-swift.Edit.agent",
              bundle.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath(),
              !NSApp.isActive, let screen = NSScreen.main?.visibleFrame else {
            throw Failure("Expected the hidden restart fixture and a display")
        }
        let folder = FileBuffer.canonicalURL(root).appending(path: "Project", directoryHint: .isDirectory)
        let file = folder.appending(path: "Notes.txt")
        let first = CGRect(x: screen.minX + 20, y: screen.minY + 40, width: 630, height: 400)
        let second = CGRect(x: screen.minX + 95, y: screen.minY + 70, width: 710, height: 460)
        let selection = NSRange(location: 2, length: 4)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: file)
        guard await app.openFiles([folder, file], in: initial), initial.folderURL?.path == folder.path else {
            throw Failure("Open the restart fixture in its project")
        }
        initial.editor.insertText("Saved on restart\n", replacementRange: .init(location: 0, length: 0))
        initial.editor.setSelectedRange(selection)
        initial.window.setFrame(first, display: false)
        let draft = app.makeDocument()
        draft.editor.insertText("Untitled draft", replacementRange: .init(location: 0, length: 0))
        draft.window.setFrame(second, display: false)
        let article = folder.appending(path: "Preview.md")
        try "# Ready article\n".write(to: article, atomically: true, encoding: .utf8)
        let markdown = app.makeDocument()
        guard await app.openFiles([article], in: markdown) else { throw Failure("Open a Markdown preview") }
        markdown.setMarkdownPreview(true, focus: true)
        guard let preview = markdown.markdownPreviewForCheck else { throw Failure("Find the original Markdown view") }
        try await preview.waitForPreparedFrame { true }
        let previewWindow = markdown.window
        let previewTitle = previewWindow.title

        let namedWindow = initial.window
        let draftWindow = draft.window
        TerminalPanel.shellForCheck = "/bin/zsh"
        defer { TerminalPanel.shellForCheck = nil }
        initial.showTerminal()
        guard let terminal = initial.runtimeWindow().terminals.values.first else { throw Failure("Open a real PTY") }
        try await wait("Start the terminal shell") { terminal.process.running }
        let process = terminal.process.shellPid
        let descriptor = terminal.process.childfd
        func send(_ command: String) {
            terminal.send(source: terminal, data: Array(command.utf8)[...])
        }
        func hasOutput(_ text: String) -> Bool {
            terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 128))?.rows.contains {
                $0.text.trimmingCharacters(in: .whitespaces) == text
            } == true
        }
        send("trap 'exit 0' TERM; printf 'before-%s\\n' update\n")
        try await wait("Read output before updating") { hasOutput("before-update") }
        let title = namedWindow.title
        guard title.contains("Notes.txt"), namedWindow.frame == first, draftWindow.frame == second, terminal.window === namedWindow else {
            throw Failure("Establish fixture geometry and terminal before updating (\(title), \(namedWindow.frame), \(draftWindow.frame))")
        }

        let previous = loader.buildInfo["EditCoreModule"] as? String
        try FileManager.default.createDirectory(at: store.url, withIntermediateDirectories: false)
        await app.replaceEditorRuntime()
        guard loader.current === app, initial.editor.isEditable, draft.editor.isEditable,
              try String(contentsOf: file, encoding: .utf8) == "Saved on restart\n" else {
            throw Failure("Keep the original editors after the session write fails")
        }
        try FileManager.default.removeItem(at: store.url)

        func swap(_ staging: URL) throws {
            guard renamex_np(staging.path, bundle.path, UInt32(RENAME_SWAP)) == 0 else {
                throw Failure("Swap the staged update into place")
            }
        }
        let empty = root.appending(path: "Incomplete.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        try swap(empty)
        await app.replaceEditorRuntime()
        guard loader.current === app, initial.editor.isEditable, draft.editor.isEditable else {
            throw Failure("Keep the original editors after loading fails")
        }
        try swap(root.appending(path: "Update.app"))
        var release: CheckedContinuation<Void, Never>?
        app.beforeCommitRuntimeForCheck = {
            await withCheckedContinuation { release = $0 }
        }
        try await ControlPanel(app: app).checkRestart(in: draft)
        do {
            try await wait("Hold the update before installing it") { release != nil }
            guard namedWindow.title == title, initial.editor.string == "Saved on restart\n",
                  namedWindow.frame == first, draftWindow.frame == second,
                  terminal.window === namedWindow, terminal.process.shellPid == process,
                  preview.window === previewWindow, previewWindow.title == previewTitle else {
                throw Failure("Held update changed title, content, frame or terminal (\(namedWindow.title), \(namedWindow.frame), \(draftWindow.frame))")
            }
        } catch {
            release?.resume()
            throw error
        }
        release?.resume()
        try await wait("Switch to the installed editor module") { loader.current !== app }
        let newModule = loader.buildInfo["EditCoreModule"] as? String
        guard let newModule, newModule != previous, NSApp.delegate != nil, !NSApp.isActive,
              namedWindow.frame == first, draftWindow.frame == second, namedWindow.title == title,
              let reopened = textView(namedWindow.contentView, with: "Saved on restart\n"),
              reopened !== initial.editor, reopened.selectedRange() == selection,
              let reopenedDraft = textView(draftWindow.contentView, with: "Untitled draft"),
              reopenedDraft !== draft.editor, draftWindow.isDocumentEdited,
              terminal.window === namedWindow, namedWindow.firstResponder === terminal,
              terminal.process.shellPid == process, terminal.process.childfd == descriptor,
              hasOutput("before-update") else {
            throw Failure("Restore both windows and keep the same shell, PTY, selection and transcript (\(namedWindow.title), \(namedWindow.frame), \(draftWindow.frame), terminal attached: \(terminal.window === namedWindow), shell: \(terminal.process.shellPid))")
        }
        send("printf 'after-%s\\n' update\n")
        try await wait("Read new output from the same shell") { hasOutput("after-update") }
        try await wait("Present the new Markdown frame") { preview.window == nil }
        guard previewWindow.title == previewTitle, let webView = webView(previewWindow.contentView),
              try await webView.evaluateJavaScript("document.body.innerText.includes('Ready article')") as? Bool == true else {
            throw Failure("Restore the rendered article in the same window")
        }
        namedWindow.close()
        draftWindow.close()
        previewWindow.close()
        guard terminal.isPermanentlyClosed else { throw Failure("Close the adopted terminal with its window") }
        try await wait("Stop the shell on ordinary window close") { !terminal.process.running }
        print("Restart passed with a new Swift module, the same windows, rendered Markdown and the same live shell.")
    }

    private static func textView(_ view: NSView?, with text: String) -> NSTextView? {
        guard let view else { return nil }
        if let editor = view as? NSTextView, editor.string == text { return editor }
        return view.subviews.lazy.compactMap { textView($0, with: text) }.first
    }

    private static func webView(_ view: NSView?) -> WKWebView? {
        guard let view else { return nil }
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap { webView($0) }.first
    }

    private static func wait(_ detail: String, for condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while !condition() {
            guard clock.now < deadline else { throw Failure(detail) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
