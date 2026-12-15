import AppKit

@MainActor
enum LanguageServerCheck {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Zig LSP check: \(message)" }
    }

    static func run(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void,
                    captureHover: (NSView, String) throws -> Void,
                    captureServers: (NSView, LanguageServerCommand) throws -> Void) async throws {
        try await checkCardMarginsOnOpen(capture: captureHover)
        try checkHoverPlacement()
        try checkHoverLayout(in: document.window, capture: captureHover)
        try checkMarkdownBlocks(in: document.window, capture: captureHover)
        try checkStructuredHover(in: document.window, capture: captureHover)
        try checkSymbolRanking()
        let folder = FileManager.default.temporaryDirectory.appending(path: "ZLS fixture \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? FileManager.default.removeItem(at: folder)
        }
        let root = FileBuffer.canonicalURL(folder)
        app.workspaceLanguageServers.setStopped(true, for: .zigAnalyzer, in: root)
        try checkPathOrder(in: root)
        let empty = root.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let main = root.appending(path: "main.zig")
        let helper = root.appending(path: "helper.zig")
        let third = root.appending(path: "other use.zig")
        let solo = root.appending(path: "solo.zig")
        let notes = root.appending(path: "Notes.txt")
        let font = root.appending(path: "Font Types #é.zig")
        let typed = root.appending(path: "Typed.zig")
        let mainText = """
            const helper = @import("helper.zig");
            const third = @import("other use.zig");
            pub fn run() usize { const emoji = "👋"; _ = emoji; return helper.identify() + third.useIt(); }
            fn first() usize { const shadowed = 1; return shadowed; }
            fn second() usize { const shadowed = 2; return shadowed; }

            """
        let helperText = """
            /// Returns a value.
            ///
            /// - See the caller for an example.
            pub fn identify() usize { return 7; }
            fn local() usize { return identify(); }

            """
        let thirdText = """
            const helper = @import("helper.zig");
            pub fn useIt() usize { return helper.identify(); }

            """
        let soloText = """
            fn onlyValue() usize { return 11; }
            pub fn run() usize { return onlyValue(); }

            """
        for (url, text) in [(main, mainText), (helper, helperText), (third, thirdText), (solo, soloText), (notes, "Notes\n")] {
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let fontText = "/// Display variant.\r\n\r\npub const FontVariant = struct { bold: bool };\r\n"
        let typedText = """
            const std = @import("std");
            const text_mod = @import("Font Types #é.zig");
            pub fn select() void {
                const variant = text_mod.FontVariant{ .bold = true };
                std.log.debug("Ready", .{});
                _ = variant;
            }
            """
        try fontText.write(to: font, atomically: true, encoding: .utf8)
        try typedText.write(to: typed, atomically: true, encoding: .utf8)

        let lsp = document.languageFeatures
        guard let zls = lsp.session(for: .zls) else { throw Failure("find the ZLS fixture session") }
        document.setFolder(empty)
        try await wait("finish discovering an unrelated folder") { lsp.session.state == .stopped }
        try expect(!lsp.statusButton.isHidden && lsp.statusIndicatorForCheck == nil,
                   "keep process usage available without a language server")
        document.setFolder(root)
        try await wait("discover ZLS while an untitled buffer is active") { lsp.statusIndicatorForCheck == .partial }
        try expect(try await app.openFile(notes, in: document) === document, "open a non-Zig file in the project folder")
        try expect(lsp.statusIndicatorForCheck == .partial && zls.canStop, "keep folder controls available over a text file")
        let clipboardTitles = ["Cut", "Copy", "Paste"]
        let plainMenu = try editorMenu(in: document, at: NSRange(location: 0, length: 5))
        try expect(plainMenu.items.map(\.title) == clipboardTitles && !plainMenu.allowsContextMenuPlugIns &&
                   !plainMenu.automaticallyInsertsWritingToolsItems && document.editor.writingToolsBehavior == .none,
                   "plain text keeps only editor commands when AppKit prepares the contextual menu")
        try expect(try await app.openFile(main, in: document) === document, "open the Zig fixture")
        try await wait("initialize ZLS from PATH (\(lsp.session.state.title))") { lsp.session.supportsDefinition }
        guard let zlsPID = zls.processIdentifier else { throw Failure("find the running ZLS process") }
        try await wait("attribute the live ZLS process to its own card in the background") {
            (app.processUsage.readings[.languageServer(zlsPID)]?.memoryBytes ?? 0) > 0
        }
        document.window.layoutIfNeeded()
        let button = lsp.statusButton
        try expect(!button.isHidden && button.title.isEmpty && button.image != nil && lsp.statusIndicatorForCheck == .partial,
                   "show partial readiness as an icon without a title")
        guard let panelButtons = document.window.documentHeader?.rightHeader else { throw Failure("find the panel controls beside Language Servers") }
        try expect(button.window === document.window &&
                   button.convert(button.bounds, to: nil).maxX <= panelButtons.convert(panelButtons.bounds, to: nil).minX,
                   "anchor Language Servers in the document header before the panel controls")
        try expect(zls.canStop && zls.canRestart && !zls.canStart, "ready ZLS controls")
        let readyControls = try checkPopoverControls(in: lsp, toggle: .stop, capture: captureServers)
        try await checkDocumentHighlights(in: document, capture: captureHover)
        try await ControlPanel(app: app).checkSymbols(in: document, documentSymbol: "run", workspaceSymbol: "identify",
                                                       workspaceFile: helper, workspaceSource: notes, capture: captureHover)
        try await wait("restore the main Zig fixture after checking symbol navigation") { lsp.session.supportsDefinition }

        let use = (mainText as NSString).range(of: "identify")
        try expect(await lsp.probe(at: use.location + 2, word: use) == use, "definition link over Unicode source")
        let hover = await lsp.hover(at: use.location + 2, word: use)
        try expect(hover?.isMarkdown == true && hover?.text.contains("Returns a value.") == true && hover?.range == use,
                   "ZLS returns fenced Markdown and the symbol range")
        try await checkEditorHoverAndClick(in: document, word: use)
        let declaration = (helperText as NSString).range(of: "identify")
        try await wait("open cross-file definition at its start") {
            document.fileURL == helper && document.editor.selectedRange().location == declaration.location
        }
        await app.navigate(.back, in: document)
        try expect(document.fileURL == main && NSLocationInRange(document.editor.selectedRange().location, use),
                   "Go Back returns to the clicked symbol")
        try await wait("synchronize the caller for context-menu navigation") { lsp.session.supportsDefinition }
        document.editor.setCaretSelections([NSRange(location: 0, length: 0)])
        let crossFileMenu = try editorMenu(in: document, at: use)
        let goToDefinition = crossFileMenu.indexOfItem(withTitle: "Go to Definition")
        try expect(goToDefinition >= 0, "offer Go to Definition on the cross-file symbol")
        var releaseRecord: CheckedContinuation<Void, Never>?
        app.recentFiles.holdFileRecordForCheck = { url in
            guard FileBuffer.canonicalURL(url) == helper else { return }
            await withCheckedContinuation { releaseRecord = $0 }
        }
        defer {
            app.recentFiles.holdFileRecordForCheck = nil
            releaseRecord?.resume()
        }
        crossFileMenu.performActionForItem(at: goToDefinition)
        try await wait("hold recording of the opened definition") { releaseRecord != nil }
        try expect(document.fileURL == helper && document.editor.selectedRange().location == declaration.location,
                   "the first presentation already selects the definition while recent-file history is pending")
        let generation = document.openRequestGeneration
        let back = Task { await app.navigate(.back, in: document) }
        try await wait("Back starts from the visible definition before the recent-file update completes") {
            document.openRequestGeneration != generation
        }
        app.recentFiles.holdFileRecordForCheck = nil
        releaseRecord?.resume()
        releaseRecord = nil
        await back.value
        try expect(document.fileURL == main && NSLocationInRange(document.editor.selectedRange().location, use),
                   "immediate Back returns to the clicked symbol even when the caret was elsewhere")
        await app.navigate(.forward, in: document)
        try expect(document.fileURL == helper && document.editor.selectedRange().location == declaration.location,
                   "Go Forward restores the original definition target")

        try await wait("reuse ZLS in the definition file") { lsp.session.supportsReferences }
        lsp.followLink(at: declaration.location + 2, word: declaration)
        try await wait("open multi-file References") { document.sidebarMode == .references && document.isSidebarVisible }
        document.window.layoutIfNeeded()
        guard let table = descend(document.window.contentView, matching: { $0.accessibilityLabel() == "Reference Results" }) as? SidebarResultTable,
              let isHeader = table.isFileHeader else { throw Failure("show the shared References table") }
        let headings = (0..<table.numberOfRows).filter(isHeader)
        try expect(headings.count >= 2 && table.numberOfRows > headings.count + 1 && table.selectedRow > 0,
                   "all reference file groups and their rows are visible when the list opens")
        let selected = table.selectedRow
        table.selectRowIndexes(IndexSet(integer: headings[1]), byExtendingSelection: false)
        try expect(table.selectedRow == selected, "file headings cannot receive selection")
        let row = headings[1] + 1
        let previous = headings[1] - 1
        try clickRow(previous, in: table, window: document.window)
        try expect(table.selectedRow == previous && document.window.firstResponder === table,
                   "clicking a result selects it without entering the editor (expected \(previous), selected \(table.selectedRow), focus \(String(describing: document.window.firstResponder)))")
        table.keyDown(with: try key(125, character: "\u{F701}", in: document.window))
        try expect(table.selectedRow == row, "Down skips the next file heading")
        try await wait("preview the next file with focus remaining in References") {
            document.fileURL != helper && document.window.firstResponder === table
        }
        try capture(document.window)
        table.keyDown(with: try key(49, character: " ", in: document.window))
        try await wait("Space transfers focus to the reference in the editor") { document.window.firstResponder === document.editor }
        try expect(document.sidebarMode == .references && table.selectedRow == row, "retain the reference list and selection after activation")
        document.window.makeFirstResponder(table)
        table.keyDown(with: try key(36, character: "\r", in: document.window))
        try await wait("Return also transfers focus to the reference") { document.window.firstResponder === document.editor }
        await app.navigate(.back, in: document)
        try expect(document.fileURL == helper && document.editor.selectedRange().location == declaration.location + 2,
                   "Go Back returns to the symbol that produced the references")

        try expect(try await app.openFile(solo, in: document) === document, "open the single-use fixture")
        try await wait("synchronize the single-use fixture") { lsp.session.supportsReferences }
        let first = (soloText as NSString).range(of: "onlyValue")
        let last = (soloText as NSString).range(of: "onlyValue", options: .backwards)
        lsp.followLink(at: first.location + 2, word: first)
        try await wait("follow the single use without opening a new References view") {
            document.editor.selectedRange().location == last.location
        }
        let symbolTitles = ["Go to Definition", "Find References", "", "Rename…", ""]
        let whitespace = try editorMenu(in: document, at: NSRange(location: first.location - 1, length: 1))
        try expect(whitespace.items.map(\.title) == clipboardTitles, "whitespace offers only clipboard commands")
        let offSymbol = NSRange(location: 0, length: 0)
        document.editor.setCaretSelections([offSymbol])
        let definitionMenu = try editorMenu(in: document, at: last, controlClick: true)
        try expect(definitionMenu.items.map(\.title) == symbolTitles + clipboardTitles,
                   "symbol navigation, rename and clipboard commands appear in separate groups in that order")
        definitionMenu.performActionForItem(at: definitionMenu.indexOfItem(withTitle: "Go to Definition"))
        try await wait("navigate to the clicked symbol's definition with the caret elsewhere") {
            document.editor.selectedRange().location == first.location
        }
        document.editor.setCaretSelections([offSymbol])
        let referencesMenu = try editorMenu(in: document, at: first)
        try expect(document.editor.selectedRange() == offSymbol, "constructing the menu leaves the caret in place")
        referencesMenu.performActionForItem(at: referencesMenu.indexOfItem(withTitle: "Find References"))
        try await wait("find the clicked symbol's reference with the caret elsewhere") {
            document.editor.selectedRange().location == last.location
        }
        document.editor.setCaretSelections([offSymbol])
        let renameMenu = try editorMenu(in: document, at: last)
        renameMenu.performActionForItem(at: renameMenu.indexOfItem(withTitle: "Rename…"))
        try await wait("focus the clicked symbol inside the editor with the caret elsewhere") {
            document.window.firstResponder === document.editor && document.editor.renameRange == last &&
                document.editor.selectedRange() == last
        }
        document.editor.cancelOperation(nil)
        try expect(document.editor.renameRange == nil && document.editor.selectedRange() == offSymbol,
                   "cancel the context rename and keep the original caret")

        try expect(try await app.openFile(typed, in: document) === document, "open the referenced-type fixture")
        try await wait("synchronize the referenced-type fixture") { lsp.session.supportsHover }
        if let stale = definitionMenu.item(withTitle: "Go to Definition") {
            try expect(!lsp.validateUserInterfaceItem(stale), "ignore the old symbol action after switching files")
        }
        let debug = (typedText as NSString).range(of: "debug")
        let debugHover = await lsp.hover(at: debug.location + 1, word: debug)
        let debugSections = debugHover.flatMap { ZLSHover(markdown: $0.text) }
        try expect(debugHover?.isMarkdown == true && debugSections?.declaration.hasPrefix("fn debug(") == true &&
                   debugSections?.types.first?.hasPrefix("fn (") == true && debugSections?.documentation?.contains("debug message") == true,
                   "parse the standard library's debug function from live ZLS output")
        let variant = (typedText as NSString).range(of: "variant")
        let typeLine = (fontText as NSString).range(of: "pub const FontVariant").location
        try await checkHoverDefinitionLink(in: document, word: variant, file: font, lineOffset: typeLine) { view in
            try captureHover(view, "hover")
        }
        await app.navigate(.back, in: document)
        try expect(document.fileURL == typed && document.editor.selectedRange().location == variant.location,
                   "Go Back returns to the word whose hover was followed")

        try await wait("enable Stop for the returned Zig document") { lsp.canPerform(.stop) }
        guard let zlsCard: NSView = statusView("card.zls", in: lsp.statusPopoverForCheck),
              let stop: NSButton = statusView("toggle", in: zlsCard), stop.isEnabled, stop.title == "Stop"
        else { throw Failure("find the enabled Stop button in the ZLS card") }
        stop.performClick(nil)
        try await wait("stop ZLS") { zls.state == .stopped }
        try expect(lsp.canPerform(.start) && !document.editor.languageInteractionEnabled, "stop disables language gestures")
        try expect(lsp.statusIndicatorForCheck == .stopped, "show the stopped workspace in red")
        let stoppedControls = try checkPopoverControls(in: lsp, toggle: .start, capture: captureServers)
        try expect(readyControls == stoppedControls, "switching between Start and Stop keeps both controls in place")
        try expect(try await app.openFile(main, in: document) === document, "navigate after stopping ZLS")
        try await wait("resolve the stopped document's workspace") { lsp.canPerform(.start) }
        try expect(zls.state == .stopped, "stop holds while switching files in the same project")
        let stoppedMenu = try editorMenu(in: document, at: use)
        try expect(stoppedMenu.items.map(\.title) == clipboardTitles, "hide symbol commands when ZLS is stopped")
        guard let start = ControlCommand.languageServerCommands(for: document).first(where: { $0.id == "lsp.start" })
        else { throw Failure("find Start LSP in Command Mode") }
        try expect(start.isAvailable(in: document, focus: document.editor), "Start LSP is available in Command Mode")
        guard let startZLS: NSButton = statusView("toggle", in: zlsCard), startZLS.title == "Start", startZLS.isEnabled else {
            throw Failure("find the ZLS Start action while both Zig servers are stopped")
        }
        startZLS.performClick(nil)
        try await wait("start explicitly from the ZLS card") { zls.supportsHover }
        let unsaved = mainText.replacingOccurrences(of: "return helper.identify()", with: "return   helper.identify()")
        document.editor.string = unsaved
        lsp.documentTextChanged()
        let moved = (unsaved as NSString).range(of: "identify")
        try expect(moved != use, "test moves the unsaved symbol")
        guard let restart = ControlCommand.languageServerCommands(for: document).first(where: { $0.id == "lsp.restart" }) else {
            throw Failure("find Restart LSP in Command Mode")
        }
        restart.run(in: document)
        try await wait("restart the ready ZLS session with the Command Mode action") { zls.supportsHover }
        let updatedHover = await lsp.hover(at: moved.location + 2, word: moved)
        try expect(updatedHover?.range == moved && updatedHover?.text.contains("Returns a value.") == true,
                   "restart synchronizes unsaved text")
        try await LanguageServerRenameCheck.run(in: app, document: document, capture: captureHover)
    }

    private static func checkSymbolRanking() throws {
        let names = ["x_domain_min", "server_only_1", "main", "server_only_2"]
        let url = URL(fileURLWithPath: "/fixture/source.zig")
        let symbols = names.enumerated().map { line, name in
            let start = LSPPosition(line: line, character: 0)
            let location = LSPLocation(url: url, range: LSPRange(start: start, end: start))
            return LSPSymbol(name: name, detail: nil, kind: 12, location: location)
        }
        let workspace = ControlNavigation.symbolResults(symbols, query: "main", workspace: true, folder: nil,
                                                        alternateCharacters: [:])
        try expect(workspace.map(\.entry.title) == ["main", "x_domain_min", "server_only_1", "server_only_2"],
                   "rank the exact workspace symbol first and retain the server-only matches")
        let local = ControlNavigation.symbolResults(symbols, query: "main", workspace: false, folder: nil,
                                                    alternateCharacters: [:])
        try expect(local.map(\.entry.title) == ["main", "x_domain_min"], "rank the exact document symbol first")
    }

    private static func checkDocumentHighlights(in document: DocumentWindow, capture: (NSView, String) throws -> Void) async throws {
        guard let provider = document.editor.occurrenceHighlighting.semanticWordHighlights else {
            throw Failure("connect semantic word highlighting to the editor")
        }
        let source = document.editor.string as NSString
        let word = "shadowed"
        let wordRanges = try NSRegularExpression(pattern: word)
            .matches(in: source as String, range: NSRange(location: 0, length: source.length)).map(\.range)
        try expect(wordRanges.count == 4 && document.languageFeatures.session.supportsDocumentHighlight,
                   "use a ready semantic provider and two distinct symbols named \(word)")

        let bounds = NSRect(x: 0, y: 0, width: 590, height: 160)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        window.contentView = scroll
        defer { window.close() }
        editor.string = source as String
        editor.didChangeText()
        window.layoutIfNeeded()
        window.makeFirstResponder(editor)
        let highlights = editor.occurrenceHighlighting
        var requestCount = 0
        var holdReply = false
        highlights.semanticWordHighlights = { offset in
            requestCount += 1
            while holdReply && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            guard !Task.isCancelled else { return [] }
            return await provider(offset)
        }
        highlights.setSemanticWordSource(.zls)
        let firstSymbol = Array(wordRanges.prefix(2))
        let firstCaret = NSRange(location: wordRanges[1].location + 2, length: 0)
        editor.setCaretSelections([firstCaret])
        try await wait("highlight only references to the first local symbol") { highlights.wordRanges == firstSymbol }
        try expect(editor.selectedRange() == firstCaret, "semantic highlights do not change the caret")
        try capture(scroll, "document-highlights")

        let settledRequests = requestCount
        holdReply = true
        for length in 1...3 {
            editor.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
            let match = NSRange(location: wordRanges[0].location + 2, length: length)
            try expect(editor.selectedRange() == NSRange(location: firstCaret.location, length: length),
                       "extend the native selection within the symbol")
            try expect(highlights.wordRanges == firstSymbol, "keep semantic highlights on the first frame of selection")
            try await wait("update literal selection matches while keeping semantic highlights") {
                highlights.selectionRanges.contains(match)
            }
            try expect(highlights.wordRanges == firstSymbol, "keep semantic highlights beside the new literal matches")
        }
        try capture(scroll, "document-highlights-selection")
        try await Task.sleep(for: .milliseconds(100))
        try expect(requestCount == settledRequests, "reuse the document highlights within the same identifier")

        let remainingCharacters = wordRanges[1].upperBound - editor.selectedRange().upperBound
        for _ in 0...remainingCharacters {
            editor.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        }
        try expect(editor.selectedRange().upperBound > wordRanges[1].upperBound, "extend the selection past the identifier")
        try expect(highlights.wordRanges.isEmpty, "clear semantic highlights when the selection crosses the identifier")
        let secondCaret = NSRange(location: wordRanges[3].location + 2, length: 0)
        editor.setCaretSelections([secondCaret])
        try await wait("hold the response for the second symbol") { requestCount > settledRequests }
        try expect(highlights.wordRanges.isEmpty, "keep highlights cleared while a different symbol is pending")
        editor.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        holdReply = false
        try await wait("move highlights to the second local symbol") { highlights.wordRanges == Array(wordRanges.suffix(2)) }
        try expect(requestCount == settledRequests + 1, "reuse the pending request within the second identifier")
        highlights.setSemanticWordSource(nil)
        try await wait("fall back to all text matches when the semantic provider is unavailable") {
            highlights.wordRanges == wordRanges
        }
    }

    private static func checkPathOrder(in root: URL) throws {
        let first = root.appending(path: "first bin", directoryHint: .isDirectory)
        let second = root.appending(path: "second bin", directoryHint: .isDirectory)
        for directory in [first, second] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let executable = directory.appending(path: "zls")
            try Data().write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        let expected = FileIdentity.at(second.appending(path: "zls"))
        let selected = ShellEnvironment.executable(in: "\(second.path):\(first.path)", named: "zls").flatMap { FileIdentity.at($0) }
        try expect(expected != nil && selected == expected, "resolve PATH entries in order")
        try expect(ShellEnvironment.executable(in: root.path, named: "zls") == nil, "skip executables outside PATH")
    }

    static func checkFolderSettings(in app: Edit, document: DocumentWindow) async throws {
        let files = FileManager.default
        let workspace = files.temporaryDirectory.appending(path: "ZLS settings \(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? files.removeItem(at: workspace)
        }
        let project = workspace.appending(path: "project", directoryHint: .isDirectory)
        let config = project.appending(path: ".edit/zig.json")
        try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = project.appending(path: "build.zig")
        try "pub fn build(_: *@import(\"std\").Build) void {}\n".write(to: source, atomically: true, encoding: .utf8)

        let outerConfig = workspace.appending(path: ".edit/zig.json")
        try files.createDirectory(at: outerConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        let relativePath = ".edit/custom zls"
        let executable = workspace.appending(path: relativePath)
        let marker = URL(filePath: executable.path + ".started")
        // Record which executable started, then let the real server handle the protocol.
        try "#!/bin/sh\n: > \"$0.started\"\nexec zls \"$@\"\n".write(to: executable, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try JSONEncoder().encode(["zls_path": relativePath]).write(to: outerConfig)
        try Data(#"{"zls_path":"missing-zls"}"#.utf8).write(to: config)

        let lsp = document.languageFeatures
        guard let zls = lsp.session(for: .zls) else { throw Failure("find the ZLS settings session") }
        document.setFolder(FileBuffer.canonicalURL(workspace))
        try await wait("launch the outer folder's relative zls_path for its nested Zig project") {
            zls.workspaceRoot?.path == FileBuffer.canonicalURL(project).path
                && zls.state == .ready && files.fileExists(atPath: marker.path)
        }
        try expect(try await app.openFile(source, in: document) === document, "open the nested Zig project")
        document.setFolder(project)
        try await wait("report the newly opened folder's missing executable for the same project root") {
            zls.failureReason?.contains("missing-zls") == true
        }
        try Data("{".utf8).write(to: config, options: .atomic)
        lsp.perform(.restart, for: .zls)
        try await wait("report a malformed folder settings file") { zls.failureReason?.contains("JSON object") == true }

        try files.removeItem(at: marker)
        try JSONEncoder().encode(["zls_path": executable.path]).write(to: config, options: .atomic)
        lsp.perform(.start, for: .zls)
        try await wait("recover using the corrected absolute zls_path") {
            zls.supportsDefinition && files.fileExists(atPath: marker.path)
        }
        try expect(zls.release != nil, "a custom executable path still receives upstream notices")
        let pin = project.appending(path: ".zls-version")
        try Data("0.17.0".utf8).write(to: pin)
        lsp.perform(.restart, for: .zls)
        try await wait("skip upstream checks when the ZLS version is pinned") { zls.supportsDefinition && zls.release == nil }
        try files.removeItem(at: pin)
        try files.removeItem(at: marker)
        try Data("{}".utf8).write(to: config, options: .atomic)
        lsp.perform(.restart, for: .zls)
        try await wait("use PATH when zls_path is absent") { zls.supportsDefinition }
        try expect(!files.fileExists(atPath: marker.path), "discard the old executable override")
        try Data(#"{"zls_path":"missing-again"}"#.utf8).write(to: config, options: .atomic)
        lsp.perform(.restart, for: .zls)
        try await wait("re-read settings when restarting a ready server") { zls.failureReason?.contains("missing-again") == true }
        document.setFolder(nil)
        try await wait("use PATH for a standalone document in the same project") { zls.supportsDefinition }
    }

    private static func checkCardMarginsOnOpen(capture: (NSView, String) throws -> Void) async throws {
        // Stop at AppKit's presentation boundary, before it can order a separate window.
        final class UnorderedPopover: NSPopover {
            private var presented = false
            private(set) var sizeOnShow = NSSize.zero
            override var isShown: Bool { presented }
            override func show(relativeTo rect: NSRect, of anchor: NSView, preferredEdge: NSRectEdge) {
                sizeOnShow = contentSize
                presented = true
            }
            override func close() {
                presented = false
                delegate?.popoverDidClose?(Notification(name: NSPopover.didCloseNotification, object: self))
            }
        }
        let native = UnorderedPopover()
        let monitor = ProcessUsageMonitor()
        let popover = LanguageServerStatusPopover(popover: native, monitor: monitor, perform: { _, _ in })
        let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 48, height: 32),
                              styleMask: .borderless, backing: .buffered, defer: true)
        anchor.isReleasedWhenClosed = false
        anchor.alphaValue = 0
        anchor.ignoresMouseEvents = true
        anchor.contentView = popover.button
        defer { anchor.close() }
        for servers: [LanguageServer] in [[.lean], [.lean], [.zls, .zigAnalyzer, .sourceKit], [.zls, .odin]] {
            popover.update(servers.map { .init(server: $0, state: .ready, progress: [], enabled: [.stop, .restart]) })
            popover.button.performClick(nil)
            let grid = popover.cardGridForCheck
            let frames = popover.cardsForCheck.map { $0.convert($0.bounds, to: grid) }
            guard native.isShown, frames.count == servers.count + 2
            else { throw Failure("prepare the server cards for presentation") }
            for (index, frame) in frames.enumerated() {
                let margin = index.isMultiple(of: 2) ? frame.minX - grid.bounds.minX : grid.bounds.maxX - frame.maxX
                try expect(!frame.isEmpty && abs(margin - 6) < 0.5,
                           "keep equal outer grid margins on first open and reopen (margin \(margin))")
            }
            popover.close()
        }

        func releaseFor(_ server: LanguageServer, _ version: String?) -> LanguageServerRelease {
            LanguageServerRelease(server: server, version: version, executable: URL(filePath: "/unused/\(server.executable)"))
        }
        func tag(_ release: LanguageServerRelease, _ version: String) -> URL {
            URL(string: "https://github.com/\(release.repository)/releases/tag/\(version)")!
        }
        let release = releaseFor(.lean, "4.9.0")
        try expect(release.notice(at: tag(release, "v4.10.0"), installed: release.version) ==
                    .init(installed: "4.9.0", latest: "4.10.0", isUpdate: true) &&
                   release.notice(at: tag(release, "v4.10.0"), installed: nil) ==
                    .init(installed: "?", latest: "4.10.0", isUpdate: false) &&
                   release.notice(at: tag(release, "v4.8.0"), installed: release.version) == nil &&
                   release.notice(at: tag(release, "v4.10.0-rc1"), installed: release.version) == nil,
                   "compare stable releases numerically")
        for (server, build, current, next): (LanguageServer, String, String, String) in [
            (.zls, "0.17.0+fork", "0.17.0", "0.18.0"),
            (.zigAnalyzer, "0.5.2+15.g0c7a252", "v0.5.2", "v0.5.3"),
            (.odin, "dev-2026-11", "dev-2026-11", "dev-2026-12"),
            (.odin, "dev-2026-12-12-c5f52e4", "dev-2026-12", "dev-2027-01"),
            (.sourceKit, "6.4.2", "swift-6.4.2-RELEASE", "swift-6.5-RELEASE"),
            (.solidity, "1.10.1-Homebrew", "v1.10.1", "v1.11.0")
        ] {
            let tool = releaseFor(server, build)
            let update = tool.notice(at: tag(tool, next), installed: build)
            try expect(tool.notice(at: tag(tool, current), installed: build) == nil &&
                       update?.isUpdate == true && update?.installed == build &&
                       tool.notice(at: tag(release, "v9.9.9"), installed: build) == nil,
                       "compare \(server.name) with its own upstream even for locally built versions")
        }
        let tools = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: tools) }
        for (server, tool, argument, output, expected): (LanguageServer, String, String, String, String) in [
            (.odin, "ols", "version", "ols version dev-2026-12-12-c5f52e4", "dev-2026-12-12-c5f52e4"),
            (.sourceKit, "swiftc", "--version", "Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9)", "6.4.2"),
            (.solidity, "forge", "--version", "forge Version: 1.10.1-Homebrew", "1.10.1-Homebrew")
        ] {
            let binary = tools.appending(path: tool)
            try "#!/bin/sh\n[ \"$1\" = \"\(argument)\" ] && echo '\(output)'\n".write(to: binary, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            let candidate = LanguageServerRelease(server: server, version: server == .solidity ? "0.3.1" : nil,
                                                  executable: tools.appending(path: server.executable))
            try expect(await candidate.installedVersion() == expected, "read the local version for \(server.name)")
        }
        var requests = 0
        var reply: CheckedContinuation<URL?, Never>?
        defer { reply?.resume(returning: nil) }
        popover.checkReleaseForTesting = { tool in
            requests += 1
            if requests == 2 { return await withCheckedContinuation { reply = $0 } }
            return tag(tool, tool.server == .odin ? "dev-2027-01" : "v4.10.0")
        }
        let ready = LanguageServerStatusPopover.ServerStatus(server: .lean, state: .ready,
                                                             progress: [], enabled: [.stop, .restart], release: release)
        popover.update([ready])
        await Task.yield()
        try expect(requests == 0, "do not check for updates while the popover is closed")
        popover.button.performClick(nil)
        let size = native.sizeOnShow
        let grid = popover.cardGridForCheck
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = native.contentViewController?.view
        defer { window.contentView = nil; window.close() }
        grid.wantsLayer = true
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            grid.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        guard let card: NSView = statusView("card.lean", in: grid),
              let tint: NSView = statusView("update", in: card), let clip = grid.superview else {
            throw Failure("prepare the Lean release check")
        }
        let frame = card.convert(card.bounds, to: grid)
        func checkTransition(to target: Float) async throws {
            var intermediate = false
            try await wait("finish the update transition") {
                guard let opacity = tint.layer?.presentation()?.opacity else { return false }
                if opacity > 0 && opacity < 1 { intermediate = true }
                return opacity == target && tint.alphaValue == CGFloat(target)
            }
            try expect(intermediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                       "animate both gaining and losing an update")
            try expect(native.contentSize == size && card.convert(card.bounds, to: grid) == frame,
                       "hold the panel and card in place while release information changes")
        }
        try expect(tint.alphaValue == 0, "start with a neutral card")
        await popover.waitForReleaseChecks()
        try await checkTransition(to: 1)
        try expect(requests == 1 && statusView("notice", in: grid) == nil, "show updates without adding rows")
        card.mouseEntered(with: NSEvent())
        try await wait("show the available update on hover") { statusView("versions", in: clip) != nil }
        guard let versions: NSTextField = statusView("versions", in: clip), let tip = versions.superview else {
            throw Failure("show versions for the hovered server")
        }
        try expect(versions.stringValue == "4.9.0 → 4.10.0" && tip.frame.maxY == card.convert(card.bounds, to: clip).minY,
                   "point at the card and show its version pair")
        popover.update([ready])
        try expect(versions.isDescendant(of: clip) && requests == 1, "keep a hovered update through status refreshes")
        popover.close()
        popover.button.performClick(nil)
        try expect(native.sizeOnShow == size && tint.alphaValue == 1 && tint.layer?.animation(forKey: "opacity") == nil &&
                   !versions.isDescendant(of: clip), "reopen fully highlighted without replaying the fade or the hover")
        try await wait("recheck the release on reopen") { reply != nil }
        try expect(native.contentSize == size && tint.layer?.presentation()?.opacity == 1,
                   "keep the cached highlight while the release check is pending")
        reply?.resume(returning: tag(release, "v4.9.0"))
        reply = nil
        await popover.waitForReleaseChecks()
        try await checkTransition(to: 0)
        popover.update([.init(server: .lean, state: .notInstalled("Lean toolchain v4.37.0 is not installed."),
                              progress: [], enabled: [.start, .restart])])
        let problem: NSTextField? = statusView("notice", in: grid)
        try expect(problem?.stringValue.contains("4.37.0") == true, "show the missing project version in the popover")
        try capture(grid, "missing")
        popover.update([.init(server: .lean, state: .ready, progress: [], enabled: [.stop, .restart])])
        await Task.yield()
        try expect(requests == 2 && native.contentSize == size, "skip pinned tools and clear the previous notice")
        let ols = releaseFor(.odin, "dev-2026-12-12-c5f52e4")
        let odin = LanguageServerStatusPopover.ServerStatus(server: .odin, state: .ready,
                                                            progress: [], enabled: [.stop, .restart], release: ols)
        popover.update([odin])
        await popover.waitForReleaseChecks()
        guard let fork: NSView = statusView("card.ols", in: grid), let forkTint: NSView = statusView("update", in: fork)
        else { throw Failure("show the OLS card") }
        popover.update([ready, odin])
        await popover.waitForReleaseChecks()
        guard let lean: NSView = statusView("card.lean", in: grid), let leanTint: NSView = statusView("update", in: lean)
        else { throw Failure("show the Lean card") }
        try expect(native.contentSize == size && leanTint.alphaValue == 1 && forkTint.alphaValue == 1,
                   "show independent releases without resizing the popover")
        fork.mouseEntered(with: NSEvent())
        try await wait("keep the fork's full version and hash on hover") {
            let line: NSTextField? = statusView("versions", in: clip)
            return line?.stringValue == "dev-2026-12-12-c5f52e4 → dev-2027-01" && line?.superview?.layer?.presentation()?.opacity == 1
        }
        for id in ["restart", "toggle"] {
            guard let button: NSButton = statusView(id, in: fork) else { throw Failure("find \(id) on the OLS card") }
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: clip.superview)
            try expect(clip.hitTest(point) === button, "keep \(id) clickable through both amber overlays")
        }
        try capture(clip, "fork")
        window.appearance = NSAppearance(named: .aqua)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            grid.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        try capture(clip, "fork-light")
        fork.mouseExited(with: NSEvent())
        try await wait("remove the hover when leaving the card") { statusView("versions", in: clip) == nil }
        try capture(clip, "update")
        popover.close()
        popover.checkReleaseForTesting = { tool in tool.server == .odin ? nil : tag(tool, "invalid") }
        popover.button.performClick(nil)
        await popover.waitForReleaseChecks()
        try expect(native.sizeOnShow == size && native.contentSize == size && leanTint.alphaValue == 1 && forkTint.alphaValue == 1,
                   "keep both releases through network failures and invalid tags")
        popover.close()
        popover.update([odin])
        popover.update([ready, odin])
        popover.button.performClick(nil)
        let restarted: NSView? = statusView("card.lean", in: grid)
        let restartedTint: NSView? = statusView("update", in: restarted)
        try expect(native.sizeOnShow == size && forkTint.alphaValue == 1 && restartedTint?.alphaValue == 0,
                   "drop the stopped tool's update even if it restarts while closed")
        popover.close()
    }

    private static func checkPopoverControls(in lsp: DocumentLanguageFeatures, toggle: LanguageServerCommand,
                                             capture: (NSView, LanguageServerCommand) throws -> Void) throws -> [NSRect] {
        guard let view = lsp.statusPopoverForCheck else { throw Failure("prepare the native server popover") }
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.appearance = lsp.statusButton.effectiveAppearance
        window.contentView = view
        defer {
            window.contentView = nil
            window.close()
        }
        window.layoutIfNeeded()
        try expect(window.acceptsMouseMovedEvents, "track the pointer in the server popover before the window becomes key")
        guard let card: NSView = statusView("card.zls", in: view) else { throw Failure("find the ZLS card") }
        let frames = try [("toggle", toggle), ("restart", LanguageServerCommand.restart)].map { id, command in
            guard let button: NSButton = statusView(id, in: card) else {
                throw Failure("find \(command.title) in the server popover")
            }
            let title = command.rawValue.capitalized
            try expect(button.title == title && button.isEnabled && button.accessibilityLabel()?.contains(title) == true &&
                       button.accessibilityLabel()?.contains("ZLS") == true,
                       "show \(title) on the button and identify the server to accessibility")
            for x in [button.bounds.minX + 1, button.bounds.midX, button.bounds.maxX - 1] {
                let point = button.convert(NSPoint(x: x, y: button.bounds.midY), to: nil)
                try expect(EditApplication.clickCursor(in: window, at: point) === NSCursor.pointingHand,
                           "show a pointing hand across the \(command.title) button")
            }
            return button.convert(button.bounds, to: view)
        }
        let toggleFrame = frames[0]
        let restartFrame = frames[1]
        try expect(view.bounds.contains(toggleFrame) && view.bounds.contains(restartFrame) &&
                   !toggleFrame.intersects(restartFrame),
                   "keep both server commands fully visible and separately clickable")
        try capture(view, toggle)
        return frames
    }

    private static func clickRow(_ row: Int, in table: SidebarResultTable, window: NSWindow) throws {
        table.scrollRowToVisible(row)
        let rect = table.frameOfCell(atColumn: 0, row: row)
        let location = NSPoint(x: rect.midX, y: rect.midY)
        try expect(table.row(at: location) == row, "target the expected native table row")
        let point = table.convert(location, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1, pressure: 1)
            else { throw Failure("create a References click") }
            return event
        }
        table.mouseDown(with: try event(.leftMouseDown))
    }

    private static func key(_ code: UInt16, character: String, in window: NSWindow) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          characters: character, charactersIgnoringModifiers: character,
                                          isARepeat: false, keyCode: code) else { throw Failure("create a keyboard event") }
        return event
    }

    private static func editorMenu(in document: DocumentWindow, at word: NSRange, controlClick: Bool = false) throws -> NSMenu {
        let editor = document.editor
        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let rect = editor.highlightRects(for: [word]).first else { throw Failure("lay out the context menu target") }
        let point = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let event = NSEvent.mouseEvent(with: controlClick ? .leftMouseDown : .rightMouseDown,
                                             location: point, modifierFlags: controlClick ? .control : [],
                                             timestamp: 0, windowNumber: document.window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let menu = editor.menu(for: event) else { throw Failure("create the editor context menu") }
        return menu
    }

    private static func checkEditorHoverAndClick(in document: DocumentWindow, word: NSRange) async throws {
        let editor = document.editor
        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let glyphs = editor.highlightRects(for: [word]).first else { throw Failure("lay out the source symbol") }
        let location = editor.convert(NSPoint(x: glyphs.midX, y: glyphs.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, clicks: Int = 0) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags,
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: document.window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: clicks, pressure: 0)
            else { throw Failure("create a local mouse event") }
            return event
        }
        editor.mouseMoved(with: try event(.mouseMoved, .command))
        try await wait("underline the symbol on Cmd-hover") { editor.languageDefinitionLinkRange == word }
        editor.mouseMoved(with: try event(.mouseMoved, []))
        try expect(editor.languageDefinitionLinkRange == nil, "clear the definition link without Command")
        try await wait("show the documentation hover") { editor.languageHoverWindowForCheck != nil }
        guard let panel = editor.languageHoverWindowForCheck, let view = panel.contentView,
              let declaration = hoverBody(.declaration, in: view), let docs = hoverBody(.documentation, in: view)
        else { throw Failure("find the declaration and documentation for a live ZLS function") }
        try expect(docs.isSelectable && !docs.isEditable && docs.string.contains("Returns a value.") &&
                   declaration.isSelectable && declaration.string.contains("fn identify()"),
                   "show selectable documentation and its signature")
        try checkFirstHoverSelection(in: panel, text: docs, editor: editor)
        editor.cancelOperation(nil)
        try expect(editor.languageHoverWindowForCheck == nil, "Escape dismisses language documentation")
        editor.mouseMoved(with: try event(.mouseMoved, .command))
        try await wait("restore the definition link for Cmd-click") { editor.languageDefinitionLinkRange == word }
        let down = try event(.leftMouseDown, .command, clicks: 1)
        NSApp.postEvent(try event(.leftMouseUp, .command, clicks: 1), atStart: true)
        editor.mouseDown(with: down)
    }

    private static func checkFirstHoverSelection(in panel: NSWindow, text: NSTextView, editor: EditorTextView) throws {
        let phrase = (text.string as NSString).range(of: "Returns a value")
        try orderQuietHover(panel)
        try expect(phrase.location != NSNotFound && text.selectedRange().length == 0 &&
                   !panel.isKeyWindow && panel.firstResponder !== text && editor.window?.firstResponder === editor,
                   "start selecting while the editor still has focus")
        let first = text.firstRect(forCharacterRange: NSRange(location: phrase.location, length: 1), actualRange: nil)
        let last = text.firstRect(forCharacterRange: NSRange(location: NSMaxRange(phrase) - 1, length: 1), actualRange: nil)
        let start = panel.convertPoint(fromScreen: NSPoint(x: first.minX + 1, y: first.midY))
        let end = panel.convertPoint(fromScreen: NSPoint(x: last.maxX - 1, y: last.midY))
        let press = try hoverMouseEvent(.leftMouseDown, at: start, in: panel)
        try expect(text.acceptsFirstMouse(for: press), "accept the starting press of the first text drag")
        let drag = try hoverMouseEvent(.leftMouseDragged, at: end, in: panel)
        let release = try hoverMouseEvent(.leftMouseUp, at: end, in: panel)
        try sendHoverGesture(press, followedBy: [drag, release], in: panel)
        let range = text.selectedRange()
        try expect(range.length >= 6 && NSIntersectionRange(phrase, range).length == range.length,
                   "select documentation with one drag (\(range))")
    }

    private static func checkHoverLayout(in owner: NSWindow, capture: (NSView, String) throws -> Void) throws {
        guard let screen = owner.screen ?? NSScreen.main else { throw Failure("find a screen for the hover layout") }
        let area = screen.visibleFrame
        let anchor = NSRect(x: area.midX, y: area.midY, width: 20, height: 14)
        let structure = """
            const Binding = struct {
                keys: []const u8,
                action: u64,
                key_context: ?KeyContext = null,
                arg: u64 = 0,
                convention: ?Convention = null,
            }
            """
        var insets: [(top: CGFloat, bottom: CGFloat)] = []
        var hasCodeBackground = false
        var codeLineGap: CGFloat?
        for (id, code) in [("hover-short", "const std_scoped = std.log.scoped(scope)"), ("hover-code", structure)] {
            let markdown = "```zig\n\(code)\n```\n```zig\n(type)\n```"
            let content = EditorHoverContent(text: markdown, isMarkdown: true)
            let attributed = content.attributedText()
            guard let panel = EditorHoverPopover(owner: owner, appearance: owner.effectiveAppearance, anchor: anchor,
                                                  presentation: .markdown(content), onNavigate: { _ in }, onEnter: {}, onExit: {}),
                  let view = panel.window.contentView,
                  let text = descend(view, matching: { $0.identifier?.rawValue == "EditorLanguageHoverText" }) as? NSTextView,
                  let scroll = text.enclosingScrollView
            else { throw Failure("lay out a fenced code hover") }
            defer { panel.close(restoreFocus: false) }
            try capture(view, id)
            let type = (text.string as NSString).range(of: "(type)")
            try expect(type.location != NSNotFound, "show the type below the code")
            let first = text.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
            let last = text.firstRect(forCharacterRange: type, actualRange: nil)
            let viewport = panel.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            insets.append((viewport.maxY - first.maxY, last.minY - viewport.minY))
            hasCodeBackground = hasCodeBackground || attributed.attribute(.backgroundColor, at: 0, effectiveRange: nil) != nil
            let lineBreak = (code as NSString).range(of: "\n")
            if lineBreak.location != NSNotFound {
                let next = text.firstRect(forCharacterRange: NSRange(location: NSMaxRange(lineBreak), length: 1), actualRange: nil)
                codeLineGap = first.minY - next.maxY
            }
        }
        try expect(insets.allSatisfy { abs($0.top - $0.bottom) < 2 }, "fit the hover with balanced vertical padding (\(insets))")
        try expect(!hasCodeBackground, "avoid text background stripes in fenced code")
        try expect(codeLineGap.map { abs($0) < 1 } == true, "keep consecutive code lines at the normal line height")
    }

    private static func checkMarkdownBlocks(in owner: NSWindow, capture: (NSView, String) throws -> Void) throws {
        let declaration = "rfl.{u} {α : Sort u} {a : α} : a = a"
        let docs = "A [linked declaration](file:///tmp/Prelude.lean#L3) and an inline `example`. "
        let markdown = "---\n\n" + docs + String(repeating: "Wrapped documentation. ", count: 7) + "\n\n***\n\n_import Init.Prelude_"
        let fragments: [Any] = [["language": "lean", "value": declaration + "\n---"], markdown]
        let data = try JSONSerialization.data(withJSONObject: ["contents": fragments])
        let hover = try JSONDecoder().decode(LSPHover.self, from: data)
        let presentation = EditorHoverPresentation(text: hover.content, isMarkdown: hover.isMarkdown, server: .lean)
        guard let screen = owner.screen ?? NSScreen.main else { throw Failure("find a screen for Markdown hover") }
        let anchor = NSRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY, width: 10, height: 15)
        for (appearanceName, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            guard let appearance = NSAppearance(named: appearanceName),
                  let popover = EditorHoverPopover(owner: owner, appearance: appearance, anchor: anchor,
                                                  presentation: presentation, onNavigate: { _ in }, onEnter: {}, onExit: {}),
                  let surface = popover.window.contentView,
                  let text = descend(surface, matching: { $0 is HoverTextView }) as? HoverTextView,
                  let storage = text.textStorage else { throw Failure("show the generic Markdown hover") }
            defer { popover.close(restoreFocus: false) }
            let plain = text.string as NSString
            let link = plain.range(of: "linked declaration")
            try expect(plain.hasPrefix(declaration + "\n---\n\n") && !plain.contains("⸻") && link.location != NSNotFound &&
                       storage.attribute(.link, at: link.location, effectiveRange: nil) as? URL == URL(string: "file:///tmp/Prelude.lean#L3"),
                       "keep the code, links and separated paragraphs in one selectable text view")
            var ruleRanges = IndexSet()
            storage.enumerateAttribute(HoverTextView.ruleKey, in: NSRange(location: 0, length: plain.length)) { value, range, _ in
                if value != nil { ruleRanges.insert(integersIn: range.location..<NSMaxRange(range)) }
            }
            try expect(ruleRanges.count == 2, "recognize thematic breaks outside fenced code")
            try capture(surface, "hover-markdown-" + suffix)

            let bounds = surface.bounds
            guard let image = surface.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure("capture Markdown hover") }
            surface.cacheDisplay(in: bounds, to: image)
            func sample(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                let column = Int((x - bounds.minX) * CGFloat(image.pixelsWide) / bounds.width)
                let row = Int((surface.isFlipped ? y - bounds.minY : bounds.maxY - y) * CGFloat(image.pixelsHigh) / bounds.height)
                return image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB)?.redComponent ?? -1
            }
            func midpoint(_ index: Int) -> CGFloat {
                let rect = text.firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil)
                return surface.convert(popover.window.convertFromScreen(rect), from: nil).midY
            }
            let y = midpoint(0)
            let contrast = sample(bounds.maxX - 18, y) - sample(6, y)
            try expect(suffix == "dark" ? contrast > 0.025 : contrast < -0.025,
                       "paint the entire code block in \(suffix) appearance")
            for offset in ruleRanges {
                let center = midpoint(offset)
                try expect((-2...2).contains { delta in
                    let y = center + CGFloat(delta)
                    return [18, bounds.midX, bounds.maxX - 18].allSatisfy { abs(sample($0, y) - sample(6, y)) > 0.035 }
                }, "draw a full-width horizontal rule in \(suffix) appearance")
            }

            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            text.selectAll(nil)
            guard let type = [.string, NSPasteboard.PasteboardType("NSStringPboardType")].first(where: text.writablePasteboardTypes.contains)
            else { throw Failure("find the plain-text copy type") }
            pasteboard.declareTypes([type], owner: nil)
            try expect(text.writeSelection(to: pasteboard, type: type) && pasteboard.string(forType: type) == text.string,
                       "copy from the fenced signature across both rules and wrapped documentation")
        }
    }

    private static func checkHoverPlacement() throws {
        let screen = NSRect(x: -1_000, y: 50, width: 1_000, height: 800)
        let content = NSSize(width: 450, height: 245)
        let middle = NSRect(x: screen.midX, y: screen.midY, width: 26, height: 16)
        let top = NSRect(x: screen.maxX - 7, y: screen.maxY - 25, width: 6, height: 16)
        let left = NSRect(x: screen.minX + 1, y: screen.midY, width: 6, height: 16)
        for (anchor, above) in [(middle, true), (top, false), (left, true)] {
            guard let placement = EditorHoverPlacement(anchor: anchor, contentSize: content, screen: screen)
            else { throw Failure("place the hover on the screen") }
            let frame = placement.frame
            let tipX = frame.minX + placement.shape.pointerX
            let gap = above ? frame.minY - anchor.maxY : anchor.minY - frame.maxY
            try expect(screen.contains(frame) && abs(tipX - anchor.midX) < 1 && (3...5).contains(gap),
                       "point to the symbol with clearance above or below, including at screen edges")
            try expect((placement.shape.contentFrame.minY > 0) == above,
                       "put the pointer on the edge that faces the symbol")
        }

        let shortScreen = NSRect(x: screen.minX, y: screen.minY, width: screen.width, height: 400)
        let anchor = NSRect(x: shortScreen.midX, y: shortScreen.midY, width: 26, height: 16)
        guard let placement = EditorHoverPlacement(anchor: anchor, contentSize: content, screen: shortScreen)
        else { throw Failure("fit a hover beside its symbol with limited vertical space") }
        try expect(shortScreen.contains(placement.frame) && !placement.frame.intersects(anchor) &&
                   placement.shape.contentFrame.height < content.height,
                   "shorten the viewport before it would cover the symbol")
    }

    private static func checkStructuredHover(in owner: NSWindow, capture: (NSView, String) throws -> Void) throws {
        let declaration = "fn debug(\n            comptime format: []const u8,\n            args: anytype,\n        ) void"
        let wrappedType = "(fn (comptime []const u8, anytype) void)"
        let referenceLine = "Go to [A](file:///tmp/A.zig#L1) | [B](file:///tmp/B.zig#L2) | [C](file:///tmp/C.zig#L3)"
        let shortExample = "std.log.debug(\"ready\", .{});"
        let longExample = "std.log.debug(\"Log a debug message with enough context to help locate a problem during development: {s}\", .{context});"
        let raw = """
            ```zig
            \(declaration)
            ```
            ```zig
            \(wrappedType)
            ```

            \(referenceLine)

            Log a debug message. This log level is intended to be used for messages which are only useful for debugging.

            ```zig
            \(shortExample)
            ```

            ```zig
            \(longExample)
            ```
            """
        let presentation = EditorHoverPresentation(text: raw, isMarkdown: true, server: .zls)
        guard let screen = owner.screen ?? NSScreen.main else { throw Failure("find a screen for the sections") }
        let area = screen.visibleFrame
        let anchor = NSRect(x: area.midX, y: area.midY, width: 20, height: 14)
        guard let panel = EditorHoverPopover(owner: owner, appearance: owner.effectiveAppearance, anchor: anchor,
                                              presentation: presentation, onNavigate: { _ in }, onEnter: {}, onExit: {}),
              let view = panel.window.contentView else { throw Failure("show the structured hover") }
        defer { panel.close(restoreFocus: false) }
        for kind in [EditorHoverPresentation.Section.Kind.declaration, .documentation] {
            let label = descend(view, matching: { $0.identifier?.rawValue == "EditorLanguageHover.\(kind.rawValue).label" })
            try expect(label?.isHidden == true &&
                       hoverBody(kind, in: view)?.accessibilityLabel() == kind.rawValue,
                       "give the \(kind.rawValue) an accessible name without a visible label")
        }
        let kinds: [EditorHoverPresentation.Section.Kind] = [.declaration, .documentation, .type, .references]
        let frames = try kinds.map { kind in
            guard let body = hoverBody(kind, in: view) else { throw Failure("find the \(kind.rawValue) content") }
            return body.convert(body.bounds, to: nil)
        }
        try expect(zip(frames, frames.dropFirst()).allSatisfy { earlier, later in earlier.minY >= later.maxY },
                   "order the signature, description, type and references")
        guard let separator = descend(view, matching: { $0.identifier?.rawValue == "EditorLanguageHover.separator" }) as? NSBox
        else { throw Failure("find the divider above hover metadata") }
        let separatorFrame = separator.convert(separator.bounds, to: nil)
        try expect(frames[1].minY > separatorFrame.maxY && separatorFrame.minY > frames[2].maxY,
                   "divide the description from metadata")
        try expect(frames[1].minX == separatorFrame.minX && frames[0].minX == separatorFrame.minX + 6 &&
                   frames[2].minX == frames[3].minX && frames[2].minX > frames[0].minX,
                   "start the description and declaration block at the left inset and keep a column for labeled rows")
        guard let type = hoverBody(.type, in: view),
              let codeBackground = type.superview?.subviews.compactMap({ $0 as? NSBox }).first(where: {
                  // The row uses the measured whole-point height. TextKit can then fit the view to a fractional line.
                  var measured = type.frame
                  measured.size.height = ceil(measured.height)
                  return $0.boxType == .custom && $0.frame == measured.insetBy(dx: -6, dy: -4)
              })
        else { throw Failure("preserve the padded code background behind the type") }
        try expect(hoverBody(.declaration, in: view)?.string == "fn debug(\n    comptime format: []const u8,\n    args: anytype,\n) void" &&
                   type.string == "fn (comptime []const u8, anytype) void",
                   "dedent the signature and remove only the outer type parentheses")
        let codeFont = EditorTextView.defaultFont
        try expect(codeBackground.cornerRadius == 6 &&
                   type.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == MonospaceFont.bold.at(codeFont.pointSize) &&
                   type.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont == codeFont,
                   "preserve the type's background and code font, including the bold fn keyword")
        try expect(hoverBody(.documentation, in: view)?.string.hasPrefix("Log a debug message.") == true,
                   "render the documentation in its own text view")
        guard let links = hoverBody(.references, in: view), links.string == "A, B, C" else { throw Failure("show comma-separated links") }
        for offset in [0, 3, 6] {
            try expect(links.textStorage?.attribute(.link, at: offset, effectiveRange: nil) is URL, "preserve each target URL")
        }
        try capture(view, "hover-sections")
        if let light = NSAppearance(named: .aqua) {
            let upperAnchor = NSRect(x: anchor.minX, y: area.maxY - 32, width: anchor.width, height: anchor.height)
            guard let lightPanel = EditorHoverPopover(owner: owner, appearance: light, anchor: upperAnchor,
                                                       presentation: presentation, onNavigate: { _ in }, onEnter: {}, onExit: {}),
                  let lightView = lightPanel.window.contentView
            else { throw Failure("draw the light hover near the top of the screen") }
            defer { lightPanel.close(restoreFocus: false) }
            try expect(lightPanel.frame.maxY < upperAnchor.minY, "leave the symbol above the light hover's pointer")
            try capture(lightView, "hover-sections-light")
            try checkLightCodeBackground(in: lightView, examples: [shortExample, longExample])
        }

        let columns = try [EditorHoverPresentation.Section.Kind.type, .references].map { kind in
            guard let label = descend(view, matching: { $0.identifier?.rawValue == "EditorLanguageHover.\(kind.rawValue).label" }) as? NSTextField,
                  let body = hoverBody(kind, in: view)
            else { throw Failure("find both columns in the \(kind.rawValue) row") }
            try expect(label.stringValue == (kind == .references ? "Links" : "Type") &&
                       label.accessibilityRole()?.rawValue == "AXHeading" &&
                       label.alignment == .right && label.textColor == .secondaryLabelColor &&
                       label.font == .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium),
                       "show the aligned native \(kind.rawValue) label")
            let labelEdge = label.convert(label.alignmentRect(forFrame: label.bounds), to: nil).maxX
            let bodyStart = body.convert(body.textContainerOrigin, to: nil).x
            let labelBaseline = label.convert(NSPoint(x: 0, y: label.isFlipped ? label.firstBaselineOffsetFromTop :
                label.bounds.height - label.firstBaselineOffsetFromTop), to: nil).y
            let firstLine = body.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
            let textLine = panel.window.convertFromScreen(firstLine)
            try expect((textLine.minY...textLine.maxY).contains(labelBaseline), "align the \(kind.rawValue) label with its first line")
            let naturalWidth = label.alignmentRect(forFrame: NSRect(origin: .zero, size: label.fittingSize)).width
            return (labelEdge: labelEdge, bodyStart: bodyStart, naturalWidth: naturalWidth)
        }
        let firstColumn = columns[0]
        try expect(columns.allSatisfy { abs($0.labelEdge - firstColumn.labelEdge) < 1 &&
                   abs($0.bodyStart - firstColumn.bodyStart) < 1 && $0.labelEdge < $0.bodyStart },
                   "share a label edge and a content column across the hover rows (\(columns))")
        let widestLabel = ceil(max(columns[0].naturalWidth, columns[1].naturalWidth))
        try expect(abs(firstColumn.labelEdge - separatorFrame.minX - widestLabel) < 1,
                   "size the label column for the widest visible label")

        let typeOnly = raw.replacingOccurrences(of: referenceLine + "\n\n", with: "")
        guard let typePanel = EditorHoverPopover(owner: owner, appearance: owner.effectiveAppearance, anchor: anchor,
                                                  presentation: EditorHoverPresentation(text: typeOnly, isMarkdown: true, server: .zls),
                                                  onNavigate: { _ in }, onEnter: {}, onExit: {}),
              let typeView = typePanel.window.contentView,
              let label = descend(typeView, matching: { $0.identifier?.rawValue == "EditorLanguageHover.Type.label" }) as? NSTextField,
              let description = hoverBody(.documentation, in: typeView)
        else { throw Failure("show a type without links") }
        defer { typePanel.close(restoreFocus: false) }
        let labelFrame = label.alignmentRect(forFrame: label.bounds)
        let naturalWidth = label.alignmentRect(forFrame: NSRect(origin: .zero, size: label.fittingSize)).width
        let labelStart = label.convert(labelFrame, to: nil).minX
        let descriptionStart = description.convert(description.bounds, to: nil).minX
        try expect(hoverBody(.references, in: typeView) == nil && abs(labelFrame.width - ceil(naturalWidth)) < 1 &&
                   abs(labelStart - descriptionStart) < 1, "place a lone Type label at the left inset")
        try capture(typeView, "hover-type-only")

        let longDocumentation = raw + String(repeating: "\n\nA documentation paragraph in a long hover.", count: 20)
        let longPresentation = EditorHoverPresentation(text: longDocumentation, isMarkdown: true, server: .zls)
        guard let longPanel = EditorHoverPopover(owner: owner, appearance: owner.effectiveAppearance, anchor: anchor,
                                                  presentation: longPresentation, onNavigate: { _ in }, onEnter: {}, onExit: {}),
              let longView = longPanel.window.contentView, let lastSection = hoverBody(.references, in: longView),
              let scroll = lastSection.enclosingScrollView, let document = scroll.documentView
        else { throw Failure("lay out the long structured hover") }
        defer { longPanel.close(restoreFocus: false) }
        let lastFrame = lastSection.convert(lastSection.bounds, to: document)
        try expect(scroll.hasVerticalScroller && !scroll.documentVisibleRect.intersects(lastFrame),
                   "cap long documentation and start at the declaration")
        lastSection.scrollToVisible(lastSection.bounds)
        try expect(scroll.documentVisibleRect.contains(lastFrame), "scroll to the links after long documentation")

        let alternatives = "```zig\nvalue\n```\n```zig\n(A)\n```\n```zig\n(B)\n```\n```txt\n(...)\n```"
        let parsed = ZLSHover(markdown: alternatives)
        try expect(parsed?.types == ["A", "B"] && parsed?.hasMoreTypes == true, "retain alternative types and the truncation marker")
        let builtin = ZLSHover(markdown: "```zig\n@as(comptime T: type, expression: anytype) T\n```\nSee **coercion**.")
        try expect(builtin?.types.isEmpty == true && builtin?.documentation == "See **coercion**.", "preserve builtin documentation")
        for unfamiliar in ["| Decimal | Hex |\n|---|---|\n| 8 | 0x8 |", alternatives + "\n\n" + alternatives,
                           "```zig\nx\n```\n```zig\nmissing wrapper\n```"] {
            let fallback = EditorHoverPresentation(text: unfamiliar, isMarkdown: true, server: .zls)
            guard case .markdown(let content) = fallback else { throw Failure("keep unsupported ZLS Markdown in the generic hover") }
            try expect(content.attributedText().length > 0, "keep fallback content visible")
        }
    }

    private static func checkLightCodeBackground(in view: NSView, examples: [String]) throws {
        let bounds = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure("capture the light hover") }
        view.cacheDisplay(in: bounds, to: bitmap)

        func red(at x: CGFloat, _ y: CGFloat) -> CGFloat? {
            let top = view.isFlipped ? y - bounds.minY : bounds.maxY - y
            let row = Int(top * CGFloat(bitmap.pixelsHigh) / bounds.height)
            let column = Int((x - bounds.minX) * CGFloat(bitmap.pixelsWide) / bounds.width)
            return bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB)?.redComponent
        }
        for kind in [EditorHoverPresentation.Section.Kind.declaration, .type] {
            guard let body = hoverBody(kind, in: view) else { throw Failure("find the light hover's \(kind.rawValue)") }
            let frame = body.convert(body.bounds, to: view)
            guard let code = red(at: frame.maxX + 2, frame.midY), let margin = red(at: 6, frame.midY)
            else { throw Failure("sample the light hover's code padding and card margin") }
            try expect(margin - code > 0.035,
                       "make the \(kind.rawValue) background visibly darker than the card in light appearance")
        }
        guard let declaration = hoverBody(.declaration, in: view), let docs = hoverBody(.documentation, in: view),
              let window = view.window else { throw Failure("find the declaration and examples in the light hover") }
        let right = declaration.convert(declaration.bounds, to: view).maxX
        for example in examples {
            let range = (docs.string as NSString).range(of: example)
            guard range.location != NSNotFound else { throw Failure("find the rendered code example") }
            let glyph = docs.firstRect(forCharacterRange: NSRange(location: range.location, length: 1), actualRange: nil)
            let y = view.convert(window.convertFromScreen(glyph), from: nil).midY
            guard !glyph.isEmpty, let inside = red(at: right + 2, y), let outside = red(at: right + 8, y)
            else { throw Failure("sample the example at the declaration's right edge") }
            try expect(outside - inside > 0.035, "extend the code example background to the declaration's right edge")
        }
    }

    private static func checkHoverDefinitionLink(in document: DocumentWindow, word: NSRange, file: URL, lineOffset: Int,
                                                 capture: (NSView) throws -> Void) async throws {
        let editor = document.editor
        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let symbol = editor.highlightRects(for: [word]).first else { throw Failure("layout the inferred-type use") }
        let location = editor.convert(NSPoint(x: symbol.midX, y: symbol.midY), to: nil)
        editor.mouseMoved(with: try hoverMouseEvent(.mouseMoved, at: location, in: document.window))
        try await wait("show the inferred-type hover from ZLS") { editor.languageHoverWindowForCheck != nil }
        guard let panel = editor.languageHoverWindowForCheck, let view = panel.contentView,
              let text = hoverBody(.references, in: view), let declaration = hoverBody(.declaration, in: view)
        else { throw Failure("find the inferred-type hover content") }
        let link = (text.string as NSString).range(of: "FontVariant", options: .backwards)
        guard link.location != NSNotFound,
              let url = text.textStorage?.attribute(.link, at: link.location, effectiveRange: nil) as? URL
        else { throw Failure("make the FontVariant name in the hover's Links row clickable") }
        let linkedFile = FileBuffer.canonicalURL(URL(filePath: url.path))
        try expect(linkedFile.path == file.path && url.fragment == "L3",
                   "retain the local line link from the actual ZLS Markdown (\(url.absoluteString), expected \(file.absoluteString)#L3)")
        try capture(view)
        try orderQuietHover(panel)
        let screen = text.firstRect(forCharacterRange: NSRange(location: link.location + 2, length: 1), actualRange: nil)
        try expect(!screen.isEmpty, "lay out the hover link target")
        let point = panel.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        for character in [link.location, link.location + 2, NSMaxRange(link) - 1] {
            let glyph = text.firstRect(forCharacterRange: NSRange(location: character, length: 1), actualRange: nil)
            for x in [glyph.minX + glyph.width / 4, glyph.midX, glyph.maxX - glyph.width / 4] {
                let target = panel.convertPoint(fromScreen: NSPoint(x: x, y: glyph.midY))
                try expect(EditApplication.clickCursor(in: panel, at: target) === NSCursor.pointingHand,
                           "show a pointing hand across the link glyph at \(character)")
            }
        }
        let prose = declaration.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let prosePoint = panel.convertPoint(fromScreen: NSPoint(x: prose.midX, y: prose.midY))
        try expect(EditApplication.clickCursor(in: panel, at: prosePoint) === NSCursor.iBeam,
                   "keep the text cursor over the declaration")
        let press = try hoverMouseEvent(.leftMouseDown, at: point, in: panel)
        try expect(!panel.isKeyWindow && panel.firstResponder !== text && document.window.firstResponder === editor,
                   "start the click while the editor still has focus")
        try expect(text.acceptsFirstMouse(for: press), "deliver the first click to the link in the non-key hover")
        let release = try hoverMouseEvent(.leftMouseUp, at: point, in: panel)
        try sendHoverGesture(press, followedBy: [release], in: panel)
        try await wait("open the definition at the linked line on the first click") {
            document.fileURL == file && editor.selectedRange().location == lineOffset &&
                document.window.firstResponder === editor && editor.languageHoverWindowForCheck == nil
        }
    }

    static func hoverMouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                             clickCount: type == .mouseMoved ? 0 : 1,
                                             pressure: type == .leftMouseDown || type == .leftMouseDragged ? 1 : 0)
        else { throw Failure("create a hover mouse event") }
        return event
    }

    private static func orderQuietHover(_ panel: NSWindow) throws {
        try expect(panel.alphaValue == 0 && panel.ignoresMouseEvents && !NSApp.isActive, "keep the hover fixture non-interactive")
        panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        panel.orderBack(nil)
        try expect(panel.isVisible && !panel.isKeyWindow, "order the transparent hover without giving it focus")
    }

    private static func sendHoverGesture(_ press: NSEvent, followedBy events: [NSEvent], in panel: NSWindow) throws {
        for event in events.reversed() { NSApp.postEvent(event, atStart: true) }
        NSApp.postEvent(press, atStart: true)
        guard let down = NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast, inMode: .default, dequeue: true)
        else { throw Failure("queue the first press in the hover") }
        panel.sendEvent(down)
        while let event = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantPast,
                                          inMode: .default, dequeue: true) {
            if panel.isVisible { panel.sendEvent(event) }
        }
    }

    static func hoverBody(_ kind: EditorHoverPresentation.Section.Kind, in view: NSView) -> NSTextView? {
        descend(view, matching: { $0.identifier?.rawValue == "EditorLanguageHover.\(kind.rawValue).body" }) as? NSTextView
    }

    static func descend(_ view: NSView?, matching predicate: (NSView) -> Bool) -> NSView? {
        guard let view else { return nil }
        if predicate(view) { return view }
        for child in view.subviews {
            if let match = descend(child, matching: predicate) { return match }
        }
        return nil
    }

    static func statusView<T: NSView>(_ name: String, in parent: NSView?) -> T? {
        descend(parent, matching: {
            !$0.isHiddenOrHasHiddenAncestor && $0.identifier?.rawValue == "Edit.LanguageServer.\(name)"
        }) as? T
    }

    static func wait(_ message: String, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try expect(condition(), message)
    }

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
}
