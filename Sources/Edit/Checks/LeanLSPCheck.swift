import AppKit

@MainActor
enum LeanLSPCheck {
    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { "Lean LSP check: \(detail)" }
    }

    static func run(in app: Edit, document: DocumentWindow, captureDefinition: (NSWindow) throws -> Void) async throws {
        let temporary = FileManager.default.temporaryDirectory.appending(path: "Lean # café \(UUID())", directoryHint: .isDirectory)
        let root = FileBuffer.canonicalURL(temporary)
        let sources = root.appending(path: "Proofs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? FileManager.default.removeItem(at: root)
        }
        try await checkLocalTools(in: root)
        let file = sources.appending(path: "Main.lean")
        let text = """
            def tripleIt (x : Nat) : Nat := x + x + x

            theorem retain (p : Prop) : p → p := by
              intro h
              exact h

            def partialSum : Nat := /- 🦜 -/ tripleIt 2
            #check tripleIt
            #check 42
            #eval 2 + 3

            example : Nat := sorry
            example : Nat := by sorry
            example : Nat := by admit
            example : True := by
              stop
              trivial
            def «sorry» := 7
            def «admit» := 8
            example (sorryThing : Nat) := sorryThing + «sorry» + «admit»
            example : String := "sorry admit" -- sorry admit
            example (lemma : Nat) : Nat := lemma
            macro "lemma " n:ident " : " t:term " := " b:term : command => `(theorem $n : $t := $b)
            lemma extensionLemma : True := by trivial
            theorem use (Star : Prop) (h : Star) : Star := ‹Star›
            @[simp] theorem auditBool (b : Bool) : (b && true) = b := by cases b <;> rfl
            #guard 2 + 3 == 5
            #eval! 6 * 7
            def nested := auxiliary 1 where auxiliary n := n + 1
            example (admit cases trivial : Nat) := admit + cases + trivial
            example := r##"raw " quote"##
            example := s!"answer {42}"

            """
        try text.write(to: file, atomically: true, encoding: .utf8)
        try require(LanguageServer.lean.command(in: sources) == ("lean", ["--server"]), "start a standalone file with lean")
        try #"name = "Proofs""#.write(to: root.appending(path: "lakefile.toml"), atomically: true, encoding: .utf8)
        let discovered = LanguageServer.lean.projectRoot(in: sources, activeFile: file, previousRoot: nil, searchesParents: true)
        try require(discovered?.path == root.path && LanguageServer.lean.command(in: root) == ("lake", ["serve", "--"]),
                    "locate the enclosing Lake package for a directly opened file")
        let dependency = root.appending(path: ".lake/packages/Library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dependency, withIntermediateDirectories: true)
        try Data().write(to: dependency.appending(path: "lean-toolchain"))
        let imported = dependency.appending(path: "Library.lean")
        try Data().write(to: imported)
        let owner = LanguageServer.lean.projectRoot(in: dependency, activeFile: imported, previousRoot: nil, searchesParents: true)
        try require(owner?.path == root.path, "keep imported sources in the parent Lake environment")

        try await checkAssistance(in: app, root: root, sources: sources)
        document.setFolder(root)
        try require(try await app.openFile(file, in: document) === document, "open the Lean file")
        let session = document.languageFeatures.session
        try require(session.server == .lean, "route the file to Lean")
        try await wait(for: "Lean initialization", session: session) { session.supportsLeanInfo }
        let ns = text as NSString
        let tactic = ns.range(of: "exact h")
        let goal = try await session.leanInfo(at: tactic.location)
        try require(goal.position == LSPPosition(line: 4, character: 2) && goal.goals?.map(\.target) == ["p"]
                    && goal.goals.map { LeanGoalDisplaySettings().hypotheses(of: $0[0]) } == ["p : Prop", "h : p"],
                    "show the local hypothesis and tactic target")
        try require(try await session.leanInfo(at: NSMaxRange(tactic)).goals == [], "distinguish a completed proof")
        let use = ns.range(of: "tripleIt 2")
        let term = try await session.leanInfo(at: use.location + 1)
        try require(term.goals == nil && term.expectedType?.target == "Nat", "show the expected type outside a tactic")
        let declaration = ns.range(of: "tripleIt")
        let locations = try await session.definition(at: use.location + 1)
        try require(locations.first?.range.nsRange(in: text) == declaration, "resolve a symbol after a non-BMP character")
        try require(try await session.hover(at: use.location + 1)?.content.contains("tripleIt (x : Nat)") == true,
                    "show the Lean hover")
        try require(try await session.documentSymbols().contains { $0.name == "retain" }, "list proof declarations")
        let endOfName = use.location + "tripleIt".utf16.count
        let editor = document.editor
        document.window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: endOfName, length: 0))
        editor.complete(nil)
        try await wait(for: "resolve the type of tripleIt in completion", session: session) {
            editor.completionLabelsForCheck.first == "tripleIt" && editor.completionDocumentationForCheck?.contains("Nat") == true
        }
        let panel = editor.completionListForCheck?.window
        let type = LanguageServerCheck.descend(panel?.contentView) { $0 is HoverTextView } as? HoverTextView
        try require(type?.font?.familyName == EditorTextView.defaultFont.familyName, "show the resolved type in the editor font")
        editor.cancelOperation(nil)
        let signature = try await session.signatureHelp(at: endOfName + 1)
        try require(signature?.signatures.first?.label.contains("x : Nat") == true, "show the pending argument type")
        try await wait(for: "#check output", session: session) {
            session.leanMessages.contains { $0.message.contains("tripleIt (x : Nat)") && $0.severity == 3 && $0.range.start.line == 7 }
        }

        try await checkHighlighting(in: document, text: text)
        let end = NSRange(location: ns.length, length: 0)
        editor.insertText("theorem unfinished : False := by\n  skip\n", replacementRange: end)
        let unsavedGoal = (editor.string as NSString).range(of: "skip")
        try require(try await session.leanInfo(at: unsavedGoal.location).goals?.map(\.target) == ["False"],
                    "synchronize an unsaved proof before the goal request")
        try await wait(for: "the unsolved goal diagnostic", session: session) {
            session.leanMessages.contains { $0.severity == 1 && $0.message.contains("unsolved goals") }
        }
        try await compareColors(in: editor.string, session: session)
        try require(try String(contentsOf: file, encoding: .utf8) == text, "keep the unsaved edit on screen only")
        editor.undoManager?.undo()
        try await wait(for: "superseding diagnostics after Undo", session: session) {
            session.leanMessages.contains { $0.severity == 3 } && !session.leanMessages.contains { $0.severity == 1 }
        }
        try await LeanInlineOutputCheck.run(in: document, source: text)
        try await checkPostfixLink(in: app, document: document, file: sources.appending(path: "Definition.lean"),
                                   capture: captureDefinition)
        try Data("leanprover/lean4:v0.0.0\n".utf8).write(to: root.appending(path: "lean-toolchain"))
        try await wait(for: "recheck a newly pinned toolchain", session: session) {
            if case .notInstalled(let reason) = session.state { return reason.contains("v0.0.0") && session.release == nil }
            return false
        }
        try require(!document.window.isVisible && document.window.alphaValue == 0 && !NSApp.isActive, "keep the check hidden")
    }

    private static func checkLocalTools(in root: URL) async throws {
        let tools = root.appending(path: "Local tools", directoryHint: .isDirectory)
        let bin = tools.appending(path: "bin", directoryHint: .isDirectory)
        let local = tools.appending(path: "Lean/bin", directoryHint: .isDirectory)
        let files = FileManager.default
        for directory in [bin, local] { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
        let elan = bin.appending(path: "elan")
        let script = #"""
        #!/bin/sh
        if [ "$1 $2" != "dump-state --no-net" ]; then
            touch "$PWD/proxy-started"
            exit 1
        fi
        name=leanprover/lean4:v4.36.0
        if [ -n "$ELAN_TOOLCHAIN" ]; then name="$ELAN_TOOLCHAIN"; fi
        echo '{"toolchains":{"installed":[{"resolved_name":"leanprover/lean4:v4.36.0","path":"'"$PWD"'/Lean"}],"resolved_active":{"cached":"'"$name"'"}}}'
        """#
        try script.write(to: elan, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: elan.path)
        try files.linkItem(at: elan, to: bin.appending(path: "lean"))
        try files.createSymbolicLink(at: bin.appending(path: "lake"), withDestinationURL: elan)
        for name in ["lean", "lake", "ols", "forge", "zig-analyzer", "zls", "sourcekit-lsp"] {
            let tool = (name == "lean" || name == "lake" ? local : bin).appending(path: name)
            try "#!/bin/sh\nexit 1\n".write(to: tool, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        func resolve(_ server: LanguageServer) async throws -> LanguageServerLaunch {
            guard let launch = try await LanguageServerLaunch.resolve(server, in: tools, openedFolder: tools,
                environment: ["PATH": bin.path + ":/usr/bin:/bin", "MISE_AUTO_INSTALL": "true"]) else {
                throw Failure(detail: "resolve \(server.name) from the fixture")
            }
            return launch
        }
        for server in LanguageServer.defaultServers {
            let launch = try await resolve(server)
            try require(launch.environment["MISE_AUTO_INSTALL"] == "false" && launch.environment["MISE_OFFLINE"] == "true",
                        "disable automatic tool installation in each server environment")
            if server == .lean {
                try require(!launch.pinned && launch.executable.path == local.appending(path: "lean").path &&
                            launch.arguments == ["--server"] && launch.version == "4.36.0", "bypass a hard-linked Lean proxy")
            }
        }
        let manifest = tools.appending(path: "lean-toolchain")
        try Data("leanprover/lean4:v4.36.0\n".utf8).write(to: manifest)
        try Data().write(to: tools.appending(path: "lakefile.toml"))
        let lake = try await resolve(.lean)
        try require(lake.pinned && lake.executable.path == local.appending(path: "lake").path &&
                    lake.arguments == ["serve", "--"] && lake.environment["PATH"]?.hasPrefix(local.path + ":") == true &&
                    lake.environment["ELAN_TOOLCHAIN"] == "leanprover/lean4:v4.36.0",
                    "keep the selected toolchain for Lake and its workers")
        try Data("leanprover/lean4:v4.37.0\n".utf8).write(to: manifest)
        do {
            _ = try await resolve(.lean)
            throw Failure(detail: "do not replace a missing project toolchain")
        } catch let error as LanguageServerLaunch.Missing {
            try require(error.reason.contains("4.37.0"), "identify the missing toolchain")
        }
        try require(!files.fileExists(atPath: tools.appending(path: "proxy-started").path), "never invoke an installer proxy")
        try files.removeItem(at: tools)
    }

    private static func checkAssistance(in app: Edit, root: URL, sources: URL) async throws {
        let source = "#check True\n"
        let file = sources.appending(path: "Assistance.lean")
        try source.write(to: file, atomically: true, encoding: .utf8)
        let document = app.makeDocument()
        defer { document.window.close() }
        document.setFolder(root)
        try require(try await app.openFile(file, in: document) === document, "open the Lean assistance fixture")
        let session = document.languageFeatures.session
        try await wait(for: "Lean completion and signature capabilities", session: session) {
            session.supportsCompletion && session.supportsSignatureHelp
        }
        let editor = document.editor
        let length = source.utf16.count
        document.window.makeFirstResponder(editor)
        let application = "\n#check Nat.add\n#check Nat\n"
        editor.insertText(application, replacementRange: NSRange(location: length, length: 0))
        let head = (editor.string as NSString).range(of: "#check Nat.add")
        try require(head.location != NSNotFound, "prepare a Lean function application")
        editor.setSelectedRange(NSRange(location: head.upperBound, length: 0))
        editor.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait(for: "automatic Lean signature on the first space", session: session) {
            editor.signatureLabelForCheck?.contains("Nat") == true
        }
        let initialSignature = editor.signatureLabelForCheck
        editor.insertText("1", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait(for: "Lean signature for the remaining argument", session: session) {
            editor.signatureLabelForCheck?.contains("Nat") == true && editor.signatureLabelForCheck != initialSignature
        }
        editor.insertText("2", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait(for: "dismiss the Lean signature after the last argument", session: session) {
            editor.signatureLabelForCheck == nil
        }
        let added = NSRange(location: length, length: editor.string.utf16.count - length)
        editor.insertText("", replacementRange: added)

        let proof = "\nexample : True := by rw\n"
        editor.insertText(proof, replacementRange: NSRange(location: length, length: 0))
        let tactics = (editor.string as NSString).range(of: "by rw")
        try require(tactics.location != NSNotFound, "prepare the Lean tactic fixture")
        editor.setSelectedRange(NSRange(location: tactics.location + 3, length: 0))
        editor.deleteBackward(nil)
        try require((editor.string as NSString).substring(with: NSRange(location: tactics.location, length: 4)) == "byrw"
                    && editor.selectedRange().location == tactics.location + 2
                    && editor.languageAssistance?.isTrackingInput == false,
                    "Lean Backspace from by |rw does not request completion for by")
    }

    private static func checkPostfixLink(in app: Edit, document: DocumentWindow, file: URL,
                                        capture: (NSWindow) throws -> Void) async throws {
        let source = """
            def Star (n : Nat) : Nat := n + 1
            postfix:max "⋆" => Star

            def sample (R : Nat) := (R, R⋆)
            """
        try source.write(to: file, atomically: true, encoding: .utf8)
        try require(try await app.openFile(file, in: document) === document, "open the postfix link fixture")
        let session = document.languageFeatures.session
        document.languageFeatures.perform(.start)
        try await wait(for: "the postfix definition server", session: session) { session.supportsDefinition }
        let text = source as NSString
        let use = text.range(of: "R⋆")
        let variable = NSRange(location: use.location, length: 1)
        let star = NSRange(location: variable.upperBound, length: 1)
        let target = text.range(of: "postfix:max")
        let editor = document.editor
        let window = document.window
        window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let starRect = editor.highlightRects(for: [star]).first,
              let variableRect = editor.highlightRects(for: [variable]).first else {
            throw Failure(detail: "lay out the two neighboring link targets")
        }
        func mouse(_ type: NSEvent.EventType, in rect: NSRect, fraction: CGFloat = 0.5, command: Bool = true) throws -> NSEvent {
            let location = editor.convert(NSPoint(x: rect.minX + rect.width * fraction, y: rect.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: command ? .command : [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: 0) else {
                throw Failure(detail: "create an isolated link event")
            }
            return event
        }
        editor.mouseMoved(with: try mouse(.mouseMoved, in: variableRect))
        try await wait(for: "the variable link beside the operator", session: session) { editor.languageDefinitionLinkRange == variable }
        for side: CGFloat in [0.25, 0.75] {
            editor.mouseMoved(with: try mouse(.mouseMoved, in: starRect, fraction: side))
            try await wait(for: "the link covering only ⋆", session: session) { editor.languageDefinitionLinkRange == star }
        }
        try capture(window)
        try require(try hasLinkUnderline(in: starRect, document: document), "draw a visible underline below ⋆")
        editor.mouseMoved(with: try mouse(.mouseMoved, in: starRect, command: false))
        try require(editor.languageDefinitionLinkRange == nil, "remove the link on Command release")
        try require(try !hasLinkUnderline(in: starRect, document: document), "remove the underline on Command release")
        editor.mouseMoved(with: try mouse(.mouseMoved, in: starRect))
        try await wait(for: "the link before Cmd-click", session: session) { editor.languageDefinitionLinkRange == star }
        NSApp.postEvent(try mouse(.leftMouseUp, in: starRect), atStart: true)
        editor.mouseDown(with: try mouse(.leftMouseDown, in: starRect))
        try await wait(for: "Cmd-click to reach the postfix declaration", session: session) {
            editor.selectedRange().location == target.location
        }
        editor.setSelectedRange(NSRange(location: use.location, length: 0))
        guard let menu = editor.menu(for: try mouse(.rightMouseDown, in: starRect, command: false)),
              let definition = menu.item(withTitle: "Go to Definition"), let action = definition.action,
              NSApp.sendAction(action, to: definition.target, from: definition) else {
            throw Failure(detail: "use the notation's context menu to go to its definition")
        }
        try await wait(for: "the context menu to reach the same postfix declaration", session: session) {
            editor.selectedRange().location == target.location
        }
    }

    private static func hasLinkUnderline(in glyph: NSRect, document: DocumentWindow) throws -> Bool {
        let clip = document.scrollView.contentView
        let bounds = clip.bounds
        let rect = clip.convert(glyph, from: document.editor)
        guard let bitmap = clip.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw Failure(detail: "capture the definition link")
        }
        clip.cacheDisplay(in: bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / bounds.width
        let x = Int(((rect.minX - bounds.minX) * scale).rounded())..<Int(((rect.maxX - bounds.minX) * scale).rounded())
        let y = Int(((rect.midY - bounds.minY) * scale).rounded())..<Int(((rect.maxY - bounds.minY) * scale).rounded())
        return y.contains { row in
            let colored = x.filter { column in
                guard (0..<bitmap.pixelsWide).contains(column), (0..<bitmap.pixelsHigh).contains(row),
                      let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                return color.blueComponent > color.redComponent + 0.25 && color.blueComponent > color.greenComponent + 0.12
            }
            return colored.count >= x.count * 3 / 4
        }
    }

    private static func checkHighlighting(in document: DocumentWindow, text: String) async throws {
        let session = document.languageFeatures.session
        try await compareColors(in: text, session: session)
        let source = text as NSString
        let tacticPlaceholders = ["sorry", "admit"].map { word in
            source.range(of: word, options: [], range: source.range(of: "by " + word))
        }
        let term = source.range(of: "sorry", options: [], range: source.range(of: ":= sorry"))
        let editor = document.editor
        document.window.appearance = NSAppearance(named: .darkAqua)
        document.window.layoutIfNeeded()
        editor.scrollRangeToVisible(NSUnionRange(term, tacticPlaceholders[1]))
        try await wait(for: "receive Lean’s proof placeholders", session: session) {
            guard let highlighting = editor.syntaxHighlighting else { return false }
            let semantic = highlighting.semanticSpansForCheck
            return highlighting.treeSpansForCheck.contains { $0.range == term && $0.color == .proofPlaceholder }
                && tacticPlaceholders.allSatisfy { range in semantic.contains { $0.range == range && $0.color == .proofPlaceholder } }
        }
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        for range in [term] + tacticPlaceholders {
            try SyntaxCheck.requireGlyphColors(in: range, document: document, expected: .proofPlaceholder)
        }

        document.toggleHighlighting(.treeSitter)
        defer { document.toggleHighlighting(.treeSitter) }
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        for range in tacticPlaceholders {
            try SyntaxCheck.requireGlyphColors(in: range, document: document, expected: .proofPlaceholder)
        }
        let tactic = source.range(of: "exact")
        editor.scrollRangeToVisible(tactic)
        try await wait(for: "receive Lean's tactic color with the Tree-sitter layer disabled", session: session) {
            editor.syntaxHighlighting?.semanticSpansForCheck.contains { $0.range == tactic && $0.color == .keyword } == true
        }
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try SyntaxCheck.requireGlyphColors(in: tactic, document: document, expected: .keyword)
        let locals = [("x", "(x : Nat)"), ("x", "x + x"), ("h", "intro h"), ("h", "exact h")].map { word, context in
            source.range(of: word, options: [], range: source.range(of: context))
        }
        editor.scrollRangeToVisible(NSUnionRange(locals[0], locals[3]))
        try await wait(for: "receive Lean's colors for local bindings and their uses", session: session) {
            guard let semantic = editor.syntaxHighlighting?.semanticSpansForCheck else { return false }
            return locals.allSatisfy { range in semantic.contains { $0.range == range && $0.color == .property } }
        }
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        for range in locals {
            try SyntaxCheck.requireGlyphColors(in: range, document: document, expected: .property)
        }
    }

    private static func compareColors(in text: String, session: LanguageServerSession) async throws {
        guard let tree = SyntaxEngine.spans(in: text, language: .lean),
              let semantic = try await session.semanticTokens(), !semantic.isEmpty else {
            throw Failure(detail: "read both Lean highlighting layers")
        }
        let source = text as NSString
        for span in semantic {
            try require(!tree.contains { $0.color != span.color && NSIntersectionRange($0.range, span.range).length > 0 },
                        "agree on the color of \(source.substring(with: span.range)) wherever both layers classify it")
        }
        let call = source.range(of: "tripleIt 2")
        let callName = NSRange(location: call.location, length: "tripleIt".utf16.count)
        let variable = source.range(of: "x", options: [], range: source.range(of: "x + x"))
        try require(!tree.contains { $0.range == callName || $0.range == variable }
                    && semantic.contains { $0.range == variable && $0.color == .property },
                    "leave ordinary references and local variables to Lean")
        let stop = source.range(of: "stop")
        try require(semantic.contains { $0.range == stop && $0.color == .keyword }
                    && !semantic.contains { $0.start >= stop.location && $0.color == .proofPlaceholder },
                    "keep stop a regular keyword and exclude quoted names, longer names, strings and comments")
        for (context, word, color) in [("where auxiliary", "auxiliary", SyntaxColor.function),
                                       ("by trivial", "trivial", .keyword),
                                       ("admit + cases", "admit", .property),
                                       ("admit + cases", "cases", .property)] {
            let range = source.range(of: word, options: [], range: source.range(of: context))
            try require(!tree.contains { NSIntersectionRange($0.range, range).length > 0 }
                        && semantic.contains { $0.range == range && $0.color == color },
                        "leave the role of \(word) in \(context) to Lean")
        }
        let raw = source.range(of: ###"r##"raw " quote"##"###)
        try require(tree.contains { $0.range == raw && $0.color == .string }
                    && semantic.allSatisfy { $0.range != raw || ($0.color == .string && !$0.isKeyword) },
                    "keep raw strings in the regular string style when Lean sends keyword tokens")
        let localName = source.range(of: "lemma", options: [], range: source.range(of: ":= lemma"))
        let extensionCommand = source.range(of: "lemma", options: [], range: source.range(of: "lemma extensionLemma"))
        try require(semantic.contains { $0.range == localName && $0.color == .property }
                    && semantic.contains { $0.range == extensionCommand && $0.color == .keyword },
                    "use the active Lean environment to distinguish a local lemma from a registered command")
        for key in ["#guard", "#eval!"] {
            let range = source.range(of: key)
            try require(semantic.contains { $0.range == range && $0.color == .keyword },
                        "color the full command token for \(key)")
        }
        let angle = source.range(of: "‹Star›")
        let name = source.range(of: "Star", options: [], range: angle)
        try require(semantic.contains { $0.range == name && $0.color == .property },
                    "color the variable within the Unicode brackets")
    }

    private static func wait(for detail: String, session: LanguageServerSession, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !ready() {
            if let reason = session.failureReason { throw Failure(detail: "\(detail) (\(reason))") }
            if session.state == .notOnPATH { throw Failure(detail: "Lean toolchain is missing from PATH") }
            guard ContinuousClock.now < deadline else { throw Failure(detail: detail) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func require(_ condition: Bool, _ detail: String) throws {
        guard condition else { throw Failure(detail: detail) }
    }
}
