import AppKit

extension LanguageServerCheck {
    static func checkZigAnalyzer(in app: Edit, replacing initial: DocumentWindow,
                                 capture: (NSView) throws -> Void) async throws {
        let files = FileManager.default
        guard let profilePath = ProcessInfo.processInfo.environment["TMPDIR"], !profilePath.isEmpty else {
            throw Failure("locate the disposable launch profile")
        }
        let profile = FileBuffer.canonicalURL(URL(filePath: profilePath, directoryHint: .isDirectory))
        let root = profile.appending(path: "Zig servers", directoryHint: .isDirectory)
        let source = root.appending(path: "fixture.zig")
        let config = root.appending(path: ".edit/zig.json")
        let restoring = files.fileExists(atPath: source.path)
        let suite = "dev.edit-swift.Edit.agent.zig-analyzer.\(profile.lastPathComponent)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("open disposable preferences") }
        var keepDefaults = false
        defer { if !keepDefaults { defaults.removePersistentDomain(forName: suite) } }
        let text = """
            /// Adds two coordinates.
            pub fn addPoint(x: i32, y: i32) i32 {
                return x + y;
            }
            pub fn example() i32 {
                return addPoint(2,3);
            }

            """
        if !restoring {
            try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: source, atomically: true, encoding: .utf8)
            try Data(#"{"zig_analyzer_path":"missing-analyzer"}"#.utf8).write(to: config)
        }
        initial.window.close()
        app.workspaceLanguageServers = WorkspaceLanguageServers(defaults: defaults)
        let document = app.makeDocument()
        defer { document.window.close() }
        document.setFolder(root)
        try expect(try await app.openFile(source, in: document) === document, "open Zig source")
        let lsp = document.languageFeatures
        let zig = lsp.session
        if restoring {
            try await wait("restore zig-analyzer on the next launch") { zig.server == .zigAnalyzer && zig.supportsHover }
            try expect(try zigPicker(in: lsp).titleOfSelectedItem == "zig-analyzer", "restore the menu selection")
            try choose(.zls, in: lsp)
            try await wait("restore the previous ZLS stop after switching back") { zig.server == .zls && zig.canStart }
            lsp.perform(.start)
            try await wait("start ZLS again") { zig.supportsHover }
            return
        }

        try await wait("start the default ZLS") { zig.server == .zls && zig.supportsHover }
        let peer = app.makeDocument()
        defer { peer.window.close() }
        peer.setFolder(root)
        try await wait("show Zig controls in the second window without an active file") { peer.languageFeatures.canPerform(.stop) }
        lsp.perform(.stop)
        try await wait("stop ZLS in both windows") { zig.canStart && peer.languageFeatures.canPerform(.start) }
        try choose(.zigAnalyzer, in: lsp)
        try await wait("show the chosen analyzer's launch error in both windows") {
            zig.failureReason?.contains("missing-analyzer") == true &&
                peer.languageFeatures.session.failureReason?.contains("missing-analyzer") == true
        }
        try expect(try zigPicker(in: lsp).titleOfSelectedItem == "zig-analyzer", "keep the failed provider selected")
        let other = profile.appending(path: "Other workspace", directoryHint: .isDirectory)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try text.write(to: other.appending(path: "other.zig"), atomically: true, encoding: .utf8)
        peer.setFolder(other)
        try await wait("use the default ZLS in a separate workspace") {
            peer.languageFeatures.session.server == .zls && peer.languageFeatures.canPerform(.stop)
        }
        try Data(#"{"zls_path":"missing-zls"}"#.utf8).write(to: config, options: .atomic)
        let editor = document.editor
        let originalDoc = (text as NSString).range(of: "Adds two coordinates.")
        editor.insertText("Adds two pixel offsets.", replacementRange: originalDoc)
        lsp.perform(.restart)
        try await wait("start zig-analyzer with the current buffer") { zig.server == .zigAnalyzer && zig.supportsHover }

        let buffer = editor.string as NSString
        let call = buffer.range(of: "addPoint", options: .backwards)
        let declaration = buffer.range(of: "addPoint")
        let offset = call.location + 2
        guard let hover = await lsp.hover(at: offset, word: call), case .markdown = hover.presentation else {
            throw Failure("use the generic renderer for a live analyzer hover")
        }
        try expect(hover.text.contains("addPoint") && hover.text.contains("Adds two pixel offsets."),
                   "preserve the analyzer's signature and current documentation")
        // Both servers can return the same fenced Zig declaration.
        let shared = "```zig\nconst n: u8 = 7\n```\n```zig\n(u8)\n```"
        guard case .structured = EditorHoverPresentation(text: shared, isMarkdown: true, server: .zls),
              case .markdown = EditorHoverPresentation(text: shared, isMarkdown: true, server: .zigAnalyzer)
        else { throw Failure("choose the hover renderer by server identity") }

        try expect(try await zig.definition(at: offset).first?.range.nsRange(in: editor.string) == declaration,
                   "navigate to the analyzer definition")
        // The analyzer defers exhaustive references until its initial workspace scan completes.
        var references: [LSPLocation] = []
        let deadline = ContinuousClock.now + .seconds(15)
        repeat {
            do {
                references = try await zig.references(at: offset, includeDeclaration: false)
                break
            } catch LSPFailure.server(let reason) where reason.contains("still being searched") {
                try await Task.sleep(for: .milliseconds(50))
            }
        } while ContinuousClock.now < deadline
        try expect(references.contains { $0.range.nsRange(in: editor.string) == call }, "find the call in references")
        try expect(try await zig.documentHighlights(at: offset).contains(call), "highlight symbol occurrences")
        try expect(try await zig.documentSymbols().contains { $0.name == "addPoint" }, "list document symbols")
        try expect(try await zig.workspaceSymbols(query: "addPoint").contains { $0.name == "addPoint" }, "find a workspace symbol")
        try expect(try await zig.prepareRename(at: offset) != nil, "prepare a rename")
        let rename = try await zig.rename(at: offset, to: "sumPoint")
        try expect(rename?.documents.flatMap(\.edits).filter { $0.newText == "sumPoint" }.count == 2, "rename both occurrences")
        let items = try await zig.completion(at: offset)
        guard let item = items.items.first(where: { $0.label == "addPoint" }) else { throw Failure("complete the function name") }
        try expect(try await zig.resolveCompletion(item).label == item.label, "resolve the selected completion")
        try expect(try await zig.signatureHelp(at: call.upperBound + 1)?.signatures.first?.label.contains("addPoint") == true,
                   "show signature help in the call")
        try await wait("apply analyzer semantic coloring to the call in the editor") {
            editor.syntaxHighlighting?.semanticSpansForCheck.contains { $0.range == call && $0.color == .function } == true
        }
        try expect(try await !zig.formatting(tabSize: 4, insertSpaces: true).isEmpty, "format the unspaced call")

        document.window.makeFirstResponder(editor)
        editor.scrollRangeToVisible(call)
        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let rect = editor.highlightRects(for: [call]).first else { throw Failure("lay out the hover target") }
        let point = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        editor.mouseMoved(with: try hoverMouseEvent(.mouseMoved, at: point, in: document.window))
        try await wait("display the analyzer hover over the call") { editor.languageHoverWindowForCheck != nil }
        guard let panel = editor.languageHoverWindowForCheck, !panel.isVisible, let view = panel.contentView else {
            throw Failure("capture the isolated native hover")
        }
        try capture(view)
        editor.cancelOperation(nil)

        let value = buffer.range(of: "x + y")
        editor.insertText("x +", replacementRange: value)
        try await wait("publish an error for the edited buffer") { !(zig.diagnostics ?? []).isEmpty }
        editor.insertText("x + y", replacementRange: NSRange(location: value.location, length: 3))
        try await wait("clear the error after correcting the buffer") { zig.diagnostics?.isEmpty == true }
        try expect(await document.save(), "save the corrected Zig file before following its import")
        let importer = root.appending(path: "caller.zig")
        let caller = """
            const fixture = @import("fixture.zig");
            pub fn example() i32 { return fixture.addPoint(1, 2); }

            """
        try caller.write(to: importer, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(importer, in: document) === document, "open the importing source")
        try await wait("synchronize the importing source") { zig.supportsDefinition }
        let imported = (caller as NSString).range(of: "addPoint")
        lsp.followLink(at: imported.location + 1, word: imported)
        try await wait("open the imported definition in the editor") {
            document.fileURL?.standardizedFileURL == source.standardizedFileURL && editor.selectedRange().location == declaration.location
        }

        let zon = root.appending(path: "options.zon")
        try ".{.width=42}\n".write(to: zon, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(zon, in: document) === document, "open a ZON document")
        try await wait("route ZON to the selected analyzer") { zig.server == .zigAnalyzer && zig.supportsFormatting }
        try expect(try await zig.formatting(tabSize: 4, insertSpaces: true).contains { $0.newText.contains(".width = 42") },
                   "format the ZON struct literal")
        try Data("{}".utf8).write(to: config, options: .atomic)
        keepDefaults = true
    }

    private static func zigPicker(in features: DocumentLanguageFeatures) throws -> NSPopUpButton {
        guard let picker = descend(features.statusPopoverForCheck, matching: {
            $0.identifier?.rawValue == "Edit.LanguageServer.zigServer"
        }) as? NSPopUpButton else { throw Failure("find the native Zig server selector") }
        return picker
    }

    private static func choose(_ server: LanguageServer, in features: DocumentLanguageFeatures) throws {
        let picker = try zigPicker(in: features)
        picker.selectItem(withTitle: server.name)
        try expect(picker.sendAction(picker.action, to: picker.target), "select \(server.name) from the LSP popover")
    }
}
