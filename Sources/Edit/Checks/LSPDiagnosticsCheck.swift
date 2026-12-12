import AppKit

@MainActor
enum LSPDiagnosticsCheck {
    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { "LSP diagnostics check: \(detail)" }
    }

    static func run(in app: Edit, document: DocumentWindow, capture: (NSWindow, String?) throws -> Void) async throws {
        try checkPublications()
        try await checkEndOfLineLenses(capture: capture)
        try checkSelectionAndOverscroll()
        let files = FileManager.default
        let root = FileBuffer.canonicalURL(files.temporaryDirectory.appending(path: "LSP Diagnostics # \(UUID())"))
        let sources = root.appending(path: "Sources/Fixture")
        let cRoot = root.appending(path: "C")
        try files.createDirectory(at: sources, withIntermediateDirectories: true)
        try files.createDirectory(at: cRoot, withIntermediateDirectories: true)
        defer {
            if app.documents.contains(where: { $0 === document }) { document.window.close() }
            try? files.removeItem(at: root)
        }
        let zig = root.appending(path: "Error.zig")
        let swift = sources.appending(path: "Error.swift")
        let swiftParser = sources.appending(path: "Parser.swift")
        let odin = root.appending(path: "Error.odin")
        let c = cRoot.appending(path: "Error.c")
        let clean = root.appending(path: "Clean.txt")
        let zigText = "pub const label = \"🧩\"; pub const value = );\r\n"
        let swiftText = "let label = \"🧩\"; let value = missingName\r\n"
        let swiftParserText = "func parserFixture() {\n" + String(repeating: " ", count: 32) + "let let = 1; let \n}\n"
        let odinText = "package fixture\nmain :: proc() { x := ) }\n"
        let cText = "int value(void) { return missing_name; }\n"
        try zigText.write(to: zig, atomically: true, encoding: .utf8)
        try swiftText.write(to: swift, atomically: true, encoding: .utf8)
        try swiftParserText.write(to: swiftParser, atomically: true, encoding: .utf8)
        try odinText.write(to: odin, atomically: true, encoding: .utf8)
        try cText.write(to: c, atomically: true, encoding: .utf8)
        try "clean\n".write(to: clean, atomically: true, encoding: .utf8)
        try """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "Fixture", targets: [.target(name: "Fixture")])
            """.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        try #"{"enable_parser_errors":true}"#.write(to: root.appending(path: "ols.json"), atomically: true, encoding: .utf8)

        app.workspaceLanguageServers.setStopped(true, for: .zigAnalyzer, in: root)
        document.setFolder(root)
        try await checkQuickFix(in: app, document: document, root: root)
        try await checkTypingDiagnostics(in: app, document: document, root: root)
        let editor = document.editor
        try require(try await app.openFile(zig, in: document) === document, "open Zig fixture")
        let zigError = (zigText as NSString).range(of: ")")
        try await wait("receive the ZLS error after an astral character") {
            editor.diagnosticRanges.contains { $0.location == zigError.location }
        }
        document.toggleHighlighting(.lsp)
        document.window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try require(!document.isHighlightingEnabled(.lsp) && !editor.diagnosticRanges.isEmpty,
                    "keep diagnostics with semantic colors off")
        let rects = editor.diagnosticRects()
        try require(!rects.isEmpty, "lay out the underline in the native editor")
        let underlines = rects.map { NSRect(x: $0.minX, y: $0.maxY - 4, width: $0.width, height: 4) }
        try require(try hasRedPixels(in: underlines, document: document), "paint the underline in the native editor")
        let end = (zigText as NSString).range(of: "\r\n").location
        guard let row = editor.laidOutLineBounds(at: end) else { throw Failure(detail: "find the diagnosed row") }
        let gap = ("0000" as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
        let messageArea = NSRect(x: row.maxX + gap, y: row.minY, width: 100, height: row.height)
        try require(try hasRedPixels(in: [messageArea], document: document), "paint the message glyphs red")
        let band = NSRect(x: row.maxX + 2, y: row.minY + 2, width: gap + 80, height: 1)
        try require(try !hasPixels(in: [band], document: document, matching: { !isLineTint($0) }),
                    "carry the same faint tint from the code through the inline message")
        try require(editor.string == zigText, "keep diagnostic text outside the source buffer")

        guard let first = editor.diagnostics.first(where: { $0.range.location == zigError.location }) else {
            throw Failure(detail: "find the primary error for the multiple-error fixture")
        }
        guard let underline = rects.first else { throw Failure(detail: "find an underlined error under the pointer") }
        let codePoint = NSPoint(x: underline.midX, y: underline.midY)
        let lensPoint = NSPoint(x: messageArea.minX + 4, y: messageArea.midY)
        try movePointer(to: codePoint, in: document)
        try await wait("show the error under the pointer") {
            guard let view = editor.languageHoverWindowForCheck?.contentView else { return false }
            return hoverContains(first.message, in: view)
        }
        if let view = editor.languageHoverWindowForCheck?.contentView,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let color = bitmap.colorAt(x: 12, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
            try require(color.map(isRed) == false, "use a neutral diagnostic card surface")
        } else {
            throw Failure(detail: "capture the diagnostic card")
        }
        try checkHorizontalScroll(in: document, lineEnd: end)

        editor.insertText("1", replacementRange: zigError)
        try require(editor.diagnosticRanges.isEmpty, "clear the diagnostic when its entire token is replaced")
        try require(editor.languageHoverWindowForCheck == nil, "dismiss the obsolete diagnostic card")
        try require(try !hasRedPixels(in: underlines + [messageArea], document: document),
                    "remove the underline and inline message from the native editor")
        editor.undoManager?.undo()
        try require(editor.string == zigText, "restore the errored source with Undo")
        try await wait("repaint the ZLS error after Undo") { !editor.diagnosticRanges.isEmpty }
        let features = document.languageFeatures
        guard let zls = features.session(for: .zls) else { throw Failure(detail: "find the ZLS diagnostics session") }
        features.perform(.stop, for: .zls)
        try require(editor.diagnosticRanges.isEmpty, "clear diagnostics as soon as the server is stopped")
        try await wait("stop ZLS") { zls.state == .stopped }
        // No server publications can replace the synthetic second error while hover is pending.
        editor.languageInteractionEnabled = true
        try checkErrorNavigation(in: document, first: first)
        editor.setDiagnostics([first])
        let singleWidth = editor.diagnosticMinimumWidth
        let detail = "Another error on this line. Its full explanation is only visible in the diagnostic card."
        editor.setDiagnostics([first, LSPError(range: first.range, lineEnd: end, message: detail, displayRange: first.displayRange)])
        let extraWidth = editor.diagnosticMinimumWidth - singleWidth
        try require(extraWidth > 0 && extraWidth < 30, "reserve room for the count and keep only the first message inline")
        try capture(document.window, nil)
        try movePointer(to: codePoint, in: document)
        try await wait("show a single error on code even when two diagnostics share its range") {
            guard let view = editor.languageHoverWindowForCheck?.contentView else { return false }
            return hoverRows(in: view) == [first.message]
        }
        try movePointer(to: lensPoint, in: document)
        try await wait("show both full errors when hovering the diagnostic lens") {
            guard let view = editor.languageHoverWindowForCheck?.contentView else { return false }
            return hoverRows(in: view) == [first.message, detail] && iconCount(in: view, color: .systemRed) == 2
        }
        if let card = editor.languageHoverWindowForCheck { try capture(card, "hover") }
        let warning = LSPError(range: first.range, lineEnd: end, message: "unused local constant",
                               displayRange: first.displayRange, severity: .warning)
        editor.setDiagnostics([warning])
        func isAmber(_ color: NSColor) -> Bool {
            color.redComponent > color.greenComponent + 0.06 && color.greenComponent > color.blueComponent + 0.17
        }
        try require(try hasPixels(in: underlines, document: document, matching: isAmber)
                    && hasPixels(in: [messageArea], document: document, matching: isAmber)
                    && editor.diagnosticHover(at: codePoint)?.entries.first?.severity == .warning,
                    "paint the warning underline and message and expose the warning on hover")
        try capture(document.window, "warning")
        editor.setDiagnostics([warning, first])
        try require(try hasRedPixels(in: [messageArea], document: document)
                    && editor.diagnosticHover(at: codePoint)?.entries.first?.severity == .error,
                    "give an error priority over a warning at the same position")
        try movePointer(to: codePoint, in: document)
        try movePointer(to: lensPoint, in: document)
        try await wait("show distinct error and warning icons in the same hover") {
            guard let view = editor.languageHoverWindowForCheck?.contentView else { return false }
            return hoverRows(in: view) == [first.message, warning.message]
                && iconCount(in: view, color: .systemRed) == 1 && iconCount(in: view, color: .systemYellow) == 1
        }
        if let card = editor.languageHoverWindowForCheck { try capture(card, "mixed-hover") }
        editor.setDiagnostics([])
        editor.languageInteractionEnabled = false
        features.perform(.start, for: .zls)
        try await wait("receive fresh diagnostics after server start") { !editor.diagnosticRanges.isEmpty }

        let title = document.window.title
        let (heldOpen, finishOpen) = AsyncStream<Void>.makeStream()
        var pending = false
        document.beforeInstallFileForCheck = { incoming in
            guard incoming.url == clean else { return }
            pending = true
            for await _ in heldOpen { break }
        }
        let opening = Task { try await app.openFile(clean, in: document) }
        defer {
            document.beforeInstallFileForCheck = nil
            finishOpen.finish()
            opening.cancel()
        }
        try await wait("hold the incoming text file") { pending }
        try require(document.window.title == title && editor.string == zigText && !editor.diagnosticRanges.isEmpty
                    && document.titleBar.errorNavigation != nil,
                    "keep the outgoing title, buffer, and diagnostics together")
        finishOpen.finish()
        try require(try await opening.value === document, "open the clean file")
        try require(document.window.title.hasSuffix("Clean.txt") && editor.diagnosticRanges.isEmpty && document.titleBar.errorNavigation == nil,
                    "clear outgoing diagnostics on the first presentation of the new file")

        try require(try await app.openFile(swift, in: document) === document, "open the Swift type-checking fixture")
        let missingName = (swiftText as NSString).range(of: "missingName")
        try await wait("receive SourceKit-LSP diagnostics for missingName") {
            editor.diagnosticRanges.contains { $0.location == missingName.location }
        }
        try require(try await app.openFile(swiftParser, in: document) === document, "open the Swift parser fixture")
        try await checkSwiftParserDiagnostics(in: document, text: swiftParserText)
        try await checkWorktreeDiagnostics(in: app, source: document, root: root, capture: capture)

        try require(try await app.openFile(odin, in: document) === document, "open the OLS fixture")
        let odinError = (odinText as NSString).range(of: "main ::")
        try await wait("receive the OLS parser diagnostics") {
            editor.diagnosticRanges.contains { $0.location == odinError.location }
        }
        let redeclared = """
            package main
            parse :: proc(input: bool) {
                input := input
                input := input
            }
            main :: proc() { parse(true) }

            """
        editor.insertText(redeclared, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try require(await document.save(formatIfEnabled: false), "save the Odin redeclaration")
        let duplicate = (redeclared as NSString).range(of: "input :=", options: .backwards)
        try await wait("underline the second declaration from the OLS compiler check") {
            features.session.diagnostics?.contains {
                $0.message.contains("Redeclaration of 'input'") && $0.range.location == duplicate.location
                    && editor.diagnosticRanges.contains($0.displayRange)
            } == true
        }
        editor.insertText("// ", replacementRange: NSRange(location: duplicate.location, length: 0))
        try require(await document.save(formatIfEnabled: false), "save the corrected Odin source")
        try await wait("clear the compiler error on the next OLS report") {
            features.session.diagnostics == [] && editor.diagnosticRanges.isEmpty
        }
        document.setFolder(cRoot)
        try require(try await app.openFile(c, in: document) === document, "open C fixture")
        let cError = (cText as NSString).range(of: "missing_name")
        try await wait("receive the Clang error through SourceKit-LSP") {
            editor.diagnosticRanges.contains { $0.location == cError.location }
        }
        document.window.close()
        try await wait("stop the fixture servers") { features.serversStoppedForCheck }
    }

    private static func checkErrorNavigation(in document: DocumentWindow, first: LSPError) throws {
        let editor = document.editor
        let selection = editor.caretSelections
        defer { editor.setCaretSelections(selection) }
        let early = (editor.string as NSString).range(of: "label")
        let marker = LSPError(range: early, lineEnd: first.lineEnd, message: "Earlier error")
        let duplicate = LSPError(range: first.range, lineEnd: first.lineEnd, message: "Different error", displayRange: first.displayRange)
        let warning = LSPError(range: early, lineEnd: first.lineEnd, message: "Warning", severity: .warning)
        editor.setCaretSelections([.init(location: 0, length: 0)])
        editor.setDiagnostics([first, duplicate, warning, marker])
        guard let control = document.titleBar.errorNavigation,
              let item = document.titleBar.toolbar.items.first(where: {
                  $0.itemIdentifier == DocumentTitleBar.diagnosticErrorsItemIdentifier
              })?.view, control.isDescendant(of: item),
              let count = control.contents.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw Failure(detail: "install the error navigator in the document toolbar")
        }
        try require(count.stringValue == "3" && !control.previous.isEnabled && control.next.isEnabled,
                    "count only the errors and disable the direction before the first one")
        control.next.performClick(nil)
        try require(editor.selectedRange() == early && count.stringValue == "1/3", "select the first error in source order")
        control.next.performClick(nil)
        try require(editor.selectedRange() == first.displayRange && count.stringValue == "2/3", "select the next underline")
        control.next.performClick(nil)
        try require(editor.selectedRange() == first.displayRange && count.stringValue == "3/3" && !control.next.isEnabled,
                    "visit both errors at the same position and stop at the last error")
        let commands = NSApp.mainMenu.map(ControlCommand.fromMenu) ?? []
        guard let previous = commands.first(where: { $0.item.action == #selector(Edit.previousDiagnosticError(_:)) }),
              let next = commands.first(where: { $0.item.action == #selector(Edit.nextDiagnosticError(_:)) }) else {
            throw Failure(detail: "find both Go commands in Command Mode")
        }
        try require(previous.result.shortcut == "⇧F8" && next.result.shortcut == "F8" &&
                    previous.isAvailable(in: document, focus: nil) && !next.isAvailable(in: document, focus: nil),
                    "show each error shortcut and validate it for this document")
        previous.run(in: document)
        try require(count.stringValue == "2/3", "visit the preceding message with the same underline")
        editor.setDiagnostics([warning])
        try require(!document.titleBar.toolbar.items.contains { $0.itemIdentifier == DocumentTitleBar.diagnosticErrorsItemIdentifier },
                    "remove navigation after a warning-only publication")
    }

    private static func checkQuickFix(in app: Edit, document: DocumentWindow, root: URL) async throws {
        let file = root.appending(path: "QuickFix.zig")
        let source = "pub fn number() u8 {\n    var value: u8 = 1;\n    return value;\n}\n"
        let location = LSPPosition(line: 1, character: 4)
        let range = LSPRange(start: location, end: .init(line: 1, character: 7))
        let context = LSPQuickFixContext(range: range, diagnostics: [])
        let snapshot = LSPDocument(url: file, language: .zig, text: source, revision: 3)
        let index = LSPTextIndex(source)
        let change: [String: Any] = ["range": range.parameters, "newText": "const"]
        let uri = file.absoluteString
        func supported(_ edit: [String: Any], extra: [String: Any] = [:]) throws -> Bool {
            let fields: [String: Any] = ["title": "test", "kind": "quickfix", "edit": edit]
            let data = try JSONSerialization.data(withJSONObject: fields.merging(extra) { _, new in new })
            let response = try JSONDecoder().decode(LSPQuickFix.Response.self, from: data)
            return response.fix(in: snapshot, index: index, context: context, server: .zls) != nil
        }
        let edits = ["changes": [uri: [change]]]
        try require(try supported(edits), "accept a complete edit for the active file")
        try require(try !supported(["changes": [uri: [change, change]]]), "reject overlapping quick fix edits")
        try require(try !supported(["changes": [uri: [change], root.appending(path: "Other.zig").absoluteString: [change]]]),
                    "reject an entire cross-file fix")
        try require(try !supported(["documentChanges": [["textDocument": ["uri": uri, "version": 2], "edits": [change]]]]),
                    "reject a fix targeting an earlier version")
        try require(try !supported(edits, extra: ["command": ["command": "extra", "title": "extra"]]),
                    "reject a fix that requires a follow-up command before making any edits")
        try require(try !supported(edits, extra: ["disabled": ["reason": "unavailable"]]), "reject disabled actions")
        try source.write(to: file, atomically: true, encoding: .utf8)
        try require(try await app.openFile(file, in: document) === document, "open quick fix fixture")
        let editor = document.editor
        func lens() -> NSButton? {
            editor.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "Edit.QuickFix" && !$0.isHidden }
        }
        try await wait("show a real ZLS quick fix to the right of the diagnostic row") { lens() != nil }
        guard let button = lens(), let row = editor.diagnosticRowMetrics(at: button.tag) else {
            throw Failure(detail: "find the laid-out quick fix")
        }
        guard let message = editor.diagnosticMessageFrame(at: button.tag) else { throw Failure(detail: "find the inline message") }
        try require(button.frame.minX > row.bounds.maxX && abs(button.frame.midY - row.bounds.midY) < 2
                    && abs(button.frame.maxX - message.minX) < 1
                    && abs(message.minX - row.bounds.maxX - editor.diagnosticGap) < 1
                    && !button.isBordered && button.imagePosition == .imageOnly && button.image != nil,
                    "place the image-only fix in the existing space just before the message")
        var menu: NSMenu?
        editor.quickFixLens.presentMenuForCheck = { menu = $0 }
        defer { editor.quickFixLens.presentMenuForCheck = nil }
        let originalSelections = editor.caretSelections
        button.performClick(nil)
        guard let dismissed = menu, dismissed.items.map(\.title) == ["use 'const'"] else {
            throw Failure(detail: "show the server title even for a single ZLS fix")
        }
        try require(editor.string == source, "opening the quick fix menu preserves the source")
        let oldEnd = button.tag
        let indent = (source as NSString).range(of: "    var").location
        guard let provider = document.languageFeatures.session(for: .zls) else { throw Failure(detail: "find the fix provider") }
        let (reports, resumeReports) = AsyncStream<Void>.makeStream()
        let (actions, resumeActions) = AsyncStream<Void>.makeStream()
        var receivedReport = false
        var receivedActions = false
        provider.beforeApplyDiagnosticsForCheck = {
            receivedReport = true
            for await _ in reports { break }
        }
        editor.quickFixLens.beforeInstallingChoicesForCheck = {
            receivedActions = true
            for await _ in actions { break }
        }
        defer {
            provider.beforeApplyDiagnosticsForCheck = nil
            editor.quickFixLens.beforeInstallingChoicesForCheck = nil
            resumeReports.finish()
            resumeActions.finish()
        }
        menu = nil
        editor.insertText(" ", replacementRange: NSRange(location: indent, length: 0))
        let indented = editor.string
        let fixed = indented.replacingOccurrences(of: "var value", with: "const value")
        try await wait("hold a replacement diagnostics publication") { receivedReport }
        try require(lens() === button && !button.isEnabled && button.tag == oldEnd + 1,
                    "keep the same inert chevron beside the rebased diagnostic while typing")
        dismissed.performActionForItem(at: 0)
        button.performClick(nil)
        try require(menu == nil && editor.string == indented, "an old fix cannot run while a publication is pending")
        editor.setPublishedDiagnostics([], leanOutputs: [])
        try require(!editor.diagnostics.isEmpty && lens() === button,
                    "a transient empty report preserves the message and its chevron")
        resumeReports.finish()
        try await wait("hold the new code actions separately from their diagnostics") { receivedActions }
        try require(lens() === button && !button.isEnabled && !editor.diagnosticsArePending,
                    "keep the chevron through the first confirmed diagnostic frame while actions are pending")
        resumeActions.finish()
        try await wait("enable current actions on the existing chevron") { lens() === button && button.isEnabled }
        provider.beforeApplyDiagnosticsForCheck = nil
        editor.quickFixLens.beforeInstallingChoicesForCheck = nil
        editor.setCaretSelections(originalSelections)
        button.performClick(nil)
        guard let reopened = menu, reopened !== dismissed else { throw Failure(detail: "reopen a dismissed quick fix menu") }
        try require(editor.string == indented && editor.caretSelections == originalSelections,
                    "dismissing the menu preserves the source and selection")
        reopened.performActionForItem(at: 0)
        try require(editor.string == fixed, "apply the ZLS replacement after choosing its title")
        dismissed.performActionForItem(at: 0)
        button.performClick(nil)
        try require(menu === reopened && editor.string == fixed, "ignore obsolete quick fix menus and lenses after editing")
        editor.undoManager?.undo()
        try require(editor.string == indented, "restore the source before choosing the fix with one Undo")
        editor.undoManager?.redo()
        try require(editor.string == fixed, "redo the complete quick fix")
        try await wait("clear fixed diagnostics and their quick fix") {
            editor.diagnostics.isEmpty && lens() == nil
        }

        editor.undoManager?.undo()
        try await wait("restore the fix to check a partial clearing report") { lens()?.isEnabled == true }
        let other = LSPError(range: NSRange(location: 0, length: 3),
                             lineEnd: LineEditing.line(at: 0, in: editor.string as NSString).contentEnd,
                             message: "Another diagnostic", severity: .warning)
        editor.setPublishedDiagnostics([], leanOutputs: [])
        editor.setPublishedDiagnostics([other], leanOutputs: [])
        try require(editor.diagnosticsArePending && lens() != nil, "retain the old presentation during removal confirmation")
        try await wait("install the latest partial report and retire the missing row") {
            editor.diagnostics == [other] && !editor.diagnosticsArePending && lens() == nil
        }
    }

    private static func checkTypingDiagnostics(in app: Edit, document: DocumentWindow, root: URL) async throws {
        let file = root.appending(path: "Typing.zig")
        let source = "test \"hello\" {\n    const std = @import(\"std\");\n    const name = 0;\n}\n"
        try source.write(to: file, atomically: true, encoding: .utf8)
        try require(try await app.openFile(file, in: document) === document, "open the typing fixture")
        let editor = document.editor
        guard let session = document.languageFeatures.session(for: .zls) else { throw Failure(detail: "find the ZLS typing session") }
        let title = document.window.title
        let unused = "unused local constant"
        let missingSemicolon = "expected ';' after statement"
        func hasMessage(_ message: String) -> Bool { editor.diagnostics.contains { $0.message == message } }
        func checkLens(_ message: String, on token: String, pending: Bool) throws {
            let text = editor.string as NSString
            let range = text.range(of: token)
            guard range.location != NSNotFound else { throw Failure(detail: "find \(token) in \(editor.string.debugDescription)") }
            let line = LineEditing.line(at: range.location, in: text)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            guard let row = editor.laidOutLineBounds(at: line.contentEnd),
                  let tokenRect = editor.highlightRects(for: [range]).first,
                  editor.diagnostics.contains(where: { $0.message == message && $0.lineEnd == line.contentEnd
                      && $0.displayRange == range }) else {
                throw Failure(detail: "keep '\(message)' on the line containing \(token) (pending \(pending))")
            }
            let gap = ("0000" as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
            let messageX = row.maxX + gap
            let area = NSRect(x: messageX, y: row.minY, width: 84, height: row.height)
            let underline = NSRect(x: tokenRect.minX, y: tokenRect.maxY - 3, width: tokenRect.width, height: 3)
            let tint = NSRect(x: row.maxX + 2, y: row.minY + 2, width: 4, height: 1)
            let hover = editor.diagnosticHover(at: NSPoint(x: area.minX + 4, y: area.midY))
            try require(try hasRedPixels(in: [area], document: document) && hasRedPixels(in: [underline], document: document)
                        && hasPixels(in: [tint], document: document, matching: isLineTint) && document.window.title == title,
                        "paint '\(message)' with its document title on the first frame (pending \(pending))")
            try require(pending ? hover == nil : hover?.entries.map(\.text).contains(message) == true,
                        "offer a hover only for a confirmed '\(message)'")
        }

        try await wait("receive both unused Zig constants") {
            editor.diagnostics.filter { $0.message == unused }.count == 2
        }
        try checkLens(unused, on: "std", pending: false)
        try checkLens(unused, on: "name", pending: false)
        let wasWrapped = editor.wrapsWords
        defer { editor.setWordWrap(wasWrapped) }
        editor.setWordWrap(false)
        let previousWidth = editor.diagnosticMinimumWidth
        let indent = NSRange(location: (source as NSString).range(of: "    const std").location, length: 1)
        editor.insertText("\t", replacementRange: indent)
        try require(editor.diagnosticMinimumWidth > previousWidth, "resize a pending lens after a space becomes a tab")
        editor.insertText(" ", replacementRange: indent)
        let name = (source as NSString).range(of: "name")
        editor.insertText("x", replacementRange: NSRange(location: name.upperBound, length: 0))
        try checkLens(unused, on: "std", pending: true)
        try checkLens(unused, on: "namex", pending: true)
        editor.insertText("asda", replacementRange: (editor.string as NSString).range(of: "const namex = 0;"))
        try checkLens(unused, on: "std", pending: true)
        try await wait("receive the missing-semicolon error on the next line") { hasMessage(missingSemicolon) }
        try checkLens(missingSemicolon, on: "asda", pending: false)

        let (held, release) = AsyncStream<Void>.makeStream()
        var reportPending = false
        session.beforeApplyDiagnosticsForCheck = {
            reportPending = true
            for await _ in held { break }
        }
        defer {
            session.beforeApplyDiagnosticsForCheck = nil
            release.finish()
        }
        let started = ContinuousClock.now
        let selection = NSRange(location: NSNotFound, length: 0)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).range(of: "asda").upperBound, length: 0))
        editor.insertText("x", replacementRange: selection)
        try checkLens(missingSemicolon, on: "asdax", pending: true)
        editor.deleteBackward(nil)
        try checkLens(missingSemicolon, on: "asda", pending: true)
        editor.deleteBackward(nil)
        try checkLens(missingSemicolon, on: "asd", pending: true)
        editor.insertText("\n", replacementRange: NSRange(location: 0, length: 0))
        try checkLens(missingSemicolon, on: "asd", pending: true)
        try await wait("hold a real ZLS report while typing") { reportPending }

        try await Task.sleep(until: started + .milliseconds(450), clock: .continuous)
        editor.insertText(" ", replacementRange: NSRange(location: 0, length: 0))
        try checkLens(missingSemicolon, on: "asd", pending: true)
        try await Task.sleep(until: started + .milliseconds(950), clock: .continuous)
        try require(editor.diagnostics.isEmpty, "expire pending lenses from the first edit during continued typing")
        release.finish()
        try await wait("install the current report after the held stale reports") { hasMessage(missingSemicolon) }
        try checkLens(missingSemicolon, on: "asd", pending: false)
        editor.insertText("_ = std;", replacementRange: (editor.string as NSString).range(of: "asd"))
        try await wait("apply an empty ZLS publication for the repaired fixture") {
            editor.diagnostics.isEmpty && !session.pathsWithErrors.contains(file.path)
        }
    }

    private static func checkWorktreeDiagnostics(
        in app: Edit, source: DocumentWindow, root: URL, capture: (NSWindow, String?) throws -> Void
    ) async throws {
        // Keep the diagnosed file closed in the observer so its folders start collapsed.
        let observer = app.makeDocument()
        defer { observer.window.close() }
        observer.setFolder(root)
        observer.toggleSidebarFocus(.worktree)
        guard let tree = observer.worktreeSidebar?.outline else { throw Failure(detail: "open the observer's Worktree") }
        func cell(_ name: String) -> (row: Int, view: NSTableCellView)? {
            for row in 0..<tree.numberOfRows {
                guard let view = tree.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
                      view.textField?.stringValue == name else { continue }
                return (row, view)
            }
            return nil
        }
        func marked(_ name: String) -> Bool {
            cell(name)?.view.subviews.contains { view in
                guard let badge = view as? NSImageView, badge.identifier?.rawValue == "Edit.WorktreeDiagnostic" else {
                    return false
                }
                return !badge.isHidden && badge.image != nil && badge.contentTintColor == .systemRed
            } == true
        }
        func item(_ name: String) -> Any? {
            cell(name).flatMap { tree.item(atRow: $0.row) }
        }

        try await wait("show a red error triangle on the unloaded Sources folder in the second window") {
            marked("Sources") && cell("Clean.txt") != nil && !marked("Clean.txt") && cell("Fixture") == nil
        }
        try require(observer.titleBar.errorNavigation == nil && source.titleBar.errorNavigation != nil,
                    "each window navigates its displayed file even when Worktree shows errors from other files")
        guard let sources = item("Sources") else { throw Failure(detail: "find Sources in the Worktree") }
        tree.expandItem(sources)
        try await wait("move the triangle from Sources to the collapsed Fixture folder") {
            !marked("Sources") && marked("Fixture") && cell("Parser.swift") == nil
        }
        guard let fixture = item("Fixture") else { throw Failure(detail: "find Fixture in the Worktree") }
        tree.expandItem(fixture)
        try await wait("mark the Swift file and not either expanded folder") {
            !marked("Sources") && !marked("Fixture") && marked("Parser.swift")
        }
        try capture(observer.window, "worktree")
        tree.collapseItem(sources)
        try await wait("restore the aggregate triangle when collapsing Sources") {
            marked("Sources") && cell("Parser.swift") == nil
        }

        let editor = source.editor
        let originalText = editor.string
        editor.insertText("func parserFixture() {}\n", replacementRange: NSRange(location: 0, length: originalText.utf16.count))
        try await wait("clear the Worktree file mark when SourceKit-LSP publishes the repaired document") {
            !source.languageFeatures.pathsWithErrors.contains { $0.hasSuffix("/Parser.swift") }
        }
        source.languageFeatures.perform(.stop)
        try await wait("clear any remaining folder marks when the Swift server stops") { !marked("Sources") }
        try require(source.editor.diagnosticRanges.isEmpty, "clear the same source's editor marks")
    }

    private static func checkSwiftParserDiagnostics(in document: DocumentWindow, text: String) async throws {
        let editor = document.editor
        let source = text as NSString
        let fragment = source.range(of: "let let =")
        let secondLet = NSRange(location: fragment.location + 4, length: 3)
        let equals = NSRange(location: secondLet.upperBound + 1, length: 0)
        let line = LineEditing.line(at: secondLet.location, in: source)
        try await wait("receive all three parser diagnostics on the Swift line") {
            editor.diagnostics.filter { $0.lineEnd == line.contentEnd }.count == 3
        }
        let errors = editor.diagnostics.filter { $0.lineEnd == line.contentEnd }
        guard let nested = errors.first(where: { $0.range.location == secondLet.location }),
              let expected = errors.first(where: { $0.range.location == equals.location }) else {
            throw Failure(detail: "find the nested let and expected-pattern diagnostics")
        }
        try require(nested.range.length == 0 && nested.displayRange == secondLet && expected.displayRange == equals,
                    "underline the entire second let and preserve the point at punctuation")

        document.window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let lastCharacter = NSRange(location: secondLet.upperBound - 1, length: 1)
        guard let lastGlyph = editor.highlightRects(for: [lastCharacter]).first,
              let value = editor.highlightRects(for: [source.range(of: "1")]).first,
              let row = editor.laidOutLineBounds(at: line.contentEnd),
              let secondPoint = editor.lineBounds(at: equals.location) else {
            throw Failure(detail: "lay out distinct Swift diagnostic hit targets")
        }
        let gap = ("0000" as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
        let lastGlyphPoint = NSPoint(x: lastGlyph.midX, y: lastGlyph.midY)
        let punctuation = NSPoint(x: secondPoint.minX + 2, y: secondPoint.midY)
        try require(editor.diagnosticHover(at: lastGlyphPoint)?.entries.map(\.text) == [nested.message]
                    && editor.diagnosticHover(at: punctuation)?.entries.map(\.text) == [expected.message],
                    "hit distinct diagnostics on the same line, including the last letter of the expanded token")
        try require(editor.diagnosticHover(at: NSPoint(x: value.midX, y: value.midY)) == nil
                    && editor.diagnosticHover(at: NSPoint(x: row.maxX + gap / 2, y: row.midY)) == nil,
                    "leave unrelated source text and the gap before the lens free of diagnostic hover")
        try movePointer(to: lastGlyphPoint, in: document)
        try await wait("show only the nested-let error from the last letter of let") {
            guard let view = editor.languageHoverWindowForCheck?.contentView else { return false }
            return hoverRows(in: view) == [nested.message]
        }
        try checkHoverPointer(at: lastGlyphPoint, in: document, target: "underlined code")
        let scroll = document.scrollView
        let origin = scroll.visibleContentOrigin
        defer { scroll.scrollToVisibleContentOrigin(origin) }
        try require(scroll.scrollToVisibleContentOrigin(NSPoint(x: origin.x + 100, y: origin.y)),
                    "scroll horizontally before hovering the long Swift diagnostic lens")
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let lensX = row.maxX + gap
        let entry = NSPoint(x: lensX + 8, y: row.midY)
        let pointer = NSPoint(x: lensX + 180, y: row.midY)
        try require(editor.diagnosticHover(at: pointer)?.entries.map(\.text) == errors.map(\.message),
                    "reach the middle of the lens at the scrolled position")
        try movePointer(to: entry, in: document)
        try movePointer(to: pointer, in: document)
        try await wait("show all Swift parser errors from the lens") {
            guard let view = editor.languageHoverWindowForCheck?.contentView else { return false }
            return hoverRows(in: view) == errors.map(\.message)
        }
        try checkHoverPointer(at: pointer, in: document, target: "scrolled lens")
    }

    private static func checkHoverPointer(at point: NSPoint, in document: DocumentWindow, target: String) throws {
        let editor = document.editor
        let screenX = document.window.convertPoint(toScreen: editor.convert(point, to: nil)).x
        let tipX = editor.languageHoverPointerScreenXForCheck
        try require(tipX.map { abs($0 - screenX) < 1 } == true,
                    "point the card at the latest hover position on the \(target) (tip \(String(describing: tipX)), pointer \(screenX))")
    }

    private static func movePointer(to point: NSPoint, in document: DocumentWindow) throws {
        let editor = document.editor
        guard let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: editor.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: document.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) else { throw Failure(detail: "create a pointer event in the diagnostic fixture") }
        editor.mouseMoved(with: event)
    }

    private static func checkPublications() throws {
        let text = "🧩 bad\r\nother"
        let url = URL(filePath: "/tmp/Diagnostics.swift")
        let document = LSPDocument(url: url, language: .swift, text: text, revision: 7)
        let index = LSPTextIndex(text)
        let error = #"{"range":{"start":{"line":0,"character":3},"end":{"line":0,"character":6}},"severity":1,"message":"First error"}"#
        let second = error.replacingOccurrences(of: "First error", with: "Second error")
        let warning = #"{"range":{"start":{"line":1,"character":0},"end":{"line":1,"character":5}},"severity":2}"#
        let invalid = #"{"range":{"start":{"line":0,"character":1},"end":{"line":0,"character":2}}}"#
        func publication(_ uri: URL, _ version: Int?, _ items: [String]) throws -> LSPPublishedDiagnostics {
            let versionField = version.map { "\"version\":\($0)," } ?? ""
            let json = "{\"uri\":\"\(uri.absoluteString)\",\(versionField)\"diagnostics\":[\(items.joined(separator: ","))]}"
            return try JSONDecoder().decode(LSPPublishedDiagnostics.self, from: Data(json.utf8))
        }
        func decode(_ uri: URL, _ version: Int?, _ items: [String]) throws -> [LSPError]? {
            try publication(uri, version, items).errors(for: document, index: index)
        }
        let information = warning.replacingOccurrences(of: "severity\":2", with: "severity\":3")
        let hint = warning.replacingOccurrences(of: "severity\":2", with: "severity\":4")
        let errors = try decode(url, 7, [error, error, second, invalid, information, hint])
        try require(errors?.map(\.message) == ["First error", "Second error"]
                    && errors?.allSatisfy { $0.range == NSRange(location: 3, length: 3) && $0.lineEnd == 6 } == true,
                    "filter invalid reports, deduplicate repeated messages and keep distinct errors at the same location")
        try require(try decode(url, 6, [error]) == nil && decode(url.appendingPathExtension("old"), 7, [error]) == nil,
                    "ignore both stale versions and other documents")
        try require(try decode(url, nil, [error])?.count == 1 && decode(url, 7, []) == [],
                    "accept unversioned reports and an empty replacement")
        let warnings = try decode(url, 7, [warning, warning])
        try require(warnings?.count == 1 && warnings?.first?.severity == .warning
                    && warnings?.first?.displayRange == (text as NSString).range(of: "other"),
                    "preserve the warning severity and deduplicate its range")
        let background = url.appendingPathExtension("other")
        try require(try publication(background, nil, [warning, error]).hasErrors
                    && !publication(background, nil, [warning]).hasErrors
                    && !publication(background, nil, []).hasErrors,
                    "classify background publications without the source text and ignore warning-only or empty reports")

        let point = NSRange(location: 4, length: 0)
        let explicit = NSRange(location: 4, length: 1)
        let lineEnd = NSRange(location: 6, length: 0)
        try require(index.diagnosticDisplayRange(point, on: 0) == NSRange(location: 3, length: 3)
                    && index.diagnosticDisplayRange(explicit, on: 0) == explicit
                    && index.diagnosticDisplayRange(lineEnd, on: 0) == lineEnd,
                    "expand a point inside a word without changing explicit ranges or line-end points")

        let word = (text as NSString).range(of: "bad")
        let firstLetter = NSRange(location: word.location, length: 1)
        let marker = LSPError(range: NSRange(location: word.location, length: 0), lineEnd: word.upperBound,
                              message: "Warning", displayRange: word, severity: .warning)
        let edits = [EditorTextChange(range: NSRange(location: 0, length: 0), delta: 2),
                     EditorTextChange(range: firstLetter, delta: -1)]
        let result = "🧩🧩 ad\r\nother" as NSString
        let remaining = result.range(of: "ad")
        let pending = marker.remapped(after: edits, in: result)
        try require(pending?.range == NSRange(location: remaining.location, length: 0)
                    && pending?.displayRange == remaining && pending?.lineEnd == remaining.upperBound && pending?.severity == .warning,
                    "keep a point diagnostic on its surviving word across two UTF-16 edits")
        let endMarker = LSPError(range: lineEnd, lineEnd: lineEnd.location, message: "Error")
        try require(endMarker.remapped(after: [.init(range: lineEnd, delta: 2)], in: "🧩 bad\r\n\r\nother") == endMarker,
                    "keep a line-end point on its original row after inserting a line break")
    }

    private static func hoverContains(_ message: String, in view: NSView) -> Bool {
        hoverRows(in: view).contains { $0.contains(message) }
    }

    private static func hoverRows(in view: NSView) -> [String] {
        if let text = view as? NSTextView, text.isSelectable { return [text.string] }
        return view.subviews.flatMap(hoverRows(in:))
    }

    private static func iconCount(in view: NSView, color: NSColor) -> Int {
        if let icon = view as? NSImageView, icon.image != nil, icon.contentTintColor == color { return 1 }
        return view.subviews.reduce(0) { $0 + iconCount(in: $1, color: color) }
    }

    private static func checkEndOfLineLenses(capture: (NSWindow, String?) throws -> Void) async throws {
        let bounds = NSRect(x: 0, y: 0, width: 560, height: 90)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        window.contentView = scroll
        defer { window.close() }

        window.title = "packet.zig"
        let line = #"test "Header length" { checkSize(); }"#
        let message = "Here 'checkSize' is undeclared"
        let source = "// packet.zig\n\n" + line
        let end = source.utf16.count
        let error = LSPError(range: (source as NSString).range(of: "checkSize"), lineEnd: end, message: message)
        func layout() {
            window.layoutIfNeeded()
            scroll.layoutSubtreeIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }

        editor.string = source
        editor.setDiagnostics([error])
        layout()
        guard let row = editor.laidOutLineBounds(at: end - 1) else { throw Failure(detail: "lay out the diagnosed declaration") }
        let gap = ("0000" as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
        let firstGlyph = NSPoint(x: row.maxX + gap + 3, y: row.midY)
        try capture(window, "last-line")
        let columnWidth = gap / 4
        try checkAlignedGlyphs(in: editor, row: row, columnWidth: columnWidth,
                               sourceX: row.minX + 6 * columnWidth, lensX: row.maxX + gap)
        try require(editor.diagnosticHover(at: firstGlyph)?.entries.map(\.text) == [message],
                    "show the diagnostic on a last line with no trailing newline")

        editor.string = source + "\n"
        let tests = EditorTestCodeLens(editor: editor)
        editor.testCodeLens = tests
        tests.update(file: URL(filePath: "/tmp/packet.zig"), language: .zig)
        layout()
        try await wait("lay out Run test next to the diagnosed declaration") {
            tests.layout()
            return tests.trailingEdge(on: row) != nil
        }
        editor.setDiagnostics([error])
        scroll.scrollToVisibleContentOrigin(NSPoint(x: editor.frame.maxX, y: 0))
        layout()
        let width = (message as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
        guard let edge = tests.trailingEdge(on: row) else { throw Failure(detail: "keep the test action while scrolling horizontally") }
        let lastGlyph = NSPoint(x: edge + gap + width - 3, y: row.midY)
        try capture(window, "test-row")
        try require(editor.visibleRect.contains(lastGlyph) && editor.diagnosticHover(at: lastGlyph)?.entries.map(\.text) == [message],
                    "scroll to the last glyph of a diagnostic after Run test (last glyph \(lastGlyph), viewport \(editor.visibleRect))")

        tests.reset()
        editor.testCodeLens = nil
        editor.setWordWrap(true)
        let wrapped = String(repeating: "H", count: 90) + " checkSize()"
        editor.string = wrapped
        editor.setDiagnostics([LSPError(range: (wrapped as NSString).range(of: "checkSize"), lineEnd: wrapped.utf16.count,
                                        message: message)])
        layout()
        guard let last = editor.laidOutLineBounds(at: wrapped.utf16.count - 1),
              let first = editor.laidOutLineBounds(at: 0) else { throw Failure(detail: "lay out wrapped EOF") }
        try require(last.minY >= first.maxY && editor.diagnosticHover(at: NSPoint(x: last.maxX + gap + 3, y: last.midY))?.entries.map(\.text) == [message],
                    "attach the diagnostic to the final soft-wrapped row")
        try checkAlignedGlyphs(in: editor, row: last, columnWidth: columnWidth, sourceX: last.minX, lensX: last.maxX + gap)

        for text in ["const size = 10;\n", ""] {
            editor.string = text
            let eof = text.utf16.count
            editor.setDiagnostics([LSPError(range: NSRange(location: eof, length: 0), lineEnd: eof, message: "Expected declaration")])
            layout()
            guard let caret = editor.lineBounds(at: eof) else { throw Failure(detail: "locate the insertion point at EOF") }
            try require(text.isEmpty || caret.minY >= (editor.laidOutLineBounds(at: 0)?.maxY ?? .infinity),
                        "place the empty final line below the previous source line")
            let point = NSPoint(x: caret.maxX + gap + 3, y: caret.midY)
            try require(editor.diagnosticHover(at: point)?.entries.map(\.text) == ["Expected declaration"],
                        "show a point diagnostic on an empty final line (EOF \(eof), caret \(caret))")
        }
    }

    private static func checkAlignedGlyphs(in editor: EditorTextView, row: NSRect, columnWidth: CGFloat,
                                          sourceX: CGFloat, lensX: CGFloat) throws {
        let sample = NSRect(x: sourceX, y: row.minY, width: lensX + columnWidth - sourceX, height: row.height)
        guard let bitmap = editor.bitmapImageRepForCachingDisplay(in: sample) else {
            throw Failure(detail: "capture the source and diagnostic glyphs")
        }
        editor.cacheDisplay(in: sample, to: bitmap)
        guard let background = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else {
            throw Failure(detail: "sample the tinted row background")
        }
        let scale = CGFloat(bitmap.pixelsWide) / sample.width
        func bottomGlyphPixel(at x: CGFloat, matching: (NSColor) -> Bool) -> Int? {
            let start = Int(((x - sample.minX) * scale).rounded(.up))
            let end = Int(((x + columnWidth - sample.minX) * scale).rounded(.down))
            return (0..<bitmap.pixelsHigh).reversed().first { y in
                (start..<end).contains { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return matching(color)
                }
            }
        }
        let sourceBottom = bottomGlyphPixel(at: sourceX) { abs($0.greenComponent - background.greenComponent) > 0.3 }
        let lensBottom = bottomGlyphPixel(at: lensX, matching: isRed)
        guard let sourceBottom, let lensBottom else { throw Failure(detail: "paint both capital H glyphs") }
        try require(abs(sourceBottom - lensBottom) <= 1,
                    "align the inline message with the code baseline (glyph bottoms \(sourceBottom) and \(lensBottom))")
    }

    private static func checkSelectionAndOverscroll() throws {
        let bounds = NSRect(x: 0, y: 0, width: 600, height: 360)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        window.contentView = scroll
        defer { window.close() }
        try require(window.makeFirstResponder(editor) && editor.hasBufferFocus, "focus the quiet diagnostic fixture")
        let line = "let value = missing"
        editor.string = line + "\n" + String(repeating: "return value ", count: 24) + "\n"
        let end = line.utf16.count
        editor.setDiagnostics([LSPError(range: (line as NSString).range(of: "missing"), lineEnd: end,
                                        message: "Cannot find 'missing' in scope")])
        window.layoutIfNeeded()
        scroll.layoutSubtreeIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let row = editor.laidOutLineBounds(at: end) else { throw Failure(detail: "lay out the quiet diagnostic row") }
        let text = NSRect(x: row.maxX + 35, y: row.minY, width: 135, height: row.height)
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count - 1))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let selectedMessage = try hasPixels(in: [text], editor: editor, scroll: scroll, matching: isRed)
        editor.setSelectedRange(NSRange(location: end + 1, length: 0))

        let clip = scroll.contentView
        var edgeColors: [NSColor] = []
        for left in [true, false] {
            let originX = left ? editor.frame.minX - 24 : editor.frame.maxX + 24 - clip.bounds.width
            clip.scroll(to: NSPoint(x: originX, y: clip.bounds.minY))
            scroll.reflectScrolledClipView(clip)
            try require(abs(clip.bounds.minX - originX) < 1, "reach the requested horizontal overscroll position")
            let x = left ? clip.bounds.minX : clip.bounds.maxX - 1
            let point = editor.convert(NSPoint(x: 0, y: row.midY), to: clip)
            let sample = NSRect(x: x, y: point.y, width: 1, height: 1)
            try require(clip.bounds.contains(sample) && !editor.frame.intersects(sample),
                        "sample outside the editor during horizontal overscroll (left \(left), clip \(clip.bounds), editor \(editor.frame), sample \(sample))")
            let rect = scroll.convert(sample, from: clip)
            guard let bitmap = scroll.bitmapImageRepForCachingDisplay(in: rect) else {
                throw Failure(detail: "capture the exposed overscroll strip")
            }
            scroll.cacheDisplay(in: rect, to: bitmap)
            guard let pixel = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else {
                throw Failure(detail: "sample the exposed overscroll strip")
            }
            edgeColors.append(pixel)
        }
        try require(selectedMessage && edgeColors.allSatisfy(isLineTint),
                    "keep the message visible under selection and paint both overscroll edges (selection \(selectedMessage), edges \(edgeColors))")
    }

    private static func checkHorizontalScroll(in document: DocumentWindow, lineEnd: Int) throws {
        let editor = document.editor
        let scroll = document.scrollView
        let original = editor.diagnostics
        let origin = scroll.visibleContentOrigin
        let viewportWidth = editor.visibleRect.width
        let wasWrapped = editor.wrapsWords
        guard let first = original.first else { throw Failure(detail: "use a live range for the long diagnostic") }
        let long = LSPError(range: first.range, lineEnd: lineEnd,
                            message: String(repeating: "An error with a long explanation. ", count: 8) + "END")
        defer {
            editor.setDiagnostics(original)
            editor.setWordWrap(wasWrapped)
            scroll.scrollToVisibleContentOrigin(origin)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        editor.setWordWrap(false)
        editor.setDiagnostics([long])
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try require(scroll.contentView.documentRect.width > viewportWidth + 400,
                    "include the full message in the unwrapped document width")

        guard let row = editor.laidOutLineBounds(at: lineEnd) else { throw Failure(detail: "lay out the long diagnostic") }
        let oldEdge = editor.visibleRect.maxX - 4
        let acrossEdge = NSRect(x: oldEdge - 10, y: row.minY + 2, width: 20, height: 1)
        for distance: CGFloat in [32, 120, 48] {
            scroll.scrollToVisibleContentOrigin(NSPoint(x: origin.x + distance, y: origin.y))
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            try require(try !hasPixels(in: [acrossEdge], document: document, matching: { !isLineTint($0) }),
                        "paint continuously across an earlier viewport edge after scrolling")
        }

        let documentEnd = scroll.contentView.documentRect.maxX
        scroll.scrollToVisibleContentOrigin(NSPoint(x: documentEnd, y: origin.y))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let tail = NSRect(x: documentEnd - 48, y: row.midY - 4, width: 36, height: 8)
        try require(try hasRedPixels(in: [tail], document: document),
                    "scroll far enough to draw the last glyphs of the message")

        editor.setWordWrap(true)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let wrappedWidth = scroll.contentView.bounds.width - scroll.contentInsets.left - scroll.contentInsets.right
        try require(!scroll.hasHorizontalScroller && abs(editor.frame.width - wrappedWidth) < 1,
                    "keep word wrap within the viewport (editor \(editor.frame.width), expected \(wrappedWidth), scroller \(scroll.hasHorizontalScroller))")
        try require(editor.laidOutLineBounds(at: lineEnd)?.height == row.height
                    && editor.diagnosticHover(at: NSPoint(x: row.maxX + 36, y: row.midY))?.entries.map(\.text).last?.hasSuffix("END") == true,
                    "keep the message on one row and reveal its full text on hover in word wrap")

        editor.setWordWrap(false)
        try require(editor.frame.width > viewportWidth + 400, "restore the message's full width after disabling Word Wrap")
        editor.setDiagnostics([])
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try require(editor.frame.width <= viewportWidth + 1, "release the extra scroll extent when the report clears")
    }

    private static func hasRedPixels(in rects: [NSRect], document: DocumentWindow) throws -> Bool {
        try hasPixels(in: rects, document: document, matching: isRed)
    }

    private static func isRed(_ pixel: NSColor) -> Bool {
        pixel.redComponent > pixel.greenComponent + 0.15 && pixel.redComponent > pixel.blueComponent + 0.15
    }

    private static func isLineTint(_ pixel: NSColor) -> Bool {
        let tint = pixel.redComponent - max(pixel.greenComponent, pixel.blueComponent)
        return (0.04...0.13).contains(tint)
    }

    static func hasPixels(in rects: [NSRect], document: DocumentWindow, matching: (NSColor) -> Bool) throws -> Bool {
        try hasPixels(in: rects, editor: document.editor, scroll: document.scrollView, matching: matching)
    }

    private static func hasPixels(in rects: [NSRect], editor: EditorTextView, scroll: NSScrollView,
                                  matching: (NSColor) -> Bool) throws -> Bool {
        let clip = scroll.contentView
        let bounds = clip.bounds
        guard let bitmap = clip.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure(detail: "capture editor pixels") }
        clip.cacheDisplay(in: bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / bounds.width
        for rect in rects {
            let frame = clip.convert(rect, from: editor)
            let x = Int(((frame.minX - bounds.minX) * scale).rounded(.down))..<Int(((frame.maxX - bounds.minX) * scale).rounded(.up))
            let y = Int(((frame.minY - bounds.minY) * scale).rounded(.down))..<Int(((frame.maxY - bounds.minY) * scale).rounded(.up))
            for row in y where (0..<bitmap.pixelsHigh).contains(row) {
                for column in x where (0..<bitmap.pixelsWide).contains(column) {
                    guard let pixel = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { continue }
                    if matching(pixel) { return true }
                }
            }
        }
        return false
    }

    private static func wait(_ detail: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            try require(ContinuousClock.now < deadline, detail)
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func require(_ condition: Bool, _ detail: String) throws {
        if !condition { throw Failure(detail: detail) }
    }
}
