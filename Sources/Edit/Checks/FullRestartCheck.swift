import AppKit
import Darwin
import EditHost

@MainActor
enum FullRestartCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?

        init(_ message: String) {
            errorDescription = message
        }
    }

    static func run(in app: Edit, initial: DocumentWindow, store: SessionStore, restoring: Bool) async throws {
        let root = store.url.deletingLastPathComponent()
        let bundle = root.appending(path: "Edit Agent.app", directoryHint: .isDirectory)
        guard Bundle.main.bundleIdentifier == "dev.edit-swift.Edit.agent",
              bundle.resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath(),
              !NSApp.isActive, let screen = NSScreen.main?.visibleFrame else {
            throw Failure("Expected the hidden full restart fixture and a display")
        }
        TerminalPanel.shellForCheck = "/bin/zsh"
        TerminalPanel.environmentForCheck = ["HOME": root.path, "ZDOTDIR": root.path, "PATH": "/usr/bin:/bin"]
        let directory = root.appending(path: "Command directory")
        let runs = directory.appending(path: "runs")
        let pidFile = root.appending(path: "original-pid")
        let file = FileBuffer.canonicalURL(root).appending(path: "Notes.txt")
        let first = CGRect(x: screen.minX + 20, y: screen.minY + 40, width: 630, height: 400)
        let second = CGRect(x: screen.minX + 95, y: screen.minY + 70, width: 710, height: 460)
        let selection = NSRange(location: 2, length: 4)
        if restoring {
            let originalPID = try String(contentsOf: pidFile, encoding: .utf8)
            initial.window.close()
            await app.restoreStartupSession(from: app.readStartupSession(from: store))
            let windows = app.documents
            let commandRestarted = try await waitForShell {
                guard let text = try? String(contentsOf: runs, encoding: .utf8) else { return false }
                let pids = text.split(separator: "\n").compactMap { pid_t($0) }
                return pids.count == 2 && pids[0] != pids[1] && windows.last?.terminalProcessIDs == [pids[1]]
            }
            let restored = originalPID != String(getpid()) && windows.map(\.window.frame) == [first, first, second]
                && windows[0].window.tabGroup?.windows == [windows[1].window, windows[0].window]
                && windows[0].window.tabGroup?.selectedWindow === windows[0].window
                && windows[1].editor.string == "First tab"
                && windows[2].window.tabAccessory == nil
                && windows.first?.fileURL == file && windows.first?.editor.string == "Saved on restart\n"
                && windows.first?.editor.selectedRange() == selection
                && windows.last?.editor.string == "Untitled draft" && windows.last?.window.isDocumentEdited == true
                && !NSApp.isActive && windows.allSatisfy { !$0.window.isVisible }
            let report = restored && commandRestarted
                ? "Restarted in a new process with two tabs, a separate window, selection, draft and the running terminal command.\n"
                : "Full restart failed. Restored windows: \(restored). Ran the command in the new shell: \(commandRestarted).\n"
            try report.write(to: root.appending(path: "full-restart-result"), atomically: true, encoding: .utf8)
            return
        }

        try String(getpid()).write(to: pidFile, atomically: true, encoding: .utf8)
        try Data().write(to: file)
        guard await app.openFiles([file], in: initial) else { throw Failure("Open the full restart fixture") }
        initial.editor.insertText("Saved on restart\n", replacementRange: .init(location: 0, length: 0))
        initial.editor.setSelectedRange(selection)
        initial.window.setFrame(first, display: false)
        let tab = app.makeDocument()
        tab.editor.insertText("First tab", replacementRange: .init(location: 0, length: 0))
        tab.window.setFrame(first, display: false)
        let draft = app.makeDocument()
        draft.editor.insertText("Untitled draft", replacementRange: .init(location: 0, length: 0))
        draft.window.setFrame(second, display: false)

        // A directory at the session path prevents the atomic save.
        try FileManager.default.createDirectory(at: store.url, withIntermediateDirectories: false)
        try await runRestart()
        guard !app.isQuitting, initial.editor.isEditable, draft.editor.isEditable else {
            throw Failure("Continue editing when a full restart cannot save the session")
        }
        try FileManager.default.removeItem(at: store.url)

        let incomplete = root.appending(path: "Incomplete.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: false)
        try swap(incomplete, with: bundle)
        do {
            try await runRestart()
        } catch {
            try swap(incomplete, with: bundle)
            throw error
        }
        try swap(incomplete, with: bundle)
        guard !app.isQuitting, initial.editor.isEditable, draft.editor.isEditable,
              try store.read()?.documents.last?.draft == "Untitled draft", !NSApp.isActive else {
            throw Failure("Keep the windows, editable buffers and draft when launching fails")
        }
        // Simulate a running host older than the signed bundle at the launch path.
        let loader = EditorRuntimeLoader.shared
        var originalHost = loader.buildInfo
        originalHost["EditHostVersion"] = "older-host"
        loader.install(app, buildInfo: originalHost)
        var choices: [String] = []
        app.confirmRestartForCheck = { alert in
            choices = alert.buttons.map(\.title)
            return .alertSecondButtonReturn
        }
        await app.replaceEditorRuntime()
        guard choices == ["Restart Edit", "Cancel"], app.canRunEditorActions,
              initial.editor.isEditable, draft.editor.isEditable, !initial.window.isVisible, !draft.window.isVisible else {
            throw Failure("Offer Restart Edit and keep both editors usable after Cancel")
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        draft.showTerminal()
        guard let terminal = draft.window.firstResponder as? TerminalSessionView,
              let pane = PanelFrameView.containing(terminal)?.body as? TerminalPane,
              try await waitForShell({ terminal.promptDirectory != nil }) else {
            throw Failure("Open a terminal at its first shell prompt")
        }
        let option = pane.resumeCommandMenuItem()
        guard let toggle = option.action, NSApp.sendAction(toggle, to: option.target, from: option) else {
            throw Failure("Enable command restart in the draft's terminal frame")
        }
        terminal.send(txt: #"cd "$HOME/Command directory""# + "\r")
        guard try await waitForShell({ terminal.promptDirectory.map(WorktreeFileOperations.path) == WorktreeFileOperations.path(directory) }) else {
            throw Failure("Enter the command's starting directory before restarting Edit")
        }
        // A relative path proves replay starts where the user submitted the entire command.
        let command = #"echo "$$" >> runs; cd ..; /bin/sleep 45"#
        terminal.send(txt: command + "\r")
        guard try await waitForShell({ pane.snapshot(includingHistory: false).commandToResume?.line == command &&
                  (try? String(contentsOf: runs, encoding: .utf8)) == "\(terminal.process.shellPid)\n" }) else {
            throw Failure("Record one active compound command before quitting the original process")
        }

        // Tab order differs from document creation order. The terminal stays separate.
        tab.window.addTabbedWindow(initial.window, ordered: .above)
        tab.window.tabGroup?.selectedWindow = initial.window
        app.confirmRestartForCheck = { _ in .alertFirstButtonReturn }
        await app.replaceEditorRuntime()
        try await Task.sleep(for: .seconds(8))
        throw Failure("Restart Edit in the hot swap alert did not launch the replacement")
    }

    private static func waitForShell(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    private static func swap(_ first: URL, with second: URL) throws {
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("Swap the staged bundle with the launch path")
        }
    }

    private static func runRestart() async throws {
        // Deliver the action outside the main dispatch queue so AppKit's nested
        // termination run loop can complete the asynchronous session save.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    guard let menu = NSApp.mainMenu?.items.first?.submenu,
                          let item = menu.item(withTitle: "Restart Edit") else {
                        continuation.resume(throwing: Failure("Find Restart Edit in the application menu"))
                        return
                    }
                    menu.performActionForItem(at: menu.index(of: item))
                    continuation.resume()
                }
            }
        }
    }
}
