import AppKit

@MainActor
enum LeanInfoviewCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ detail: String) { errorDescription = "Lean Infoview check: " + detail }
    }

    static func run(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void) async throws {
        let root = FileBuffer.canonicalURL(FileManager.default.temporaryDirectory.appending(path: "Lean Infoview"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? FileManager.default.removeItem(at: root)
        }
        try await checkUnicode(in: document)
        let proof = root.appending(path: "Proof.lean")
        let plain = root.appending(path: "Notes.txt")
        let source = """
        theorem swap (p q : Prop) (h : p ∧ q) : q ∧ p := by
          constructor
          · exact h.right
          · exact h.left

        #check And.intro
        """
        try source.write(to: proof, atomically: true, encoding: .utf8)
        try "Notes".write(to: plain, atomically: true, encoding: .utf8)
        document.window.setContentSize(NSSize(width: 980, height: 570))
        guard try await app.openFile(proof, in: document) === document else { throw Failure("open a standalone Lean proof") }
        let editor = document.editor
        let model = document.leanInfoview.model
        let tactic = (source as NSString).range(of: "exact h.right")
        editor.setSelectedRange(NSRange(location: tactic.location, length: 0))
        func showsGoal(_ goal: String) -> Bool {
            guard case let .result(_, goals, _, _, _) = model.state else { return false }
            return goals?.contains { $0.contains(goal) } == true
        }
        try await wait("automatically show the hypotheses and target at the caret") {
            document.isPanelVisible(.right) && showsGoal("⊢ q")
        }
        guard document.window.firstResponder === editor else { throw Failure("preserve typing focus on automatic open") }
        try capture(document.window)

        let previous = model.state
        let (held, resume) = AsyncStream<Void>.makeStream()
        var pending = false
        document.leanInfoview.beforeDisplayForCheck = {
            pending = true
            for await _ in held { break }
        }
        defer {
            resume.finish()
            document.leanInfoview.beforeDisplayForCheck = nil
        }
        let lastTactic = (source as NSString).range(of: "exact h.left")
        editor.setSelectedRange(NSRange(location: lastTactic.location, length: 0))
        guard model.state == previous && !model.locationsCurrent else { throw Failure("keep the last goal and location together") }
        try await wait("receive and hold the new goal") { pending }
        try await wait("expire a stale goal") { if case .status = model.state { true } else { false } }
        resume.finish()
        document.leanInfoview.beforeDisplayForCheck = nil
        try await wait("display the current goal after the held reply") { showsGoal("⊢ p") }

        let check = (source as NSString).range(of: "#check")
        editor.setSelectedRange(NSRange(location: check.location, length: 0))
        try await wait("display a Lean info message at its source line") {
            guard case let .result(_, _, _, messages, line) = model.state else { return false }
            return line == 5 && messages.contains { $0.range.start.line == line && $0.message.contains("And.intro") }
        }
        document.languageFeatures.perform(.stop)
        try await wait("clear proof state on Stop") { if case .status(let status) = model.state { status.contains("Stopped") } else { false } }
        document.languageFeatures.perform(.start)
        try await wait("restore the proof after Start") { if case .result = model.state { true } else { false } }
        guard let menu = NSApp.mainMenu,
              let lines = menu.items.compactMap(\.submenu).lazy.compactMap({ $0.item(withTitle: "Lines")?.submenu }).first,
              let above = lines.item(withTitle: "Insert Line Above"), let below = lines.item(withTitle: "Insert Line Below"),
              let infoview = menu.item(withTitle: "View")?.submenu?.item(withTitle: "Toggle Lean Infoview"),
              infoview.keyEquivalent == "\r", infoview.keyEquivalentModifierMask == [.command, .shift],
              above.keyEquivalent.isEmpty, below.keyEquivalent == "\r", below.keyEquivalentModifierMask == .command
        else { throw Failure("assign Shift-Command-Return to Infoview and keep Command-Return for Insert Line Below") }
        func returnKey(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                             windowNumber: document.window.windowNumber, context: nil, characters: "\r",
                                             charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else {
                throw Failure("create a Return shortcut for the document window")
            }
            return key
        }
        let shortcut = try returnKey([.command, .shift])
        guard app.routeWindowEvent(shortcut) == nil, !model.isPresented, editor.string == source else {
            throw Failure("consume Shift-Command-Return before the line commands and hide Infoview")
        }
        guard app.routeWindowEvent(shortcut) == nil else { throw Failure("reopen Infoview with its shortcut") }
        try await wait("show the existing frame again") { if case .result = model.state { model.isPresented } else { false } }

        let (heldFile, install) = AsyncStream<Void>.makeStream()
        var opening = false
        document.beforeInstallFileForCheck = { file in
            guard file.url == plain else { return }
            opening = true
            for await _ in heldFile { break }
        }
        let task = Task { try await app.openFile(plain, in: document) }
        defer {
            install.finish()
            document.beforeInstallFileForCheck = nil
        }
        try await wait("hold the replacement file") { opening }
        guard document.window.title.contains(proof.lastPathComponent), case .result = model.state,
              editor.string == source else { throw Failure("retain the outgoing file, title, and proof while opening") }
        install.finish()
        guard try await task.value === document, model.state == .idle, editor.string == "Notes",
              document.window.title.contains(plain.lastPathComponent) else { throw Failure("clear the frame with the incoming file") }

        // The quiet window is unordered. Supply its first responder for the usual menu dispatch.
        let originalAboveTarget = above.target
        let originalBelowTarget = below.target
        above.target = editor
        below.target = editor
        defer {
            above.target = originalAboveTarget
            below.target = originalBelowTarget
        }
        guard infoview.keyEquivalent.isEmpty, above.keyEquivalent == "\r", above.keyEquivalentModifierMask == [.command, .shift],
              let forwarded = app.routeWindowEvent(shortcut), menu.performKeyEquivalent(with: forwarded),
              editor.string == "\nNotes" else { throw Failure("keep Shift-Command-Return bound to Insert Line Above outside Lean") }
        document.setSyntaxLanguage(.lean)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        let commandReturn = try returnKey(.command)
        guard let forwardedReturn = app.routeWindowEvent(commandReturn), menu.performKeyEquivalent(with: forwardedReturn),
              editor.string == "\nNotes\n" else { throw Failure("keep Command-Return bound to Insert Line Below in Lean") }
    }

    private static func checkUnicode(in document: DocumentWindow) async throws {
        let editor = document.editor
        document.setSyntaxLanguage(.lean)
        guard editor.indentationSettings == Indentation(style: .spaces, width: 2) else { throw Failure("default Lean to two spaces") }
        let bullet: NSString = "  · constructor"
        let line = LineEditing.newline(bullet, selection: NSRange(location: bullet.length, length: 0), separator: "\n",
                                       settings: editor.indentationSettings, language: .lean)
        guard line.replacement == "\n    " else { throw Failure("indent the next tactic after a bullet") }
        let insertion = NSRange(location: NSNotFound, length: 0)
        func type(_ string: String) async throws {
            for character in string {
                try await Task.sleep(for: .milliseconds(10))
                editor.insertText(String(character), replacementRange: insertion)
            }
        }
        for (key, code): (String, UInt16) in [("\\", 42), ("a", 0), ("l", 37), ("p", 35), ("h", 4), ("a", 0)] {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: document.window.windowNumber, context: nil,
                                               characters: key, charactersIgnoringModifiers: key,
                                               isARepeat: false, keyCode: code) else { throw Failure("create Lean input event") }
            try await Task.sleep(for: .milliseconds(10))
            editor.keyDown(with: event)
        }
        guard editor.string == "α" else { throw Failure("replace an unambiguous Lean spelling as it is typed") }
        try await Task.sleep(for: .milliseconds(10))
        editor.undoManager?.undo()
        guard editor.string == #"\alpha"# else { throw Failure("undo the conversion to its typed spelling") }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        try await type(#" \to"#)
        try await Task.sleep(for: .milliseconds(10))
        editor.insertTab(nil)
        guard editor.string.hasSuffix(" →") else { throw Failure("commit an ambiguous abbreviation with Tab") }
        try await type(#" \<>"#)
        if editor.string.hasSuffix(#"\<>"#) { editor.insertTab(nil) }
        try await type("x")
        guard editor.string.hasSuffix("⟨x⟩") else { throw Failure("place the caret inside an auto-closing Unicode pair") }
        try await type(#" \to "#)
        guard editor.string.hasSuffix("⟨x → ⟩") else { throw Failure("finish an abbreviation with a space") }
        try await Task.sleep(for: .milliseconds(10))
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.insertText("", replacementRange: editor.selectedRange())
        editor.undoManager?.removeAllActions()
    }

    private static func wait(_ detail: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(detail) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
