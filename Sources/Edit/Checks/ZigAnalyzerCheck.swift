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
            /// A point in screen coordinates.
            pub const PixelPoint = extern struct {
                horizontal: i32,
                vertical: i32,
            };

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
            try checkZigChoice(in: lsp, selected: .zigAnalyzer, switchingTo: .zls)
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
        try checkZigChoice(in: lsp, selected: .zls, switchingTo: .zigAnalyzer)
        try await wait("show the chosen analyzer's launch error in both windows") {
            zig.failureReason?.contains("missing-analyzer") == true &&
                peer.languageFeatures.session.failureReason?.contains("missing-analyzer") == true
        }
        try checkZigChoice(in: lsp, selected: .zigAnalyzer)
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
        guard let hover = await lsp.hover(at: offset, word: call), case .structured(let function) = hover.presentation else {
            throw Failure("structure a live analyzer function hover")
        }
        try expect(hover.text.contains("addPoint") && hover.text.contains("Adds two pixel offsets."),
                   "preserve the analyzer's signature and current documentation")
        try expect(function.filter { $0.kind != .note }.map(\.kind) == [.declaration, .documentation],
                   "show only the signature and documentation supplied for a function")
        let field = buffer.range(of: "vertical")
        guard let fieldHover = await lsp.hover(at: field.location + 1, word: field),
              case .structured(let fieldSections) = fieldHover.presentation else { throw Failure("hover a live struct field") }
        try expect(fieldSections.first { $0.kind == .offset }?.content.attributedText().string == "4 bytes",
                   "show the field's actual byte offset")
        try checkAnalyzerHoverFields()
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
        let typeName = buffer.range(of: "PixelPoint")
        editor.scrollRangeToVisible(typeName)
        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        guard let rect = editor.highlightRects(for: [typeName]).first else { throw Failure("lay out the hover target") }
        let point = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        editor.mouseMoved(with: try hoverMouseEvent(.mouseMoved, at: point, in: document.window))
        try await wait("display the analyzer hover over the struct") { editor.languageHoverWindowForCheck != nil }
        guard let panel = editor.languageHoverWindowForCheck, !panel.isVisible, let view = panel.contentView else {
            throw Failure("capture the isolated native hover")
        }
        try expect(hoverBody(.declaration, in: view)?.string.contains("PixelPoint") == true &&
                   hoverBody(.documentation, in: view)?.string == "A point in screen coordinates." &&
                   hoverBody(.size, in: view)?.string == "8 bytes" && hoverBody(.alignment, in: view)?.string == "4 bytes",
                   "display the live struct's signature, documentation and aligned layout rows")
        try capture(view)
        editor.cancelOperation(nil)

        let value = buffer.range(of: "x + y")
        editor.insertText("x +", replacementRange: value)
        try await wait("publish an error for the edited buffer") { !(zig.diagnostics ?? []).isEmpty }
        editor.insertText("x + y", replacementRange: NSRange(location: value.location, length: 3))
        try await wait("clear the error after correcting the buffer") { zig.diagnostics?.isEmpty == true }
        let lineEnd = value.upperBound + 1 // Include the semicolon.
        editor.insertText(" ", replacementRange: NSRange(location: lineEnd, length: 0))
        editor.setCaretSelections([NSRange(location: lineEnd + 1, length: 0)], record: false)
        document.setSaveCleanupEnabled(false)
        document.toggleFormatOnSave()
        try expect(await document.save(), "save the corrected Zig file before following its import")
        let formatted = editor.string
        try expect(try formatted.contains("return x + y;\n}") && String(contentsOf: source, encoding: .utf8) == formatted,
                   "remove the trailing space with the analyzer and save the result")
        try expect(editor.selectedRange() == NSRange(location: lineEnd, length: 0),
                   "keep the caret before the newline when the analyzer removes trailing whitespace")
        document.toggleFormatOnSave()
        document.setSaveCleanupEnabled(true)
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

    private static func checkAnalyzerHoverFields() throws {
        let source = "[main.zig:4](file:///tmp/main.zig#L4)"
        let sample = """
            ```zig
            fn load() !void
            ```

            fqn: `main.load`

            errors: `error{Missing}`

            inferred from the call at \(source)

            Loads a resource.

            ```text
            size: 12 · align: 4
            ```

            Refers to 2 other declarations under other instances; go to definition lists them
            """
        guard let rows = ZigAnalyzerHover.sections(in: sample),
              rows.map(\.kind) == [.declaration, .documentation, .fullName, .errors, .source, .instances] else {
            throw Failure("group optional analyzer fields after the full documentation")
        }
        let origin = rows[4].content.attributedText()
        let link = (origin.string as NSString).range(of: "main.zig:4")
        try expect(link.location != NSNotFound && (origin.attribute(.link, at: link.location, effectiveRange: nil) as? URL)?
                   .absoluteString == "file:///tmp/main.zig#L4", "retain the inference link and its line")
        try expect(rows[1].content.attributedText().string.contains("size: 12 · align: 4"), "keep the documentation example")

        let compound = """
            ```zig
            @embedFile(comptime path: []const u8) *const [N:0]u8
            ```

            Reads a file.

            Inferred result:

            ```zig
            *const [20:0]u8
            ```

            Embedded file `note.txt`: 20 bytes

            ````text
            ```

            ---

            offset: 4
            ````

            ---

            ```zig
            *const [2:0]u8
            ```

            at \(source), inferred from the exit at \(source)

            ---

            _The project is still loading, so this result may be incomplete._
            """
        guard let blocks = ZigAnalyzerHover.sections(in: compound),
              blocks.map(\.kind) == [.declaration, .documentation, .inferredResult, .embeddedFile, .instance, .source, .note]
        else { throw Failure("keep the inferred result and each alternative with its own fields") }
        let preview = blocks[3].content.attributedText().string
        try expect(preview.contains("note.txt") && preview.contains("```\n\n---\n\noffset: 4"), "preserve literal embedded text")

        let config = "Order within a group.\n\n- `.name`: By name.\n\nDefault: `.path`\n\nExample:\n\n```zig\n.sort = .name,\n```"
        try expect(ZigAnalyzerHover.sections(in: config)?.map(\.kind) == [.documentation, .defaultValue, .example],
                   "present a setting's documentation, default and example")
        try expect(ZigAnalyzerHover.sections(in: "Ordinary **Markdown**.") == nil, "preserve ordinary Markdown hovers")
    }

    private static func checkZigChoice(in features: DocumentLanguageFeatures, selected: LanguageServer,
                                       switchingTo server: LanguageServer? = nil) throws {
        guard let cards = features.statusPopoverForCheck,
              let heading: NSButton = statusView("zigServer", in: cards) else { throw Failure("find the Zig card heading") }
        let window = NSWindow(contentRect: cards.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isMovable = false
        window.contentView = cards
        defer { window.contentView = nil; window.close() }
        heading.performClick(nil)
        window.layoutIfNeeded()
        guard let zls: NSButton = statusView("provider.zls", in: cards),
              let analyzer: NSButton = statusView("provider.zigAnalyzer", in: cards),
              let back: NSButton = statusView("back", in: cards) else { throw Failure("open both Zig provider choices") }
        try expect(zls.state == (selected == .zls ? .on : .off) &&
                   analyzer.state == (selected == .zigAnalyzer ? .on : .off),
                   "mark only the current provider \(selected.name)")
        func click(_ point: NSPoint, in button: NSButton, releasingAt end: NSPoint? = nil) throws {
            let location = button.convert(point, to: nil)
            guard let hit = cards.hitTest(button.convert(point, to: cards.superview)) else {
                throw Failure("hit the popover at \(point) in the \(button.title) row")
            }
            let press = try hoverMouseEvent(.leftMouseDown, at: location, in: window)
            let release = button.convert(end ?? point, to: nil)
            NSApp.postEvent(try hoverMouseEvent(.leftMouseUp, at: release, in: window), atStart: true)
            if end != nil {
                NSApp.postEvent(try hoverMouseEvent(.leftMouseDragged, at: release, in: window), atStart: true)
            }
            NSApp.postEvent(press, atStart: true)
            guard let down = NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast, inMode: .default, dequeue: true) else {
                throw Failure("queue the provider row click")
            }
            hit.mouseDown(with: down)
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                hit.mouseUp(with: up)
            }
        }
        let current = selected == .zls ? zls : analyzer
        let bounds = current.bounds
        let images = current.subviews.compactMap { $0 as? NSImageView }.sorted { $0.frame.minX < $1.frame.minX }
        guard let name = current.subviews.first(where: { $0 is NSTextField }), let logo = images.first,
              let check = images.last, check !== logo, !check.isHidden else { throw Failure("lay out the selected row contents") }
        func center(_ view: NSView) -> NSPoint { NSPoint(x: view.frame.midX, y: view.frame.midY) }
        let trailing = NSPoint(x: (name.frame.maxX + check.frame.minX) / 2, y: bounds.midY)
        let outside = NSPoint(x: bounds.maxX + 2, y: bounds.midY)
        try click(outside, in: current)
        try expect(!back.isHiddenOrHasHiddenAncestor && features.session.server == selected,
                   "clicking beyond the row leaves the Zig provider chooser open")
        try click(trailing, in: current, releasingAt: outside)
        try expect(!back.isHiddenOrHasHiddenAncestor && features.session.server == selected,
                   "releasing outside the provider row cancels the choice")
        let hits = [("empty trailing space", trailing), ("logo", center(logo)), ("name", center(name)),
                    ("checkmark", center(check)), ("leading edge", NSPoint(x: bounds.minX + 1, y: bounds.midY)),
                    ("trailing edge", NSPoint(x: bounds.maxX - 1, y: bounds.midY)),
                    ("top edge", NSPoint(x: bounds.midX, y: bounds.minY + 1)),
                    ("bottom edge", NSPoint(x: bounds.midX, y: bounds.maxY - 1))]
        for (part, point) in hits {
            try click(point, in: current)
            try expect(!heading.isHiddenOrHasHiddenAncestor && back.isHiddenOrHasHiddenAncestor &&
                       features.session.server == selected, "activate the \(selected.name) row at its \(part)")
            heading.performClick(nil)
        }
        if let server {
            let other = server == .zls ? zls : analyzer
            try click(NSPoint(x: other.bounds.maxX - 2, y: other.bounds.midY), in: other)
        } else {
            back.performClick(nil)
        }
        let restored: NSButton? = statusView("zigServer", in: cards)
        try expect(restored != nil && features.session.server == (server ?? selected),
                   "return to the Zig card with the selected provider")
    }
}
