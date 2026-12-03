import AppKit

@MainActor
enum LeanInfoviewCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ detail: String) { errorDescription = "Lean Infoview check: " + detail }
    }

    static func run(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void,
                    captureHover: (NSView) throws -> Void, captureUnicode: (NSView) throws -> Void) async throws {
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
            guard case let .result(_, _, goals, _, _) = model.state else { return false }
            return goals?.contains { $0.target == goal } == true
        }
        try await wait("automatically show the hypotheses and target at the caret") {
            document.isPanelVisible(.right) && showsGoal("q")
        }
        func primaryText(_ key: String) -> String? {
            (PanelSessionCheck.find("Edit.Lean.Current." + key, in: document.window.contentView) as? NSTextField)?.stringValue
        }
        guard let previousHeading = currentHeading(in: document), let previousGoal = primaryText("Tactic.Goal.0"),
              previousGoal.contains("⊢ q") else { throw Failure("render the tactic goal and filename directly") }
        guard document.window.firstResponder === editor else { throw Failure("preserve typing focus on automatic open") }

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
        guard model.state == previous && !model.locationsCurrent, currentHeading(in: document) == previousHeading,
              primaryText("Tactic.Goal.0") == previousGoal else { throw Failure("keep the last visible goal and location together") }
        try await wait("receive and hold the new goal") { pending }
        try await wait("expire a stale goal") { if case .status = model.state { true } else { false } }
        resume.finish()
        document.leanInfoview.beforeDisplayForCheck = nil
        try await wait("display the current goal after the held reply") {
            showsGoal("p") && currentHeading(in: document) == "Proof.lean:4:4" && primaryText("Tactic.Goal.0")?.contains("⊢ p") == true
        }

        let check = (source as NSString).range(of: "#check")
        editor.setSelectedRange(NSRange(location: check.location, length: 0))
        try await wait("display a Lean info message at its source line") {
            guard case let .result(_, position, _, _, messages) = model.state else { return false }
            return position == LSPPosition(line: 5, character: 0)
                && messages.contains { $0.range.start.line == position.line && $0.message.contains("And.intro") }
                && primaryText("Message")?.contains("And.intro") == true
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
        let lastReport = model.state
        let lastHeading = currentHeading(in: document)
        let lastMessage = primaryText("Message")
        guard app.routeWindowEvent(shortcut) == nil, !model.isPresented, editor.string == source else {
            throw Failure("consume Shift-Command-Return before the line commands and hide Infoview")
        }
        guard app.routeWindowEvent(shortcut) == nil, model.isPresented, model.state == lastReport,
              lastHeading != nil, currentHeading(in: document) == lastHeading, primaryText("Message") == lastMessage else {
            throw Failure("show the last complete report on the first frame after reopening Infoview")
        }
        try await wait("confirm the current report after reopening") { model.locationsCurrent }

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
        guard document.window.title.contains(proof.lastPathComponent), currentHeading(in: document) == "Proof.lean:6:0",
              editor.string == source else { throw Failure("retain the outgoing file, title, and proof while opening") }
        install.finish()
        guard try await task.value === document, model.state == .idle, currentHeading(in: document) == nil, editor.string == "Notes",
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
        try await checkReferenceExample(in: app, document: document, root: root, capture: capture, captureHover: captureHover)
        try await checkGoalSettings(in: app, document: document, root: root)
        try await checkUnicodeHover(in: app, document: document, root: root, capture: captureUnicode)
    }

    private static func checkUnicodeHover(in app: Edit, document: DocumentWindow, root: URL,
                                          capture: (NSView) throws -> Void) async throws {
        let file = root.appending(path: "Notation.lean")
        let source = """
        def composition (α g : Nat → Nat) := α ∘ g
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        guard try await app.openFile(file, in: document) === document else { throw Failure("open the Unicode hover fixture") }
        let editor = document.editor
        let session = document.languageFeatures.session
        try await wait("start Lean for Unicode documentation") { session.supportsHover }
        let text = source as NSString
        let composition = text.range(of: "∘")
        let alpha = text.range(of: "α", options: .backwards)
        let expected = #"\o  \comp  \circ"#
        func move(to range: NSRange) throws {
            document.window.layoutIfNeeded()
            if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
            guard let glyph = editor.highlightRects(for: [range]).first else { throw Failure("lay out the Unicode hover target") }
            let point = editor.convert(NSPoint(x: glyph.midX, y: glyph.midY), to: nil)
            editor.mouseMoved(with: try LanguageServerCheck.hoverMouseEvent(.mouseMoved, at: point, in: document.window))
        }
        func hoverText(in view: NSView?) -> String {
            guard let view else { return "" }
            if let text = view as? HoverTextView { return text.string }
            return view.subviews.map { hoverText(in: $0) }.joined(separator: "\n")
        }
        func textOnScreen() -> String { hoverText(in: editor.languageHoverWindowForCheck?.contentView) }
        func backslashRow(in hover: NSView?) -> (label: NSTextField, body: HoverTextView)? {
            guard let label = PanelSessionCheck.find("EditorLanguageHover.Backslash.label", in: hover) as? NSTextField,
                  label.stringValue == "Backslash", !label.isHidden,
                  let body = PanelSessionCheck.find("EditorLanguageHover.Backslash.body", in: hover) as? HoverTextView else { return nil }
            return (label, body)
        }
        try move(to: composition)
        try await wait("show every exact composition input alongside Lean documentation") {
            backslashRow(in: editor.languageHoverWindowForCheck?.contentView)?.body.string == expected
                && textOnScreen().contains("Function composition")
        }
        guard let hover = editor.languageHoverWindowForCheck?.contentView, let row = backslashRow(in: hover),
              let signature = PanelSessionCheck.find("EditorLanguageHover.Declaration.body", in: hover) as? HoverTextView,
              let documentation = PanelSessionCheck.find("EditorLanguageHover.Description.body", in: hover) as? HoverTextView
        else { throw Failure("find the Lean type, Backslash property and documentation") }
        func windowRect(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        guard windowRect(row.label).maxX < windowRect(row.body).minX,
              windowRect(signature).minY > windowRect(row.body).maxY,
              windowRect(row.body).minY > windowRect(documentation).maxY else {
            throw Failure("lay out the Backslash label beside its value below the type and above the documentation")
        }
        try capture(hover)

        editor.setDiagnostics([LSPError(range: composition, lineEnd: text.length, message: "Notation fixture error")])
        try move(to: composition)
        try await wait("keep the error and its Unicode input in the same hover") {
            textOnScreen().contains("Notation fixture error")
                && backslashRow(in: editor.languageHoverWindowForCheck?.contentView)?.body.string == expected
        }
        document.languageFeatures.perform(.stop)
        try await wait("stop Lean before the local-only hover") { !editor.languageInteractionEnabled }
        try move(to: composition)
        try await wait("show the Backslash row with Lean stopped") {
            backslashRow(in: editor.languageHoverWindowForCheck?.contentView)?.body.string == expected
        }
        guard !textOnScreen().contains("Notation fixture error"), !textOnScreen().contains("Function composition") else {
            throw Failure("discard stale server information from the Unicode hover")
        }
        try move(to: alpha)
        try await wait("update the hint when moving to a different glyph") {
            textOnScreen().contains(#"\alpha"#) && !textOnScreen().contains(expected)
        }
        document.setSyntaxLanguage(.plainText)
        guard editor.languageHoverWindowForCheck == nil else { throw Failure("dismiss the Unicode hover when leaving Lean mode") }
    }

    private static func checkReferenceExample(in app: Edit, document: DocumentWindow, root: URL,
                                              capture: (NSWindow) throws -> Void, captureHover: (NSView) throws -> Void) async throws {
        let file = root.appending(path: "d1.lean")
        let source = """
        #check 42

        #eval 2 + 3

        theorem x : 42 = 42 :=
            rfl
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        guard try await app.openFile(file, in: document) === document else { throw Failure("open the reference proof") }
        let editor = document.editor
        let word = (source as NSString).range(of: "rfl")
        editor.setSelectedRange(NSRange(location: word.location, length: 0))
        document.window.setContentSize(NSSize(width: 1060, height: 520))
        document.window.appearance = NSAppearance(named: .darkAqua)
        try await wait("show the expected type, command results and completed theorem in the reference proof") {
            guard case let .result(_, position, _, expected, messages) = document.leanInfoview.model.state else { return false }
            return position == LSPPosition(line: 5, character: 4) && expected?.target == "42 = 42" && messages.contains { $0.message == "42 : Nat" }
                && messages.contains { $0.message == "5" } && messages.contains { $0.isSilent && $0.message.contains("Goals accomplished") }
        }
        guard currentHeading(in: document) == "d1.lean:6:4" else { throw Failure("show the current file and Lean position in the report heading") }
        try capture(document.window)
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let rect = editor.highlightRects(for: [word]).first else { throw Failure("lay out rfl for the native hover") }
        let point = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        editor.mouseMoved(with: try LanguageServerCheck.hoverMouseEvent(.mouseMoved, at: point, in: document.window))
        try await wait("open the documentation for rfl") { editor.languageHoverWindowForCheck?.contentView != nil }
        guard let hover = editor.languageHoverWindowForCheck?.contentView else { throw Failure("capture the rfl hover") }
        hover.layoutSubtreeIfNeeded()
        try captureHover(hover)
    }

    private static func checkGoalSettings(in app: Edit, document: DocumentWindow, root: URL) async throws {
        let file = root.appending(path: "Settings.lean")
        let source = """
        theorem settingsExample (α : Type) [i : Inhabited α] (a : α) : True ∧ True := by
          let b := a
          constructor
          · exact True.intro
          · exact True.intro
        """
        try source.write(to: file, atomically: true, encoding: .utf8)
        let (heldReport, release) = AsyncStream<Void>.makeStream()
        var reportPending = false
        document.leanInfoview.beforeDisplayForCheck = {
            reportPending = true
            for await _ in heldReport { break }
        }
        defer {
            release.finish()
            document.leanInfoview.beforeDisplayForCheck = nil
        }
        guard try await app.openFile(file, in: document) === document else { throw Failure("open the display settings proof") }
        guard document.window.title.contains(file.lastPathComponent), currentHeading(in: document) == nil else {
            throw Failure("clear the previous Lean filename and proof together while the new report is pending")
        }
        try await wait("hold the report for the newly opened file") { reportPending }
        guard currentHeading(in: document) == nil else { throw Failure("keep the outgoing filename out of the pending report") }
        release.finish()
        document.leanInfoview.beforeDisplayForCheck = nil
        try await wait("display the replacement filename and position with its proof") { currentHeading(in: document) == "Settings.lean:1:0" }
        let session = document.languageFeatures.session
        try await wait("initialize the display settings proof") { session.supportsLeanInfo }
        let offset = (source as NSString).range(of: "exact True.intro").location
        let info = try await session.leanInfo(at: offset)
        guard let goal = info.goals?.first, goal.name == "left", goal.target == "True",
              goal.hypotheses.contains(where: { $0.names == ["α"] && $0.isType }),
              goal.hypotheses.contains(where: { $0.names == ["i"] && $0.isInstance }),
              goal.hypotheses.contains(where: { $0.names == ["b"] && $0.value == "a" }) else {
            throw Failure("obtain type, instance, let value and case name from the running Lean server")
        }
        var options = LeanGoalDisplaySettings()
        options.hideTypes = true
        options.hideInstances = true
        options.hideLetValues = true
        options.targetFirst = true
        guard options.hypotheses(of: goal) == ["b : α", "a : α"] else { throw Failure("filter and reverse the local context") }
        options.hideInaccessible = true
        let grouped = LeanGoal(hypotheses: [LeanHypothesis(names: ["x✝¹", "y"], type: "Nat")], target: "True")
        guard options.hypotheses(of: grouped) == ["y : Nat"] else { throw Failure("keep accessible names in a mixed bundle") }

        let suite = "Edit.LeanGoalCheck." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("create isolated preferences") }
        defer { defaults.removePersistentDomain(forName: suite) }
        options.hideGoalNames = true
        options.emphasizeFirstGoal = true
        LeanGoalPreferences(defaults: defaults).saved = options
        guard LeanGoalPreferences(defaults: defaults).saved == options else { throw Failure("reload all seven saved preferences") }
    }

    private static func currentHeading(in document: DocumentWindow) -> String? {
        (PanelSessionCheck.find("Edit.Lean.Current.Title", in: document.window.contentView) as? NSTextField)?.stringValue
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
