import AppKit
import Darwin

@MainActor
enum RestartCheck {
    // AppKit runs a nested event loop during termination. Deliver actions as events,
    // outside the main dispatch queue that also runs the asynchronous session save.
    static func send(_ action: @escaping @MainActor () -> Void) async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform {
                MainActor.assumeIsolated { action() }
                continuation.resume()
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func run(in app: Edit, initial: DocumentWindow, store: SessionStore, restoring: Bool) async throws {
        let root = store.url.deletingLastPathComponent()
        let bundle = root.appending(path: "Edit Agent.app", directoryHint: .isDirectory)
        guard Bundle.main.bundleIdentifier == "dev.edit-swift.Edit.agent",
              bundle.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath(),
              !NSApp.isActive else { throw Failure("Expected the disposable restart fixture") }
        let folder = FileBuffer.canonicalURL(root).appending(path: "Project", directoryHint: .isDirectory)
        let file = folder.appending(path: "Notes.txt")
        guard let screen = NSScreen.main?.visibleFrame else { throw Failure("Find the main display") }
        let first = CGRect(x: screen.minX + 20, y: screen.minY + 40, width: 630, height: 400)
        let second = CGRect(x: screen.minX + 95, y: screen.minY + 70, width: 710, height: 460)
        let selection = NSRange(location: 2, length: 4)
        if restoring {
            initial.window.close()
            await app.restoreStartupSession(from: app.readStartupSession(from: store))
            let windows = app.documents
            var failures: [String] = []
            if Bundle.main.infoDictionary?["EditCommitID"] as? String != "updated" { failures.append("build") }
            if windows.map(\.window.frame) != [first, second] { failures.append("frames \(windows.map(\.window.frame))") }
            if windows.first?.fileURL != FileBuffer.canonicalURL(file) { failures.append("file") }
            if windows.first?.editor.string != "Saved on restart\n" { failures.append("autosave") }
            if windows.first?.folderURL?.path != folder.path { failures.append("project folder") }
            if windows.first?.editor.selectedRange() != selection { failures.append("selection") }
            if windows.last?.editor.string != "Untitled draft" || windows.last?.window.isDocumentEdited != true {
                failures.append("draft")
            }
            if NSApp.isActive || windows.contains(where: \.window.isVisible) { failures.append("quiet launch") }
            let result = failures.isEmpty ? "Restart passed with the updated build and two restored windows.\n"
                : "Restart failed for \(failures.joined(separator: ", ")).\n"
            try result.write(to: root.appending(path: "restored"), atomically: true, encoding: .utf8)
            return
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: file)
        guard await app.openFiles([folder, file], in: initial), initial.folderURL?.path == folder.path else {
            throw Failure("Open restart fixture in its project")
        }
        initial.editor.insertText("Saved on restart\n", replacementRange: .init(location: 0, length: 0))
        initial.editor.setSelectedRange(selection)
        initial.window.setFrame(first, display: false)
        let draft = app.makeDocument()
        draft.editor.insertText("Untitled draft", replacementRange: .init(location: 0, length: 0))
        draft.window.setFrame(second, display: false)

        // A directory at the session path makes the atomic rename fail.
        try FileManager.default.createDirectory(at: store.url, withIntermediateDirectories: false)
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let restart = menu.item(withTitle: "Restart Edit") else { throw Failure("Find Restart Edit") }
        await send { menu.performActionForItem(at: menu.index(of: restart)) }
        guard initial.editor.isEditable, draft.editor.isEditable, draft.editor.string == "Untitled draft",
              try String(contentsOf: file, encoding: .utf8) == "Saved on restart\n" else {
            throw Failure("Recover after the blocked session write")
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
        await send { menu.performActionForItem(at: menu.index(of: restart)) }
        guard !app.isQuitting, initial.editor.isEditable, draft.editor.isEditable,
              try store.read()?.documents.last?.draft == "Untitled draft" else {
            throw Failure("Keep both editors usable when the replacement cannot launch")
        }
        try swap(root.appending(path: "Update.app"))
        try await ControlPanel(app: app).checkRestart(in: draft)
        throw Failure("Restart did not terminate the original process")
    }
}
