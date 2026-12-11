import AppKit

@MainActor
enum OdinLSPCheck {
    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { "OLS check: \(detail)" }
    }

    static func run(in app: Edit, document: DocumentWindow, captureHover: (NSView, String) throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Odin # ? café \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = FileBuffer.canonicalURL(folder)
        let sources = root.appending(path: "src", directoryHint: .isDirectory)
        let main = sources.appending(path: "main.odin")
        let helper = sources.appending(path: "helper.odin")
        let config = root.appending(path: "ols.json")
        let text = """
            package fixture
            import "core:fmt"
            import "base:runtime"
            import "core:text/scanner"
            main :: proc() {
                label := "🦜"; result := double_value(2)
                child_loc := 213
                second_loc := 7
                _ = child_loc+second_loc
                fmt.println(label)
                _ = result
            }

            AbsLoc :: struct {}
            make_loc :: proc() -> AbsLoc {
                return AbsLoc
            }
            Точка :: struct {}
            make_point :: proc() -> Точка {
                return Точка
            }

            """
        let declaration = """
            package fixture
            // Doubles a value.
            double_value :: proc(value: int) -> int { return value * 2 }

            """
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? FileManager.default.removeItem(at: root)
        }
        try text.write(to: main, atomically: true, encoding: .utf8)
        try declaration.write(to: helper, atomically: true, encoding: .utf8)
        try #"{"enable_checker":false}"#.write(to: config, atomically: true, encoding: .utf8)

        let looseRoot = LanguageServer.odin.projectRoot(in: sources, activeFile: main, previousRoot: nil, searchesParents: true)
        try require(looseRoot?.path == root.path,
                    "resolve the enclosing ols.json when opening a loose document (got \(looseRoot?.path ?? "nil"), expected \(root.path))")
        document.setFolder(root)
        try require(try await app.openFile(main, in: document) === document, "open Odin source in the test window")
        let lsp = document.languageFeatures
        let session = lsp.session
        try require(session.server == .odin && document.resolvedSyntaxLanguage == .odin, "route Odin to OLS")
        try await wait("start OLS from PATH", session: session) { session.state == .ready }
        try require(session.workspaceRoot?.path == root.path && lsp.statusIndicatorForCheck == .ready,
                    "use the ols.json project and show OLS as ready")
        let generation = session.generation
        let editor = document.editor
        try await checkImportHover("core:fmt", in: document, capture: captureHover)
        try await checkImportHover("base:runtime", in: document, capture: captureHover)
        try await checkImportColor(in: document)
        try await checkEditingImportPath(in: document)
        try await checkTypingCompoundLiteral("AbsLoc", expireForegroundParse: true, in: document)
        try await checkTypingCompoundLiteral("Точка", expireForegroundParse: false, in: document)
        try await checkEditingLocalName(in: document)

        let use = (text as NSString).range(of: "double_value")
        let declarationName = (declaration as NSString).range(of: "double_value")
        let offset = use.location + 2
        let locations = try await session.definition(at: offset)
        try require(locations.count == 1 && locations.first?.url.path == helper.path
                    && locations.first?.range.nsRange(in: declaration) == declarationName,
                    "resolve the cross-file definition through a path with reserved characters")
        let hover = await lsp.hover(at: offset, word: use)
        try require(hover?.text.contains("Doubles a value.") == true && hover?.range == use,
                    "show the OLS hover and interpret its UTF-16 range after an emoji")
        let references = try await session.references(at: offset, includeDeclaration: true)
        let referencePaths = Set(references.map { $0.url.path })
        try require(referencePaths == [main.path, helper.path],
                    "find the reference and declaration with decoded paths (got \(referencePaths.sorted()))")
        try require(await lsp.documentHighlights(at: offset) == [use], "highlight occurrences at the correct UTF-16 offsets")
        try require(try await session.documentSymbols().contains { $0.name == "main" }, "list document symbols")
        try require(try await lsp.workspaceSymbols(query: "double_value").contains {
            $0.name == "double_value" && $0.location.url.path == helper.path
        }, "include OLS results in workspace symbol search")
        try await ControlPanel(app: app).checkSymbols(in: document, documentSymbol: "main", workspaceSymbol: "double_value",
                                                       workspaceFile: helper, capture: captureHover)
        try await wait("synchronize the caller after browsing symbols", session: session) { session.supportsDocumentSymbols }

        let unsaved = "\nunsaved_only :: 4\n"
        editor.insertText(unsaved, replacementRange: NSRange(location: text.utf16.count, length: 0))
        try require(try await session.documentSymbols().contains { $0.name == "unsaved_only" }
                    && String(contentsOf: main, encoding: .utf8) == text,
                    "query an unsaved declaration before it reaches disk")
        editor.undoManager?.undo()
        try require(editor.string == text, "restore the caller before testing navigation")

        document.toggleHighlighting(.treeSitter)
        document.window.layoutIfNeeded()
        try await wait("receive OLS semantic colors", session: session) {
            editor.syntaxHighlighting?.semanticSpansForCheck.contains {
                $0.range == use && $0.color == .function
            } == true
        }
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try SyntaxCheck.requireGlyphColors(in: use, document: document, expected: .function)
        document.toggleHighlighting(.treeSitter)

        let title = document.window.title
        let (pending, release) = AsyncStream<Void>.makeStream()
        var staged = false
        document.beforeInstallFileForCheck = { file in
            guard file.url.path == helper.path else { return }
            staged = true
            for await _ in pending { break }
        }
        defer {
            release.finish()
            document.beforeInstallFileForCheck = nil
        }
        lsp.followLink(at: offset, word: use)
        try await wait("hold the OLS definition destination before installation") { staged }
        try require(document.window.title == title && editor.string == text, "keep the source text and title together")
        release.finish()
        try await wait("open the OLS definition") { document.fileURL?.path == helper.path }
        try require(document.window.title.hasSuffix("helper.odin") && editor.string == declaration
                    && editor.selectedRange().location == declarationName.location,
                    "install the destination title and text together and select its definition")
        document.beforeInstallFileForCheck = nil
        try require(try await app.openFile(main, in: document) === document, "return to the caller")
        try require(session.generation == generation, "reuse OLS when switching files in the same project")

        editor.setCaretSelections([NSRange(location: offset, length: 0)], record: false)
        document.window.makeFirstResponder(editor)
        try require(editor.onRenameSymbol?() == true, "start OLS Rename Symbol")
        try await wait("select the name returned by prepareRename") { editor.renameRange == use }
        editor.insertText("twice", replacementRange: editor.selectedRange())
        editor.onSubmitSymbolRename?()
        try await wait("apply OLS edits to the open buffer and the closed file") {
            editor.renameRange == nil && editor.string == text.replacingOccurrences(of: "double_value", with: "twice")
                && (try? String(contentsOf: helper, encoding: .utf8)) == declaration.replacingOccurrences(of: "double_value", with: "twice")
        }
        let renamedUse = (editor.string as NSString).range(of: "twice")
        try await wait("resolve the renamed symbol after the index update") {
            await lsp.hover(at: renamedUse.location + 1, word: renamedUse)?.text.contains("twice") == true
        }
        let updatedHelper = declaration.replacingOccurrences(of: "double_value", with: "twice")
            .replacingOccurrences(of: "Doubles a value.", with: "Updated on disk.")
        try updatedHelper.write(to: helper, atomically: true, encoding: .utf8)
        try await wait("refresh OLS after modifying a closed Odin file") {
            await lsp.hover(at: renamedUse.location + 1, word: renamedUse)?.text.contains("Updated on disk.") == true
        }

        try await checkImportDefinitions(in: document)
        try await checkSplittingNames(in: app, document: document, root: root)
        try await checkTreeSitterBase(in: app, document: document, root: root)
        try await checkPostfixCompletion(in: app, document: document, root: root)
        lsp.perform(.stop)
        try await wait("stop OLS") { session.state == .stopped }
        try require(app.workspaceLanguageServers.isStopped(.odin, in: root)
                    && !app.workspaceLanguageServers.isStopped(.zls, in: root)
                    && !app.workspaceLanguageServers.isStopped(.sourceKit, in: root),
                    "save the stop preference for OLS only")
        try #"{"enable_checker":false,"enable_semantic_tokens":false}"#.write(to: config, atomically: true, encoding: .utf8)
        lsp.perform(.restart)
        try await wait("restart OLS with the updated config", session: session) { session.state == .ready }
        try require(session.supportsHover && !session.supportsSemanticTokens
                    && !app.workspaceLanguageServers.isStopped(.odin, in: root),
                    "respect the project's semantic token setting and clear the stopped preference")
        try require(!document.window.isVisible && document.window.alphaValue == 0 && !NSApp.isActive,
                    "keep the isolated OLS check hidden")
    }

    private static func checkPostfixCompletion(in app: Edit, document: DocumentWindow, root: URL) async throws {
        let file = root.appending(path: "Postfix.odin")
        let source = """
            package postfix
            Number :: union {int, f64}
            parse :: proc(input: bool) {
                input := "abc"
                entries: map[string]int
                values: [dynamic]int
                number: Number

            }
            """
        try source.write(to: file, atomically: true, encoding: .utf8)
        try require(try await app.openFile(file, in: document) === document, "open the Odin postfix fixture")
        let editor = document.editor
        let session = document.languageFeatures.session
        document.focusContent()
        try await wait("start postfix completion", session: session) { session.supportsCompletion }
        let line = (source as NSString).range(of: "\n}").location
        func check(_ expression: String, typing prefix: [(UInt16, String)] = [], choose label: String,
                   before: String, after: String) async throws {
            let initial = "    " + expression
            editor.insertText(initial, replacementRange: NSRange(location: line, length: 0))
            editor.setCaretSelections([NSRange(location: line + initial.utf16.count, length: 0)], record: false)
            try LanguageServerEditingCheck.key(47, ".", in: document)
            for (code, letter) in prefix {
                try LanguageServerEditingCheck.key(code, letter, in: document)
            }
            try await wait("offer \(label) for \(expression).\(prefix)", session: session) {
                guard let table = editor.completionListForCheck, table.selectedRow >= 0 else { return false }
                return editor.completionLabelsForCheck.contains(label) && editor.completionFrameForCheck != nil
                    && table.delegate?.tableView?(table, shouldSelectRow: table.selectedRow) == true
            }
            let typed = editor.string
            let caret = editor.selectedRange()
            guard let row = editor.completionLabelsForCheck.firstIndex(of: label) else {
                throw Failure(detail: "find the \(label) completion")
            }
            for _ in 0..<row { try LanguageServerEditingCheck.key(125, "\u{F701}", in: document) }
            try LanguageServerEditingCheck.key(48, "\t", in: document)
            let expected = (source as NSString).replacingCharacters(in: NSRange(location: line, length: 0),
                                                                   with: "    " + before + after)
            try require(editor.string == expected && editor.selectedRange() == NSRange(location: line + 4 + before.utf16.count, length: 0),
                        "expand \(expression).\(label) and place the caret (got \(editor.string.debugDescription), \(editor.selectedRange()))")
            editor.undoManager?.undo()
            try require(editor.string == typed && editor.selectedRange() == caret,
                        "undo \(expression).\(label) in one step (got \(editor.string.debugDescription), \(editor.selectedRange()))")
            editor.insertText("", replacementRange: NSRange(line..<caret.location))
            try require(editor.string == source, "restore the Odin fixture")
        }
        try await check("input", choose: "for", before: "for i in input {\n        ", after: "\n    }")
        try await check("entries", typing: [(3, "f"), (31, "o")], choose: "for",
                        before: "for k, v in entries {\n        ", after: "\n    }")
        try await check("number", choose: "switch", before: "switch v in number {\n        ", after: "\n    }")
        try await check("values", choose: "append", before: "append(&values, ", after: ")")
        try await check("input", choose: "len", before: "len(input)", after: "")
    }

    private static func checkImportDefinitions(in document: DocumentWindow) async throws {
        let lsp = document.languageFeatures
        let editor = document.editor
        let source = editor.string as NSString
        let title = document.window.title
        let (pending, release) = AsyncStream<Void>.makeStream()
        var destination: FileBuffer?
        document.beforeInstallFileForCheck = { file in
            destination = file
            for await _ in pending { break }
        }
        defer {
            release.finish()
            document.beforeInstallFileForCheck = nil
            lsp.definitionMenuForCheck = nil
        }
        for part in ["core", "fmt"] {
            let word = source.range(of: part)
            lsp.definitionMenuForCheck = nil
            lsp.followLink(at: word.location + 1, word: word)
            try await wait("offer the package files for \(part)") { lsp.definitionMenuForCheck != nil }
            guard let menu = lsp.definitionMenuForCheck else { throw Failure(detail: "build the definition menu") }
            menu.update()
            let index = menu.indexOfItem(withTitle: "fmt.odin:1:1")
            try require(menu.items.count > 1 && index >= 0 && menu.items.allSatisfy(\.isEnabled),
                        "enable every package file for \(part)")
            if part == "fmt" { menu.performActionForItem(at: index) }
        }
        try await wait("stage the selected fmt.odin file") { destination != nil }
        try require(document.window.title == title && editor.string == source as String, "keep the caller until fmt.odin is ready")
        release.finish()
        try await wait("open the chosen package file") { document.fileURL == destination?.url }
        try require(document.window.title.hasSuffix("fmt.odin") && editor.string == destination?.text
                    && editor.selectedRange().location == 0, "open fmt.odin at the package position with its own title")
        lsp.definitionMenuForCheck?.update()
        try require(lsp.definitionMenuForCheck?.items.allSatisfy { !$0.isEnabled } == true,
                    "disable choices after leaving their source")
    }

    private static func checkImportColor(in document: DocumentWindow) async throws {
        let editor = document.editor
        guard let highlighting = editor.syntaxHighlighting else { throw Failure(detail: "attach Odin highlighting") }
        let original = editor.string
        let source = original as NSString
        let name = source.range(of: "fmt")
        let prefix = source.range(of: "core:")
        try await wait("color the imported package with OLS") {
            highlighting.semanticSpansForCheck.contains { $0.range == name && $0.color == .type }
                && highlighting.syntaxCoveredRangeForCheck != nil
        }
        func checkColors() throws {
            try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
            try SyntaxCheck.requireGlyphColors(in: prefix, document: document, expected: .string)
        }
        try checkColors()
        let (pending, release) = AsyncStream<Void>.makeStream()
        highlighting.beforeInstallSemanticTokensForCheck = {
            for await _ in pending { break }
        }
        defer {
            release.finish()
            highlighting.beforeInstallSemanticTokensForCheck = nil
        }
        let edit = source.range(of: "result")
        editor.insertText("s", replacementRange: NSRange(location: edit.upperBound, length: 0))
        try checkColors()
        try await wait("install Tree-sitter colors with the OLS reply held") {
            highlighting.syntaxCoveredRangeForCheck != nil
        }
        try checkColors()
        release.finish()
        try await wait("install the fresh OLS colors") { !highlighting.needsFullSemanticTokensForCheck }
        try checkColors()

        let (treePending, releaseTree) = AsyncStream<Void>.makeStream()
        highlighting.expireForegroundParseForCheck = true
        highlighting.beforeInstallTreeTokensForCheck = {
            for await _ in treePending { break }
        }
        defer {
            releaseTree.finish()
            highlighting.beforeInstallTreeTokensForCheck = nil
            highlighting.expireForegroundParseForCheck = false
        }
        editor.undoManager?.undo()
        try require(editor.string == original, "undo the typing fixture")
        try checkColors()
        try await wait("install OLS colors while Tree-sitter is held") { !highlighting.needsFullSemanticTokensForCheck }
        try checkColors()
        releaseTree.finish()
        try await wait("install the fresh import string") { highlighting.syntaxCoveredRangeForCheck != nil }
        try checkColors()
    }

    private static func checkEditingImportPath(in document: DocumentWindow) async throws {
        let editor = document.editor
        guard let highlighting = editor.syntaxHighlighting else { throw Failure(detail: "attach Odin highlighting") }
        let source = editor.string
        let name = (source as NSString).range(of: "scanner")
        let directory = (source as NSString).range(of: "core:text/")
        try await wait("color the nested import with OLS") {
            highlighting.semanticSpansForCheck.contains { $0.range == name && $0.color == .type }
                && highlighting.syntaxCoveredRangeForCheck != nil
        }
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
        let (pending, release) = AsyncStream<Void>.makeStream()
        var held = false
        highlighting.beforeInstallSemanticTokensForCheck = {
            held = true
            for await _ in pending { break }
        }
        defer {
            release.finish()
            highlighting.beforeInstallSemanticTokensForCheck = nil
        }
        let last = NSRange(location: name.upperBound - 1, length: 1)
        editor.setSelectedRange(NSRange(location: name.upperBound, length: 0))
        editor.deleteBackward(nil)
        try require(editor.string == (source as NSString).replacingCharacters(in: last, with: ""),
                    "backspace inside the nested import")
        try SyntaxCheck.requireGlyphColors(in: NSRange(location: name.location, length: name.length - 1),
                                           document: document, expected: .type)
        editor.insertText("r", replacementRange: editor.selectedRange())
        try require(editor.string == source, "type the end of the imported package name")
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
        try await wait("hold OLS after editing the import") { held && highlighting.syntaxCoveredRangeForCheck != nil }
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
        try SyntaxCheck.requireGlyphColors(in: directory, document: document, expected: .string)
        release.finish()
        try await wait("install OLS after editing the import") { !highlighting.needsFullSemanticTokensForCheck }
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)

        highlighting.beforeInstallSemanticTokensForCheck = nil
        highlighting.expireForegroundParseForCheck = true
        let (treePending, releaseTree) = AsyncStream<Void>.makeStream()
        highlighting.beforeInstallTreeTokensForCheck = {
            for await _ in treePending { break }
        }
        defer {
            releaseTree.finish()
            highlighting.beforeInstallTreeTokensForCheck = nil
            highlighting.expireForegroundParseForCheck = false
        }
        let tail = NSRange(location: directory.upperBound - 1, length: 1 + name.length)
        let parent = (source as NSString).range(of: "text", options: [], range: directory)
        editor.setSelectedRange(tail)
        editor.insertText("", replacementRange: editor.selectedRange())
        try SyntaxCheck.requireGlyphColors(in: parent, document: document, expected: .type)
        try await wait("install OLS with the import parse held") { !highlighting.needsFullSemanticTokensForCheck }
        try SyntaxCheck.requireGlyphColors(in: parent, document: document, expected: .type)
        editor.insertText("/scanner", replacementRange: editor.selectedRange())
        try require(editor.string == source, "restore the nested import after typing its final component")
        try SyntaxCheck.requireGlyphColors(in: directory, document: document, expected: .string)
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
        releaseTree.finish()
        try await wait("install the nested import parse") { highlighting.syntaxCoveredRangeForCheck != nil }
        try SyntaxCheck.requireGlyphColors(in: directory, document: document, expected: .string)
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
        editor.breakUndoCoalescing()
    }

    private static func checkTypingCompoundLiteral(_ type: String, expireForegroundParse: Bool,
                                                   in document: DocumentWindow) async throws {
        let editor = document.editor
        guard let highlighting = editor.syntaxHighlighting else { throw Failure(detail: "attach Odin highlighting") }
        let source = editor.string
        let expression = (source as NSString).range(of: "return \(type)")
        let name = NSRange(location: expression.upperBound - type.utf16.count, length: type.utf16.count)
        let afterName = NSRange(location: name.upperBound, length: 0)
        try await wait("color \(type) in the return expression") {
            highlighting.semanticSpansForCheck.contains { $0.range == name && $0.color == .type }
                && highlighting.syntaxCoveredRangeForCheck != nil
        }
        func checkType(_ phase: String) throws {
            do {
                try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .type)
            } catch {
                let local = highlighting.treeSpansForCheck.filter { NSIntersectionRange($0.range, name).length > 0 }
                let semantic = highlighting.semanticSpansForCheck.filter { NSIntersectionRange($0.range, name).length > 0 }
                throw Failure(detail: "\(type) \(phase): \(error.localizedDescription) Tree-sitter: \(local), OLS: \(semantic)")
            }
        }
        try checkType("before typing")

        let (pending, release) = AsyncStream<Void>.makeStream()
        var held = false
        highlighting.expireForegroundParseForCheck = expireForegroundParse
        highlighting.beforeInstallSemanticTokensForCheck = {
            held = true
            for await _ in pending { break }
        }
        defer {
            highlighting.expireForegroundParseForCheck = false
            highlighting.beforeInstallSemanticTokensForCheck = nil
            release.finish()
        }
        document.focusContent()
        editor.setSelectedRange(afterName)
        try LanguageServerEditingCheck.key(33, "{", in: document, modifiers: .shift)
        try require(editor.string == (source as NSString).replacingCharacters(in: afterName, with: "{}")
                    && editor.selectedRange() == NSRange(location: afterName.location + 1, length: 0),
                    "insert a matched pair of braces after \(type) and place the caret between them")
        try checkType("on the first frame after opening the literal")
        try await wait("hold OLS after parsing the compound literal") { held && highlighting.syntaxCoveredRangeForCheck != nil }
        try checkType("with the new parse and OLS held")
        release.finish()
        try await wait("install OLS after opening the literal") { !highlighting.needsFullSemanticTokensForCheck }
        try require(highlighting.semanticSpansForCheck.contains { $0.range == name && $0.color == .type },
                    "decode the OLS type range for \(type) without including the braces")
        try checkType("with updated OLS")
        editor.deleteBackward(nil)
        try require(editor.string == source, "Backspace removes the brace pair")
        try checkType("on the first frame after deleting the braces")
        try await wait("recolor the restored bare type") { !highlighting.needsFullSemanticTokensForCheck }
        try checkType("after removing the braces")
        editor.breakUndoCoalescing()
    }

    private static func checkEditingLocalName(in document: DocumentWindow) async throws {
        let editor = document.editor
        guard let highlighting = editor.syntaxHighlighting else { throw Failure(detail: "attach Odin highlighting") }
        let source = editor.string as NSString
        let name = source.range(of: "child_loc")
        try await wait("color the local binding before editing") {
            highlighting.semanticSpansForCheck.contains { $0.range == name && $0.color == .property }
                && highlighting.syntaxCoveredRangeForCheck != nil
        }
        try SyntaxCheck.requireGlyphColors(in: name, document: document, expected: .property)
        let (pending, release) = AsyncStream<Void>.makeStream()
        var held = false
        var holdsTree = false
        var treeIsHeld = false
        highlighting.beforeInstallSemanticTokensForCheck = {
            held = true
            for await _ in pending { break }
        }
        highlighting.beforeInstallTreeTokensForCheck = {
            treeIsHeld = true
            defer { treeIsHeld = false }
            while holdsTree && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
        }
        defer {
            highlighting.beforeInstallSemanticTokensForCheck = nil
            highlighting.beforeInstallTreeTokensForCheck = nil
            highlighting.expireForegroundParseForCheck = false
            holdsTree = false
            release.finish()
        }
        func checkName(_ spelling: String, _ phase: String) throws {
            let range = NSRange(location: name.location, length: spelling.utf16.count)
            try require((editor.string as NSString).substring(with: range) == spelling, "edit the local binding: \(phase)")
            do {
                try SyntaxCheck.requireGlyphColors(in: range, document: document, expected: .property)
                try SyntaxCheck.requireGlyphColors(in: (editor.string as NSString).range(of: "213"),
                                                   document: document, expected: .number)
            } catch {
                throw Failure(detail: "\(spelling) \(phase): \(error.localizedDescription)")
            }
        }
        func type(_ text: String, at offset: Int, replacing length: Int = 0) {
            editor.setSelectedRange(NSRange(location: name.location + offset, length: length))
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        document.focusContent()
        type("c", at: 4, replacing: 1)
        try checkName("chilc_loc", "on the first frame after replacing a letter")
        type("2", at: name.length)
        try checkName("chilc_loc2", "on the first frame after the suffix")
        try await wait("hold OLS after the local rename parses") { held && highlighting.syntaxCoveredRangeForCheck != nil }
        try checkName("chilc_loc2", "after Tree-sitter while OLS is held")
        release.finish()
        try await wait("publish the new local binding") { !highlighting.needsFullSemanticTokensForCheck }
        try checkName("chilc_loc2", "with fresh OLS")

        highlighting.beforeInstallSemanticTokensForCheck = nil
        highlighting.expireForegroundParseForCheck = true
        holdsTree = true
        type("é_", at: 0)
        try checkName("é_chilc_loc2", "after inserting a Unicode prefix")
        type("X", at: 5)
        try checkName("é_chiXlc_loc2", "after inserting a letter in the middle")
        editor.deleteBackward(nil)
        try checkName("é_chilc_loc2", "after Backspace in the middle")
        type("child_loc", at: 0, replacing: "é_chilc_loc2".utf16.count)
        try checkName("child_loc", "after replacing the whole name")
        try require(editor.string == source as String, "restore the local binding fixture")
        try await wait("refresh OLS while the name edits are held in Tree-sitter") {
            treeIsHeld && !highlighting.needsFullSemanticTokensForCheck
        }
        try checkName("child_loc", "after OLS while Tree-sitter is held")
        holdsTree = false
        try await wait("publish the unchanged local declaration in Tree-sitter") {
            highlighting.syntaxCoveredRangeForCheck != nil
        }
        try checkName("child_loc", "after both layers refresh")

        let expression = source.range(of: "child_loc+second_loc")
        let plus = expression.location + name.length
        editor.setSelectedRange(NSRange(location: plus + 1, length: 0))
        editor.deleteBackward(nil)
        let joined = NSRange(location: expression.location, length: expression.length - 1)
        try require((editor.string as NSString).substring(with: joined) == "child_locsecond_loc",
                    "join two identifiers by deleting their operator")
        try SyntaxCheck.requireGlyphColors(in: joined, document: document, expected: .plain)
        editor.insertText("+", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(editor.string == source as String, "restore the two operands")
        try await wait("restore the semantic token after splitting the operands") { !highlighting.needsFullSemanticTokensForCheck }
        try SyntaxCheck.requireGlyphColors(in: NSRange(location: expression.location, length: name.length),
                                           document: document, expected: .property)

        let line = source.lineRange(for: name)
        let commentOffset = line.location
        editor.setSelectedRange(NSRange(location: commentOffset, length: 0))
        editor.insertText("//", replacementRange: NSRange(location: NSNotFound, length: 0))
        let commentedName = NSRange(location: name.location + 2, length: name.length)
        try await wait("classify the old binding as a comment") { highlighting.syntaxCoveredRangeForCheck != nil }
        try SyntaxCheck.requireGlyphColors(in: commentedName, document: document, expected: .comment)
        editor.setSelectedRange(NSRange(location: commentOffset, length: 2))
        editor.deleteBackward(nil)
        try require(editor.string == source as String, "restore the uncommented fixture")
        editor.breakUndoCoalescing()
    }

    private static func checkSplittingNames(in app: Edit, document: DocumentWindow, root: URL) async throws {
        let file = root.appending(path: "Split.odin")
        let source = """
            package split
            AbsLoc :: struct {}
            main :: proc() {
                child_loc := 213
                _ = child_loc
            }
            """
        try source.write(to: file, atomically: true, encoding: .utf8)
        try require(try await app.openFile(file, in: document) === document, "open the Odin name-splitting fixture")
        try await checkSplittingName("child_loc", after: "child", color: .property, expires: true, in: document)
        try await checkSplittingName("AbsLoc", after: "Abs", color: .type, expires: false, in: document)
    }

    private static func checkSplittingName(_ spelling: String, after prefix: String, color: SyntaxColor,
                                           expires: Bool, in document: DocumentWindow) async throws {
        let editor = document.editor
        guard let highlighting = editor.syntaxHighlighting else { throw Failure(detail: "attach Odin highlighting") }
        let source = editor.string as NSString
        let name = source.range(of: spelling)
        let left = NSRange(location: name.location, length: prefix.utf16.count)
        let gap = NSRange(location: left.upperBound, length: 1)
        let right = NSRange(gap.upperBound..<(name.upperBound + 1))
        try await wait("color \(spelling) before splitting") {
            highlighting.semanticSpansForCheck.contains { $0.range == name && $0.color == color }
                && highlighting.syntaxCoveredRangeForCheck != nil
        }

        let (pending, release) = AsyncStream<Void>.makeStream()
        var held = false
        highlighting.beforeInstallSemanticTokensForCheck = {
            held = true
            for await _ in pending { break }
        }
        defer {
            release.finish()
            highlighting.beforeInstallSemanticTokensForCheck = nil
        }
        func checkColors(_ leftColor: SyntaxColor, _ rightColor: SyntaxColor, _ phase: String) throws {
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            do {
                try SyntaxCheck.requireGlyphColors(in: left, document: document, expected: leftColor)
                try SyntaxCheck.requireGlyphColors(in: right, document: document, expected: rightColor)
            } catch {
                throw Failure(detail: "\(spelling) \(phase): \(error.localizedDescription)")
            }
        }

        document.focusContent()
        let insertion = NSRange(location: gap.location, length: 0)
        let expected = source.replacingCharacters(in: insertion, with: " ")
        editor.setSelectedRange(insertion)
        editor.insertText(" ", replacementRange: insertion)
        if editor.string != expected {
            let actual = editor.string as NSString
            let line = actual.lineRange(for: NSRange(location: min(insertion.location, actual.length), length: 0))
            throw Failure(detail: "split \(spelling) with a space, found \(actual.substring(with: line).debugDescription)")
        }
        try checkColors(color, color, "on the first split frame")
        try require(!highlighting.semanticSpansForCheck.contains { NSIntersectionRange($0.range, gap).length > 0 },
                    "leave the inserted space outside the inherited tokens")
        try await wait("hold OLS while Tree-sitter classifies the split \(spelling)") {
            held && highlighting.syntaxCoveredRangeForCheck != nil
        }
        try checkColors(color, color, "while OLS is pending")
        if expires {
            try await wait("expire both temporary fragments while OLS is held") {
                !highlighting.semanticSpansForCheck.contains { $0.provisional && ($0.range == left || $0.range == right) }
            }
            try checkColors(.plain, .plain, "after the provisional timeout")
        }
        release.finish()
        try await wait("publish OLS tokens for the split \(spelling)") { !highlighting.needsFullSemanticTokensForCheck }
        try checkColors(expires ? .plain : color, color, "after OLS responds")

        highlighting.beforeInstallSemanticTokensForCheck = nil
        editor.setSelectedRange(NSRange(location: gap.upperBound, length: 0))
        editor.deleteBackward(nil)
        try require(editor.string == source as String, "restore \(spelling) after the split")
        editor.breakUndoCoalescing()
        try await wait("color the restored \(spelling)") {
            !highlighting.needsFullSemanticTokensForCheck && highlighting.syntaxCoveredRangeForCheck != nil
        }
    }

    private static func checkTreeSitterBase(in app: Edit, document: DocumentWindow, root: URL) async throws {
        let file = root.appending(path: "SemanticBase.odin")
        let text = #"""
            package semantic_base
            import format "core:fmt"
            Scalar :: distinct int
            Direction :: enum { Left, Right = Left }
            Callback :: #type proc(value: int) -> int
            Bare_Callback :: proc(value: int) -> int
            Record :: struct { field: int, callback: Callback, dir: Direction }
            Constant :: 3
            @(private = "file", require_results)
            twice :: proc(value: int) -> int { return value * 2 }
            callback_value: Callback = twice
            C_NAME :: "puts"
            foreign import libc "system:c"
            foreign libc {
                @(link_name=C_NAME)
                print_c :: proc "c" (value: cstring) -> i32 ---
            }
            demo :: proc() {
                item := Record{field = Constant, callback = twice, dir = .Left}
                _ = Record{Constant, twice, .Left}
                _ = Scalar(2)
                _ = item.callback(3)
                _ = callback_value(4)
                _ = Direction.Right
                _ = format.println
                format.println(item.field)
            }
            pending :: proc(value: int) -> int {
                return

            """#
        try text.write(to: file, atomically: true, encoding: .utf8)
        try require(try await app.openFile(file, in: document) === document, "open the highlighting comparison fixture")
        let session = document.languageFeatures.session
        try await wait("start OLS highlighting for the comparison fixture", session: session) {
            session.supportsSemanticTokens
        }
        guard let tree = SyntaxEngine.spans(in: text, language: .odin),
              let semantic = try await session.semanticTokens() else {
            throw Failure(detail: "read Tree-sitter and live OLS colors")
        }

        let source = text as NSString
        let examples: [(context: String, token: String, tree: SyntaxColor?, ols: SyntaxColor)] = [
            ("Callback :: #type", "Callback", .type, .type),
            ("Bare_Callback :: proc", "Bare_Callback", nil, .type),
            ("Left, Right", "Right", .property, .property),
            ("Right = Left", "Left", nil, .property),
            ("field: int", "field", .property, .property),
            ("field = Constant", "field", .property, .property),
            ("callback = twice", "twice", nil, .function),
            ("dir = .Left", "Left", .property, .property),
            ("Record{Constant, twice", "Constant", nil, .property),
            ("Record{Constant, twice", "twice", nil, .function),
            ("Scalar(2)", "Scalar", nil, .type),
            ("item.callback(3)", "callback", nil, .property),
            ("callback_value(4)", "callback_value", nil, .property),
            ("Direction.Right", "Right", nil, .property),
            ("_ = format.println", "println", nil, .function),
            ("format.println(item.field)", "println", nil, .function),
            ("format.println(item.field)", "field", nil, .property),
            (#"private = "file", require_results"#, "require_results", .property, .property),
            ("link_name=C_NAME", "link_name", .property, .property),
            ("link_name=C_NAME", "C_NAME", nil, .property),
            ("print_c :: proc", "print_c", .function, .function),
            ("pending :: proc", "pending", nil, .function),
        ]
        for example in examples {
            let context = source.range(of: example.context)
            try require(context.location != NSNotFound, "find \(example.context) in the fixture")
            let token = source.range(of: example.token, options: [], range: context)
            try require(token.location != NSNotFound, "find \(example.token) in \(example.context)")
            let captures = tree.filter { NSIntersectionRange($0.range, token).length > 0 }
            if let expected = example.tree {
                try require(captures.count == 1 && captures.first?.color == expected && captures.first?.range == token,
                            "paint \(example.token) as \(expected) in \(example.context)")
            } else {
                try require(captures.isEmpty, "leave \(example.token) in \(example.context) to OLS")
            }
            try require(semantic.contains { $0.range == token && $0.color == example.ols },
                        "receive the \(example.ols) OLS color for \(example.token) in \(example.context)")
        }
        for token in semantic {
            try require(!tree.contains { $0.color != token.color && NSIntersectionRange($0.range, token.range).length > 0 },
                        "agree on the color of \(source.substring(with: token.range)) wherever the layers overlap")
        }
    }

    private static func checkImportHover(_ importPath: String, in document: DocumentWindow,
                                         capture: (NSView, String) throws -> Void) async throws {
        let editor = document.editor
        let path = (editor.string as NSString).range(of: importPath)
        guard path.location != NSNotFound, let name = importPath.split(separator: ":").last else {
            throw Failure(detail: "find \(importPath) in the fixture")
        }
        let word = NSRange(location: path.upperBound - name.utf16.count, length: name.utf16.count)
        let response = await document.languageFeatures.hover(at: word.location + 1, word: word)
        try require(response?.range == word, "anchor the package hover at the import in the current file")

        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let glyphs = editor.highlightRects(for: [word]).first,
              let move = NSEvent.mouseEvent(with: .mouseMoved,
                  location: editor.convert(NSPoint(x: glyphs.midX, y: glyphs.midY), to: nil),
                  modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: document.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { throw Failure(detail: "create the pointer event over the Odin import") }
        editor.mouseMoved(with: move)
        try await wait("show the live \(importPath) hover") { editor.languageHoverWindowForCheck != nil }
        defer { editor.cancelOperation(nil) }
        guard let panel = editor.languageHoverWindowForCheck, let view = panel.contentView,
              let declaration = hoverBody("Declaration", in: view),
              let documentation = hoverBody("Description", in: view)
        else { throw Failure(detail: "show separate declaration and documentation sections for \(importPath)") }
        try require(!panel.isVisible && panel.alphaValue == 0, "keep the hover capture hidden")
        let signature = "\(name): package"
        try require(declaration.string == signature && declaration.isSelectable && documentation.isSelectable,
                    "render the selectable package signature in its own code block")
        let mono = EditorTextView.defaultFont.fontName
        try require(fontName(in: declaration, at: signature) == mono, "render the signature in the editor font")
        try require(documentation.enclosingScrollView?.hasVerticalScroller == true,
                    "keep the full package documentation scrollable")
        if name == "fmt" {
            try require(fontName(in: documentation, at: "I/O") == mono
                        && fontName(in: documentation, at: "General:") != mono,
                        "render inline code and prose with their respective fonts")
            try require(documentation.string.contains("General:\n%v")
                        && documentation.string.contains("\n%#v")
                        && fontName(in: documentation, at: "%#v") == mono,
                        "keep adjacent tab-indented format verbs on separate code lines")
            try capture(view, "")
        } else {
            try require(documentation.string.contains("compiler\nIMPORTANT NOTE(bill):")
                        && documentation.string.contains("\nImport Name:")
                        && documentation.string.contains("\nConstant Variables:")
                        && fontName(in: documentation, at: "type_info_of") == mono,
                        "preserve the authored line breaks and inline code in runtime documentation")
            try checkAlignedNamingFields(in: documentation)
            try capture(view, "runtime")
            let body = documentation.string as NSString
            let pattern = body.range(of: "File pattern")
            guard pattern.location != NSNotFound else { throw Failure(detail: "find the first table header") }
            let description = body.range(of: "Description", options: [], range: NSRange(
                location: pattern.upperBound, length: body.length - pattern.upperBound))
            try require(description.location != NSNotFound, "find the second table header")
            documentation.scrollRangeToVisible(pattern)
            let left = documentation.firstRect(forCharacterRange: pattern, actualRange: nil)
            let right = documentation.firstRect(forCharacterRange: description, actualRange: nil)
            try require(!left.isEmpty && !right.isEmpty && abs(left.midY - right.midY) < 1 && right.minX > left.maxX,
                        "show the Markdown table headers in separate columns on the same row")
            try capture(view, "runtime-table")
        }
    }

    private static func checkAlignedNamingFields(in view: NSTextView) throws {
        let labels = ["Package Name", "Import Name", "Types", "Enum Values", "Procedures", "Local Variables",
                      "Constant Variables"]
        let text = view.string as NSString
        let columns = try labels.map { label in
            let prefix = text.range(of: "\n\(label):\t")
            guard prefix.location != NSNotFound else { throw Failure(detail: "recognize the \(label) field") }
            let value = NSRange(location: prefix.upperBound, length: 1)
            let rect = view.firstRect(forCharacterRange: value, actualRange: nil)
            try require(!rect.isEmpty, "locate the rendered value for \(label)")
            return rect.minX
        }
        try require(columns.dropFirst().allSatisfy { abs($0 - columns[0]) < 1 },
                    "start all naming values in the same column")
        try require(OLSHover.alignedFields(in: "Alpha: one\nBravo: two\nGamma: three") == nil
                    && OLSHover.alignedFields(in: "Name:     A\nOther:  B\nThird:  C") == nil,
                    "leave prose and unevenly padded lines in their original layout")
    }

    private static func hoverBody(_ name: String, in view: NSView) -> NSTextView? {
        if view.identifier?.rawValue == "EditorLanguageHover.\(name).body" { return view as? NSTextView }
        return view.subviews.lazy.compactMap { hoverBody(name, in: $0) }.first
    }

    private static func fontName(in view: NSTextView, at text: String) -> String? {
        let index = (view.string as NSString).range(of: text).location
        guard index != NSNotFound else { return nil }
        return (view.textStorage?.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.fontName
    }

    private static func wait(_ detail: String, session: LanguageServerSession? = nil,
                             until condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            if let session, let failure = session.failureReason {
                throw Failure(detail: "\(detail) (\(failure))")
            }
            if session?.state == .notOnPATH { throw Failure(detail: "ols is not on PATH") }
            guard ContinuousClock.now < deadline else { throw Failure(detail: detail) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private static func require(_ condition: Bool, _ detail: String) throws {
        guard condition else { throw Failure(detail: detail) }
    }
}
