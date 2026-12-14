import AppKit
import QuartzCore

extension LanguageServerCheck {
    static func checkZigAnalyzer(in app: Edit, replacing initial: DocumentWindow,
                                 capture: (NSView, String?) throws -> Void) async throws {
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
            const std = @import("std");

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
            pub fn allocate(allocator: std.mem.Allocator) !void {
                const result = allocator.create(u8);
                _ = result;
                _ = std.testing.allocator.alloc(u8, 10);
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
        guard let zig = lsp.session(for: .zigAnalyzer), let zls = lsp.session(for: .zls) else {
            throw Failure("find independent Zig language sessions")
        }
        if restoring {
            try await wait("restore the independent Stop setting on the next launch") {
                zig.supportsHover && zls.isEligible && zls.state == .stopped
            }
            try checkZigCards(in: lsp, zlsAction: "Start", analyzerAction: "Stop", toggle: .zls)
            try await wait("start ZLS without stopping zig-analyzer") { zls.supportsHover && zig.supportsHover }
            return
        }

        let peer = app.makeDocument()
        defer { peer.window.close() }
        peer.setFolder(root)
        try await wait("start ZLS and show the missing analyzer in both windows") {
            zls.supportsHover && zig.failureReason?.contains("missing-analyzer") == true &&
                peer.languageFeatures.session(for: .zigAnalyzer)?.failureReason?.contains("missing-analyzer") == true
        }
        try checkZigCards(in: lsp, zlsAction: "Stop", analyzerAction: "Start")

        let editor = document.editor
        let originalDoc = (text as NSString).range(of: "Adds two coordinates.")
        editor.insertText("Adds two pixel offsets.", replacementRange: originalDoc)
        let buffer = editor.string as NSString
        let call = buffer.range(of: "addPoint", options: .backwards)
        let declaration = buffer.range(of: "addPoint")
        let offset = call.location + 2
        guard let fallback = await lsp.hover(at: offset, word: call), case .structured(let fallbackSections) = fallback.presentation else {
            throw Failure("use ZLS hover when zig-analyzer is missing")
        }
        try expect(fallbackSections.contains { $0.kind == .type } && fallback.text.contains("Adds two pixel offsets.")
                   && lsp.documentSymbolSession === zls && lsp.renameSession === zls && lsp.highlightingSession === zls,
                   "use ZLS routes and its unsaved text while zig-analyzer is unavailable")
        try expect(try String(contentsOf: source, encoding: .utf8) == text, "keep the fixture edit unsaved")
        try await checkErrorUnionCompletion(in: document, server: .zls)

        let zlsGeneration = zls.generation
        try Data("{}".utf8).write(to: config, options: .atomic)
        lsp.perform(.restart, for: .zigAnalyzer)
        try await wait("start zig-analyzer alongside ZLS with the edited buffer") { zig.supportsHover && zls.supportsHover }
        try expect(zls.generation == zlsGeneration && lsp.documentSymbolSession === zig && lsp.renameSession === zig
                   && lsp.highlightingSession === zig && lsp.formattingSession === zls,
                   "prefer zig-analyzer for symbols, rename and semantic tokens, and ZLS for formatting")
        try checkZigCards(in: lsp, zlsAction: "Stop", analyzerAction: "Stop")

        guard let hover = await lsp.hover(at: offset, word: call), case .structured(let function) = hover.presentation else {
            throw Failure("structure a live analyzer function hover")
        }
        try expect(hover.text.contains("addPoint") && hover.text.contains("Adds two pixel offsets."),
                   "preserve the analyzer's signature and current documentation")
        try expect(function.filter { $0.kind != .note }.map(\.kind) == [.declaration, .documentation, .type],
                   "append the ZLS Type to the analyzer signature and documentation")
        let field = buffer.range(of: "vertical")
        guard let fieldHover = await lsp.hover(at: field.location + 1, word: field),
              case .structured(let fieldSections) = fieldHover.presentation else { throw Failure("hover a live struct field") }
        let fieldMetadata = fieldSections.filter { $0.kind.followsDivider }.map(\.kind)
        try expect(fieldMetadata.first == .type && fieldMetadata.contains(.offset) &&
                   fieldSections.first { $0.kind == .offset }?.content.attributedText().string == "4 bytes",
                   "place the ZLS Type first and retain the analyzer's field offset")
        try checkAnalyzerHoverFields()
        // Both servers can return the same fenced Zig declaration.
        let shared = "```zig\nconst n: u8 = 7\n```\n```zig\n(u8)\n```"
        guard case .structured = EditorHoverPresentation(text: shared, isMarkdown: true, server: .zls),
              case .markdown = EditorHoverPresentation(text: shared, isMarkdown: true, server: .zigAnalyzer)
        else { throw Failure("choose the hover renderer by server identity") }

        try expect(try await zig.definition(at: offset).first?.range.nsRange(in: editor.string) == declaration,
                   "navigate to the analyzer definition")
        // The analyzer defers exhaustive references until the workspace scan or project loading completes.
        var references: [LSPLocation] = []
        let deadline = ContinuousClock.now + .seconds(15)
        repeat {
            do {
                references = try await zig.references(at: offset, includeDeclaration: false)
                break
            } catch LSPFailure.server(let reason) where reason.contains("still being searched") || reason.contains("still loading") {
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
        try await checkZigCompletionDocumentation(in: document, at: offset)

        try await checkProgressiveZigHover(in: document, type: buffer.range(of: "PixelPoint"), capture: capture)

        let zigGeneration = zig.generation
        try checkZigCards(in: lsp, zlsAction: "Stop", analyzerAction: "Stop", toggle: .zls)
        try await wait("stop only ZLS in the workspace's windows") {
            zls.state == .stopped && peer.languageFeatures.session(for: .zls)?.state == .stopped && zig.supportsHover
        }
        guard let analyzerOnly = await lsp.hover(at: offset, word: call),
              case .structured(let analyzerSections) = analyzerOnly.presentation else {
            throw Failure("keep the analyzer hover while ZLS is stopped")
        }
        try expect(zig.generation == zigGeneration && analyzerSections.filter { $0.kind != .note }.map(\.kind)
                   == [.declaration, .documentation] && lsp.formattingSession === zig,
                   "keep the analyzer's process and hover, and use its formatter when ZLS stops")

        let value = buffer.range(of: "x + y")
        try await checkErrorUnionCompletion(in: document, server: .zigAnalyzer)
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
            pub fn example() i32 {
                const point = fixture.PixelPoint{ .horizontal = 1, .vertical = 2 };
                return fixture.addPoint(point.horizontal, point.vertical);
            }

            """
        try caller.write(to: importer, atomically: true, encoding: .utf8)
        lsp.perform(.start, for: .zls)
        try await wait("rejoin ZLS to the current source") { zls.supportsHover && zig.supportsHover }
        try await checkZigFileTransition(to: importer, from: source, text: caller, in: document, app: app, sessions: [zig, zls])
        let pointName = (caller as NSString).range(of: "point")
        guard let pointHover = await lsp.hover(at: pointName.location + 1, word: pointName),
              case .structured(let pointSections) = pointHover.presentation,
              let linkSection = pointSections.last, linkSection.kind == .references
        else { throw Failure("place ZLS Links last on the analyzer hover over an imported type") }
        try expect(pointSections.first { $0.kind.followsDivider }?.kind == .type &&
                   pointSections.first?.content.attributedText().string.contains("const point:") == true,
                   "keep the analyzer's declaration and put the ZLS Type first below the divider")
        let links = linkSection.content.attributedText()
        let link = (links.string as NSString).range(of: "PixelPoint")
        try expect(link.location != NSNotFound &&
                   (links.attribute(.link, at: link.location, effectiveRange: nil) as? URL).map {
                       FileBuffer.canonicalURL($0).path == source.path
                   } == true, "retain the live ZLS link to the imported type")
        try await checkProgressiveZigHover(in: document, type: pointName, expectedLink: source) { _, _ in }
        try await checkZigImportCompletion(in: document, text: caller)

        let imported = (caller as NSString).range(of: "addPoint")
        lsp.followLink(at: imported.location + 1, word: imported)
        try await wait("open the imported definition in the editor") {
            document.fileURL?.standardizedFileURL == source.standardizedFileURL && editor.selectedRange().location == declaration.location
        }

        let zon = root.appending(path: "options.zon")
        try ".{.width=42}\n".write(to: zon, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(zon, in: document) === document, "open a ZON document")
        try await wait("synchronize the ZON document with both Zig servers") { zig.supportsFormatting && zls.supportsFormatting }
        let zonSymbols = try await zig.documentSymbols()
        try expect(lsp.documentSymbolSession === zig && zonSymbols.contains { $0.name == "width" },
                   "show the ZON outline from the analyzer")
        document.setSaveCleanupEnabled(false)
        document.toggleFormatOnSave()
        try expect(await document.save() && editor.string == ".{ .width = 42 }\n", "format ZON on Save while both servers run")
        document.toggleFormatOnSave()

        try expect(try await app.openFile(importer, in: document) === document, "return to Zig before switching semantic sources")
        try await checkZigSemanticHandoff(in: document, at: imported, from: zig, to: zls)
        try await wait("stop only zig-analyzer in both windows") {
            zig.state == .stopped && peer.languageFeatures.session(for: .zigAnalyzer)?.state == .stopped && zls.supportsHover
        }
        let visibleHover = await lsp.hover(at: pointName.location + 1, word: pointName)
        try expect(visibleHover?.text.contains("fixture.PixelPoint{") == true &&
                   lsp.renameSession === zls && lsp.highlightingSession === zls,
                   "fall back to ZLS's own full hover, rename and semantic tokens after stopping the primary")
        lsp.perform(.start, for: .zigAnalyzer)
        try await wait("resume zig-analyzer without disturbing ZLS") { zig.supportsHover && zls.supportsHover }

        try await checkZigCompletionInEachServerMode(in: app, profile: profile)

        let other = profile.appending(path: "Other workspace", directoryHint: .isDirectory)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try text.write(to: other.appending(path: "other.zig"), atomically: true, encoding: .utf8)
        peer.setFolder(other)
        try await wait("discover both Zig servers in a separate workspace") {
            peer.languageFeatures.session(for: .zls)?.state == .ready &&
                peer.languageFeatures.session(for: .zigAnalyzer)?.state == .ready
        }
        lsp.perform(.stop, for: .zls)
        try await wait("persist only the ZLS stop in the original workspace") {
            zls.state == .stopped && zig.supportsHover && peer.languageFeatures.session(for: .zls)?.state == .ready
        }
        try await checkZigFormattingViewport(in: app, profile: profile)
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

    private static func checkProgressiveZigHover(in document: DocumentWindow, type: NSRange, expectedLink: URL? = nil,
                                                capture: (NSView, String?) throws -> Void) async throws {
        let editor = document.editor
        let features = document.languageFeatures
        let (held, release) = AsyncStream<Void>.makeStream()
        var pending = false
        features.beforeApplyZLSHoverForCheck = {
            pending = true
            for await _ in held { break }
        }
        defer {
            features.beforeApplyZLSHoverForCheck = nil
            release.finish()
            editor.invalidateLanguageInteraction()
        }

        document.window.makeFirstResponder(editor)
        editor.scrollRangeToVisible(type)
        document.window.layoutIfNeeded()
        if let layout = editor.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
            layout.textViewportLayoutController.layoutViewport()
        }
        guard let rect = editor.highlightRects(for: [type]).first else { throw Failure("lay out the hover target") }
        let point = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let move = try hoverMouseEvent(.mouseMoved, at: point, in: document.window)
        let started = ContinuousClock.now
        editor.mouseMoved(with: move)
        try await wait("show the analyzer hover while the ZLS supplement is held") {
            pending && editor.languageHoverWindowForCheck != nil
        }
        guard let panel = editor.languageHoverWindowForCheck, !panel.isVisible, let view = panel.contentView,
              let declaration = hoverBody(.declaration, in: view), declaration.string.contains("PixelPoint") else {
            throw Failure("display the primary declaration in the isolated hover")
        }
        try expect(ContinuousClock.now - started >= .milliseconds(350), "wait at least 350 ms before showing the symbol hover")
        let frame = panel.frame
        let title = document.window.title
        let source = editor.string
        let selection = (declaration.string as NSString).range(of: "PixelPoint")
        let prefix = "EditorLanguageHover.Type"
        guard let label = descend(view, matching: { $0.identifier?.rawValue == "\(prefix).label" }) as? NSTextField,
              !label.isHidden, label.stringValue == "Type",
              let status = descend(view, matching: { $0.identifier?.rawValue == "\(prefix).status" }) as? NSTextView,
              !status.isHidden, status.string == "Waiting for ZLS…", !status.isSelectable,
              let highlight = descend(view, matching: { $0.identifier?.rawValue == "\(prefix).loadingHighlight" }),
              let gradient = highlight.layer?.sublayers?.first as? CAGradientLayer,
              hoverBody(.type, in: view) == nil else {
            throw Failure("show the Type label and waiting message while ZLS is pending")
        }
        try expect(descend(view, matching: { $0.identifier?.rawValue.hasPrefix("EditorLanguageHover.Links.") == true }) == nil,
                   "leave Links out of the pending hover")
        let labelFrame = label.convert(label.bounds, to: view)
        let statusFrame = status.convert(status.bounds, to: view)
        try expect(labelFrame.maxX < statusFrame.minX && (statusFrame.minY...statusFrame.maxY).contains(labelFrame.midY) &&
                   highlight.frame.contains(status.frame), "align the Type waiting message inside its highlight")
        let sweep = gradient.animation(forKey: "sweep") as? CABasicAnimation
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try expect(sweep == nil, "keep the waiting text still with Reduce Motion")
        } else {
            let startX = (sweep?.fromValue as? NSNumber)?.doubleValue ?? 0
            let endX = (sweep?.toValue as? NSNumber)?.doubleValue ?? 0
            try expect(sweep?.keyPath == "position.x" && startX < 0 && endX > highlight.bounds.width,
                       "sweep the loading highlight from left to right across the Type row")
        }
        try expect(highlight.superview?.subviews.prefix(while: { $0 !== highlight }).contains { view in
            guard let background = view as? NSBox else { return false }
            return background.fillColor == HoverTextView.codeBackground && background.frame.contains(status.frame)
        } == true, "draw the Type waiting message inside the normal code block background")
        if expectedLink == nil {
            try expect(hoverBody(.documentation, in: view)?.string == "A point in screen coordinates." &&
                       hoverBody(.size, in: view)?.string == "8 bytes" && hoverBody(.alignment, in: view)?.string == "4 bytes",
                       "show the analyzer description and layout while ZLS is pending")
        }
        try capture(view, "pending")
        try expect(panel.makeFirstResponder(declaration), "select the declaration while the supplement is pending")
        declaration.setSelectedRange(selection)
        editor.mouseMoved(with: move)
        try await Task.sleep(for: .milliseconds(520))
        release.finish()
        try await wait("fill the reserved row when ZLS finishes later") {
            guard let type = hoverBody(.type, in: view) else { return false }
            return expectedLink == nil ? type.string == "type" : hoverBody(.references, in: view) != nil
        }
        let updatedDeclaration = hoverBody(.declaration, in: view)
        let settledFrame = panel.frame
        try expect(editor.languageHoverWindowForCheck === panel && settledFrame.minX == frame.minX &&
                   settledFrame.width == frame.width &&
                   (settledFrame.minY == frame.minY || settledFrame.maxY == frame.maxY) &&
                   document.window.title == title && editor.string == source &&
                   panel.firstResponder === updatedDeclaration && updatedDeclaration?.selectedRange() == selection,
                   "fit the one-line Type while keeping the card anchored and preserving its selection")
        try expect(descend(view, matching: { $0.identifier?.rawValue.hasSuffix(".loadingHighlight") == true }) == nil,
                   "clear the Type highlight when ZLS settles")
        if let expectedLink {
            guard let links = hoverBody(.references, in: view)?.textStorage,
                  links.length > 0, let link = links.attribute(.link, at: 0, effectiveRange: nil) as? URL else {
                throw Failure("show the Links row after the server supplies a clickable reference")
            }
            try expect(FileBuffer.canonicalURL(link).path == expectedLink.path, "link to the imported type")
        } else {
            try expect(abs(settledFrame.height - frame.height) <= 1 &&
                       descend(view, matching: { $0.identifier?.rawValue == "EditorLanguageHover.Links.label" }) == nil,
                       "keep the same height and omit Links when ZLS supplies only Type")
        }
        updatedDeclaration?.setSelectedRange(NSRange(location: 0, length: 0))
        try capture(view, nil)
        let variant = expectedLink == nil ? "Type only" : "Type and Links"
        print("Edit passed the progressive Zig hover check for \(variant).")
    }

    private static func checkZigCompletionDocumentation(in document: DocumentWindow, at offset: Int) async throws {
        let editor = document.editor
        document.window.makeFirstResponder(editor)
        editor.setCaretSelections([NSRange(location: offset, length: 0)], record: false)
        editor.complete(nil)
        defer { editor.cancelOperation(nil) }
        try await wait("show the analyzer completion type in its list row and above its documentation") {
            guard editor.completionLabelsForCheck.first == "addPoint",
                  let table = editor.completionListForCheck,
                  let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true),
                  let documentation = editor.completionDocumentationForCheck,
                  let type = documentation.split(whereSeparator: \.isNewline).first else { return false }
            let rowHasType = cell.subviews.compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == type && $0.font?.familyName == EditorTextView.defaultFont.familyName
            }
            return type.hasPrefix("fn (") && type.contains("i32") && documentation.contains("Adds two pixel offsets.") &&
                rowHasType && editor.languageAssistance?.completionDocumentationStartsWithCodeForCheck == true
        }
    }

    private static func checkZigCompletionInEachServerMode(in app: Edit, profile: URL) async throws {
        let folder = profile.appending(path: "Member completion")
        let nested = folder.appending(path: "nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let dependency = nested.appending(path: "dependency.zig")
        try "pub const beforeEdit = 1;\n".write(to: dependency, atomically: true, encoding: .utf8)
        let file = folder.appending(path: "members.zig")
        let text = """
            const std = @import("std");
            const dep = @import("nested/dependency.zig");
            const Helpers = struct {
                pub const alias = usize;
                pub fn Factory(comptime T: type) type { return T; }
            };
            pub fn example() void {
                _ = Helpers.alias;
                _ = dep.beforeEdit;
                _ = std.mem.Allocator.;
            }

            """
        try text.write(to: file, atomically: true, encoding: .utf8)
        let document = app.makeDocument()
        defer { document.window.close() }
        document.setFolder(folder)
        try expect(try await app.openFile(file, in: document) === document, "open the Allocator member completion fixture")
        let features = document.languageFeatures
        guard let analyzer = features.session(for: .zigAnalyzer), let zls = features.session(for: .zls) else {
            throw Failure("find both completion providers")
        }
        try await wait("start both completion providers") { analyzer.supportsCompletion && zls.supportsCompletion }
        let editor = document.editor
        let buffer = text as NSString
        let member = buffer.range(of: "Allocator.").upperBound
        func complete(at offset: Int) {
            document.window.makeFirstResponder(editor)
            editor.setCaretSelections([NSRange(location: offset, length: 0)], record: false)
            editor.complete(nil)
        }
        func leftType(_ label: String) -> String? {
            guard let index = editor.completionLabelsForCheck.firstIndex(of: label),
                  let cell = editor.completionListForCheck?.view(atColumn: 0, row: index, makeIfNecessary: true) else { return nil }
            return cell.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
                .first { !$0.isEmpty && $0 != label }
        }
        func checkSelectedType(_ message: String, fromZLS: Bool) async throws {
            complete(at: member + "noRes".utf16.count)
            try await wait(message) {
                guard editor.completionLabelsForCheck.first == "noResize", let left = leftType("noResize"),
                      let right = editor.completionDocumentationForCheck?.split(whereSeparator: \.isNewline).first else { return false }
                let prefix = fromZLS ? "fn (" : "pub fn noResize("
                return left.hasPrefix(prefix) && left == String(right)
                    && editor.languageAssistance?.completionDocumentationStartsWithCodeForCheck == true
            }
            editor.cancelOperation(nil)
        }

        // A server can initialize before it has loaded the standard library for this file.
        let indexingDeadline = ContinuousClock.now + .seconds(15)
        var indexed = false
        repeat {
            let result = try? await analyzer.completion(at: member)
            indexed = result?.items.contains { $0.label == "noResize" } == true
            if !indexed { try await Task.sleep(for: .milliseconds(100)) }
        } while !indexed && ContinuousClock.now < indexingDeadline
        try expect(indexed, "index Allocator in the analyzer before opening the native completion list")

        complete(at: member)
        do {
            try await wait("show ZLS types on multiple Allocator rows at once") {
                leftType("noResize")?.hasSuffix("bool") == true && leftType("noRemap")?.hasSuffix("?[*]u8") == true
            }
        } catch {
            let candidates = editor.completionLabelsForCheck
            let resize = leftType("noResize")
            let remap = leftType("noRemap")
            throw Failure("show types on Allocator rows (candidates \(candidates), noResize \(String(describing: resize)), noRemap \(String(describing: remap)))")
        }
        editor.cancelOperation(nil)
        complete(at: buffer.range(of: "Helpers.").upperBound)
        try await wait("show types for aliases and type factories with different server kinds") {
            leftType("alias") == "usize" && leftType("Factory")?.contains("comptime T: type") == true
        }
        editor.cancelOperation(nil)
        editor.insertText("noRes", replacementRange: NSRange(location: member, length: 0))
        try await checkSelectedType("show the same ZLS type in the selected row and first code block", fromZLS: true)

        features.perform(.stop, for: .zls)
        try await wait("keep analyzer completion available with ZLS stopped") { zls.state == .stopped && analyzer.supportsCompletion }
        try await checkSelectedType("show analyzer-resolved type in the selected row and first code block", fromZLS: false)
        complete(at: buffer.range(of: "\"std\"").location + 1)
        try await wait("show the analyzer's named module with an empty path when it supplies only a name") {
            editor.completionLabelsForCheck.contains("std") &&
                editor.languageAssistance?.completionPathDetailsForCheck["std"] == nil
        }
        editor.cancelOperation(nil)

        features.perform(.start, for: .zls)
        features.perform(.stop, for: .zigAnalyzer)
        try await wait("keep ZLS completion available with analyzer stopped") { analyzer.state == .stopped && zls.supportsCompletion }
        try await checkSelectedType("show ZLS's own completion type in the selected row and first code block", fromZLS: true)
        complete(at: buffer.range(of: "nested/").upperBound)
        try await wait("offer a relative path but no bare module names inside a directory") {
            editor.languageAssistance?.completionPathDetailsForCheck["dependency.zig"] == "nested/dependency.zig"
                && !editor.completionLabelsForCheck.contains("std") && !editor.completionLabelsForCheck.contains("builtin")
                && editor.completionDocumentationFrameForCheck == nil
        }
        editor.cancelOperation(nil)

        let field = buffer.range(of: "dep.beforeEdit").location + "dep.".utf16.count
        let before = try await zls.completion(at: field)
        try expect(before.items.contains { $0.label == "beforeEdit" }, "cache the imported file without opening it")
        try "pub const afterEdit = 2;\n".write(to: dependency, atomically: true, encoding: .utf8)
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            let items = try await zls.completion(at: field)
            if items.items.contains(where: { $0.label == "afterEdit" }) { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw Failure("refresh the closed import after an external edit with only ZLS running")
    }

    private static func checkErrorUnionCompletion(in document: DocumentWindow, server: LanguageServer) async throws {
        let editor = document.editor
        guard let assistance = editor.languageAssistance else { throw Failure("find language assistance") }
        let original = editor.string
        let receiver = (original as NSString).range(of: "_ = result;")
        try expect(receiver.location != NSNotFound, "find the allocation result")
        let caret = receiver.upperBound - 1
        let empty = NSRange(location: caret, length: 0)
        var editLocation = caret
        func press(_ character: String, keyCode: UInt16) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: document.window.windowNumber, context: nil,
                                              characters: character, charactersIgnoringModifiers: character,
                                              isARepeat: false, keyCode: keyCode) else {
                throw Failure("create a key event for the completion notice")
            }
            editor.keyDown(with: event)
        }
        func typeDot(at offset: Int? = nil) throws {
            editLocation = offset ?? caret
            document.window.makeFirstResponder(editor)
            editor.setCaretSelections([NSRange(location: editLocation, length: 0)], record: false)
            try press(".", keyCode: 47)
        }
        func deleteDot() {
            editor.insertText("", replacementRange: NSRange(location: caret, length: 1))
        }

        var heldReply: CheckedContinuation<Void, Never>?
        defer {
            assistance.beforeApplyCompletionNoticeForCheck = nil
            heldReply?.resume()
            assistance.dismiss()
            let inserted = editor.string.utf16.count - original.utf16.count
            if inserted > 0 { editor.insertText("", replacementRange: NSRange(location: editLocation, length: inserted)) }
        }
        assistance.beforeApplyCompletionNoticeForCheck = {
            await withCheckedContinuation { heldReply = $0 }
        }
        try typeDot()
        try await wait("receive the error union hover from \(server.name)") { heldReply != nil }
        try expect(assistance.completionNoticeFrameForCheck == nil, "keep the popup closed until the hover is applied")
        let pendingRequest = assistance.completionRequestForCheck
        editor.setCaretSelections([empty], record: false)
        heldReply?.resume()
        heldReply = nil
        assistance.beforeApplyCompletionNoticeForCheck = nil
        await pendingRequest?.value
        try expect(assistance.completionNoticeFrameForCheck == nil, "discard a hover superseded by moving the caret")

        deleteDot()
        try typeDot()
        try await wait("show the \(server.name) error union notice after typing a dot") {
            assistance.completionNoticeFrameForCheck != nil &&
                editor.completionDocumentationForCheck?.contains("result: error{OutOfMemory}!*u8") == true &&
                editor.completionDocumentationForCheck?.contains("Handle the error") == true
        }
        guard let frame = editor.completionFrameForCheck, let anchor = editor.completionCaretFrameForCheck,
              let layout = assistance.completionNoticeLayoutForCheck,
              let screen = document.window.screen else { throw Failure("measure the completion notice at the caret") }
        let code = layout.code
        try expect(abs(frame.height - layout.content.height) <= 1 && frame.height < 120,
                   "fit the first notice to its content (panel \(frame.height), content \(layout.content.height))")
        try expect(abs(code.minY - code.minX) <= 1 && abs(code.minY - (layout.content.maxX - code.maxX)) <= 1,
                   "give the code block equal top and side margins on first display (code \(code))")
        let rightSpace = screen.visibleFrame.maxX - 8 - anchor.maxX - 4
        guard let documentation = editor.completionDocumentationFrameForCheck else {
            throw Failure("find the notice inside the completion panel")
        }
        try expect(abs(documentation.minX - frame.minX) <= 1 && abs(documentation.maxX - frame.maxX) <= 1 &&
                   abs(documentation.minY - frame.minY) <= 1 && abs(documentation.maxY - frame.maxY) <= 1,
                   "fill the completion panel (panel \(frame), message \(documentation))")
        try expect(editor.completionLabelsForCheck.isEmpty && editor.completionListForCheck == nil &&
                   assistance.completionNoticeHasSyntaxColorsForCheck && document.window.firstResponder === editor,
                   "keep the notice colored and informational with focus in the editor")
        if rightSpace >= 550 {
            let expectedX = anchor.maxX + 4
            try expect(abs(frame.width - 550) <= 1 && abs(frame.minX - expectedX) <= 1,
                       "use the regular completion width and anchor (panel \(frame), expected x \(expectedX))")
        }
        try press("\u{1B}", keyCode: 53)
        try expect(assistance.completionNoticeFrameForCheck == nil, "dismiss the notice with Escape")

        deleteDot()
        try typeDot()
        try await wait("show the notice again before Return") { assistance.completionNoticeFrameForCheck != nil }
        try press("\r", keyCode: 36)
        try expect(editor.string.contains("result.\n") && assistance.completionNoticeFrameForCheck == nil,
                   "insert a newline and dismiss the notice on Return")
        let added = editor.string.utf16.count - original.utf16.count
        editor.insertText("", replacementRange: NSRange(location: caret, length: added))

        let call = (original as NSString).range(of: "std.testing.allocator.alloc(u8, 10)")
        try expect(call.location != NSNotFound, "find the direct allocation call")
        try typeDot(at: call.upperBound)
        try await wait("show the \(server.name) error union notice for a direct call") {
            assistance.completionNoticeFrameForCheck != nil &&
                editor.completionDocumentationForCheck?.contains("fn alloc(") == true &&
                editor.completionDocumentationForCheck?.contains("![]T") == true &&
                assistance.completionNoticeHasSyntaxColorsForCheck
        }
    }

    private static func checkZigImportCompletion(in document: DocumentWindow, text: String) async throws {
        let editor = document.editor
        let path = (text as NSString).range(of: "fixture.zig")
        document.window.makeFirstResponder(editor)
        editor.setCaretSelections([NSRange(location: path.location, length: 0)], record: false)
        editor.complete(nil)
        defer { editor.cancelOperation(nil) }
        try await wait("show import completion with module paths and a single wide list") {
            guard let paths = editor.languageAssistance?.completionPathDetailsForCheck,
                  let total = editor.completionFrameForCheck, let list = editor.completionListFrameForCheck else { return false }
            return paths["std"]?.hasPrefix("/") == true &&
                ["fixture.zig", "./fixture.zig"].contains(paths["fixture.zig"] ?? "") &&
                editor.completionDocumentationFrameForCheck == nil && abs(total.width - list.width) < 1
        }
    }

    private static func checkZigFormattingViewport(in app: Edit, profile: URL) async throws {
        let root = profile.appending(path: "Zig formatting", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let document = app.makeDocument()
        defer { document.window.close() }
        document.setFolder(root)
        let features = document.languageFeatures
        let editor = document.editor
        guard let zls = features.session(for: .zls), let analyzer = features.session(for: .zigAnalyzer),
              let scroll = editor.enclosingScrollView else { throw Failure("find the Zig formatter and editor viewport") }
        let short = "fn f(x: u32) void {\n const y = 42;\n}"
        let padded = short + "\n" + (0..<180).map { "// Row \($0)\n" }.joined()
        document.toggleFormatOnSave()

        for (name, source) in [("unused.zig", short), ("format-scroll.zig", padded)] {
            let file = root.appending(path: name)
            try source.write(to: file, atomically: true, encoding: .utf8)
            try expect(try await app.openFile(file, in: document) === document, "open the formatting fixture")
            try await wait("load live zig-analyzer colors alongside the ZLS formatter") {
                features.formattingSession === zls && features.highlightingSession === analyzer
                    && editor.syntaxHighlighting?.usesLSPForCheck == true
            }
            document.setSaveCleanupEnabled(false)
            document.window.layoutIfNeeded()
            let caret = NSRange(location: (source as NSString).length, length: 0)
            editor.revealNavigationSelection(caret)
            editor.setCaretSelections([caret], record: false)
            scroll.scrollToVisibleContentOrigin(.zero)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let position = editor.capturePosition()
            let (held, release) = AsyncStream<Void>.makeStream()
            var pending = false
            editor.beforeApplyLanguageFormattingForCheck = {
                pending = true
                for await _ in held { break }
            }
            let title = document.window.title
            let saving = Task { await document.save() }
            defer {
                editor.beforeApplyLanguageFormattingForCheck = nil
                release.finish()
                saving.cancel()
            }
            try await wait("hold the ZLS result with analyzer colors displayed") { pending }
            try expect(editor.string == source && document.window.title == title && editor.capturePosition() == position,
                       "keep the buffer, window title and viewport while Save waits")
            release.finish()
            let expected = source.replacingOccurrences(of: "\n const", with: "\n    const") + (source.hasSuffix("\n") ? "" : "\n")
            try expect(try await saving.value && editor.string == expected && String(contentsOf: file, encoding: .utf8) == expected,
                       "save the complete formatted buffer even with unused declarations")
            let saved = editor.capturePosition()
            try expect(saved.selections == [NSRange(location: (expected as NSString).length, length: 0)] &&
                       abs(saved.verticalOffset - position.verticalOffset) < 1 &&
                       editor.laidOutLineBounds(at: 0)?.intersects(scroll.documentVisibleRect) == true &&
                       document.window.title == title,
                       "map the caret without scrolling away or hiding the formatted text (\(position.verticalOffset) → \(saved.verticalOffset))")
        }
        try await checkTrailingSpaceFormatting(in: document, app: app, root: root)
    }

    private static func checkTrailingSpaceFormatting(in document: DocumentWindow, app: Edit, root: URL) async throws {
        let file = root.appending(path: "trailing-space.zig")
        let prefix = (0..<21).map { index in
            "test \"case \(index)\" {\n    const input = \(index);\n    _ = input;\n}\n\n"
        }.joined()
        let source = prefix + "fn sample() void {\n    const marker = 42;\n}\n\nconst afterEdit = 123;\n\ntest sample {}\n"
            + (0..<70).map { "const value\($0) = \($0);\n" }.joined()
        try source.write(to: file, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(file, in: document) === document, "open a format fixture with the caret deep in the buffer")
        document.setSaveCleanupEnabled(false)
        document.window.layoutIfNeeded()
        let editor = document.editor
        let scroll = document.scrollView
        let window = document.window
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.setContentSize(NSSize(width: 720, height: 480))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        document.focusContent()
        try expect(window.isVisible && !NSApp.isActive, "prepare a quiet live viewport for the Zig Save check")
        let caret = NSRange(location: (source as NSString).range(of: "const marker = 42;").upperBound, length: 0)
        let lowerLine = (source as NSString).range(of: "const afterEdit = 123;").location
        try await wait("apply analyzer semantic colors alongside the ZLS formatter") {
            document.languageFeatures.highlightingSession?.server == .zigAnalyzer &&
                document.languageFeatures.formattingSession?.server == .zls &&
                editor.syntaxHighlighting?.needsFullSemanticTokensForCheck == false
        }
        editor.revealNavigationSelection(caret)
        guard let row = editor.laidOutLineBounds(at: caret.location) else { throw Failure("find the formatting row") }
        func painted(at y: Int) throws -> Bool {
            let bitmap = try EditorCheck.liveViewportBitmap(in: scroll.contentView)
            guard let pixels = bitmap.bitmapData, y >= 0, y + 15 <= bitmap.pixelsHigh else { return false }
            return (y..<y + 15).contains { row in
                (12..<90).contains { column in
                    let index = row * bitmap.bytesPerRow + 4 * column
                    return max(pixels[index], pixels[index + 1], pixels[index + 2]) > 135
                }
            }
        }

        func press(_ key: String, code: UInt16) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                                               keyCode: code) else { throw Failure("create a native editing key event") }
            editor.keyDown(with: event)
        }

        for (distance, interval) in [(9, 15), (12, 67), (15, 100), (17, 120)] {
            scroll.scrollToVisibleContentOrigin(NSPoint(x: 0, y: row.minY - CGFloat(distance) * row.height))
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            editor.setCaretSelections([caret], record: false)
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            let origin = scroll.visibleContentOrigin
            let line = editor.laidOutLineBounds(at: caret.location)
            try expect(origin.y > 1_000 && line?.intersects(scroll.documentVisibleRect) == true,
                       "start with the caret visible in a scrolled Zig buffer")
            guard let lower = editor.laidOutLineBounds(at: lowerLine) else { throw Failure("lay out the text below the caret") }
            let lowerY = Int(lower.minY - scroll.contentView.bounds.minY)
            try expect(try painted(at: lowerY), "paint the line below the caret before typing")
            for key in 1...10 {
                try press(" ", code: 49)
                try await Task.sleep(for: .milliseconds(interval))
                try expect(scroll.visibleContentOrigin == origin, "keep the viewport at the same position after a native Space")
                try expect(editor.selectedRange() == NSRange(location: caret.location + key, length: 0),
                           "advance the caret by exactly one space after each native key event")
            }
            for _ in 0..<2 {
                try expect(await document.save() && editor.string == source && editor.selectedRange() == caret,
                           "save the complete formatted file and keep the caret before the newline")
                try await Task.sleep(for: .milliseconds(25))
                try expect(scroll.visibleContentOrigin == origin && editor.laidOutLineBounds(at: caret.location)?.minY == line?.minY,
                           "keep the scrolled viewport and caret row in the first frame after Save")
                try expect(try painted(at: lowerY), "draw the text below the caret in the first formatted frame")
            }
        }

        // A delayed geometry correction can hide a bad frame from a post-Save snapshot.
        // Observe every decoration pass while typing on a test declaration deep in the file.
        editor.simulateKeyWindowForCheck = true
        defer {
            editor.didRefreshLinesForCheck = nil
            editor.simulateKeyWindowForCheck = false
        }
        let target = NSRange(location: (source as NSString).range(of: "test sample {}").upperBound, length: 0)
        editor.setCaretSelections([target], record: false)
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 0, y: row.minY - 6 * row.height))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let testRow = editor.laidOutLineBounds(at: target.location),
              let syntax = editor.syntaxHighlighting else { throw Failure("find the test row and syntax layers") }
        try await wait("show a caret and Run test without activating the editor") {
            editor.multiCaret.indicatorGroup?.caretRects.count == 1 &&
                editor.testCodeLens?.trailingEdge(on: testRow) != nil && !syntax.needsFullSemanticTokensForCheck
        }
        let origin = scroll.visibleContentOrigin
        var passes = 0
        var mismatch: String?
        editor.didRefreshLinesForCheck = { highlight in
            passes += 1
            let caretY = editor.multiCaret.indicatorGroup.flatMap { group in
                group.caretRects.first.map { $0.midY + group.frame.minY }
            }
            let lens = editor.testCodeLens?.trailingEdge(on: testRow) != nil
            if mismatch == nil, highlight.midY != testRow.midY || caretY != testRow.midY ||
                !lens || scroll.visibleContentOrigin != origin {
                mismatch = "expected row \(testRow.midY), highlight \(highlight.midY), caret \(String(describing: caretY)), "
                    + "lens \(lens), scroll \(origin) → \(scroll.visibleContentOrigin)"
            }
        }
        // Force a genuine weight change across the visible paragraphs as well.
        document.toggleHighlighting(.lsp)
        document.toggleHighlighting(.treeSitter)
        try await wait("draw regular text with the caret on the declaration") { passes > 0 }
        document.toggleHighlighting(.treeSitter)
        document.toggleHighlighting(.lsp)
        try await wait("restore both layers on the test row") {
            syntax.syntaxCoveredRangeForCheck != nil && !syntax.needsFullSemanticTokensForCheck
        }
        for _ in 0..<3 {
            for key in [" ", " ", "\u{7f}", "\u{7f}", " "] {
                let previous = passes
                try press(key, code: key == " " ? 49 : 51)
                try await wait("refresh the edited viewport") {
                    passes > previous && syntax.syntaxCoveredRangeForCheck != nil
                }
            }
            try expect(await document.save() && editor.string == source && editor.selectedRange() == target,
                       "format the test declaration in place")
            try await wait("apply semantic tokens to the saved test declaration") { !syntax.needsFullSemanticTokensForCheck }
        }
        if let mismatch { throw Failure("align the caret, highlight and Run test in each frame: \(mismatch)") }
        editor.didRefreshLinesForCheck = nil

        // Only the bottom of a tall viewport could disappear after semantic tokens
        // arrived. The caret, scroll origin and the next few lines all stayed put.
        window.setContentSize(NSSize(width: 750, height: 923))
        let second = root.appending(path: "indent.zig")
        let lines = (0..<76).map { "const input\($0): usize = \($0); // input data\n" }.joined()
            + String(repeating: "\n", count: 41)
            + (0..<12).map { "const output\($0): usize = input\($0) + 12;\n" }.joined()
        let before = lines + "fn example() usize {\n"
        let after = "\n\n    const x = input1;\n    const y = input2;\n    const z = input3; // "
            + String(repeating: "Z", count: 100) + "\n\n    return x + y + z + ();\n}\n\n"
            + (0..<33).map { "// Lower line \($0)\n" }.joined()
        try (before + "        " + after).write(to: second, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(second, in: document) === document, "open the tall indentation fixture")
        document.setSaveCleanupEnabled(true)
        document.focusContent()
        window.layoutIfNeeded()
        let indent = NSRange(location: before.utf16.count + 8, length: 0)
        editor.setCaretSelections([indent], record: false)
        editor.revealNavigationSelection(indent)
        try await wait("show the invalid expression and semantic highlighting") {
            !editor.diagnostics.isEmpty && !syntax.needsFullSemanticTokensForCheck
        }
        guard let indentRow = editor.laidOutLineBounds(at: indent.location) else { throw Failure("locate the indentation") }
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 0, y: indentRow.midY - 588))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await wait("install the scrolled syntax query") {
            syntax.syntaxCoveredRangeForCheck.map { NSLocationInRange(indent.location, $0) } == true
        }
        let top = scroll.contentView.bounds.minY
        let bottomY = Int(indentRow.minY + 16 * indentRow.height - top)
        var hold = true
        var pending = false
        syntax.beforeInstallSemanticTokensForCheck = {
            pending = true
            while hold && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(4)) }
            pending = false
        }
        defer {
            hold = false
            syntax.beforeInstallSemanticTokensForCheck = nil
        }
        func checkBottom(after action: String) async throws {
            try await wait("hold the semantic response after \(action)") { pending }
            try expect(try painted(at: bottomY), "paint the bottom while waiting after \(action)")
            hold = false
            try await wait("install full tokens after \(action)") { !pending && !syntax.needsFullSemanticTokensForCheck }
            try expect(try scroll.contentView.bounds.minY == top && painted(at: bottomY),
                       "keep the last visible lines painted after \(action) and the full semantic response")
            hold = true
        }
        try press("\u{7f}", code: 51)
        try await checkBottom(after: "Backspace")
        try press("\t", code: 48)
        try await checkBottom(after: "Tab")
        try expect(await document.save() && editor.string == before + after, "clean the indentation on Save")
        try await checkBottom(after: "Save")
    }

    private static func checkZigSemanticHandoff(in document: DocumentWindow, at call: NSRange,
                                                 from analyzer: LanguageServerSession, to zls: LanguageServerSession) async throws {
        let features = document.languageFeatures
        guard let highlighting = document.editor.syntaxHighlighting else { throw Failure("find the native Zig highlighting layers") }
        func colorsCall() -> Bool {
            highlighting.semanticSpansForCheck.contains { $0.range == call && $0.color == .function }
        }
        try await wait("apply analyzer semantic coloring to the importing file") {
            features.highlightingSession === analyzer && colorsCall() && !highlighting.needsFullSemanticTokensForCheck
        }
        let alternate = try await zls.semanticTokens()
        try expect(alternate?.contains { $0.range == call && $0.color == .function } == true, "warm the alternate Zig semantic source")
        let title = document.window.title
        let text = document.editor.string
        let (held, release) = AsyncStream<Void>.makeStream()
        var pending = false
        highlighting.beforeInstallSemanticTokensForCheck = {
            pending = true
            for await _ in held { break }
        }
        defer {
            highlighting.beforeInstallSemanticTokensForCheck = nil
            release.finish()
        }
        try checkZigCards(in: features, zlsAction: "Stop", analyzerAction: "Stop", toggle: .zigAnalyzer)
        try expect(features.highlightingSession === zls && colorsCall(), "keep the displayed colors on the first fallback frame")
        try await wait("hold the alternate semantic result before it paints") { pending }
        try expect(document.window.title == title && document.editor.string == text && colorsCall() &&
                   highlighting.needsFullSemanticTokensForCheck,
                   "keep the document, title, and analyzer colors paired while waiting for the ZLS result")
        release.finish()
        try await wait("paint the first ZLS semantic result without an empty frame") {
            colorsCall() && !highlighting.needsFullSemanticTokensForCheck
        }
    }

    private static func checkZigCards(in features: DocumentLanguageFeatures, zlsAction: String, analyzerAction: String,
                                      toggle: LanguageServer? = nil) throws {
        guard let cards = features.statusPopoverForCheck,
              let zls: NSView = statusView("card.zls", in: cards),
              let analyzer: NSView = statusView("card.zig-analyzer", in: cards)
        else { throw Failure("find separate ZLS and zig-analyzer status cards") }
        let window = NSWindow(contentRect: cards.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = cards
        defer { window.contentView = nil; window.close() }
        window.layoutIfNeeded()
        let zlsFrame = zls.convert(zls.bounds, to: cards)
        let analyzerFrame = analyzer.convert(analyzer.bounds, to: cards)
        try expect(!zlsFrame.isEmpty && !analyzerFrame.isEmpty && !zlsFrame.intersects(analyzerFrame),
                   "lay out both Zig cards in the same popover")
        for (server, card, action) in [(LanguageServer.zls, zls, zlsAction), (.zigAnalyzer, analyzer, analyzerAction)] {
            guard let button: NSButton = statusView("toggle", in: card),
                  let restart: NSButton = statusView("restart", in: card)
            else { throw Failure("find the lifecycle controls on the \(server.name) card") }
            try expect(button.title == action && button.isEnabled && restart.isEnabled
                       && button.accessibilityLabel()?.contains(server.name) == true
                       && restart.accessibilityLabel()?.contains(server.name) == true,
                       "expose the independent \(action) and Restart actions for \(server.name)")
            if toggle == server { button.performClick(nil) }
        }
    }

    private static func checkZigFileTransition(to incoming: URL, from outgoing: URL, text: String, in document: DocumentWindow,
                                               app: Edit, sessions: [LanguageServerSession]) async throws {
        let title = document.window.title
        let outgoingText = document.editor.string
        let revisions = sessions.map(\.revision)
        let (heldOpen, finishOpen) = AsyncStream<Void>.makeStream()
        var pending = false
        document.beforeInstallFileForCheck = { snapshot in
            guard snapshot.url == incoming else { return }
            pending = true
            for await _ in heldOpen { break }
        }
        let opening = Task { try await app.openFile(incoming, in: document) }
        defer {
            document.beforeInstallFileForCheck = nil
            finishOpen.finish()
            opening.cancel()
        }
        try await wait("hold the incoming Zig source before it is installed") { pending }
        try expect(document.fileURL == outgoing && document.window.title == title && document.editor.string == outgoingText
                   && sessions.map(\.revision) == revisions,
                   "keep visible text and title with both outgoing LSP snapshots while the open is held")
        finishOpen.finish()
        try expect(try await opening.value === document, "open the importing Zig file after releasing the hold")
        try expect(document.fileURL == incoming && document.window.title.hasSuffix(incoming.lastPathComponent)
                   && document.editor.string == text && zip(sessions.map(\.revision), revisions).allSatisfy { $0.0 != $0.1 },
                   "install the incoming title, text and both LSP document revisions together on the first frame")
    }
}
