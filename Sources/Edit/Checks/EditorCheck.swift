import AppKit

@MainActor
enum EditorCheck {
    static func checkCoveredHover(in document: DocumentWindow, about: AboutEditPanel) async throws {
        let editor = document.editor
        defer { document.window.close() }
        editor.string = "symbol"
        editor.languageInteractionEnabled = true
        document.window.layoutIfNeeded()
        guard let rect = editor.highlightRects(for: [NSRange(location: 0, length: 6)]).first else {
            throw Failure("lay out a hover target")
        }
        let location = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let move = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: .command,
                                           timestamp: 0, windowNumber: document.window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 0, pressure: 0) else { throw Failure("create a hover event") }
        defer {
            editor.invalidateLanguageInteraction()
            editor.hoverWindowsForCheck = nil
            editor.languageHover = nil
            editor.languageProbe = nil
        }
        var requests = 0
        var probes = 0
        var delivered = false
        editor.languageProbe = { _, word in probes += 1; return word }
        editor.languageHover = { _, word, primary in
            requests += 1
            editor.hoverWindowsForCheck = (document.window, about)
            let reply = EditorLanguageHover(text: "late reply", isMarkdown: false, range: word,
                                            server: .zls, solidityDocumentation: nil)
            await primary(reply)
            delivered = true
            return reply
        }
        // The isolated windows are unordered. Supply the key and frontmost windows independently.
        for windows: (NSWindow, NSWindow) in [(about, document.window), (document.window, about)] {
            editor.hoverWindowsForCheck = windows
            editor.mouseMoved(with: move)
            try await Task.sleep(for: .milliseconds(400))
            try expect(requests == 0 && probes == 0 && editor.languageHoverWindowForCheck == nil,
                       "ignore mouse movement over a background or covered editor")
        }
        editor.hoverWindowsForCheck = (document.window, document.window)
        editor.mouseMoved(with: move)
        try await LanguageServerCheck.wait("deliver a hover after another panel covers the symbol") { delivered }
        try expect(editor.languageHoverWindowForCheck == nil && editor.languageDefinitionLinkRange == nil,
                   "discard primary and final replies behind a panel")

        editor.languageHover = { _, word, _ in
            EditorLanguageHover(text: "visible", isMarkdown: false, range: word, server: .zls, solidityDocumentation: nil)
        }
        editor.hoverWindowsForCheck = (document.window, document.window)
        editor.mouseMoved(with: move)
        try await LanguageServerCheck.wait("resume hovering the same symbol after returning to the editor") {
            editor.languageHoverWindowForCheck != nil && editor.languageDefinitionLinkRange != nil
        }
        editor.hoverWindowsForCheck = (about, about)
        editor.mouseMoved(with: move)
        try expect(editor.languageHoverWindowForCheck == nil && editor.languageDefinitionLinkRange == nil,
                   "clear the visible hover and Command-link when About Edit takes focus")
        try await checkHoverReplacement(in: document)
    }

    private static func checkHoverReplacement(in document: DocumentWindow) async throws {
        let editor = document.editor
        let window = document.window
        editor.string = "first    second    third"
        editor.hoverWindowsForCheck = (window, window)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let words = editor.string as NSString
        func move(to token: String) throws {
            let range = words.range(of: token)
            guard let rect = editor.highlightRects(for: [range]).first,
                  let event = NSEvent.mouseEvent(with: .mouseMoved,
                      location: editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil),
                      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                      eventNumber: 0, clickCount: 0, pressure: 0) else { throw Failure("move between hover targets") }
            editor.mouseMoved(with: event)
        }
        func body() -> String? {
            let view = editor.languageHoverWindowForCheck?.contentView
            return (LanguageServerCheck.descend(view) { $0 is HoverTextView } as? HoverTextView)?.string
        }

        var reply: CheckedContinuation<Void, Never>?
        defer { reply?.resume() }
        var pending: String?
        editor.languageHover = { _, range, _ in
            let word = words.substring(with: range)
            if word != "first" {
                pending = word
                await withCheckedContinuation { reply = $0 }
            }
            return EditorLanguageHover(text: word, isMarkdown: false, range: range, server: .zls, solidityDocumentation: nil)
        }
        try move(to: "first")
        try await LanguageServerCheck.wait("show the first token's hover") { body() == "first" }
        guard let panel = editor.languageHoverWindowForCheck, let x = editor.languageHoverPointerScreenXForCheck else {
            throw Failure("locate the first hover's arrow")
        }
        let original = panel.frame
        try move(to: "second")
        try await LanguageServerCheck.wait("hold the second token's response") { pending == "second" }
        try await Task.sleep(for: .milliseconds(75))
        try expect(editor.languageHoverWindowForCheck === panel && panel.frame == original &&
                   body() == "first" && editor.languageHoverPointerScreenXForCheck == x,
                   "keep the first card and arrow together while waiting")
        reply?.resume()
        reply = nil
        try await LanguageServerCheck.wait("replace the hover in place") { body() == "second" }
        try expect(editor.languageHoverWindowForCheck === panel && (editor.languageHoverPointerScreenXForCheck ?? x) > x,
                   "move the arrow with the new content in the same panel")
        try move(to: "third")
        try await LanguageServerCheck.wait("hold an unanswered request") { pending == "third" }
        try expect(body() == "second", "keep the second card until the timeout")
        try await Task.sleep(for: .milliseconds(330))
        try expect(editor.languageHoverWindowForCheck == nil, "expire the previous hover even if the new request never finishes")
        try move(to: "first")
        reply?.resume()
        reply = nil
        try await LanguageServerCheck.wait("ignore the obsolete third reply") { body() == "first" }
        pending = nil
        try move(to: "second")
        try await LanguageServerCheck.wait("start a new switch") { pending == "second" }
        try move(to: "first")
        reply?.resume()
        reply = nil
        try await Task.sleep(for: .milliseconds(330))
        try expect(body() == "first", "cancel the switch and departure when returning to the original token")
    }

    static func run(in document: DocumentWindow) throws {
        let (window, editor, scrollView) = (document.window, document.editor, document.scrollView)
        // Check focus and editing without activating the sample window or using the owner's clipboard.
        try expect(!window.isVisible && !NSApplication.shared.isActive, "quiet test window")
        try expect(window.firstResponder === editor && editor.string.isEmpty, "focused, empty editor")
        try expect(editor.textLayoutManager != nil, "TextKit 2 editor")
        try checkCenteredText(in: document)
        try checkDoubleClick(in: document)

        guard let undo = editor.undoManager else { throw Failure("window undo manager") }
        undo.groupsByEvent = false
        func edit(_ action: () -> Void) {
            undo.beginUndoGrouping()
            action()
            editor.breakUndoCoalescing()
            undo.endUndoGrouping()
        }
        func setBuffer(_ string: String, at location: Int = 0, length: Int = 0) {
            editor.string = string
            editor.setSelectedRange(NSRange(location: location, length: length))
            undo.removeAllActions()
        }

        edit { editor.insertText("Café 👋", replacementRange: editor.selectedRange()) }
        try expect(editor.string == "Café 👋", "Unicode input")
        try expect(editor.tryToPerform(Selector(("undo:")), with: nil), "Undo menu action on responder chain")
        try expect(editor.string.isEmpty, "undo native text input")
        try expect(editor.tryToPerform(Selector(("redo:")), with: nil), "Redo menu action on responder chain")
        try expect(editor.string == "Café 👋", "redo native text input")

        guard let menu = NSApp.mainMenu else { throw Failure("find the editor menus") }
        guard let application = menu.items.first?.submenu, let app = NSApp.delegate as? Edit else {
            throw Failure("find the application menu")
        }
        application.update()
        try expect(application.items.map(\.title) == ["About Edit", "", "Show Edit Data in Finder", "", "Hot Swap Edit", "Restart Edit", "Quit Edit"] &&
                   application.items[1].isSeparatorItem,
                   "keep system editing commands out of the application menu")
        let commands = ControlCommand.fromMenu(menu)
        try expect(commands.contains { $0.title == "Hot Swap Edit" && $0.item.action == #selector(Edit.hotSwapEdit(_:)) } &&
                   commands.contains { $0.title == "Restart Edit" && $0.item.action == #selector(Edit.restartEdit(_:)) },
                   "expose separate application actions in Command Mode")
        guard let locations = application.item(withTitle: "Show Edit Data in Finder")?.submenu, let quit = application.items.last,
              let profile = ProcessInfo.processInfo.environment["TMPDIR"] else { throw Failure("find Edit's storage locations") }
        let root = URL(filePath: profile, directoryHint: .isDirectory).standardizedFileURL
        let targets = locations.items.compactMap { ($0.representedObject as? URL)?.standardizedFileURL }
        try expect(targets == [root, root.appending(path: "\(Bundle.main.bundleIdentifier!).plist"), ZigTestCache.location(isolated: true).standardizedFileURL] &&
                   locations.items.allSatisfy { $0.target === app && $0.action == #selector(Edit.revealDataLocation(_:)) } &&
                   Set(commands.filter { $0.item.action == #selector(Edit.revealDataLocation(_:)) }.map(\.id)).count == 3,
                   "offer the actual app data, preference file and test cache separately in Finder and Control")
        try expect(quit.isEnabled && quit.action == #selector(NSApplication.terminate(_:)) &&
                   quit.keyEquivalent == "q" && quit.keyEquivalentModifierMask == .command, "keep Command-Q active")
        application.performActionForItem(at: 0)
        guard let panel = app.aboutPanel, let info = Bundle.main.infoDictionary,
              let change = info["EditChangeID"] as? String, let commit = info["EditCommitID"] as? String,
              let time = info["EditBuildTime"] as? NSNumber else { throw Failure("open About Edit with build metadata") }
        let built = Date(timeIntervalSince1970: time.doubleValue).formatted(date: .abbreviated, time: .shortened)
        let values = (0..<panel.details.numberOfRows).compactMap {
            (panel.details.cell(atColumnIndex: 1, rowIndex: $0).contentView as? NSTextField)?.stringValue
        }
        try expect(values == [change, commit, built].filter { !$0.isEmpty }, "show change before commit and build date")
        let link = panel.github.attributedStringValue.attribute(.link, at: 0, effectiveRange: nil) as? URL
        try expect(link?.absoluteString == "https://github.com/kana-sama/edit.swift", "link to Edit on GitHub")
        application.performActionForItem(at: 0)
        try expect(app.aboutPanel === panel && !panel.isVisible, "reuse one quiet About window")
        let caseCommands = ControlCommand.fromMenu(menu)
        guard let uppercase = caseCommands.first(where: { $0.title == "Edit: Uppercase" }),
              let lowercase = caseCommands.first(where: { $0.title == "Edit: Lowercase" }),
              let uppercaseAction = uppercase.item.action, let lowercaseAction = lowercase.item.action else {
            throw Failure("expose the case transformations in Edit and Command Mode")
        }
        setBuffer("straße · café · Keep")
        editor.setCaretSelections([NSRange(location: 0, length: 6), NSRange(location: 9, length: 4)])
        edit { _ = editor.tryToPerform(uppercaseAction, with: uppercase.item) }
        try expect(editor.string == "STRASSE · CAFÉ · Keep" && editor.caretSelections.count == 2,
                   "uppercase both selections including a Unicode length change")
        undo.undo()
        try expect(editor.string == "straße · café · Keep" && editor.caretSelections.count == 2,
                   "undo all uppercase replacements together")
        setBuffer("ÉDIT · Keep", length: 4)
        edit { _ = editor.tryToPerform(lowercaseAction, with: lowercase.item) }
        try expect(editor.string == "édit · Keep", "lowercase the selected text")
        editor.isEditable = false
        let disablesCaseWhenReadOnly = !editor.validateUserInterfaceItem(uppercase.item) &&
            !editor.validateUserInterfaceItem(lowercase.item)
        editor.isEditable = true
        try expect(disablesCaseWhenReadOnly, "disable case transformations in a read-only editor")

        guard let lines = menu.items.compactMap(\.submenu).lazy.compactMap({ $0.item(withTitle: "Lines")?.submenu }).first,
              let comment = lines.item(withTitle: "Toggle Line Comments"),
              let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                             timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                             characters: "/", charactersIgnoringModifiers: "/", isARepeat: false,
                                             keyCode: 44) else {
            throw Failure("find the line comment menu and shortcut")
        }
        try expect(!editor.validateUserInterfaceItem(comment), "disable line comments in plain text")
        document.setSyntaxLanguage(.swift)
        // Keep the fixture unordered while AppKit dispatches the menu key equivalent.
        comment.target = window.firstResponder
        defer { comment.target = nil }
        setBuffer("    café", at: 6)
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == "    // café" &&
                   editor.selectedRange() == NSRange(location: 9, length: 0),
                   "Command-/ comments an indented Swift line and moves the caret with the text")
        undo.undo()
        try expect(editor.string == "    café" && editor.selectedRange() == NSRange(location: 6, length: 0),
                   "undo line comment and restore the caret")
        undo.redo()
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == "    café",
                   "redo and toggle the Swift comment off")
        document.setSyntaxLanguage(.zig)
        let zigLines = [
            "const dt = playdate.system.getElapsedTime();",
            "const radius = 100;",
            "playdate.sprite.moveTo(",
            "sprite,",
            "@cos(dt) * radius + radius + 70,",
            "@sin(dt) * radius + radius + 70,",
            ");"
        ]
        for gap in ["", "\n    \t\n"] {
            let commented = zigLines.map { "        // " + $0 }.joined(separator: "\n" + gap)
            let uncommented = zigLines.map { "        " + $0 }.joined(separator: "\n" + gap)
            let originalSelection = NSRange(location: 0, length: commented.utf16.count)
            setBuffer(commented, length: originalSelection.length)
            try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == uncommented &&
                       editor.selectedRange() == NSRange(location: 0, length: uncommented.utf16.count),
                       "Command-/ removes all Zig line comments through blank and whitespace-only lines")
            undo.undo()
            try expect(editor.string == commented && editor.selectedRange() == originalSelection,
                       "undo the Zig uncomment in one step and restore the selection")
        }
        let commentedCode = """
            const outsideSelection = 0;
                // const prev_draw_mode = playdate.graphics.setDrawMode(.fill_white);
                // defer _ = playdate.graphics.setDrawMode(prev_draw_mode);
            const longLine = "\(String(repeating: "0123456789", count: 16))";
            """
        let uncommentedCode = commentedCode.replacingOccurrences(of: "    // ", with: "    ")
        let commentStart = (commentedCode as NSString).range(of: "playdate.graphics").location
        let commentEnd = (commentedCode as NSString).range(of: "ics.setDrawMode(prev_draw_mode)").location
        for horizontalOffset: CGFloat in [0, 40] {
            setBuffer(commentedCode, at: commentStart, length: commentEnd - commentStart)
            window.layoutIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            scrollView.scrollToVisibleContentOrigin(NSPoint(x: horizontalOffset, y: 0))
            func checkHorizontalPosition(_ stage: String) throws {
                let actual = scrollView.visibleContentOrigin.x
                try expect(abs(actual - horizontalOffset) < 0.5,
                           "keep horizontal position \(stage) (\(horizontalOffset) → \(actual))")
            }
            try checkHorizontalPosition("before toggling line comments")
            try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == uncommentedCode,
                       "uncomment a partial multiline selection")
            try checkHorizontalPosition("after uncommenting")
            try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == commentedCode,
                       "comment a partial multiline selection")
            try checkHorizontalPosition("after commenting")
            undo.undo()
            try expect(editor.string == uncommentedCode, "undo commenting a partial multiline selection")
            try checkHorizontalPosition("after Undo")
            undo.redo()
            try expect(editor.string == commentedCode, "redo commenting a partial multiline selection")
            try checkHorizontalPosition("after Redo")
        }
        setBuffer("    ", at: 4)
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == "    // " &&
                   editor.selectedRange() == NSRange(location: 7, length: 0),
                   "insert a comment on a line containing only indentation")
        document.setSyntaxLanguage(.python)
        let mixed = "      one\r\n\r\n\t\t#two\r\nthree"
        let commentedMixed = "    #   one\r\n\r\n\t# \t#two\r\nthree"
        setBuffer(mixed, length: (mixed as NSString).range(of: "three").location)
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == commentedMixed,
                   "align Python comments in a mixed selection and skip the blank and following lines")
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == mixed,
                   "round-trip mixed lines with CRLF separators")
        undo.undo()
        try expect(editor.string == commentedMixed, "undo a multiline toggle in one step")
        setBuffer("one\ntwo")
        editor.setCaretSelections([0, 2, 6].map { NSRange(location: $0, length: 0) })
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == "# one\n# two" &&
                   editor.caretSelections.map(\.location) == [2, 4, 10],
                   "comment each line once and preserve all carets")
        setBuffer("# one\ntwo")
        editor.setCaretSelections([2, 8].map { NSRange(location: $0, length: 0) })
        try expect(lines.performKeyEquivalent(with: shortcut) && editor.string == "one\n# two" &&
                   editor.caretSelections.map(\.location) == [0, 8],
                   "toggle comments independently at separate carets")
        editor.isEditable = false
        try expect(!editor.validateUserInterfaceItem(comment), "disable line comments in a read-only editor")
        editor.isEditable = true
        document.setSyntaxLanguage(nil)

        guard let moveUp = lines.item(withTitle: "Move Line Up"),
              let moveDown = lines.item(withTitle: "Move Line Down"),
              let editMenu = lines.supermenu,
              let undoAction = editMenu.item(withTitle: "Undo")?.action,
              let redoAction = editMenu.item(withTitle: "Redo")?.action else {
            throw Failure("find the Move Line, Undo, and Redo menu items")
        }
        moveUp.target = editor
        moveDown.target = editor
        defer {
            moveUp.target = nil
            moveDown.target = nil
        }
        let lineMoves: [(arrow: String, code: UInt16, before: Int, after: Int)] = [("\u{F700}", 126, 7, 1), ("\u{F701}", 125, 2, 7)]
        for (arrow, code, before, after) in lineMoves {
            guard let moveKey = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                                 modifierFlags: [.option, .numericPad, .function],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: arrow, charactersIgnoringModifiers: arrow,
                                                 isARepeat: false, keyCode: code) else {
                throw Failure("create the Move Line shortcut")
            }
            setBuffer("  red\nblue", at: before)
            var moved = false
            edit { moved = lines.performKeyEquivalent(with: moveKey) }
            try expect(moved && editor.string == "blue\n  red" &&
                       editor.selectedRange() == NSRange(location: after, length: 0), "move the caret with its line")
            try expect(editor.tryToPerform(undoAction, with: nil) && editor.string == "  red\nblue", "Undo restores the line order")
            try expect(editor.selectedRange() == NSRange(location: before, length: 0),
                       "Undo returns the original caret after moving a line (got \(editor.selectedRange()))")
            try expect(editor.tryToPerform(redoAction, with: nil) && editor.string == "blue\n  red" &&
                       editor.selectedRange() == NSRange(location: after, length: 0),
                       "Redo returns the caret to the moved line")
        }

        setBuffer("  first\nsecond", at: 7)
        edit { editor.insertNewline(nil) }
        try expect(editor.string == "  first\n  \nsecond", "Return copies indentation")
        undo.undo()
        try expect(editor.string == "  first\nsecond", "undo Return")
        edit { editor.insertLineAbove(nil) }
        try expect(editor.string == "  \n  first\nsecond", "insert indented line above")
        undo.undo()
        edit { editor.insertLineBelow(nil) }
        try expect(editor.string == "  first\n  \nsecond", "insert indented line below")

        try checkTyping(in: document, undo: undo)

        setBuffer("a\nb\nc", length: 3)
        edit { editor.insertTab(nil) }
        try expect(editor.string == "    a\n    b\nc", "Tab indents selected lines")
        let indentedSelection = editor.selectedRange()
        edit { editor.insertBacktab(nil) }
        let outdentedSelection = NSRange(location: 0, length: 3)
        try expect(editor.string == "a\nb\nc" && editor.selectedRange() == outdentedSelection,
                   "Shift-Tab restores selected lines and keeps them selected")
        undo.undo()
        try expect(editor.string == "    a\n    b\nc" && editor.selectedRange() == indentedSelection,
                   "one Undo restores the indentation and selection across both lines")
        undo.redo()
        try expect(editor.string == "a\nb\nc" && editor.selectedRange() == outdentedSelection,
                   "Redo removes both indents and keeps the selection")
        edit { editor.moveLinesDown(nil) }
        try expect(editor.string == "c\na\nb", "move block below final line without newline")
        try expect(editor.selectedRange() == NSRange(location: 2, length: 3), "move retains selection")
        undo.undo()
        try expect(editor.string == "a\nb\nc" && editor.selectedRange() == NSRange(location: 0, length: 3),
                   "Undo restores the moved block and the original selection")
        undo.redo()
        try expect(editor.string == "c\na\nb" && editor.selectedRange() == NSRange(location: 2, length: 3),
                   "Redo restores the block and its moved selection")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        setBuffer("first\nlast", at: 8)
        edit { editor.copyLine(to: pasteboard, cutting: true) }
        try expect(editor.string == "first", "cut the unterminated final line")
        try expect(pasteboard.string(forType: .string) == "last\n", "whole-line plain text")
        undo.undo()
        try expect(editor.string == "first\nlast", "undo whole-line cut")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        edit { _ = editor.pasteLine(from: pasteboard) }
        try expect(editor.string == "last\nfirst\nlast", "paste a whole line above the caret")

        setBuffer("first\nsecond", at: 6)
        edit { editor.deleteToBeginningOfLine(nil) }
        try expect(editor.string == "firstsecond", "delete at line start joins the previous line")
        setBuffer("first\nsecond", at: 5)
        edit { editor.deleteToEndOfLine(nil) }
        try expect(editor.string == "firstsecond", "delete at line end joins the next line")

        let wideLine = String(repeating: "0123456789", count: 20)
        setBuffer(wideLine + String(repeating: "\nA second line", count: 60))
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        editor.scrollRangeToVisible(NSRange(location: wideLine.utf16.count, length: 0))
        try expect(scrollView.hasHorizontalScroller && scrollView.contentView.bounds.minX > 0, "horizontal overflow")
        editor.scrollRangeToVisible(NSRange(location: editor.string.utf16.count, length: 0))
        try expect(scrollView.hasVerticalScroller && scrollView.contentView.bounds.minY > 0, "vertical overflow")
        try expect(editor.textLayoutManager != nil, "editing stays on TextKit 2")

        try MultiCaretCheck.run(in: window, editor: editor, undo: undo)

        let sample = "let greeting = \"Hello, Edit!\"\n\nprint(greeting)"
        let selection = (sample as NSString).range(of: "Hello, Edit!")
        setBuffer(sample, at: selection.location, length: selection.length)
        let secondLine = (sample as NSString).range(of: "\n").location + 1
        func checkTypography(size: CGFloat, lineHeight: CGFloat) throws {
            try expect(editor.font?.fontName == "MonaspaceNeon-Regular" && editor.font?.pointSize == size,
                       "use Monaspace Neon Regular at \(size) points")
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let lineOrigins = [0, secondLine, secondLine + 1].map { location in
                editor.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil).minY
            }
            for index in 1..<lineOrigins.count {
                let step = abs(lineOrigins[index] - lineOrigins[index - 1])
                try expect(abs(step - lineHeight) < 0.5, "line step \(step) should be \(lineHeight) points")
            }
        }
        try checkTypography(size: 12, lineHeight: 18)
        editor.increaseTextSize(nil)
        try checkTypography(size: 13, lineHeight: 20)
        try expect(editor.selectedRange() == selection, "text size preserves selection")
        editor.resetTextSize(nil)
        try checkTypography(size: 12, lineHeight: 18)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        editor.refreshCurrentLine()
    }

    static func checkViewportResize(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        let scroll = document.scrollView
        defer { window.close() }

        let preferredStyle = scroll.scrollerStyle
        for style: NSScroller.Style in [.overlay, .legacy] {
            scroll.scrollerStyle = style
            try checkFirstColumnWithInspector(in: document)
        }
        scroll.scrollerStyle = preferredStyle

        let line = "Prefix " + String(repeating: "0123456789 ", count: 45)
        editor.string = Array(repeating: line, count: 70).joined(separator: "\n")
        window.makeFirstResponder(editor)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()

        for sidebar in [false, true] {
            if sidebar {
                document.performFind(.findInSidebar)
                window.layoutIfNeeded()
                await Task.yield()
                try expect(scroll.contentInsets.left > 0, "resize check includes a visible sidebar")
            }
            let cases: [(NSRange, NSPoint, CGFloat)] = [
                (NSRange(location: 280, length: 0), .zero, 540),
                (NSRange(location: 0, length: 5), NSPoint(x: 145, y: 72), 900),
                (NSRange(location: 280, length: 0), NSPoint(x: 145, y: 72), 640),
            ]
            for (selection, origin, width) in cases {
                editor.setSelectedRange(selection)
                editor.scrollRangeToVisible(selection)
                scroll.scrollToVisibleContentOrigin(origin)
                editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
                func checkPosition(_ stage: String) throws {
                    let actual = scroll.visibleContentOrigin
                    try expect(abs(actual.x - origin.x) < 1 && abs(actual.y - origin.y) < 1
                               && editor.selectedRange() == selection,
                               "resize preserves the viewport and selection \(stage), sidebar \(sidebar), \(origin) → \(actual)")
                }

                try checkPosition("before resizing")
                var frame = window.frame
                frame.size.width = width
                editor.viewWillStartLiveResize()
                window.setFrame(frame, display: false)
                window.layoutIfNeeded()
                try checkPosition("during resizing")
                editor.viewDidEndLiveResize()
                try checkPosition("at the end of resizing")
                try await Task.sleep(for: .milliseconds(20))
                try checkPosition("after layout settles")
            }
        }
    }

    static func checkInspectorOverflow(in document: DocumentWindow) async throws {
        let (window, scroll, editor) = (document.window, document.scrollView, document.editor)
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 1180, height: 610), display: false)
        try expect(window.alphaValue == 0 && window.ignoresMouseEvents && !NSApp.isActive, "isolate the inspector drag")
        window.orderBack(nil)
        scroll.scrollerStyle = .overlay

        func showLine(columns: Int) {
            editor.string = "First line\n" + String(repeating: "W", count: columns)
                + "\n" + String(repeating: "last\n", count: 60)
            window.layoutIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            scroll.scrollToVisibleContentOrigin(.zero)
            window.displayIfNeeded()
        }

        func scrollHorizontally(_ delta: Int32, phase: CGScrollPhase? = nil) throws {
            guard let input = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: 0, wheel2: delta, wheel3: 0) else { throw Failure("create horizontal wheel input") }
            if let phase { input.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
            guard let event = NSEvent(cgEvent: input) else { throw Failure("create a native horizontal wheel event") }
            scroll.scrollWheel(with: event)
        }

        showLine(columns: 115)
        document.performFind(.toggleSidebar)
        document.togglePanel(.right)
        document.focusContent()
        window.layoutIfNeeded()
        let cellWidth = ("W" as NSString).size(withAttributes: [.font: editor.font ?? EditorTextView.defaultFont]).width
        let usableWidth = scroll.safeAreaRect.width - 2 * editor.textContainerOrigin.x - 12
        showLine(columns: max(1, Int(usableWidth / cellWidth)))
        try expect(scroll.contentInsets.left > 200 && scroll.contentInsets.right > 200 &&
                   scroll.horizontalScroller?.isEnabled == false, "start with a line that fits between the two panels")
        // Exercise TextKit's width update after a gesture that started when the line fit.
        try scrollHorizontally(-20, phase: .began)
        try scrollHorizontally(-40, phase: .changed)
        try scrollHorizontally(0, phase: .ended)
        showLine(columns: 115)
        try await Task.sleep(for: .milliseconds(120))
        let scrollerEnabled = scroll.horizontalScroller?.isEnabled == true
        try scrollHorizontally(-1000)
        try await Task.sleep(for: .milliseconds(80))
        guard let manager = editor.textLayoutManager else { throw Failure("find the TextKit 2 layout manager") }
        let textEnd = manager.usageBoundsForTextContainer.maxX + editor.textContainerOrigin.x
        let exposedEnd = editor.convert(scroll.safeAreaRect, from: scroll).maxX
        let wheelReachedEnd = scroll.visibleContentOrigin.x > 30 && exposedEnd + 0.5 >= textEnd
        scroll.scrollToVisibleContentOrigin(.zero)
        try await Task.sleep(for: .milliseconds(80))

        let split = document.documentSplitView
        guard let inspector = split.arrangedSubviews.last else { throw Failure("find the right inspector") }
        let divider = NSPoint(x: inspector.frame.minX - split.dividerThickness / 2, y: split.bounds.midY)
        func mouse(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type,
                        location: split.convert(NSPoint(x: divider.x + offset, y: divider.y), to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            else { throw Failure("create a native inspector divider event") }
            return event
        }

        // Sample the submitted layer without asking AppKit to redraw during tracking.
        func hasText(in strip: NSRect) -> Bool {
            guard let layer = scroll.layer?.presentation() ?? scroll.layer,
                  let bitmap = CGContext(data: nil, width: Int(strip.width), height: Int(strip.height),
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            bitmap.translateBy(x: -strip.minX, y: -strip.minY)
            layer.render(in: bitmap)
            return (0..<bitmap.height).contains { row in
                (0..<bitmap.width).contains { column in bytes[row * bitmap.bytesPerRow + column * 4] > 180 }
            }
        }

        let edge = scroll.safeAreaRect.maxX
        let strip = NSRect(x: edge + 25, y: 0, width: 28, height: 115)
        try expect(hasText(in: strip.offsetBy(dx: -80, dy: 0)), "sample the long line inside the original viewport")
        let paintedUnderInspector = hasText(in: strip)
        let start = try mouse(.leftMouseDown, offset: 0)
        let move = try mouse(.leftMouseDragged, offset: 105)
        let end = try mouse(.leftMouseUp, offset: 105)
        let origin = scroll.visibleContentOrigin
        var sampledDrag = false
        var exposedText = false
        let driver = DragSample {
            sampledDrag = scroll.safeAreaRect.maxX > strip.maxX
            exposedText = hasText(in: strip)
            NSApp.postEvent(end, atStart: false)
        }
        let sample = Timer(timeInterval: 0.1, target: driver, selector: #selector(DragSample.fire), userInfo: nil, repeats: false)
        RunLoop.main.add(sample, forMode: .eventTracking)
        NSApp.postEvent(move, atStart: false)
        split.mouseDown(with: start)
        sample.invalidate()

        try expect(sampledDrag, "sample the wider editor before releasing the divider")
        try expect(exposedText, "paint the newly exposed part of the long line during the drag")
        let finalOrigin = scroll.visibleContentOrigin
        try expect(abs(finalOrigin.x - origin.x) < 1 && abs(finalOrigin.y - origin.y) < 1,
                   "keep the viewport in place through the inspector drag")
        try expect(scrollerEnabled && wheelReachedEnd, "scroll to the end of a line extending under the inspector")
        try expect(paintedUnderInspector, "keep the text painted under the inspector before it moves")
    }

    private final class DragSample: NSObject {
        let sample: () -> Void
        init(_ sample: @escaping () -> Void) { self.sample = sample }
        @objc func fire() { sample() }
    }

    private static func checkFirstColumnWithInspector(in document: DocumentWindow) throws {
        let (window, editor, scroll) = (document.window, document.editor, document.scrollView)
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 910, height: 610), display: false)
        try expect(window.alphaValue == 0 && window.ignoresMouseEvents && !NSApp.isActive, "isolate the scrolling window")
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let line = String(repeating: "0123456789", count: 9)
        editor.string = "first column\n" + line
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))

        func firstColumnInset() throws -> CGFloat {
            window.layoutIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let first = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
            try expect(first.height > 0, "lay out the first character")
            return window.convertFromScreen(first).minX - scroll.convert(scroll.safeAreaRect, to: nil).minX
        }

        let initial = try firstColumnInset()
        for sidebar in [false, true] {
            if sidebar { document.performFind(.toggleSidebar) }
            document.togglePanel(.right)
            document.focusContent()
            for width: CGFloat in [820, 940] {
                window.setContentSize(NSSize(width: width, height: 610))
                let inset = try firstColumnInset()
                try expect(abs(inset - initial) < 1, "keep the first column in place while resizing with the inspector")
            }

            let clip = scroll.contentView
            scroll.scrollToVisibleContentOrigin(NSPoint(x: 100, y: scroll.visibleContentOrigin.y))
            try expect(scroll.visibleContentOrigin.x > 1, "scroll the long line horizontally")
            // Return to the resting edge chosen by AppKit for horizontal scrolling.
            let left = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -1000, dy: 0))
            clip.scroll(to: left.origin)
            scroll.reflectScrolledClipView(clip)
            let returned = try firstColumnInset()
            try expect(abs(returned - initial) < 1,
                       "return to the same first column after horizontal scrolling, sidebar \(sidebar), \(initial) → \(returned)")

            document.togglePanel(.right)
            let closed = try firstColumnInset()
            try expect(abs(closed - initial) < 1, "keep the first column in place after closing the inspector")
            if sidebar { document.performFind(.toggleSidebar) }
        }
    }

    static func checkScrollReversal(in app: Edit) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Scroll Reversal \(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let document = app.makeDocument()
        let window = document.window
        defer {
            window.close()
            try? FileManager.default.removeItem(at: root)
        }
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 1470, height: 923), display: false)
        window.orderBack(nil)
        try expect(window.alphaValue == 0 && window.ignoresMouseEvents && !NSApp.isActive, "quiet live scrolling check")

        // Alternate between sections with short declarations and sections with long signatures.
        let rows = (0..<10_258).map { row in
            let width = switch row {
            case 0..<720: 24 + row * 17 % 34
            case 720..<795: 24 + row * 43 % 97
            case 795..<905: 24 + row * 19 % 24
            case 905..<1050: 32 + row * 31 % 98
            default: 24 + row * 47 % 93
            }
            return "\(row) " + String(repeating: "x", count: width)
        }
        let source = rows.joined(separator: "\n") + "\n"
        let url = root.appending(path: "Declarations.txt")
        try Data(source.utf8).write(to: url)
        _ = try await app.openFile(root, in: document)
        _ = try await app.openFile(url, in: document, focusEditor: false)
        window.layoutIfNeeded()
        window.displayIfNeeded()

        let editor = document.editor
        let scroll = document.scrollView
        guard let manager = editor.textLayoutManager else { throw Failure("TextKit 2 scroll layout") }
        let viewport = manager.textViewportLayoutController
        let starts = [0] + source.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset + 1 : nil }
        let destination = NSRange(location: starts[949] + 12, length: 0)
        document.navigate(to: destination, from: nil)
        window.displayIfNeeded()

        func firstViewportRow() throws -> Int {
            guard let range = viewport.viewportRange,
                  let row = starts.firstIndex(of: manager.offset(from: manager.documentRange.location, to: range.location)) else {
                throw Failure("TextKit provides a laid-out first row")
            }
            return row
        }

        let down: [Int32] = [5, 28, 58, 35, 63, 104, 17, 52, 21, 8, 8, 15, 16, 44, 40, 67, 98, 32, 15, 25, 21, 10,
                             8, 3, 29, 77, 80, 80, 19, 6, 43, 12, 11, 9, 9, 16, 6, 6, 5, 5, 4, 4, 3, 3, 2, 2, 1, 1, 1]
        func scrollBy(_ points: Int32) throws {
            guard let input = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: -points, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: input) else { throw Failure("create pixel scroll event") }
            scroll.scrollWheel(with: event)
            window.displayIfNeeded()
        }

        guard let lineHeight = editor.defaultParagraphStyle?.minimumLineHeight, lineHeight > 0 else {
            throw Failure("fixed line height for unwrapped scrolling")
        }
        let originalFrame = window.frame
        editor.simulateKeyWindowForCheck = true
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 914, height: 568), display: false)
        window.displayIfNeeded()

        // Leave the prefix above the viewport with provisional paragraph positions.
        let clip = scroll.contentView
        let top = editor.textContainerOrigin.y + 1141 * lineHeight - 2
        clip.scroll(to: NSPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(clip)
        window.displayIfNeeded()
        guard let previous = viewport.viewportRange,
              let prefix = editor.textRange(NSRange(location: 0, length: starts[1140] + 100), in: manager) else {
            throw Failure("locate the scroll destination in the long file")
        }
        let previousRow = try firstViewportRow()
        manager.invalidateLayout(for: prefix)
        manager.ensureLayout(for: previous)
        clip.scroll(to: NSPoint(x: 0, y: top - 5))
        scroll.reflectScrolledClipView(clip)
        // A display pass can hide a jump in the first layout after reversing.
        let first = try firstViewportRow()
        try expect(abs(first - previousRow) <= 1, "keep the same row on a five-point reversal (\(previousRow + 1) → \(first + 1))")
        window.displayIfNeeded()

        document.navigate(to: destination, from: nil)
        window.displayIfNeeded()
        let arrows: [(UInt16, String, Int32, Int)] = [(123, "\u{F702}", 1000, -1), (124, "\u{F703}", -1000, 0)]
        for (code, key, distance, delta) in arrows {
            try scrollBy(distance)
            guard let previous = viewport.viewportRange,
                  !editor.charRange(previous, in: manager).contains(editor.selectedRange().location) else {
                throw Failure("scroll away from the caret")
            }
            manager.invalidateLayout(for: manager.documentRange)
            manager.ensureLayout(for: previous)
            try LanguageServerEditingCheck.key(code, key, in: document, modifiers: [.function, .numericPad])
            window.displayIfNeeded()
            let caret = destination.location + delta
            guard let range = viewport.viewportRange, editor.charRange(range, in: manager).contains(caret),
                  let line = editor.laidOutLineBounds(at: caret) else { throw Failure("lay out the caret on the first arrow") }
            try expect(editor.selectedRange() == NSRange(location: caret, length: 0) &&
                       line.minY >= scroll.visibleContentOrigin.y && line.maxY <= scroll.documentVisibleRect.maxY,
                       "show the caret on the first horizontal arrow after scrolling away")
        }
        editor.simulateKeyWindowForCheck = false
        window.setFrame(originalFrame, display: false)
        window.displayIfNeeded()
        document.navigate(to: destination, from: nil)
        window.displayIfNeeded()

        for delta in down {
            try scrollBy(delta)
            await Task.yield()
        }
        let initialHeight = editor.frame.height
        let up: [Int32] = [-24, -49, -65, -76, -38, -21, -13, -6, -3]
        var upwardStepTimes: [Duration] = []
        for delta in up {
            let previousRow = try firstViewportRow()
            let previousOrigin = scroll.contentView.bounds.minY
            let start = ContinuousClock.now
            try scrollBy(delta)
            upwardStepTimes.append(start.duration(to: .now))
            let nextRow = try firstViewportRow()
            let movement = scroll.contentView.bounds.minY - previousOrigin
            try expect(abs(movement - CGFloat(delta)) < 1
                       && abs(movement - CGFloat(nextRow - previousRow) * lineHeight) < 2 * lineHeight,
                       "first frame of upward scroll follows the clip movement (\(previousRow + 1) → \(nextRow + 1), \(movement) pt)")
            try expect(abs(editor.frame.height - initialHeight) < lineHeight,
                       "scrollbar extent stays stable during upward scrolling")
            await Task.yield()
        }
        let median = upwardStepTimes.sorted()[upwardStepTimes.count / 2]
        // A full layout took over 150 ms per step on this fixture. Allow headroom for a busy host.
        try expect(median < .milliseconds(75), "upward wheel steps stay responsive (median \(median))")
        try expect(editor.selectedRange() == destination && editor.string == source, "scrolling preserves selection and text")

        guard let content = manager.textContentManager else { throw Failure("find the native editing transaction") }
        let nextLine = NSRange(location: starts[1_200], length: 0)
        let originBeforeReveal = scroll.contentView.bounds.origin
        content.performEditingTransaction {
            editor.scrollRangeToVisible(nextLine)
        }
        try expect(scroll.contentView.bounds.origin == originBeforeReveal,
                   "keep the viewport in place during a native editing transaction")
        try await Task.sleep(for: .milliseconds(20))
        try expect(scroll.contentView.bounds.minY > originBeforeReveal.y &&
                   editor.laidOutLineBounds(at: nextLine.location)?.intersects(scroll.documentVisibleRect) == true,
                   "reveal the offscreen row after the native transaction ends")

        content.performEditingTransaction {
            editor.scrollRangeToVisible(destination)
        }
        try scrollBy(64)
        let userOrigin = scroll.contentView.bounds.origin
        try await Task.sleep(for: .milliseconds(20))
        try expect(scroll.contentView.bounds.origin == userOrigin,
                   "a later wheel step supersedes the pending caret reveal (\(userOrigin) → \(scroll.contentView.bounds.origin))")

        let sourceText = source as NSString
        guard let undo = editor.undoManager else { throw Failure("window undo manager") }
        // Shrink the document past the old viewport, including the empty-buffer case.
        for start in [starts[940], 0] {
            let selection = NSRange(location: start, length: sourceText.length - start)
            document.navigate(to: destination, from: nil)
            window.displayIfNeeded()
            editor.setSelectedRange(selection)
            undo.beginUndoGrouping()
            editor.deleteBackward(nil)
            editor.breakUndoCoalescing()
            undo.endUndoGrouping()
            window.displayIfNeeded()
            let caret = NSRange(location: start, length: 0)
            try expect(editor.string == sourceText.substring(to: start) && editor.selectedRange() == caret,
                       "Backspace deletes the selection and collapses it to the first character")
            let caretRect = editor.firstRect(forCharacterRange: caret, actualRange: nil)
            let visible = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            try expect(caretRect.height > 0 && caretRect.intersects(visible),
                       "the caret is visible on the first frame after deleting from a scrolled document")
            undo.undo()
            window.displayIfNeeded()
            try expect(editor.string == source, "undo deletion in a long scrolled document")
        }

        // A partial layout after invalidation can give the old viewport's first
        // paragraph a provisional Y. Resolving it must not undo a wheel step.
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 0, y: 450))
        window.displayIfNeeded()
        guard let row = editor.laidOutLineBounds(at: starts[50]) else { throw Failure("visible reference row") }
        for delta: Int32 in [70, 41, 29, 27, 20, 11, 6, 3, 1, -44, -28, -11, -5, -1] {
            guard let previous = viewport.viewportRange else { throw Failure("previous scroll viewport") }
            let origin = scroll.contentView.bounds.minY
            manager.invalidateLayout(for: manager.documentRange)
            manager.ensureLayout(for: previous)
            try scrollBy(delta)
            let movement = scroll.contentView.bounds.minY - origin
            try expect(abs(movement - CGFloat(delta)) < 1,
                       "scroll after partial layout (requested \(delta), moved \(movement) pt)")
            try expect(editor.laidOutLineBounds(at: starts[50])?.minY == row.minY,
                       "the same row follows the scroll on the first displayed frame")
        }
    }

    static func checkScrolledZoom(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        let scroll = document.scrollView
        let clip = scroll.contentView
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        // Keep AppKit's backing layers live without displaying or activating the test window.
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try expect(window.isVisible && !NSApp.isActive && window.alphaValue == 0, "quiet live zoom check")

        let text = (0..<1_200).map { row in
            "\tlet row_\(row) = \"This line should always stay visible when resizing the editor font.\";"
        }.joined(separator: "\n")
        let caret = NSRange(location: 0, length: 0)
        editor.string = text
        editor.setSelectedRange(caret)
        document.setSyntaxLanguage(.rust)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        func rowBounds(at offset: Int) -> NSRect {
            let rect = editor.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            return editor.convert(window.convertFromScreen(rect), from: nil)
        }

        func textTop() -> CGFloat { scroll.documentVisibleRect.minY + scroll.contentInsets.top }
        func textBottom() -> CGFloat { scroll.documentVisibleRect.maxY - scroll.contentInsets.bottom }

        func checkTopRow(_ offset: Int) throws {
            let row = rowBounds(at: offset)
            let top = textTop()
            try expect(row.minY <= top && top < row.maxY, "zoom preserves the top visible row")
        }

        let source = text as NSString
        let topRow = source.range(of: "row_920 =")
        func scrollToTopRow() {
            editor.scrollRangeToVisible(topRow)
            let row = rowBounds(at: topRow.location)
            var origin = clip.bounds.origin
            origin.y += row.minY + row.height / 2 - textTop()
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }

        scrollToTopRow()
        try await checkTextPaint(in: clip, after: "scrolling deep into the buffer")
        try expect(clip.bounds.minY > 10_000, "the zoom test starts deep in the buffer")
        try checkTopRow(topRow.location)
        editor.decreaseTextSize(nil)
        try await checkTextPaint(in: clip, after: "decreasing text size without scrolling")
        try checkTopRow(topRow.location)
        editor.increaseTextSize(nil)
        try await checkTextPaint(in: clip, after: "increasing text size without scrolling")
        try checkTopRow(topRow.location)
        editor.increaseTextSize(nil)
        editor.resetTextSize(nil)
        try await checkTextPaint(in: clip, after: "resetting text size without scrolling")
        try checkTopRow(topRow.location)
        try expect(editor.string == text && editor.selectedRange() == caret, "zoom preserves text and the offscreen caret")

        let middleRow = source.range(of: "row_930 =")
        editor.setSelectedRange(middleRow)
        editor.increaseTextSize(nil)
        try await checkTextPaint(in: clip, after: "zooming with the active row still visible")
        try checkTopRow(topRow.location)

        for length in [0, 4] {
            editor.resetTextSize(nil)
            if length == 0 {
                for _ in 0..<5 { editor.decreaseTextSize(nil) }
            }
            scrollToTopRow()
            let rowHeight = rowBounds(at: topRow.location).height
            let offsetNearBottom = editor.characterIndexForInsertion(
                at: NSPoint(x: editor.textContainerOrigin.x, y: textBottom() - rowHeight)
            )
            let selection = NSRange(location: offsetNearBottom, length: length)
            editor.setSelectedRange(selection)
            scrollToTopRow()
            let before = rowBounds(at: selection.location)
            try expect(before.minY > textTop() && before.maxY <= textBottom(), "active row starts near the bottom")

            if length == 0 {
                editor.resetTextSize(nil)
            } else {
                editor.increaseTextSize(nil)
            }
            try await checkTextPaint(in: clip, after: "revealing the active row")
            let after = rowBounds(at: selection.location)
            try expect(after.minY >= textTop() && abs(after.maxY - textBottom()) <= 1,
                       "zoom scrolls just enough to reveal the previously visible active row")
            try expect(editor.selectedRange() == selection, "revealing the active row preserves the selection")
        }
    }

    static func checkCurrentLinePaint() async throws {
        let bounds = NSRect(x: 0, y: 0, width: 720, height: 480)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        editor.isEditable = false
        window.contentView = scroll
        window.makeFirstResponder(editor)
        let clip = scroll.contentView
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        try expect(window.isVisible && !NSApp.isActive, "quiet live active-line check")

        let wideLine = String(repeating: " ", count: 240) + "x\n"
        editor.string = String(repeating: wideLine, count: 25)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()

        let activeRows = [1, 3, 5]
        let referenceRow = 8
        let rowBounds = try Dictionary(uniqueKeysWithValues: (activeRows + [referenceRow]).map { row in
            guard let line = editor.lineBounds(at: wideLine.utf16.count * row) else {
                throw Failure("lay out row \(row) for the active-line check")
            }
            return (row, line)
        })

        func paint(_ row: Int, in frame: NSBitmapImageRep) throws -> [NSColor] {
            guard let line = rowBounds[row] else { throw Failure("find the row to sample") }
            let y = Int(clip.convert(line, from: editor).midY - clip.bounds.minY)
            return try stride(from: 2, to: frame.pixelsWide - 18, by: 4).map { x in
                guard let sample = frame.colorAt(x: x, y: y) else { throw Failure("sample active-line paint") }
                return sample
            }
        }

        func checkFrame(active row: Int?, at x: CGFloat) async throws {
            try await Task.sleep(for: .milliseconds(65))
            try expect(abs(scroll.visibleContentOrigin.x - x) < 1, "active-line check keeps horizontal position \(x)")
            let frame = try liveViewportBitmap(in: clip)
            let plain = try paint(referenceRow, in: frame)
            if let row {
                let active = try paint(row, in: frame)
                try expect(Set(active).count == 1 && zip(active, plain).allSatisfy { $0.0 != $0.1 },
                           "paint active row \(row) across the viewport at horizontal offset \(x)")
            }
            for other in activeRows where other != row {
                let old = try paint(other, in: frame)
                try expect(old == plain, "clear old active row \(other) at horizontal offset \(x)")
            }
        }

        func selectRow(_ row: Int) {
            editor.setSelectedRange(NSRange(location: wideLine.utf16.count * row + 76, length: 0))
        }
        selectRow(1)
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 460, y: 0))
        try await checkFrame(active: 1, at: 460)
        scroll.scrollToVisibleContentOrigin(.zero)
        try await checkFrame(active: 1, at: 0)
        selectRow(3)
        try await checkFrame(active: 3, at: 0)
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 460, y: 0))
        try await checkFrame(active: 3, at: 460)
        selectRow(5)
        try await checkFrame(active: 5, at: 460)
        scroll.scrollToVisibleContentOrigin(.zero)
        try await checkFrame(active: 5, at: 0)
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 900, y: 0))
        try await checkFrame(active: 5, at: 900)
        selectRow(1)
        try await checkFrame(active: 1, at: 900)
        scroll.scrollToVisibleContentOrigin(.zero)
        try await checkFrame(active: 1, at: 0)
        window.makeFirstResponder(nil)
        try await checkFrame(active: nil, at: 0)
        window.makeFirstResponder(editor)
        try await checkFrame(active: 1, at: 0)
        window.simulatedKeyStatus = false
        try await checkFrame(active: nil, at: 0)
    }

    static func liveViewportBitmap(in clip: NSClipView) throws -> NSBitmapImageRep {
        let bounds = clip.bounds
        guard let layer = clip.layer,
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ) else { throw Failure("capturing the live viewport") }
        bitmap.size = bounds.size
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Failure("viewport graphics context") }
        let rendered = layer.presentation() ?? layer
        let context = graphics.cgContext
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -rendered.bounds.minX, y: -rendered.bounds.minY)
        rendered.render(in: context)
        return bitmap
    }

    private static func checkTextPaint(in clip: NSClipView, after action: String) async throws {
        // Let Core Animation commit the frame. Do not force layout or display while inspecting it.
        try await Task.sleep(for: .milliseconds(80))
        let bitmap = try liveViewportBitmap(in: clip)
        guard let bytes = bitmap.bitmapData else { throw Failure("read live viewport pixels") }
        var blankHeight = 0
        for y in stride(from: 52, to: bitmap.pixelsHigh - 12, by: 2) {
            let hasText = stride(from: 8, to: min(bitmap.pixelsWide - 18, 385), by: 2).contains { x in
                let offset = y * bitmap.bytesPerRow + 4 * x
                return max(bytes[offset], bytes[offset + 1], bytes[offset + 2]) > 135
            }
            blankHeight = hasText ? 0 : blankHeight + 2
            try expect(blankHeight < 50, "zoom keeps the viewport painted after \(action)")
        }
    }

    private static func checkTyping(in document: DocumentWindow, undo: UndoManager) throws {
        let (window, editor) = (document.window, document.editor)
        func range(_ offset: Int, _ length: Int = 0) -> NSRange { NSRange(location: offset, length: length) }
        func set(_ source: String, _ ranges: NSRange...) {
            editor.string = source
            editor.setCaretSelections(ranges, record: false)
            undo.removeAllActions()
        }
        func key(_ characters: String, code: UInt16, shifted: Bool = false) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shifted ? .shift : [],
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: code) else { throw Failure("create a typing event") }
            undo.beginUndoGrouping()
            editor.keyDown(with: event)
            editor.breakUndoCoalescing()
            undo.endUndoGrouping()
        }

        set("fn () ", range(6))
        try key("{", code: 33, shifted: true)
        try expect(editor.string == "fn () {}" && editor.selectedRange() == range(7), "type both braces around the caret")
        try key("\r", code: 36)
        try expect(editor.string == "fn () {\n    \n}" && editor.selectedRange() == range(12), "Return splits the brace pair and indents its interior")
        undo.undo()
        try expect(editor.string == "fn () {}" && editor.selectedRange() == range(7), "Undo restores the one-line pair and caret")
        undo.undo()
        try expect(editor.string == "fn () " && editor.selectedRange() == range(6), "Undo removes both inserted braces")
        undo.redo()
        undo.redo()
        try expect(editor.string == "fn () {\n    \n}" && editor.selectedRange() == range(12), "Redo restores the split pair and caret")
        editor.setSelectedRange(range(13))
        try key("}", code: 30, shifted: true)
        try expect(editor.string == "fn () {\n    \n}" && editor.selectedRange() == range(14), "type over the auto-inserted closing brace after Redo")

        set("  call(  ", range(9))
        try key("\r", code: 36)
        try expect(editor.string == "  call(  \n    " && editor.selectedRange() == range(14), "Return indents to the next stop after an opener")
        set("fn () {  }", range(7))
        try key("\r", code: 36)
        try expect(editor.string == "fn () {\n    \n  }" && editor.selectedRange() == range(12),
                   "Return splits a pair across whitespace before the closer")
        let previousLanguage = document.manualSyntaxLanguage
        document.setSyntaxLanguage(.python)
        set("if ready:", range(9))
        editor.setIndentation(Indentation(style: .spaces, width: 2))
        try key("\r", code: 36)
        try expect(editor.string == "if ready:\n  " && editor.selectedRange() == range(12), "Python Return uses the configured width after a colon")
        editor.setIndentation(.standard)
        document.setSyntaxLanguage(previousLanguage)

        set("🙂 café\nnext", range(3, 9))
        try key("'", code: 39)
        try expect(editor.string == "🙂 'café\nnext'" && editor.selectedRange() == range(4, 9), "wrap a multiline Unicode selection in quotes")
        undo.undo()
        try expect(editor.string == "🙂 café\nnext" && editor.selectedRange() == range(3, 9), "Undo restores the original selected text")
        try key("]", code: 30)
        try expect(editor.string == "🙂 ]" && editor.selectedRange() == range(4), "a closing bracket replaces selected text")
        set("x  y", range(1, 2))
        try key("[", code: 33)
        try expect(editor.string == "x[y" && editor.selectedRange() == range(2), "an opener replaces whitespace-only selections")

        set("can", range(3))
        try key("'", code: 39)
        try expect(editor.string == "can'", "type an apostrophe after a word")
        set("", range(0))
        try key("\"", code: 39, shifted: true)
        try expect(editor.string == "\"\"" && editor.selectedRange() == range(1), "type a pair of double quotes")
        try key("x", code: 7)
        try key("y", code: 16)
        try key("\u{7f}", code: 51)
        try key("\"", code: 39, shifted: true)
        try expect(editor.string == "\"x\"" && editor.selectedRange() == range(3),
                   "type through an auto-inserted quote after typing and Backspace (\(editor.string), \(editor.selectedRange()))")
        set("\\", range(1))
        try key("\"", code: 39, shifted: true)
        try expect(editor.string == "\\\"", "type an escaped quote")
        set("hello", range(2))
        try key("[", code: 33)
        try expect(editor.string == "he[llo", "type a single opener in the middle of a word")
        set(")", range(0))
        try key(")", code: 29, shifted: true)
        try expect(editor.string == "))", "insert a closer before a manually entered closer")
        set(")", range(0))
        try key("(", code: 25, shifted: true)
        try expect(editor.string == "()" && editor.selectedRange() == range(1), "reuse an existing unmatched closer")
        set("()", range(1))
        try key("(", code: 25, shifted: true)
        try expect(editor.string == "(())" && editor.selectedRange() == range(2), "insert a nested pair before a matched closer")
        set(".value", range(0))
        try key("(", code: 25, shifted: true)
        try expect(editor.string == "().value" && editor.selectedRange() == range(1), "autoclose a bracket before a period")
        set("", range(0))
        try key("[", code: 33)
        try key("\u{7f}", code: 51)
        try expect(editor.string.isEmpty && editor.selectedRange() == range(0), "Backspace removes both sides of a fresh pair")
        undo.undo()
        try expect(editor.string == "[]" && editor.selectedRange() == range(1), "Undo restores the empty pair and caret")
        try key("\u{7f}", code: 51)
        try expect(editor.string.isEmpty, "Undo restores the auto-pair tracking")

        set("    a\n  b", range(4), range(8))
        try key("\u{7f}", code: 51)
        try expect(editor.string == "a\nb" && editor.caretSelections == [range(0), range(2)],
                   "Backspace deletes leading spaces to each preceding tab stop")
        set("    if (ok) {\n  ", range(16))
        try key("\t", code: 48)
        try expect(editor.string == "    if (ok) {\n        " && editor.selectedRange() == range(22),
                   "Tab uses the enclosing indentation on a whitespace-only line")
        set("    first\n\t\t", range(12))
        try key("\t", code: 48)
        try expect(editor.string == "    first\n\t\t    " && editor.selectedRange() == range(16),
                   "Tab advances beyond existing tab indentation when the surrounding code uses spaces")
        undo.undo()
        try expect(editor.string == "    first\n\t\t" && editor.selectedRange() == range(12),
                   "Undo restores the original tabs and caret")
        document.setSyntaxLanguage(.javascript)
        set("abc", range(0, 3))
        try key("`", code: 50)
        try expect(editor.string == "`abc`" && editor.selectedRange() == range(1, 3), "wrap a JavaScript selection in backticks")
        set("html", range(4))
        try key("`", code: 50)
        try expect(editor.string == "html``" && editor.selectedRange() == range(5), "pair a JavaScript tagged template delimiter")
        document.setSyntaxLanguage(.lean)
        let header = "  calc dec k (enc k m)\n"
        let steps = "  _ =  k ^^^ (k ^^^ m)  := by rw [enc, dec]\n  _ =  m                := by rfl"
        let later = "\n  \n  _ = x := h\n  _ = y := i"
        let calc = header + steps + later
        for (needle, offset) in [("_", 0), ("_ =", 2), ("_ =", 3), (":=", 0), (":=", 2)] {
            let at = (steps as NSString).range(of: needle, options: .backwards).location + offset
            let caret = range(header.utf16.count + at)
            set(calc, caret)
            try key(" ", code: 49)
            let replacement = needle.prefix(offset) + " " + needle.dropFirst(offset)
            let expected = header + steps.replacingOccurrences(of: needle, with: replacement) + later
            try expect(editor.string == expected && editor.selectedRange() == range(caret.location + 2),
                       "share spaces around \(needle) within one calc group (\(editor.string))")
            undo.undo()
            try expect(editor.string == calc && editor.selectedRange() == caret, "Undo the entire calc edit and caret")
            undo.redo()
            try key("\u{7f}", code: 51)
            try expect(editor.string == calc && editor.selectedRange() == caret, "Backspace restores both calc gaps")
        }
        set(calc, range((calc as NSString).range(of: "m                :=").location + 1))
        try key("x", code: 7)
        try expect(editor.string == calc.replacingOccurrences(of: "m                :=", with: "mx               :="),
                   "consume padding before moving a calc column")
        set(calc, range((calc as NSString).range(of: "(k ^^^ m)").location + 2))
        try key("x", code: 7)
        try expect(editor.string == calc.replacingOccurrences(of: "(k ^^^ m)", with: "(kx ^^^ m)")
            .replacingOccurrences(of: "m                :=", with: "m                 :="), "grow the widest calc expression")
        try key("\u{7f}", code: 51)
        try expect(editor.string == calc, "shrink the proof column again")
        set(calc, range((calc as NSString).range(of: "y :=").location + 1))
        try key("x", code: 7)
        try expect(editor.string == header + steps + "\n  \n  _ = x  := h\n  _ = yx := i", "align a group below a blank line")
        let reused = ":= calc enc k m_1 ^^^ enc k m_2\n  _ =  a   := h\n  _ =   bb  := i"
        set(reused, range((reused as NSString).range(of: ":= i").location))
        try key(" ", code: 49)
        try expect(editor.string == ":= calc enc k m_1 ^^^ enc k m_2\n  _ =  a    := h\n  _ =  bb   := i",
                   "align steps after an initial expression on the assignment line")
        let inline = "example : a = b := calc a = c := h\n  _ = b := i"
        set(inline, range((inline as NSString).range(of: "c :=").location + 1))
        try key("x", code: 7)
        try expect(editor.string == "example : a = b := calc a = cx := h\n  _                       = b  := i",
                   "align the first equality after calc without changing the theorem statement")
        let first = "calc f (x := α) = g (y := β) := by rfl\r\n  _ = z := h"
        set(first, range((first as NSString).range(of: "z").location))
        try key("x", code: 7)
        try expect(editor.string == "calc f (x := α) = g (y := β) := by rfl\r\n  _             = xz         := h",
                   "align an explicit first equality and skip nested assignments")
        let pair = "calc\n  x = α := h\n  _ = z := i"
        set(pair, range((pair as NSString).range(of: "α").upperBound))
        try key("(", code: 25, shifted: true)
        try expect(editor.string == "calc\n  x = α() := h\n  _ = z   := i", "align a generated pair in the first expression")
        try key("\u{7f}", code: 51)
        try expect(editor.string == pair, "delete the generated pair and its padding")
        let partial = "calc a\n  _ = b := h\n  _ = xyz :"
        set(partial, range(partial.utf16.count))
        try key("=", code: 24)
        try expect(editor.string == "calc a\n  _ = b   := h\n  _ = xyz :=" &&
                   editor.selectedRange().location == editor.string.utf16.count, "join a newly completed calc step")
        let unrelated = "def x := 1\n" + steps
        let gap = range((unrelated as NSString).range(of: "_ =").upperBound)
        set(unrelated, gap)
        try key(" ", code: 49)
        try expect(editor.string == (unrelated as NSString).replacingCharacters(in: gap, with: " "), "leave rows outside calc alone")
        set("", range(0))
        document.setSyntaxLanguage(previousLanguage)
        undo.beginUndoGrouping()
        editor.insertText("[", replacementRange: range(NSNotFound))
        editor.breakUndoCoalescing()
        undo.endUndoGrouping()
        try expect(editor.string == "[", "explicit text input inserts its literal text")

        set("  abc\n\t x\né", range(2), range(8), range(11))
        try key("\t", code: 48)
        try expect(editor.string == "    abc\n\t    x\né   " && editor.caretSelections == [range(4), range(13), range(19)],
                   "Tab aligns several carets using logical columns and existing tabs")

        set("left\n  ", range(0, 4), range(7))
        try key("[", code: 33)
        try expect(editor.string == "[\n  [" && editor.caretSelections == [range(1), range(5)],
                   "mixed selections and empty carets insert literal brackets together")
        undo.undo()
        try expect(editor.string == "left\n  " && editor.caretSelections == [range(0, 4), range(7)], "Undo restores both caret ranges")

        set("keep\r\n\t[]\r\nprotected\r\n()", range(8), range(23))
        let previousSeparator = editor.preferredLineEnding
        editor.preferredLineEnding = "\r\n"
        defer {
            editor.exitFocus()
            editor.preferredLineEnding = previousSeparator
        }
        editor.beginFocus()
        try key("\r", code: 36)
        try expect(editor.string == "keep\r\n\t[\r\n        \r\n\t]\r\nprotected\r\n(\r\n    \r\n)" &&
                   editor.caretSelections == [range(18), range(42)], "Return splits CRLF pairs in multiple Focus blocks")
        undo.undo()
        try expect(editor.string == "keep\r\n\t[]\r\nprotected\r\n()" && editor.caretSelections == [range(8), range(23)],
                   "Undo restores both focused pairs and their carets")
    }

    private static func checkCenteredText(in document: DocumentWindow) throws {
        let (window, editor) = (document.window, document.editor)
        let appearance = window.appearance
        window.appearance = NSAppearance(named: .darkAqua)
        defer {
            editor.resetTextSize(nil)
            editor.string = ""
            window.appearance = appearance
        }

        let sample = "var w = std.Io.Writer.fixed(&a);"
        editor.string = "{\n\(sample)\n}"
        let source = editor.string as NSString
        let selection = source.range(of: sample)
        let letter = source.range(of: "I")
        editor.setSelectedRange(selection)
        for height in [CGFloat(18), 20] {
            if height > 18 { editor.increaseTextSize(nil) }
            window.layoutIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            guard let row = editor.laidOutLineBounds(at: selection.location),
                  let glyph = editor.highlightRects(for: [letter]).first?.integral else { throw Failure("lay out the selected letter I") }
            try expect(row.height == height, "keep the native row height at \(height) points")
            let rect = NSRect(x: glyph.minX, y: row.minY, width: glyph.width, height: row.height)
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width) * 2,
                                                pixelsHigh: Int(rect.height) * 2, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw Failure("capture the selected letter at Retina scale")
            }
            bitmap.size = rect.size
            editor.cacheDisplay(in: rect, to: bitmap)
            let inkRows = (0..<bitmap.pixelsHigh).filter { y in
                (0..<bitmap.pixelsWide).contains { x in
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return pixel.redComponent > 0.6 && pixel.greenComponent > 0.6
                }
            }
            guard let top = inkRows.first, let last = inkRows.last else { throw Failure("find the selected letter in the bitmap") }
            let bottom = bitmap.pixelsHigh - last - 1
            let tolerance = height == 18 ? 0 : 2
            try expect(abs(top - bottom) <= tolerance, "center the selected letter I at row height \(height) (\(top)/\(bottom) px)")
        }
    }

    private static func checkDoubleClick(in document: DocumentWindow) throws {
        let (window, editor) = (document.window, document.editor)
        let sample = "  playdate_mod.getEmittedDocs(),  \nnext"
        let previousLanguage = document.manualSyntaxLanguage
        editor.string = sample
        defer {
            document.setSyntaxLanguage(previousLanguage)
            editor.string = ""
            editor.undoManager?.removeAllActions()
        }
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()

        func event(_ type: NSEvent.EventType, at offset: Int, count: Int) throws -> NSEvent {
            let hit = NSRange(location: offset, length: 0)
            let rect = editor.firstRect(forCharacterRange: hit, actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.minX, y: rect.midY))
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: count,
                                                 clickCount: count, pressure: type == .leftMouseUp ? 0 : 1) else {
                throw Failure("create a text selection mouse event")
            }
            return event
        }
        func doubleClick(at offset: Int, draggingTo target: Int? = nil) throws {
            NSApp.postEvent(try event(.leftMouseUp, at: offset, count: 1), atStart: true)
            editor.mouseDown(with: try event(.leftMouseDown, at: offset, count: 1))
            NSApp.postEvent(try event(.leftMouseUp, at: target ?? offset, count: 2), atStart: true)
            if let target { NSApp.postEvent(try event(.leftMouseDragged, at: target, count: 2), atStart: true) }
            editor.mouseDown(with: try event(.leftMouseDown, at: offset, count: 2))
        }

        let text = sample as NSString
        for (offset, expected) in [(10, text.range(of: "playdate_mod")), (14, text.range(of: "playdate_mod")),
                                   (15, text.range(of: "getEmittedDocs")), (31, text.range(of: "(),")),
                                   (1, NSRange(location: 0, length: 2)), (33, NSRange(location: 32, length: 2))] {
            try doubleClick(at: offset)
            let selected = editor.selectedRange()
            try expect(selected == expected, "double-click selection at \(offset), got \(selected), expected \(expected)")
        }
        for (target, start, end, affinity) in [(1, 1, 14, NSSelectionAffinity.upstream),
                                               (15, 2, 15, .downstream), (22, 2, 29, .downstream)] {
            try doubleClick(at: 10, draggingTo: target)
            try expect(editor.selectedRange() == NSRange(start..<end) && editor.selectionAffinity == affinity,
                       "extend a double-click selection to \(target), got \(editor.selectedRange())")
        }

        document.setSyntaxLanguage(.lean)
        let lean = "‹Star› ⟨Star⟩ ‹Starred› «quoted»" as NSString
        editor.string = lean as String
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let name = lean.range(of: "Star")
        let other = lean.range(of: "Star", options: [], range: lean.range(of: "⟨Star⟩"))
        let quoted = lean.range(of: "«quoted»")
        for range in [name, other, quoted] {
            try doubleClick(at: range.location + 1)
            try expect(editor.selectedRange() == range, "select only \(lean.substring(with: range)) in Lean")
        }
        try doubleClick(at: name.location + 1, draggingTo: other.location + 1)
        try expect(editor.selectedRange() == NSUnionRange(name, other), "extend Lean word selection without the closing bracket")
        editor.setSelectedRange(NSRange(location: name.location, length: 0))
        editor.moveWordRight(nil)
        try expect(editor.selectedRange() == NSRange(location: name.upperBound, length: 0), "stop at the end of the Lean name")
        editor.deleteWordBackward(nil)
        try expect(editor.string == "‹› ⟨Star⟩ ‹Starred› «quoted»", "delete the Lean name without its brackets")

        let matches = OccurrenceSearch.Input(text: lean as String, scopes: nil, selections: [[name]], activeEnd: name.upperBound)
        try expect(matches.wordRange(language: .lean) == name
                   && matches.wordMatches(for: name, language: .lean) == [name, other],
                   "highlight the same Lean word beside both Unicode brackets")
        var options = FindOptions()
        options.wholeWord = true
        try expect(matches.selectionMatches(options: options, activeFindQuery: nil, session: nil, language: .lean) == [other],
                   "exclude the longer Lean identifier from whole-word selection matches")

        let command = "#eval! ‹x'› f? α₁ foo! Nat.succ !flag" as NSString
        editor.string = command as String
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        for spelling in ["#eval!", "x'", "f?", "α₁", "foo!", "succ", "!flag"] {
            let range = command.range(of: spelling)
            try doubleClick(at: range.location + 1)
            try expect(editor.selectedRange() == range,
                       "match Lean's word separators when clicking \(spelling), got \(editor.selectedRange())")
        }
        let flag = command.range(of: "flag")
        try expect(OccurrenceSearch.leanWord(at: flag.location + 1, in: command) == flag,
                   "exclude a leading exclamation mark from the Lean word pattern")
        let first = command.range(of: "foo!")
        editor.setSelectedRange(NSRange(location: first.location + 1, length: 0))
        editor.selectNextOccurrence(nil)
        try expect(editor.selectedRange() == first, "keep the suffix when selecting the next Lean occurrence")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        guard condition() else { throw Failure(description) }
    }

    private struct Failure: LocalizedError {
        let description: String

        init(_ description: String) { self.description = description }

        var errorDescription: String? { "Failed editor check for \(description)." }
    }
}

// Exercise key-window drawing without making a test window key on the desktop.
final class EditorFocusCheckWindow: NSWindow {
    var simulatedKeyStatus = true {
        didSet {
            guard oldValue != simulatedKeyStatus else { return }
            let event = simulatedKeyStatus ? Self.didBecomeKeyNotification : Self.didResignKeyNotification
            NotificationCenter.default.post(name: event, object: self)
        }
    }

    override var isKeyWindow: Bool { simulatedKeyStatus }
}
