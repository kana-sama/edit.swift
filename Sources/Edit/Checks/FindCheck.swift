import AppKit

@MainActor
enum FindCheck {
    static func run(in app: Edit, capture: (NSWindow) throws -> Void = { _ in }) async throws {
        try checkMatcher()
        try await checkWideMatchLayout(in: app.makeDocument())
        try await checkBufferFind(in: app, capture: capture)
        try await checkObscuredMatch(in: app.makeDocument())

        let document = app.makeDocument()
        let window = document.window
        let editor = document.editor
        defer { window.close() }

        editor.string = "cat cat\ncat"
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        document.performFind(.findInSidebar)
        let table = try require(
            descendant(of: window.contentView, type: SidebarActionResultTable.self),
            "Find installs a native result table"
        )
        try await waitUntil("initial matches") { table.numberOfRows == 3 }
        try expect(editor.selectedRange() == NSRange(location: 0, length: 3), "opening Find preserves selection")
        document.performFind(.replace)
        let replacement = try require(
            window.firstResponder as? NSTextView, "Replace focuses its native input"
        )
        replacement.insertText("dog", replacementRange: NSRange(location: 0, length: replacement.string.utf16.count))
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        func previewIsVisible() -> Bool {
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            return editor.subviews.contains { !$0.isHidden && $0.accessibilityLabel()?.hasPrefix("Replace ") == true }
        }
        await Task.yield()
        try expect(previewIsVisible(), "inline preview is visible")
        window.layoutIfNeeded()
        let editorArea = editor.visibleRect
        try click(NSPoint(x: editorArea.maxX - 40, y: editorArea.minY + 80), in: editor)
        try expect(window.firstResponder === editor && !previewIsVisible() && table.selectedRow == 0,
                   "clicking in the editor clears the preview and keeps the result selected")
        let result = table.frameOfCell(atColumn: 0, row: 0)
        try click(NSPoint(x: result.minX + 25, y: result.midY), in: table)
        try expect(window.firstResponder === table && table.selectedRow == 0, "click keeps focus on the same result")
        try expect(previewIsVisible(),
                   "clicking the same result restores its replacement preview")
        try expect(editor.string == "cat cat\ncat", "preview never edits the document")
        document.performFind(.dismissSelected)
        try expect(table.numberOfRows == 2, "dismiss removes only the chosen occurrence")
        let undo = try require(editor.undoManager, "Find uses the document undo manager")
        undo.removeAllActions()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        document.performFind(.replaceSelected)
        undo.endUndoGrouping()
        try await waitUntil("remaining match after single replacement; text=\(editor.string)") { table.numberOfRows == 1 }
        try expect(editor.string == "cat dog\ncat", "replace selected leaves a dismissed match unchanged")

        undo.beginUndoGrouping()
        document.performFind(.replaceAll)
        undo.endUndoGrouping()
        try await waitUntil("all retained matches replaced; text=\(editor.string)") { document.canPerformFind(.next) && table.numberOfRows == 0 }
        try expect(editor.string == "cat dog\ndog", "replace all applies only retained matches")
        undo.undo()
        try expect(editor.string == "cat dog\ncat", "one Undo restores Replace All")
        undo.undo()
        try expect(editor.string == "cat cat\ncat", "a second Undo restores Replace Selected")
        try await waitUntil("matches restored by undo; text=\(editor.string)") { table.numberOfRows == 2 }

        let menu = try sidebarMenu(in: window).menu
        let refreshIndex = menu.indexOfItem(withTitle: "Refresh Search")
        try expect(refreshIndex >= 0, "Refresh Search is in the sidebar menu")
        menu.performActionForItem(at: refreshIndex)
        try await waitUntil("dismissed match restored by the Refresh Search menu item") { table.numberOfRows == 3 }
        document.performFind(.toggleSidebar)
        try expect(window.firstResponder === editor, "hiding Find restores editor focus")
        document.performFind(.next)
        try expect(editor.string == "cat cat\ncat", "finding with the sidebar hidden preserves text")
        try await checkQueryFocusAndUndo(in: app.makeDocument())
        try await checkDismissalDuringDisjointEdits(in: app.makeDocument())
        try await checkReturnNavigation(in: app.makeDocument())
        try await checkResumingResult(in: app)
        try await checkRenderedHighlights(in: app.makeDocument())
        try await checkSidebarLayout(in: app.makeDocument())
        try checkImmediateSidebarToggles(in: app.makeDocument())
        try await checkSidebarModes(in: app)
        try await checkWindowSession(in: app)
        try expect(NSApplication.shared.activationPolicy() == .prohibited &&
                   !NSApplication.shared.isActive && !window.isVisible, "Find stays in the isolated hidden window")
    }

    private static func checkBufferFind(in app: Edit, capture: (NSWindow) throws -> Void) async throws {
        let document = app.makeDocument()
        let window = document.window
        let editor = document.editor
        defer { window.close() }
        let source = "cat CAT scatter cat.\nfirst\nsecond"
        editor.string = source
        let first = NSRange(location: 0, length: 3)
        editor.setSelectedRange(first)
        window.makeFirstResponder(editor)
        window.layoutIfNeeded()
        let scroll = document.scrollView
        let viewport = scroll.visibleContentOrigin
        let editorFrame = scroll.convert(scroll.bounds, to: nil)
        let menu = try require(NSApp.mainMenu?.items.compactMap(\.submenu).first {
            $0.item(withTitle: "Find…") != nil
        }, "Edit menu")
        func event(_ key: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: key), "native Find key event")
        }
        let commandF = try event(3, "f", .command)
        func openFind() throws {
            try expect(menu.performKeyEquivalent(with: commandF), "the Edit menu handles Command-F")
        }
        func button(_ label: String) throws -> NSButton {
            try require(descendant(of: window.contentView, type: NSButton.self) {
                $0.toolTip == label && !$0.isHiddenOrHasHiddenAncestor
            }, label)
        }
        func status(_ value: String) -> Bool {
            descendant(of: window.contentView, type: NSTextField.self) {
                $0.stringValue == value && !$0.isHiddenOrHasHiddenAncestor
            } != nil
        }
        func shortcut(_ key: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags) throws {
            try expect(app.routeWindowEvent(event(key, text, modifiers)) == nil, "Find consumes \(modifiers) \(key)")
        }

        try openFind()
        let field = try require(descendant(of: window.contentView, type: NSSearchField.self) {
            $0.currentEditor() === window.firstResponder
        }, "Command-F focuses the native search field")
        let input = try require(field.currentEditor() as? NSTextView, "in-buffer Find editor")
        try expect(field.placeholderString == "Find in Current Buffer" && input.string == "cat" && input.selectedRange() == first,
                   "Command-F seeds a single-line selection and selects the whole query")
        window.layoutIfNeeded()
        try expect(!document.isSidebarVisible && scroll.visibleContentOrigin == viewport &&
                   scroll.convert(scroll.bounds, to: nil) == editorFrame && editor.selectedRange() == first,
                   "opening in-buffer Find keeps the editor position, size, and selection")
        let undo = try require(input.undoManager, "the overlay has query Undo")
        try expect(undo !== editor.undoManager, "the overlay owns its query Undo history")
        try await waitUntil("initial active match and count") { status("1 of 3") }
        let jujutsu = try event(5, "G", [.command, .shift])
        try expect(app.routeWindowEvent(jujutsu) != nil && !menu.performKeyEquivalent(with: jujutsu) &&
                   editor.selectedRange() == first && status("1 of 3"),
                   "leave Shift-Command-G to Jujutsu even with an active search")
        let controls = try ["Match Case", "Whole Word", "Regular Expression", "Previous Match", "Next Match",
                            "Open in Sidebar", "Close Find"].map { try button($0) }
        func frames() -> [NSRect] {
            window.layoutIfNeeded()
            return ([field] + controls).map { $0.convert($0.bounds, to: nil) }
        }
        let initial = frames()
        let lowerRow = initial.dropFirst()
        try expect(lowerRow.allSatisfy {
            $0.maxY <= initial[0].minY && abs($0.midY - initial[1].midY) <= 1 &&
                $0.minX >= initial[0].minX && $0.maxX <= initial[0].maxX
        }, "all seven buttons share the row below the full-width search field")
        let highlights = document.resultDecorations.visibleHighlightsForCheck
        let originalTitle = window.title
        let (updates, resume) = AsyncStream<Void>.makeStream()
        var held = false
        document.beforePublishingBufferFindForCheck = {
            held = true
            for await _ in updates { break }
        }
        defer { resume.finish(); document.beforePublishingBufferFindForCheck = nil }
        input.keyDown(with: try event(7, "x"))
        try await waitUntil("hold the typed query") { held }
        try expect(status("1 of 3") && !highlights.isEmpty && document.resultDecorations.visibleHighlightsForCheck == highlights &&
                   frames() == initial && window.title == originalTitle,
                   "typing retains the last complete count, highlights and control positions until publication")
        resume.finish()
        document.beforePublishingBufferFindForCheck = nil
        try await waitUntil("publish no matches") { status("No results") }
        try expect(frames() == initial && document.resultDecorations.visibleHighlightsForCheck.isEmpty &&
                   window.title == originalTitle, "the first no-results frame updates highlights without moving controls")

        let (slow, finish) = AsyncStream<Void>.makeStream()
        document.beforePublishingBufferFindForCheck = { for await _ in slow { break } }
        defer { finish.finish() }
        input.insertText(String(repeating: "s", count: 80), replacementRange: input.selectedRange())
        try expect(status("No results") && frames() == initial, "a longer miss never flashes Searching or resizes Find")
        try await waitUntil("show pending feedback for a slow query") { status("Searching…") }
        try expect(frames() == initial, "pending feedback keeps the same field and button positions")
        finish.finish()
        document.beforePublishingBufferFindForCheck = nil
        try await waitUntil("finish the slow miss") { status("No results") }
        try shortcut(36, "\r", .control)
        try expect(input.string.hasSuffix("\n") && field.stringValue == input.string && frames() == initial,
                   "Control-Return inserts a line break without growing Find")
        input.replaceAllTextUndoably(with: "first\nsecond")
        try await waitUntil("match a multiline query") { status("1 of 1") }
        try expect(frames() == initial && editor.selectedRange() == (source as NSString).range(of: "first\nsecond"),
                   "multiline text scrolls inside the same field")
        input.replaceAllTextUndoably(with: "cat")
        try await waitUntil("restore the initial matches") { status("1 of 3") }
        input.setSelectedRange(NSRange(location: 2, length: 0))
        try openFind()
        try expect(window.firstResponder === input && input.selectedRange() == first,
                   "repeated Command-F reselects the full query")

        try button("Match Case").performClick(nil)
        try await waitUntil("case-insensitive substring count") { status("1 of 4") }
        try shortcut(13, "w", [.command, .option])
        try await waitUntil("whole-word, case-insensitive count") { status("1 of 3") }
        let uppercase = (source as NSString).range(of: "CAT")
        let last = (source as NSString).range(of: "cat.")
        let third = NSRange(location: last.location, length: 3)
        try shortcut(36, "\r", .shift)
        try expect(editor.selectedRange() == third, "Shift-Return wraps to the last match")
        input.keyDown(with: try event(36, "\r"))
        try expect(editor.selectedRange() == first && window.firstResponder === input,
                   "Return wraps and keeps focus in the query")
        input.keyDown(with: try event(36, "\r"))
        try expect(editor.selectedRange() == uppercase, "Return advances to the next whole-word match")
        try shortcut(36, "\r", .option)
        try expect(window.firstResponder === editor && editor.selectedRange() == uppercase &&
                   Set(editor.caretSelections) == Set([first, uppercase, third]) && !field.isHiddenOrHasHiddenAncestor,
                   "Option-Return selects all exact matches, keeps the primary match, and leaves Find visible")
        try shortcut(53, "\u{1b}", [])
        try expect(field.isHiddenOrHasHiddenAncestor && window.firstResponder === editor &&
                   editor.caretSelections.count == 3 && editor.string == source,
                   "Escape dismisses Find and preserves the multicursor selections")
        document.performFind(.next)
        try expect(editor.selectedRange() == third, "Find Next still uses the last in-buffer query")

        let second = (source as NSString).range(of: "second")
        editor.setCaretSelections([NSRange(location: second.location + 2, length: 0)])
        // Synthetic commands can share an AppKit event group with the preceding typing.
        undo.removeAllActions()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        try openFind()
        undo.endUndoGrouping()
        undo.groupsByEvent = true
        try expect(input.string == "second" && input.selectedRange() == NSRange(location: 0, length: 6),
                   "Command-F seeds the word under the caret")
        undo.undo()
        try expect(input.string == "cat" && field.stringValue == "cat" && editor.string == source,
                   "Undo after reopening restores the previous query without editing the document")
        undo.redo()
        try expect(input.string == "second", "Redo restores the seeded query")
        window.makeFirstResponder(editor)
        editor.setCaretSelections([(source as NSString).range(of: "first\nsecond")])
        try openFind()
        try expect(input.string == "second" && input.selectedRange() == NSRange(location: 0, length: 6),
                   "a multiline selection keeps the remembered query selected")
        try shortcut(15, "r", [.command, .option])
        window.makeFirstResponder(editor)
        editor.setCaretSelections([last])
        try openFind()
        try expect(input.string == #"cat\."# && input.selectedRange() == NSRange(location: 0, length: 5),
                   "regex seeding escapes a literal selection and selects the entire escaped query")
        input.replaceAllTextUndoably(with: "[")
        try await waitUntil("invalid in-buffer regex") { status("Invalid regex") }
        try expect(frames() == initial, "an invalid regex leaves both rows in place")
        input.replaceAllTextUndoably(with: "cat")
        try await waitUntil("current query supersedes the invalid regex") { status("3 of 3") }
        window.layoutIfNeeded()
        try capture(window)

        let normalSize = window.frame.size
        window.setContentSize(NSSize(width: 295, height: 385))
        window.layoutIfNeeded()
        let content = document.editorContentView
        try expect(([field] + controls).allSatisfy {
            !$0.isHiddenOrHasHiddenAncestor && !$0.bounds.isEmpty && content.bounds.contains($0.convert($0.bounds, to: content))
        },
                   "every Find control stays inside a narrow editor pane")
        window.setFrame(NSRect(origin: window.frame.origin, size: normalSize), display: false)

        let transition = FileManager.default.temporaryDirectory.appending(path: "buffer-find-\(UUID()).txt")
        try Data("different file\n".utf8).write(to: transition)
        defer { try? FileManager.default.removeItem(at: transition) }
        let (pending, release) = AsyncStream<Void>.makeStream()
        var staged = false
        document.beforeInstallFileForCheck = { file in
            guard file.url == FileBuffer.canonicalURL(transition) else { return }
            staged = true
            for await _ in pending { break }
        }
        let title = window.title
        let opening = Task { try await app.openFile(transition, in: document) }
        defer {
            document.beforeInstallFileForCheck = nil
            release.finish()
            opening.cancel()
        }
        try await waitUntil("hold an incoming text buffer") { staged }
        try expect(window.title == title && editor.string == source && status("3 of 3"),
                   "outgoing text, title, and match count stay together while opening")
        release.finish()
        _ = try await opening.value
        document.beforeInstallFileForCheck = nil
        try expect(window.title == transition.lastPathComponent && editor.string == "different file\n" && !status("3 of 3"),
                   "the first incoming frame pairs the new text and title and drops the old matches")
        try await waitUntil("the incoming buffer has its own match count") { status("No results") }

        let folder = FileManager.default.temporaryDirectory.appending(path: "buffer-find-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        document.setFolder(folder)
        document.performFind(.findWorkspace)
        try expect(document.findScope == .workspace && document.isSearchSidebarVisible, "workspace Search is already open")
        try openFind()
        try expect(document.findScope == .workspace && window.firstResponder === input && input.string == "cat",
                   "Command-F leaves existing Workspace scope and layout in place")
        try button("Open in Sidebar").performClick(nil)
        let sidebarInput = try require(window.firstResponder as? FindFieldTextView, "handoff focuses sidebar Find")
        try expect(field.isHiddenOrHasHiddenAncestor && sidebarInput !== input &&
                   document.findScope == .buffer && sidebarInput.string == "cat" &&
                   sidebarInput.selectedRange() == first &&
                   document.findSettings.options == FindOptions(caseSensitive: false, wholeWord: true, regularExpression: true),
                   "Open in Sidebar hands off the whole query and all three options to Current Buffer")
        document.performFind(.replace)
        try expect((window.firstResponder as? FindFieldTextView)?.placeholder == "Replace" && document.isSearchSidebarVisible,
                   "Replace opens in the sidebar")
    }

    private static func checkObscuredMatch(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        defer { window.close() }
        window.setContentSize(NSSize(width: 820, height: 420))
        let match = "needle"
        let indent = String(repeating: " ", count: 85)
        let rows = 31
        editor.string = match + String(repeating: "\n" + indent + match, count: rows - 1)
        let first = NSRange(location: 0, length: match.utf16.count)
        let second = NSRange(location: first.upperBound + 1 + indent.utf16.count, length: first.length)
        let third = NSRange(location: second.upperBound + 1 + indent.utf16.count, length: first.length)
        editor.setSelectedRange(first)
        window.makeFirstResponder(editor)
        document.performFind(.find)
        try await waitUntil("publish matches before navigating under the Find bar") {
            descendant(of: window.contentView, type: NSTextField.self) { $0.stringValue == "1 of \(rows)" } != nil
        }
        let input = window.firstResponder
        let field = try require(descendant(of: window.contentView, type: NSSearchField.self) {
            $0.currentEditor() === input
        }, "locate the focused Find field")
        var ancestor: NSView? = field
        while ancestor != nil && !(ancestor is NSGlassEffectView) { ancestor = ancestor?.superview }
        let bar = try require(ancestor, "locate the floating Find bar")
        func frame(_ range: NSRange) -> NSRect {
            window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil))
        }
        func barFrame() -> NSRect { bar.convert(bar.bounds, to: nil) }
        window.layoutIfNeeded()
        let initial = barFrame()
        try expect(initial.intersects(frame(second)), "the second match lies under the initial Find bar")
        document.performFind(.next)
        let moved = barFrame()
        try expect(editor.selectedRange() == second && !moved.intersects(frame(second)) && moved != initial,
                   "the next match is exposed on the first frame")
        document.performFind(.next)
        try expect(editor.selectedRange() == third && barFrame() == moved && !moved.intersects(frame(third)),
                   "consecutive exposed matches keep the controls stationary")
        document.performFind(.previous)
        try expect(editor.selectedRange() == second && !barFrame().intersects(frame(second)) && window.firstResponder === input,
                   "backward navigation leaves the match visible and keyboard focus in Find")
        for _ in 2..<rows {
            document.performFind(.next)
            try expect(!barFrame().intersects(frame(editor.selectedRange())), "keep the active match exposed on every row")
            if barFrame() == initial { break }
        }
        try expect(barFrame() == initial, "move Find back to its top corner when a match reaches the bottom corner")
    }

    private static func checkQueryFocusAndUndo(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        defer { window.close() }
        editor.string = "cat cat dog. dog?"
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let menu = try require(NSApp.mainMenu?.items.compactMap(\.submenu).first {
            $0.item(withTitle: "Find in Sidebar") != nil
        }, "the Edit menu")
        let index = menu.indexOfItem(withTitle: "Find in Sidebar")
        try expect(index >= 0, "Find in Sidebar is available in the Edit menu")
        func pressFind() throws { menu.performActionForItem(at: index) }

        try pressFind()
        let find = try require(window.firstResponder as? FindFieldTextView, "Find in Sidebar focuses the query field")
        let table = try require(descendant(of: window.contentView, type: SidebarActionResultTable.self), "query results")
        let undo = try require(find.undoManager, "the query has its own Undo history")
        try expect(undo !== editor.undoManager, "query Undo is independent of document Undo")
        // Synthetic key and menu dispatch do not always create separate AppKit event groups.
        undo.groupsByEvent = false
        func editQuery(_ action: () throws -> Void) rethrows {
            undo.beginUndoGrouping()
            defer {
                find.breakUndoCoalescing()
                undo.endUndoGrouping()
            }
            try action()
        }
        editQuery { find.insertText("cat", replacementRange: find.selectedRange()) }
        try await waitUntil("the typed query finds both cats") { table.numberOfRows == 2 }
        window.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try pressFind()
        try expect(window.firstResponder === find && find.selectedRange() == NSRange(location: 0, length: 3),
                   "Find in Sidebar focuses and selects the whole existing query from the results")
        find.setSelectedRange(NSRange(location: 2, length: 0))
        try pressFind()
        try expect(window.firstResponder === find && find.selectedRange() == NSRange(location: 0, length: 3),
                   "repeating Find in Sidebar stays in Find and selects all again")

        document.performFind(.toggleRegex)
        window.makeFirstResponder(editor)
        let selection = (editor.string as NSString).range(of: "dog.")
        editor.setSelectedRange(selection)
        try editQuery { try pressFind() }
        try expect(window.firstResponder === find && find.string == #"dog\."# &&
                   find.selectedRange() == NSRange(location: 0, length: 5) && editor.selectedRange() == selection,
                   "Find in Sidebar seeds and selects the literal editor selection in regex mode")
        try await waitUntil("the literal selection finds only dog with a period") { table.numberOfRows == 1 }
        document.performFind(.toggleSidebar)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try pressFind()
        try expect(window.firstResponder === find && find.string == #"dog\."#, "Find retains its query after hiding")
        try expect(find.tryToPerform(Selector(("undo:")), with: nil) && find.string == "cat" &&
                   document.findSettings.query == "cat" && editor.string == "cat cat dog. dog?",
                   "Undo after reopening restores the previous search without editing the document")
        try await waitUntil("Undo refreshes the results for the restored query") { table.numberOfRows == 2 }
        try expect(find.tryToPerform(Selector(("redo:")), with: nil) && find.string == #"dog\."#,
                   "Redo restores the query seeded from the selection")
        try pressFind()
        editQuery { find.insertText("missing", replacementRange: find.selectedRange()) }
        try await waitUntil("typing replaces the selected query") { table.numberOfRows == 0 }
        try expect(find.tryToPerform(Selector(("undo:")), with: nil) && find.string == #"dog\."#,
                   "Undo restores a query overwritten by typing")

        document.performFind(.replace)
        let replace = try require(window.firstResponder as? FindFieldTextView, "Replace has a separate field")
        let replaceUndo = try require(replace.undoManager, "Replace has its own Undo history")
        replaceUndo.groupsByEvent = false
        func typeReplacement(_ value: String) {
            replaceUndo.beginUndoGrouping()
            replace.insertText(value, replacementRange: replace.selectedRange())
            replace.breakUndoCoalescing()
            replaceUndo.endUndoGrouping()
        }
        typeReplacement("first")
        try pressFind()
        try expect(window.firstResponder === find, "Find in Sidebar moves focus from Replace to Find")
        document.performFind(.replace)
        typeReplacement("second")
        try expect(replace.tryToPerform(Selector(("undo:")), with: nil) && replace.string == "first" && find.string == #"dog\."#,
                   "Replace keeps its own edits and Undo after losing focus")
    }

    private static func checkDismissalDuringDisjointEdits(in document: DocumentWindow) async throws {
        let editor = document.editor
        defer { document.window.close() }
        editor.string = "cat cat cat"
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        document.performFind(.findInSidebar)
        let table = try require(descendant(of: document.window.contentView, type: SidebarActionResultTable.self), "find the results")
        try await waitUntil("three initial matches") { table.numberOfRows == 3 }
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        document.performFind(.dismissSelected)

        let undo = try require(editor.undoManager, "find the document undo manager")
        undo.removeAllActions()
        undo.groupsByEvent = false
        let edits = [EditorTextEdit(range: NSRange(location: 0, length: 0), text: "!"),
                     EditorTextEdit(range: NSRange(location: 11, length: 0), text: "!")]
        try expect(editor.applyMultiEdits(edits, selections: [NSRange(location: 13, length: 0)]), "apply two disjoint insertions")
        try await waitUntil("keep the middle match dismissed after the edits") { document.canPerformFind(.next) && table.numberOfRows == 2 }
        try expect(editor.string == "!cat cat cat!" && undo.canUndo, "register one undo for the transaction")
        undo.undo()
        try await waitUntil("keep the middle match dismissed after undo") { document.canPerformFind(.next) && table.numberOfRows == 2 }
        try expect(editor.string == "cat cat cat", "undo both insertions together")
    }

    private static func checkWindowSession(in app: Edit) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "find-session-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Sample.txt")
        try Data("alpha ALPHA\nBeta Bota\n".utf8).write(to: file)
        let first = app.makeDocument()
        let second = app.makeDocument()
        let untouched = app.makeDocument()

        func type(_ value: String, command: FindCommand, in document: DocumentWindow) throws {
            document.performFind(command)
            let field = try require(document.window.firstResponder as? FindFieldTextView, "search session input")
            field.insertText(value, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        }

        func setWidth(_ width: CGFloat, in document: DocumentWindow) throws {
            let split = try require(document.window.contentViewController as? NSSplitViewController, "search session split view")
            split.splitView.setPosition(width, ofDividerAt: 0)
            document.window.layoutIfNeeded()
        }

        _ = try await app.openFile(file, in: first)
        _ = try await app.openFile(file, in: second)
        try type("alpha", command: .findInSidebar, in: first)
        first.performFind(.toggleCase)
        try type("first replacement", command: .replace, in: first)
        try setWidth(240, in: first)
        try type("B.ta", command: .findInSidebar, in: second)
        second.performFind(.toggleRegex)
        try type("second replacement", command: .replace, in: second)
        second.performFind(.toggleReplace)
        try setWidth(325, in: second)
        second.performFind(.toggleSidebar)

        let all = app.sessionSnapshot()
        let snapshot = EditorSession(documents: Array(all.documents.suffix(3)), activeIndex: 0, lastWindow: nil)
        let store = SessionStore(url: directory.appending(path: "session.json"))
        try store.write(snapshot)
        var saved = try require(try store.read(), "read back window search sessions")
        let firstSettings = try require(saved.documents[0].findSettings, "snapshot of first window's search")
        let secondSettings = try require(saved.documents[1].findSettings, "snapshot of second window's search")
        try expect(firstSettings.query == "alpha" && secondSettings.query == "B.ta" && saved.documents[2].findSettings == nil,
                   "search state is saved per window even for two views of the same file")
        try expect(firstSettings.width != secondSettings.width, "the windows keep independent sidebar widths")
        try expect(saved.documents.map(\.sidebarMode) == [.search, .search, nil],
                   "persist Search as a chosen mode and omit the mode for an unused sidebar")
        saved.documents[1].sidebarMode = nil // A legacy session saved Search settings without its mode.

        [first, second, untouched].forEach { $0.window.close() }
        let placeholder = app.makeDocument()
        await app.restore(saved, reusing: placeholder)
        let restored = Array(app.documents.suffix(3))
        defer { restored.forEach { $0.window.close() } }
        try expect(restored.first === placeholder, "restoring search keeps the associated editor windows")
        try expect(restored[0].sessionDocument().findSettings == firstSettings &&
                   restored[1].sessionDocument().findSettings == secondSettings,
                   "each window restores its own replacement, options, width, and visibility")

        let firstTable = try require(descendant(of: restored[0].window.contentView, type: SidebarActionResultTable.self),
                                     "the first sidebar reopens visibly")
        try await waitUntil("the first window reruns its case-insensitive query") { firstTable.numberOfRows == 2 }
        let split = restored[1].window.contentViewController as? NSSplitViewController
        try expect(!restored[1].isSidebarVisible && split?.splitViewItems.first?.isCollapsed == true &&
                   restored[1].canPerformFind(.next),
                   "the second sidebar stays hidden and still has its own query")
        restored[1].performFind(.toggleSidebar)
        try expect(restored[1].isSidebarVisible && restored[1].sidebarMode == .search,
                   "Command-B restores a legacy Search sidebar")
        restored[1].performFind(.findInSidebar)
        let secondField = try require(restored[1].window.firstResponder as? FindFieldTextView, "the restored second query field")
        let secondTable = try require(descendant(of: restored[1].window.contentView, type: SidebarActionResultTable.self),
                                      "the second sidebar opens on demand")
        try expect(secondField.string == "B.ta", "opening hidden Find preserves its saved query")
        try await waitUntil("the second window reruns its regex") { secondTable.numberOfRows == 2 }

        let fresh = app.makeDocument()
        defer { fresh.window.close() }
        for document in [restored[2], fresh] {
            try expect(!document.isSidebarVisible && document.sessionDocument().sidebarMode == nil,
                       "an unused sidebar stays hidden and has no remembered mode")
            document.performFind(.toggleSidebar)
            let picker = try sidebarMenu(in: document.window, showsTitle: true)
            try expect(document.isSidebarVisible && document.worktreeSidebar != nil &&
                       picker.modePicker?.selectedItem?.title == "Worktree",
                       "Command-B shows Worktree when a folderless window has no saved sidebar mode")
            document.performFind(.findInSidebar)
            let field = try require(document.window.firstResponder as? FindFieldTextView, "empty search field")
            try expect(field.string.isEmpty, "windows without saved search state start with an empty query")
        }
    }

    private static func checkReturnNavigation(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        editor.string = "cat cat\ncat"
        document.performFind(.findInSidebar)
        let find = try require(window.firstResponder as? FindFieldTextView, "Return check Find field")
        let table = try require(descendant(of: window.contentView, type: SidebarActionResultTable.self), "Return check results")
        let pressReturn = try require(
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: "\r",
                             charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
            "plain Return key event"
        )

        find.keyDown(with: pressReturn)
        try expect(window.firstResponder === find, "Find keeps focus when there are no matches")
        find.insertText("cat", replacementRange: NSRange(location: 0, length: 0))
        find.keyDown(with: pressReturn)
        try await waitUntil("Return focuses the first result when the pending search completes") {
            window.firstResponder === table && table.selectedRow == 0
        }
        table.keyDown(with: pressReturn)
        try expect(window.firstResponder === editor && editor.selectedRange() == NSRange(location: 3, length: 0) &&
                   editor.string == "cat cat\ncat", "Return in a search result focuses the editor after the match")

        document.performFind(.replace)
        let replace = try require(window.firstResponder as? FindFieldTextView, "Return check Replace field")
        replace.insertText("dog", replacementRange: NSRange(location: 0, length: 0))
        window.makeFirstResponder(find)
        find.keyDown(with: pressReturn)
        try expect(window.firstResponder === replace, "Return in Find moves to Replace when it is open")
        replace.keyDown(with: pressReturn)
        try expect(window.firstResponder === table && table.selectedRow == 0, "Return in Replace focuses the first result")
        table.keyDown(with: pressReturn)
        try await waitUntil("Return on a result applies one replacement and advances") {
            editor.string == "dog cat\ncat" && table.numberOfRows == 2 && window.firstResponder === table &&
                table.selectedRow == 0
        }

        window.makeFirstResponder(find)
        find.insertText("missing", replacementRange: NSRange(location: 0, length: find.string.utf16.count))
        find.keyDown(with: pressReturn)
        try expect(window.firstResponder === replace, "Return in Find moves to Replace with no results")
        replace.keyDown(with: pressReturn)
        try await waitUntil("the unmatched query finishes without moving focus out of Replace") {
            table.numberOfRows == 0 && window.firstResponder === replace
        }

        document.performFind(.toggleReplace)
        find.insertText("cat", replacementRange: NSRange(location: 0, length: find.string.utf16.count))
        find.keyDown(with: pressReturn)
        document.performFind(.findInSidebar)
        try await waitUntil("Find in Sidebar keeps Find focused instead of yielding to a pending result") {
            table.numberOfRows == 2 && window.firstResponder === find && document.isSidebarVisible
        }
    }

    private static func checkResumingResult(in app: Edit) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "find-result-focus-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appending(path: "First.txt")
        let second = directory.appending(path: "Second.txt")
        try Data("cat one\ncat two\ncat three\ncat four\n".utf8).write(to: first)
        try Data("cat other\ncat last\n".utf8).write(to: second)
        let document = app.makeDocument()
        defer { document.window.close() }
        let window = document.window
        let editor = document.editor
        _ = try await app.openFile(first, in: document)
        document.performFind(.findInSidebar)
        let field = try require(window.firstResponder as? FindFieldTextView, "Find starts in its query field")
        let table = try require(descendant(of: window.contentView, type: SidebarActionResultTable.self), "Find result focus table")
        func key(_ characters: String, code: UInt16) throws -> NSEvent {
            try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                        "Find keyboard event")
        }

        let enter = try key("\r", code: 36)
        let down = try key("\u{F701}", code: 125)
        let space = try key(" ", code: 49)
        func caretAfter(_ match: String) -> NSRange {
            NSRange(location: (editor.string as NSString).range(of: match).location + 3, length: 0)
        }

        field.insertText("cat", replacementRange: NSRange(location: 0, length: 0))
        field.keyDown(with: enter)
        try await waitUntil("Return focuses the first result") { window.firstResponder === table && table.selectedRow == 0 }
        table.keyDown(with: down)
        try expect(table.selectedRow == 1, "Down selects the second match")
        table.keyDown(with: space)
        try expect(window.firstResponder === editor && editor.selectedRange() == caretAfter("cat two"),
                   "Space opens the selected match after its text")
        document.performFind(.findInSidebar)
        try expect(window.firstResponder === field && table.selectedRow == 1 && field.string == "cat",
                   "Find in Sidebar focuses the query without clearing the active match after Space")

        window.makeFirstResponder(table)
        table.keyDown(with: enter)
        try expect(window.firstResponder === editor && editor.selectedRange() == caretAfter("cat two"),
                   "Return opens the same selected match")
        editor.insertText("cat zero\n", replacementRange: NSRange(location: 0, length: 0))
        document.performFind(.findInSidebar)
        try await waitUntil("the active result follows an earlier insertion without stealing Find focus") {
            table.numberOfRows == 5 && window.firstResponder === field && table.selectedRow == 2
        }
        window.makeFirstResponder(table)
        table.keyDown(with: enter)
        try expect(editor.selectedRange() == caretAfter("cat two"), "the resumed row still points to the original match")

        let removedMatch = (editor.string as NSString).range(of: "cat two")
        editor.insertText("gone two", replacementRange: removedMatch)
        document.performFind(.findInSidebar)
        try await waitUntil("the next surviving match becomes active without stealing Find focus") {
            table.numberOfRows == 4 && window.firstResponder === field && table.selectedRow == 2
        }
        window.makeFirstResponder(table)
        table.keyDown(with: enter)
        try expect(editor.selectedRange() == caretAfter("cat three"), "the next row opens the following match")

        _ = try await app.openFile(second, in: document)
        document.performFind(.findInSidebar)
        try await waitUntil("Find in Sidebar on another file starts at its query field") {
            table.numberOfRows == 2 && window.firstResponder === field && table.selectedRow == -1
        }
        field.keyDown(with: enter)
        try expect(window.firstResponder === table && table.selectedRow == 0, "the query can focus a result in the new file")
        table.keyDown(with: down)
        document.performFind(.toggleReplace)
        table.keyDown(with: space)
        try expect(window.firstResponder === editor && editor.selectedRange() == caretAfter("cat last") &&
                   editor.string.contains("cat last"), "Space opens a result with Replace visible")
        let lastMatch = (editor.string as NSString).range(of: "cat last")
        editor.insertText("gone last", replacementRange: lastMatch)
        document.performFind(.findInSidebar)
        try await waitUntil("removing the last match wraps to the first remaining result") {
            table.numberOfRows == 1 && window.firstResponder === field && table.selectedRow == 0
        }
        window.makeFirstResponder(table)
        table.keyDown(with: space)
        editor.insertText("no matches", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        document.performFind(.findInSidebar)
        try await waitUntil("an empty result list returns focus to Find") {
            table.numberOfRows == 0 && window.firstResponder === field
        }
    }

    private static func checkWideMatchLayout(in document: DocumentWindow) async throws {
        defer { document.window.close() }
        let editor = document.editor
        let manager = try require(editor.textLayoutManager, "lay out the wide search fixture")
        let unit = "foo\tאבג🧭 xyz "
        let text = String(repeating: unit, count: 512) + "\n" + String(repeating: unit, count: 512)
        let size = unit.utf16.count
        let ranges = (0..<1024).map { NSRange(location: $0 * size + ($0 < 512 ? 0 : 1), length: size - 1) }
        editor.string = text
        document.window.layoutIfNeeded()
        let decorations = document.resultDecorations
        decorations.update(snapshot: text, ranges: ranges, selected: nil, preview: nil)
        for wraps in [false, true] {
            editor.setWordWrap(wraps)
            for index in [15, 760, 2] {
                editor.scrollRangeToVisible(ranges[index])
                manager.textViewportLayoutController.layoutViewport()
                let visible = editor.visibleRect
                let matches = decorations.visibleHighlightsForCheck
                let reference = editor.highlightRects(for: ranges).filter { $0.intersects(visible) }
                try expect(!reference.isEmpty && matches.filter { $0.intersects(visible) } == reference,
                           "keep native search geometry through tabs, bidirectional text and viewport edges")
                if !wraps {
                    try expect(matches.count < ranges.count / 2,
                               "limit wide-line match geometry to the current and prepared drawing area")
                }
            }
            if !wraps {
                let window = document.window
                let scroll = document.scrollView
                let clip = scroll.contentView
                window.setFrameOrigin(NSPoint(x: -12_000, y: -12_000))
                try expect(window.alphaValue == 0 && window.ignoresMouseEvents && !NSApp.isActive, "isolate the live Find scroll")
                window.orderBack(nil)
                window.displayIfNeeded()
                CATransaction.flush()
                let layer = try require(clip.layer, "attach the search viewport backing")
                let row = try require(editor.laidOutLineBounds(at: 0), "locate the search highlight row")
                let y = clip.convert(row, from: editor).minY + 1
                let x = clip.bounds.minX
                let distance = Int32(ceil(max(clip.bounds.width, editor.preparedContentRect.maxX - x) + clip.bounds.width))
                let input = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                                wheel1: 0, wheel2: -distance, wheel3: 0), "make a horizontal wheel event")
                scroll.scrollWheel(with: try require(NSEvent(cgEvent: input), "deliver the horizontal wheel"))
                try await waitUntil("present the horizontal scroll beyond the prepared tiles") {
                    (layer.presentation() ?? layer).bounds.minX >= x + CGFloat(distance) - 1
                }
                // Sample the submitted layer at the new position without asking AppKit for another layout or display.
                let rendered = layer.presentation() ?? layer
                let sample = NSRect(x: rendered.bounds.midX, y: y, width: 120, height: 1)
                let bitmap = try require(clip.bitmapImageRepForCachingDisplay(in: sample), "sample horizontally exposed matches")
                let graphics = try require(NSGraphicsContext(bitmapImageRep: bitmap), "read the first scrolled stripe")
                let context = graphics.cgContext
                context.translateBy(x: -sample.minX, y: sample.maxY)
                context.scaleBy(x: 1, y: -1)
                rendered.render(in: context)
                let hasYellow = (0..<bitmap.pixelsWide).contains { column in
                    guard let color = bitmap.colorAt(x: column, y: 0)?.usingColorSpace(.sRGB) else { return false }
                    return min(color.redComponent, color.greenComponent) > color.blueComponent + 0.12
                }
                window.orderOut(nil)
                try expect(hasYellow, "paint search backgrounds in the first horizontally scrolled frame")
            }
        }
    }

    private static func checkRenderedHighlights(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        let clip = document.scrollView.contentView
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        let text = "use first::Item;\n\nuse second::Item;\n" +
            String(repeating: "fn example() {}\n", count: 70) + "use third::Item;\nuse fourth::Item;\n"
        editor.string = text
        document.setSyntaxLanguage(.rust)
        document.performFind(.findInSidebar)
        let input = try require(window.firstResponder as? FindFieldTextView, "Find input for the render check")
        let table = try require(descendant(of: window.contentView, type: SidebarActionResultTable.self), "render check result table")
        let manager = try require(editor.textLayoutManager, "TextKit 2 for the render check")
        input.insertText("us", replacementRange: NSRange(location: 0, length: 0))
        // Use the backing layer of a non-interactive, transparent window without repainting for the capture.
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try expect(window.isVisible && !NSApp.isActive && window.alphaValue == 0, "quiet search render check")
        try await waitUntil("the Rust sample has syntax colors and search results") {
            var hasSyntax = false
            manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attrs, _ in
                hasSyntax = attrs[.foregroundColor] is NSColor
                return !hasSyntax
            }
            return table.numberOfRows == 4 && hasSyntax
        }

        let words = ["use first", "use second", "use third", "use fourth"]
        func hasPaint(active: Int, other: Int, checkingOutline: Bool = false) -> Bool {
            let bounds = clip.bounds
            guard let layer = clip.layer,
                  let bitmap = clip.bitmapImageRepForCachingDisplay(in: bounds),
                  let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
            let rendered = layer.presentation() ?? layer
            let context = graphics.cgContext
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -rendered.bounds.minX, y: -rendered.bounds.minY)
            rendered.render(in: context)

            func sample(_ index: Int, belowTop: CGFloat) -> NSColor? {
                let offset = (editor.string as NSString).range(of: words[index]).location
                guard offset != NSNotFound else { return nil }
                let range = NSRange(location: offset, length: 2)
                let screenRect = editor.firstRect(forCharacterRange: range, actualRange: nil)
                let rect = clip.convert(window.convertFromScreen(screenRect), from: nil)
                // The middle falls between the two monospaced glyphs, clear of the rounded corners.
                let point = NSPoint(x: rect.midX, y: rect.minY + belowTop)
                guard bounds.contains(point) else { return nil }
                let x = Int((point.x - bounds.minX) * CGFloat(bitmap.pixelsWide) / bounds.width)
                let y = Int((point.y - bounds.minY) * CGFloat(bitmap.pixelsHigh) / bounds.height)
                return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
            }
            guard let current = sample(active, belowTop: 3), let passive = sample(other, belowTop: 3),
                  passive.redComponent - passive.greenComponent < 0.12,
                  passive.redComponent - passive.blueComponent > 0.12 else { return false }
            if checkingOutline {
                guard let edge = sample(active, belowTop: -1.5), let formerEdge = sample(other, belowTop: -1.5) else { return false }
                return edge.redComponent - edge.blueComponent > 0.30 &&
                    abs(edge.greenComponent - current.greenComponent) > 0.18 &&
                    abs(formerEdge.redComponent - formerEdge.blueComponent) < 0.12
            }
            return current.redComponent - current.greenComponent > 0.12
        }

        document.performFind(.next)
        try await waitUntil("the first selected result is orange and the second is yellow") { hasPaint(active: 0, other: 1) }
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await waitUntil("the painted highlight moves to the selected row") { hasPaint(active: 1, other: 0) }

        let first = NSRange(location: 0, length: 2)
        let second = NSRange(location: (text as NSString).range(of: words[1]).location, length: 2)
        window.makeFirstResponder(editor)
        editor.setCaretSelections([first])
        document.performFind(.find)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            try await waitUntil("outline the native in-buffer selection in \(appearance.rawValue)") {
                editor.selectedRange() == first && hasPaint(active: 0, other: 1, checkingOutline: true)
            }
            document.performFind(.next)
            try await waitUntil("move the outline and clear its old edge in \(appearance.rawValue)") {
                editor.selectedRange() == second && hasPaint(active: 1, other: 0, checkingOutline: true)
            }
            document.performFind(.previous)
        }
        document.endBufferFind()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        document.performFind(.previous)
        let viewport = try require(manager.textViewportLayoutController.viewportRange, "visible Rust text")
        manager.invalidateRenderingAttributes(for: viewport)
        manager.textViewportLayoutController.layoutViewport()
        try await waitUntil("the painted highlights survive a reset of TextKit's rendering attributes") {
            hasPaint(active: 0, other: 1)
        }

        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        try await waitUntil("the editor scrolls to and paints the distant result") { hasPaint(active: 2, other: 3) }
        document.performFind(.next)
        try await waitUntil("the painted highlight follows forward navigation") { hasPaint(active: 3, other: 2) }
        document.performFind(.next)
        try await waitUntil("navigation wraps and paints the first result again") { hasPaint(active: 0, other: 1) }

        // Scroll without changing the active match or yielding for another search or layout task.
        for index in [3, 0] {
            let offset = (text as NSString).range(of: words[index]).location
            let match = NSRange(location: offset, length: 2)
            editor.scrollRangeToVisible(match)
            manager.textViewportLayoutController.layoutViewport()
            let rect = try require(editor.highlightRects(for: [match]).first, "lay out the scrolled match")
            let sample = NSRect(x: rect.midX, y: rect.minY + 3, width: 1, height: 1)
            let bitmap = try require(editor.bitmapImageRepForCachingDisplay(in: sample), "capture the scrolled match")
            editor.cacheDisplay(in: sample, to: bitmap)
            let color = try require(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB), "read the match background")
            try expect(color.redComponent - color.blueComponent > 0.12,
                       "paint the match background on the first scroll frame at offset \(offset)")
        }

        var update = AsyncStream<Void>.makeStream()
        var held = 0
        document.beforePublishingBufferFindForCheck = {
            held += 1
            for await _ in update.stream { break }
        }
        defer {
            document.beforePublishingBufferFindForCheck = nil
            update.continuation.finish()
        }
        window.makeFirstResponder(editor)
        let offset = (editor.string as NSString).range(of: words[1]).location
        let insertion = NSRange(location: offset, length: 0)
        editor.setSelectedRange(insertion)
        editor.revealRangeWithLayout(editor.selectedRange())
        let space = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil,
                                                characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
                                                keyCode: 49), "typing in the source editor")
        // Shift the match far enough that its old paint cannot satisfy the pixel probe.
        for _ in 0..<3 { editor.keyDown(with: space) }
        try expect(editor.string == (text as NSString).replacingCharacters(in: insertion, with: "   "),
                   "the spaces are typed before the second match")
        try await waitUntil("hold the updated buffer search") { held == 1 }
        try expect(!document.canPerformFind(.dismissSelected), "pending matches cannot be dismissed")
        try expect(document.resultDecorations.visibleHighlightsForCheck.count == 2,
                   "both visible search highlights survive the edit before search publishes")
        try await waitUntil("paint both matches at their current positions while search is held") {
            hasPaint(active: 0, other: 1)
        }
        update.continuation.finish()
        try await waitUntil("publish current results with the same active and passive highlights") {
            document.canPerformFind(.dismissSelected) && hasPaint(active: 0, other: 1)
        }

        update = AsyncStream<Void>.makeStream()
        let survivingHighlight = Array(document.resultDecorations.visibleHighlightsForCheck.prefix(1))
        let removedMatch = (editor.string as NSString).range(of: "us")
        editor.setSelectedRange(removedMatch)
        editor.insertText("xx", replacementRange: editor.selectedRange())
        try await waitUntil("hold the search after removing the active match") { held == 2 }
        try expect(document.resultDecorations.visibleHighlightsForCheck == survivingHighlight,
                   "clear the edited match and keep the untouched match while search is held")
        try await waitUntil("expire the provisional highlights while search remains held") {
            document.resultDecorations.visibleHighlightsForCheck.isEmpty
        }
        update.continuation.finish()
        try await waitUntil("select the surviving match when a slow search completes") {
            table.numberOfRows == 3 && table.selectedRow == 0 && document.canPerformFind(.dismissSelected) &&
                document.resultDecorations.visibleHighlightsForCheck == survivingHighlight
        }
    }

    private static func checkSidebarLayout(in document: DocumentWindow) async throws {
        let window = document.window
        let editor = document.editor
        let scroll = document.scrollView
        let clip = scroll.contentView
        let lines = (0..<100).map { index in
            "checksum = \"" + String(index) + String(repeating: "abcdef0123456789", count: 12) + "\""
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Search layout.toml")
        let text = lines.joined(separator: "\n")
        try Data(text.utf8).write(to: url)
        document.load(try FileBuffer.read(url))
        let caret = NSRange(location: lines[0].utf16.count, length: 0)
        editor.setSelectedRange(caret)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let documentToolbar = try require(window.toolbar, "document toolbar")
        try expect(documentToolbar.displayMode == .iconOnly && !documentToolbar.allowsDisplayModeCustomization,
                   "the document toolbar uses fixed icon display")
        let titlebarBottom = window.contentLayoutRect.maxY
        let titlebarInset = scroll.contentInsets.top
        let initialFrame = scroll.convert(scroll.bounds, to: nil)
        try expect(window.styleMask.contains(.fullSizeContentView) && window.toolbar?.isVisible == true &&
                   window.titlebarAppearsTransparent && document.titleBar.row.window === window && scroll.automaticallyAdjustsContentInsets &&
                   initialFrame.maxY > titlebarBottom && titlebarInset > 0,
                   "the native titlebar overlaps the editor's scroll view before Search opens")
        func firstLineFrame() -> NSRect {
            let bounds = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
            return window.convertFromScreen(bounds)
        }
        let firstAtTop = firstLineFrame()
        try expect(firstAtTop.height > 0 && firstAtTop.maxY <= titlebarBottom,
                   "the system inset keeps the first line below the titlebar at the top")
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let firstUnderTitlebar = firstLineFrame()
        try expect(firstUnderTitlebar.height > 0 && firstUnderTitlebar.minY >= titlebarBottom &&
                   firstUnderTitlebar.maxY <= initialFrame.maxY,
                   "the first line scrolls up under the native titlebar")
        editor.scrollRangeToVisible(NSRange(location: editor.string.utf16.count - 1, length: 1))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        clip.scroll(to: NSPoint(x: 0, y: 40))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        document.scrollView.reflectScrolledClipView(clip)
        let origin = scroll.visibleContentOrigin
        document.performFind(.findInSidebar)
        try await Task.sleep(for: .milliseconds(30))
        let openedOrigin = scroll.visibleContentOrigin
        try expect(abs(openedOrigin.x - origin.x) < 1 && abs(openedOrigin.y - origin.y) < 1,
                   "opening the sidebar preserves editor scroll position (\(origin) to \(openedOrigin))")
        try expect(editor.selectedRange() == caret, "sidebar layout preserves the editor selection")

        let split = try require(window.contentViewController as? NSSplitViewController, "Find uses a native split view")
        let sidebar = split.splitViewItems[0].viewController.view
        let sidebarFrame = sidebar.convert(sidebar.bounds, to: nil)
        try expect(sidebarFrame.maxY > window.contentLayoutRect.maxY && sidebarFrame.minY <= window.contentLayoutRect.minY,
                   "sidebar spans the window including titlebar (\(sidebarFrame), content \(window.contentLayoutRect))")
        let editorFrame = scroll.convert(scroll.bounds, to: nil)
        try expect(editorFrame.maxY > window.contentLayoutRect.maxY && abs(editorFrame.maxY - sidebarFrame.maxY) < 1 &&
                   abs(scroll.contentInsets.top - titlebarInset) < 1,
                   "the editor still scrolls under the same titlebar when the sidebar opens")
        try expect(abs(editorFrame.minX - initialFrame.minX) < 1 && scroll.contentInsets.left > 0 &&
                   abs(editorFrame.minX + scroll.contentInsets.left - sidebarFrame.maxX) < 2,
                   "the full-width editor is inset only at the native sidebar's exposed edge")
        let sampleLocation = (text as NSString).range(of: lines[6]).location
        func sampleFrame() -> NSRect {
            let screen = editor.firstRect(forCharacterRange: NSRange(location: sampleLocation, length: 1), actualRange: nil)
            return window.convertFromScreen(screen)
        }
        let glyphAtRest = sampleFrame()
        try expect(glyphAtRest.height > 0 && glyphAtRest.minX >= sidebarFrame.maxX,
                   "the first column stays clear of the sidebar at the leftmost scroll position")
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 140, y: origin.y))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let glyphBehindSidebar = sampleFrame()
        try expect(glyphBehindSidebar.height > 0 && glyphBehindSidebar.minX > sidebarFrame.minX &&
                   glyphBehindSidebar.maxX < sidebarFrame.maxX && abs(glyphAtRest.minX - glyphBehindSidebar.minX - 140) < 2,
                   "horizontal scrolling carries the same text underneath the sidebar")
        let scroller = try require(scroll.horizontalScroller, "the native editor horizontal scroller")
        try expect(scroller.convert(scroller.bounds, to: nil).minX >= sidebarFrame.maxX - 1,
                   "the horizontal scroller starts at the exposed edge of the editor")
        let bitmap = try require(clip.bitmapImageRepForCachingDisplay(in: clip.bounds), "editor underlay bitmap")
        clip.cacheDisplay(in: clip.bounds, to: bitmap)
        let glyphInClip = clip.convert(glyphBehindSidebar, from: nil)
        let scale = CGFloat(bitmap.pixelsWide) / clip.bounds.width
        let from = max(0, Int((glyphInClip.minX - clip.bounds.minX) * scale))
        let to = min(bitmap.pixelsWide, Int((glyphInClip.maxX - clip.bounds.minX) * scale) + 1)
        let paintsBehindSidebar = stride(from: bitmap.pixelsHigh / 4, to: bitmap.pixelsHigh * 3 / 4, by: 3).contains { y in
            guard let background = bitmap.colorAt(x: 8, y: y)?.usingColorSpace(.sRGB) else { return false }
            return (from..<max(from, to)).contains { x in
                guard let ink = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return max(abs(ink.redComponent - background.redComponent),
                           abs(ink.greenComponent - background.greenComponent),
                           abs(ink.blueComponent - background.blueComponent)) > 0.08
            }
        }
        try expect(paintsBehindSidebar, "TextKit paints glyphs in the editor region underneath the sidebar")
        editor.scrollRangeToVisible(NSRange(location: sampleLocation, length: 1))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try expect(sampleFrame().minX >= sidebarFrame.maxX,
                   "revealing a text range brings it back into the exposed editor")
        scroll.scrollToVisibleContentOrigin(origin)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let icon = FileIcons.image(for: url, appearance: window.effectiveAppearance)
        try expect(icon != nil && HeaderCheck.fileIcon(in: document)?.image === icon,
                   "the title bar retains its Seti icon with the sidebar toolbar installed")

        let query = try require(window.firstResponder as? NSTextView, "Find focuses its input")
        query.insertText("checksum", replacementRange: NSRange(location: 0, length: query.string.utf16.count))
        let sidebarToolbar = try require(window.toolbar, "sidebar toolbar")
        try expect(sidebarToolbar.displayMode == .iconOnly && !sidebarToolbar.allowsDisplayModeCustomization &&
                   sidebarToolbar.items.isEmpty,
                   "the sidebar toolbar uses fixed icons without a separate Refresh button")
        let picker = try sidebarMenu(in: window, showsTitle: true)
        let options = try sidebarMenu(in: window)
        let items = picker.menu.items
        try expect(picker.view?.isHiddenOrHasHiddenAncestor == false && items.map(\.title) == ["Worktree", "Jujutsu", "Search"] &&
                   items[0].isEnabled && !items[0].isHidden && !items[1].isEnabled &&
                   !items[1].isHidden && items[2].isEnabled && items[2].state == .on,
                   "the sidebar title is a mode switcher with unavailable modes listed")
        let menuButton = try require(options.view as? NSButton, "native ellipsis button")
        try expect(!menuButton.isHiddenOrHasHiddenAncestor && !menuButton.isBordered && options.menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Refresh Search", "Tree Mode"] &&
                   menuButton.target === options && menuButton.action != nil,
                   "the borderless ellipsis opens Search actions only")
        let menuOrigin = options.popupOrigin(in: menuButton)
        try expect(abs(menuOrigin.x + options.menu.size.width - menuButton.bounds.maxX) < 0.5 &&
                   menuOrigin.x < menuButton.bounds.minX, "the options open to the left of the ellipsis")
        window.makeFirstResponder(editor)
        picker.menu.performActionForItem(at: picker.menu.indexOfItem(withTitle: "Search"))
        try expect(window.firstResponder === query && query.string == "checksum",
                   "selecting Search focuses Find and preserves the query")
        document.performFind(.replace)
        let replacement = try require(window.firstResponder as? NSTextView, "Replace focuses its input")
        replacement.insertText("digest", replacementRange: NSRange(location: 0, length: replacement.string.utf16.count))
        let table = try require(descendant(of: sidebar, type: SidebarActionResultTable.self), "Find has a native results table")
        try await waitUntil("one result per long source line") { table.numberOfRows == lines.count }
        let group = try require(descendant(of: sidebar, type: SidebarResultGroupHeader.self), "find the Search file heading")
        let groupIcon = try require(group.subviews.first { $0 is NSImageView }, "find the Search file icon")
        let groupBadge = try require(group.subviews.first { $0 is NSBox && !$0.isHidden }, "find the Search count badge")
        table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        for width in [280.0, split.splitViewItems[0].minimumThickness] {
            split.splitView.setPosition(width, ofDividerAt: 0)
            window.layoutIfNeeded()
            let iconLeft = sidebar.convert(groupIcon.bounds, from: groupIcon).minX
            let badgeRight = sidebar.bounds.maxX - sidebar.convert(groupBadge.bounds, from: groupBadge).maxX
            try expect(abs(iconLeft - 10) < 1 && abs(badgeRight - 10) < 1,
                       "align the Search file heading with the controls (icon \(iconLeft), badge \(badgeRight))")
            let cell = try require(table.view(atColumn: 0, row: 4, makeIfNecessary: true) as? SidebarActionResultCell,
                                   "a visible match has a result row")
            cell.layoutSubtreeIfNeeded()
            let field = try require(descendant(of: cell, type: NSTextField.self), "result has an excerpt")
            try expect(field.stringValue.hasPrefix("checksum ="), "long excerpts keep their matching prefix")
            try expect(field.frame.height <= cell.bounds.height && field.maximumNumberOfLines == 1,
                       "long excerpts are one line and fit at sidebar width \(width)")
            let font = field.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            try expect(font == editor.font, "result excerpts use the editor font")
            let dismiss = try resultAction(in: cell, named: "Dismiss This Match")
            let apply = try resultAction(in: cell, named: "Replace This Match")
            let cellFrame = cell.convert(cell.bounds, to: nil)
            let clip = try require(table.enclosingScrollView?.contentView, "results scroll clip")
            let viewport = clip.convert(clip.bounds, to: nil)
            let leftInset = cellFrame.minX - viewport.minX
            let rightInset = viewport.maxX - cellFrame.maxX
            try expect(leftInset >= 0 && leftInset <= 6 && abs(leftInset - rightInset) < 1,
                       "each row uses the results viewport with small balanced insets (\(cellFrame), \(viewport))")
            let sidebarBounds = sidebar.convert(sidebar.bounds, to: nil)
            try expect(abs(viewport.minX - sidebarBounds.minX) < 1 && sidebarBounds.maxX - viewport.maxX <= 16,
                       "results use the sidebar width with room for the system scrollbar")
            try expect(!dismiss.isHidden && abs(dismiss.frame.maxX - (cell.bounds.maxX - 1)) < 1,
                       "Dismiss stays at the right edge of the result row")
            try checkExcerptGap(field, before: apply, in: cell)
            let style = field.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            try expect(style?.tighteningFactorForTruncation == 0, "truncating excerpts preserves character spacing")
            let selectedFrame = field.frame
            cell.updateSelection(false)
            cell.layoutSubtreeIfNeeded()
            try expect(dismiss.isHidden && field.frame == selectedFrame,
                       "the result excerpt keeps its width when selection changes (\(selectedFrame) to \(field.frame))")
            let row = table.rect(ofRow: 4)
            let pointer = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
            table.mouseEntered(with: try hoverEvent(.mouseEntered, at: pointer, in: window))
            try expect(!dismiss.isHidden && field.frame == selectedFrame,
                       "the result excerpt keeps its width when row buttons appear on hover")
            table.mouseExited(with: try hoverEvent(.mouseExited, at: pointer, in: window))
            cell.updateSelection(true)
        }
        let fourthLine = lines.prefix(4).reduce(0) { $0 + $1.utf16.count + 1 }
        let followingLine = fourthLine + lines[4].utf16.count + 1
        func lineRect(_ location: Int) -> NSRect {
            editor.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        }
        let previewDistance = abs(lineRect(fourthLine).minY - lineRect(followingLine).minY)
        try expect(previewDistance > lineRect(fourthLine).height * 1.75,
                   "the next document line remains visible below the replacement preview")
        try expect(editor.string == lines.joined(separator: "\n"), "the preview leaves the source buffer unchanged")
        editor.increaseTextSize(nil)
        document.performFind(.clearSelection)
        let plainDistance = abs(lineRect(fourthLine).minY - lineRect(followingLine).minY)
        let nearbyLine = followingLine + lines[5].utf16.count + 1
        let nearbyDistance = abs(lineRect(followingLine).minY - lineRect(nearbyLine).minY)
        try expect(plainDistance < previewDistance && abs(plainDistance - nearbyDistance) <= 1,
                   "clearing a zoomed preview restores the current line spacing")
        editor.resetTextSize(nil)
        document.performFind(.toggleReplace)
        window.layoutIfNeeded()
        try checkResultHover(in: table, window: window)

        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: sampleLocation, length: 0))
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 140, y: origin.y))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        editor.doCommand(by: #selector(NSResponder.moveRight(_:)))
        try expect(editor.selectedRange().location == sampleLocation + 1, "keyboard navigation moves the caret")
        let exposedEdge = sidebar.convert(sidebar.bounds, to: nil).maxX
        try await waitUntil("keyboard navigation reveals a caret behind the resized sidebar") {
            let range = NSRange(location: editor.selectedRange().location, length: 1)
            let rect = editor.firstRect(forCharacterRange: range, actualRange: nil)
            return rect.height > 0 && window.convertFromScreen(rect).minX >= exposedEdge
        }

        scroll.scrollToVisibleContentOrigin(NSPoint(x: 140, y: origin.y))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let insertion = editor.selectedRange()
        editor.insertText("x", replacementRange: insertion)
        try expect(editor.selectedRange().location == insertion.location + 1, "typing keeps the insertion caret")
        try await waitUntil("typing reveals the insertion point behind the sidebar") {
            let rect = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            return rect.height > 0 && window.convertFromScreen(rect).minX >= exposedEdge
        }

        let firstCharacter = NSRange(location: 0, length: 0)
        editor.setSelectedRange(firstCharacter)
        let drags: [(NSPoint, CGFloat)] = [
            (NSPoint(x: 0, y: 0), 9),
            (NSPoint(x: 140, y: 80), -6),
        ]
        for (position, distance) in drags {
            scroll.scrollToVisibleContentOrigin(position)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let beforeDrag = scroll.visibleContentOrigin
            try expect(abs(beforeDrag.x - position.x) < 1 && abs(beforeDrag.y - position.y) < 1,
                       "the editor is scrolled to the starting position for the divider drag")
            let width = sidebar.frame.width
            try dragDivider(split.splitView, sidebar: sidebar, in: window, by: distance)
            window.layoutIfNeeded()
            await Task.yield()
            try expect(abs(sidebar.frame.width - width - distance) < 1,
                       "dragging the native divider changes the sidebar width")
            let afterDrag = scroll.visibleContentOrigin
            try expect(abs(afterDrag.x - beforeDrag.x) < 1 && abs(afterDrag.y - beforeDrag.y) < 1,
                       "dragging the sidebar divider preserves the editor scroll position (\(beforeDrag) to \(afterDrag))")
            try expect(editor.selectedRange() == firstCharacter, "dragging the sidebar divider preserves selection")
        }

        document.performFind(.toggleSidebar)
        await Task.yield()
        try expect(picker.modePicker?.isHiddenOrHasHiddenAncestor == true && menuButton.isHiddenOrHasHiddenAncestor &&
                   picker.view?.isAccessibilityHidden() == true,
                   "the collapsed sidebar hides its mode picker and options")
        clip.scroll(to: NSPoint(x: 140, y: 40))
        document.scrollView.reflectScrolledClipView(clip)
        let scrolled = scroll.visibleContentOrigin
        document.performFind(.toggleSidebar)
        await Task.yield()
        try expect(abs(scroll.visibleContentOrigin.x - scrolled.x) < 1,
                   "reopening the sidebar preserves a nonzero horizontal scroll offset")
        let reopened = try sidebarMenu(in: window, showsTitle: true)
        let button = try require(reopened.modePicker, "the reopened sidebar has a native mode picker")
        try expect(window.documentHeader?.sidebarMenu === reopened && button.window === window &&
                   button.isEnabled && !button.isHiddenOrHasHiddenAncestor && !button.bounds.isEmpty &&
                   button.visibleRect.contains(button.bounds) && button.menu === reopened.menu,
                   "reopening the narrow sidebar keeps the mode picker visible and usable (width \(sidebar.frame.width))")
        let worktree = try require(reopened.menu.item(withTitle: "Worktree"), "the reopened picker offers Worktree")
        try expect(worktree.isEnabled, "Worktree is available in the reopened picker")
        reopened.menu.performActionForItem(at: reopened.menu.index(of: worktree))
        try expect(document.sidebarMode == .worktree, "switching modes works after reopening the narrow sidebar")
    }

    private static func resultAction(in cell: SidebarActionResultCell, named name: String) throws -> NSButton {
        try require(cell.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == name },
                    "result row action \(name)")
    }

    private static func checkExcerptGap(_ excerpt: NSTextField, before button: NSButton, in cell: SidebarActionResultCell) throws {
        let buttonCell = try require(button.cell as? NSButtonCell, "the row action has a native button cell")
        let glyph = button.convert(buttonCell.imageRect(forBounds: button.bounds), to: cell)
        let gap = glyph.minX - excerpt.frame.maxX
        try expect(gap >= -1 && gap <= 6,
                   "the excerpt uses the available width before the action symbol (gap \(gap))")
    }

    private static func click(_ point: NSPoint, in view: NSView) throws {
        let window = try require(view.window, "click window")
        let location = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "click event")
        }
        window.makeFirstResponder(view)
        let press = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        NSApp.postEvent(press, atStart: true)
        let down = try require(NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast,
                                              inMode: .default, dequeue: true), "queued click")
        view.mouseDown(with: down)
        if NSApp.currentEvent === down {
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        }
    }

    private static func hoverEvent(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, trackingNumber: 0, userData: nil),
                    "search result hover event")
    }

    private static func checkResultHover(in table: SidebarActionResultTable, window: NSWindow) throws {
        let scroll = try require(table.enclosingScrollView, "search results are scrollable")
        let clip = scroll.contentView
        let row = table.rect(ofRow: 4)
        let location = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let before = try require(table.view(atColumn: 0, row: 4, makeIfNecessary: true) as? SidebarActionResultCell, "first hovered row")
        let dismissBefore = try resultAction(in: before, named: "Dismiss This Match")
        let field = try require(descendant(of: before, type: NSTextField.self), "search-only excerpt")
        before.layoutSubtreeIfNeeded()
        try checkExcerptGap(field, before: dismissBefore, in: before)

        table.mouseEntered(with: try hoverEvent(.mouseEntered, at: location, in: window))
        try expect(!dismissBefore.isHidden, "only the row under the pointer exposes its Dismiss action")
        clip.scroll(to: NSPoint(x: 0, y: 30 * table.rowHeight))
        scroll.reflectScrolledClipView(clip)
        window.layoutIfNeeded()
        let hovered = table.row(at: table.convert(location, from: nil))
        try expect(hovered >= 0 && hovered != 4 && dismissBefore.isHidden,
                   "scrolling clears hover from the old or reused row")
        let after = try require(table.view(atColumn: 0, row: hovered, makeIfNecessary: true) as? SidebarActionResultCell, "new hovered row")
        let dismissAfter = try resultAction(in: after, named: "Dismiss This Match")
        table.mouseEntered(with: try hoverEvent(.mouseEntered, at: location, in: window))
        try expect(!dismissAfter.isHidden, "the pointer location resolves to the new row after scrolling")
        let visible = table.rows(in: table.visibleRect)
        for row in visible.location..<NSMaxRange(visible) where row != hovered {
            guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarActionResultCell else { continue }
            let button = try resultAction(in: cell, named: "Dismiss This Match")
            try expect(button.isHidden, "other inactive rows stay clear after scrolling")
        }
        table.mouseExited(with: try hoverEvent(.mouseExited, at: location, in: window))
        try expect(dismissAfter.isHidden, "leaving the list clears the final hovered row")
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
    }

    private static func checkImmediateSidebarToggles(in document: DocumentWindow) throws {
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 1024, height: 620), display: false)
        window.orderBack(nil)
        try expect(window.isVisible && window.alphaValue == 0 && !NSApp.isActive,
                   "exercise sidebar visibility in a transparent ordered window")
        let toolbar = try require(window.toolbar, "find the toolbar before installing any sidebar")
        let fileTitle = document.titleBar.fileTitle

        let folder = FileManager.default.temporaryDirectory.appending(path: "Sidebar toggle \(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        document.setFolder(folder)
        let width: CGFloat = 420
        document.sidebar.width = width
        let frame = window.frame

        func checkOpened(_ mode: SidebarMode) throws {
            let split = try require(window.contentViewController as? NSSplitViewController, "find the sidebar split")
            let sidebar = try require(split.splitViewItems.first, "find the leading sidebar")
            let title = try sidebarMenu(in: window, showsTitle: true)
            try expect(document.isSidebarVisible && document.sidebarMode == mode && !sidebar.isCollapsed &&
                       abs(sidebar.viewController.view.frame.width - width) < 1 && window.frame == frame,
                       "show the sidebar at its remembered width in the same call")
            try expect(window.toolbar === toolbar && fileTitle != nil &&
                       document.titleBar.fileTitle === fileTitle,
                       "open the sidebar without rebuilding the toolbar or re-creating the file title")
            try expect(title.view?.window === window && title.view?.isHiddenOrHasHiddenAncestor == false &&
                       title.view?.superview?.layer?.animation(forKey: #keyPath(CALayer.transform)) == nil &&
                       title.view?.superview?.layer?.animation(forKey: #keyPath(CALayer.opacity)) == nil,
                       "show the full-size native title immediately")
        }

        func closeSidebar() throws {
            document.performFind(.toggleSidebar)
            let split = try require(window.contentViewController as? NSSplitViewController, "find the sidebar split")
            let header = try sidebarMenu(in: window, showsTitle: true)
            try expect(!document.isSidebarVisible && split.splitViewItems.first?.isCollapsed == true &&
                       header.modePicker?.isHiddenOrHasHiddenAncestor == true &&
                       window.firstResponder === document.editor && window.frame == frame,
                       "hide the sidebar and return to the editor in the same call")
        }

        for _ in 0..<2 {
            document.toggleSidebarFocus(.worktree)
            try checkOpened(.worktree)
            try expect(window.firstResponder === document.sidebar.worktreePanel?.focusOutline, "focus Worktree on opening")
            try closeSidebar()

            document.performFind(.findInSidebar)
            try checkOpened(.search)
            try expect(window.firstResponder is FindFieldTextView, "focus Find on opening")
            try closeSidebar()
        }
    }

    private static func checkSidebarModes(in app: Edit) async throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        let root = FileManager.default.temporaryDirectory.appending(path: "Sidebar modes \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        document.setFolder(root)
        let window = document.window
        try expect(document.sessionDocument().sidebarMode == nil, "a new folder window has no remembered mode")
        app.toggleSidebar(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree && document.worktreeSidebar != nil,
                   "Command-B opens Worktree in a new folder window")
        app.toggleSidebar(nil)

        app.openSidebarFind(nil)
        let findField = try require(window.firstResponder as? FindFieldTextView, "Find in Sidebar focuses Find")
        try expect(document.isSidebarVisible && document.sidebarMode == .search,
                   "Find in Sidebar reveals a hidden sidebar in Search mode")
        app.openSidebarFind(nil)
        try expect(document.isSidebarVisible && window.firstResponder === findField,
                   "repeating Find in Sidebar keeps focus in Find")
        app.openSidebarFind(nil)
        app.toggleWorktreeSidebar(nil)
        let outline = try require(document.worktreeSidebar?.outline, "Command-Shift-E focuses Worktree")
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree && window.firstResponder === outline,
                   "Command-Shift-E switches from Find to Worktree")
        app.toggleWorktreeSidebar(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree && window.firstResponder === document.editor,
                   "repeating Shift-Command-E keeps Worktree visible and returns to the editor")
        app.toggleWorktreeSidebar(nil)
        app.openSidebarFind(nil)
        try expect(document.sidebarMode == .search && window.firstResponder === findField,
                   "Find in Sidebar switches from focused Worktree to Find")
        app.openSidebarFind(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .search && window.firstResponder === findField,
                   "repeating Find in Sidebar still focuses Find after switching from Worktree")
        app.openSidebarFind(nil)
        window.layoutIfNeeded()
        let ellipsis = try sidebarMenu(in: window)
        let title = try sidebarMenu(in: window, showsTitle: true)
        let titleButton = try require(title.modePicker, "the title is a native pop-up selector")
        let titleCell = try require(titleButton.cell as? NSPopUpButtonCell, "a native pop-up cell tracks selection")
        func titleLeadingEdge() -> CGFloat {
            window.layoutIfNeeded()
            let titleRect = titleCell.titleRect(forBounds: titleButton.bounds)
            return titleButton.convert(titleRect, to: nil).minX
        }
        let titlebarBottom = window.contentLayoutRect.maxY
        let split = try require(window.contentViewController as? NSSplitViewController, "sidebar split view")
        let sidebar = split.splitViewItems[0].viewController.view
        func checkHeader() throws {
            window.layoutIfNeeded()
            let title = try sidebarMenu(in: window, showsTitle: true)
            let ellipsis = try sidebarMenu(in: window)
            let titleButton = try require(title.modePicker, "the current native sidebar title")
            let ellipsisButton = try require(ellipsis.view as? NSButton, "the current native sidebar options use an icon button")
            let titleFrame = titleButton.convert(titleButton.bounds, to: nil)
            let ellipsisFrame = ellipsisButton.convert(ellipsisButton.bounds, to: nil)
            let sidebarFrame = sidebar.convert(sidebar.bounds, to: nil)
            try expect(titleButton.window === window && ellipsisButton.window === window &&
                       !titleButton.isHiddenOrHasHiddenAncestor && !ellipsisButton.isHiddenOrHasHiddenAncestor &&
                       titleButton.visibleRect.contains(titleButton.bounds) && ellipsisButton.visibleRect.contains(ellipsisButton.bounds) &&
                       titleButton.menu === title.menu && !titleButton.pullsDown &&
                       titleFrame.maxX <= ellipsisFrame.minX && abs(sidebarFrame.maxX - ellipsisFrame.maxX - 10) <= 0.5 &&
                       abs(titleFrame.midY - ellipsisFrame.midY) < 0.5 &&
                       abs(window.contentLayoutRect.maxY - titlebarBottom) < 0.5,
                       "the title and ellipsis share the sidebar header (title \(titleFrame), ellipsis \(ellipsisFrame), sidebar \(sidebarFrame))")
        }
        try checkHeader()
        document.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        try checkHeader()
        let menu = title.menu
        let searchLeading = titleLeadingEdge()
        try expect(titleButton.selectedItem === menu.item(withTitle: "Search"),
                   "the native pop-up positions the selected Search row over its control")
        try expect(menu.item(withTitle: "Worktree")?.isEnabled == true, "opening a folder enables Worktree")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Worktree"))
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree &&
                   menu.items.map(\.title) == ["Worktree", "Jujutsu", "Search"] &&
                   ellipsis.menu.items.map(\.title) == ["New File…", "New Folder…", "New Scratch…", "Reconnect Project Scratches…", "", "Show Hidden Files", "Show Scratches"] &&
                   ellipsis.menu.item(withTitle: "New File…")?.isEnabled == true &&
                   ellipsis.menu.item(withTitle: "New Folder…")?.isEnabled == true &&
                   menu.item(withTitle: "Jujutsu")?.isEnabled == false &&
                   menu.item(withTitle: "Jujutsu")?.isHidden == false &&
                   menu.item(withTitle: "Search")?.isEnabled == true && menu.item(withTitle: "Worktree")?.state == .on,
                   "Worktree still offers Search alongside its own menu option")
        let worktreeLeading = titleLeadingEdge()
        try expect(abs(worktreeLeading - searchLeading) < 0.5,
                   "Worktree and Search share a leading text edge (\(worktreeLeading) and \(searchLeading) pt)")
        let semibold = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        func checkTitleWeight() throws {
            let display = try require(titleCell.menuItem, "the pop-up cell has a header item")
            try expect(display.title == "Worktree" && display.image != nil &&
                       display.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == semibold,
                       "Worktree stays semibold with its chevron")
        }
        try checkTitleWeight()
        titleButton.highlight(true)
        menu.update()
        try expect(titleButton.selectedItem === menu.item(withTitle: "Worktree"),
                   "AppKit tracks the current mode in the native pop-up")
        try checkTitleWeight()
        titleButton.highlight(false)
        try checkTitleWeight()

        let sidebarWidth = sidebar.frame.width
        let minimumWidth = split.splitViewItems[0].minimumThickness
        for width in [minimumWidth + 10, minimumWidth + 4, minimumWidth, 278.5, 279, 279.5, 310.5, 311, sidebarWidth] {
            split.splitView.setPosition(width, ofDividerAt: 0)
            try checkHeader()
            let leading = titleLeadingEdge()
            try expect(abs(leading - worktreeLeading) < 0.1,
                       "resizing a Worktree sidebar keeps its title at \(worktreeLeading) pt (got \(leading) pt at width \(width))")
        }
        split.splitView.setPosition(minimumWidth, ofDividerAt: 0)
        try checkHeader()
        let titleFont = try require(titleButton.font, "the sidebar title has a native font")
        let titleRect = titleCell.titleRect(forBounds: titleButton.bounds)
        let displayedTitle = titleCell.menuItem?.title ?? ""
        let textWidth = (displayedTitle as NSString).size(withAttributes: [.font: titleFont]).width
        try expect(displayedTitle == "Worktree" &&
                   titleRect.width >= floor(textWidth),
                   "the complete Worktree title fits after switching modes (text \(textWidth), title \(titleRect.width), button \(titleButton.bounds.width), intrinsic \(titleButton.intrinsicContentSize.width))")
        split.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Search"))
        try expect(document.sidebarMode == .search && window.firstResponder is FindFieldTextView,
                   "choosing Search from Worktree opens the Find field")
        try expect(abs(titleLeadingEdge() - searchLeading) < 0.5, "returning to Search keeps the same left inset")
        try checkHeader()
        let longName = root.appending(path: "A document with a long name beside the sidebar controls.txt")
        try Data("content".utf8).write(to: longName)
        document.load(try FileBuffer.read(longName))
        let toolbar = try require(window.toolbar, "dragging uses the native sidebar toolbar")
        for mode in [SidebarMode.search, .worktree] {
            if document.sidebarMode != mode { document.toggleSidebarFocus(mode) }
            for width in [min(650, split.splitView.bounds.width - 129), 266, minimumWidth, sidebarWidth] {
                try dragDivider(split.splitView, sidebar: sidebar, in: window, by: width - sidebar.frame.width)
                try checkHeader()
            }
        }
        try dragDivider(split.splitView, sidebar: sidebar, in: window, by: 460 - sidebar.frame.width)
        try checkHeader()
        toolbar.isVisible = false
        try dragDivider(split.splitView, sidebar: sidebar, in: window, by: 266 - sidebar.frame.width)
        toolbar.isVisible = true
        try checkHeader()

        app.toggleSidebar(nil)
        try expect(!document.isSidebarVisible && document.sidebarMode == .worktree &&
                   titleButton.isHiddenOrHasHiddenAncestor,
                   "Command-B hides the tree header and remembers its mode")
        window.layoutIfNeeded()
        let folderButton = try require(HeaderCheck.folderButton(in: window), "the project button")
        let folderLeading = folderButton.convert(folderButton.bounds, to: nil).minX
        try expect(abs(folderLeading - worktreeLeading) < 0.5,
                   "the folder and sidebar titles share a leading edge (\(folderLeading) and \(worktreeLeading) pt)")
        app.toggleSidebar(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree &&
                   window.firstResponder === document.editor,
                   "Command-B reopens the tree and keeps editor focus")
        app.openSidebarFind(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .search &&
                   window.firstResponder is FindFieldTextView, "Find in Sidebar switches an open tree directly to Search")

        document.toggleSidebarFocus(.worktree)
        app.toggleSidebar(nil)
        document.sidebar.width = 185
        app.openSidebarFind(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .search &&
                   window.firstResponder is FindFieldTextView, "Find in Sidebar also switches a hidden tree directly to Search")
        try checkHeader()
        try expect(sidebar.frame.width >= split.splitViewItems[0].minimumThickness,
                   "a stored narrower sidebar width still fits the header")
        app.toggleSidebar(nil)
        app.toggleWorktreeSidebar(nil)
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree && window.firstResponder === outline,
                   "Command-Shift-E reveals Worktree when Search was hidden")
        app.toggleWorktreeSidebar(nil)
        try expect(document.isSidebarVisible && window.firstResponder === document.editor,
                   "repeating Command-Shift-E keeps the sidebar open and returns editor focus")

        var record = document.sessionDocument()
        record.findSettings?.width = 256
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.window.layoutIfNeeded()
        await app.restore(EditorSession(documents: [record], activeIndex: 0, lastWindow: nil), reusing: restored)
        restored.window.layoutIfNeeded()
        let restoredSplit = try require(restored.window.contentViewController as? NSSplitViewController,
                                        "restoring the session reopens the split view")
        let restoredSidebar = restoredSplit.splitViewItems[0].viewController.view
        let restoredOptions = try sidebarMenu(in: restored.window)
        let restoredButton = try require(restoredOptions.view, "restoring Worktree attaches its options button")
        let restoredInset = restoredSidebar.convert(restoredSidebar.bounds, to: nil).maxX
            - restoredButton.convert(restoredButton.bounds, to: nil).maxX
        try expect(restored.sidebarMode == .worktree && restored.isSidebarVisible && restoredOptions.view?.isHiddenOrHasHiddenAncestor == false &&
                   restoredButton.window === restored.window && abs(restoredInset - 10) < 0.5,
                   "restoring an open Worktree places its menu at the trailing edge (\(restoredInset) pt)")
        try expect(descendant(of: restoredSidebar, type: SidebarActionResultTable.self) == nil,
                   "restoring Worktree does not construct the Search panel")
        let restoredOutline = try require(restored.worktreeSidebar?.outline, "find the restored Worktree outline")
        let scratches = try require(restored.sidebar.worktreePanel?.scratches, "find the separate scratch outline")
        let (global, _) = try await app.scratchStore.create(name: "Folderless Sidebar.txt", text: "Global scratch",
                                                           format: FileFormat(), in: nil)
        restored.window.makeFirstResponder(restoredOutline)
        restored.setFolder(nil)
        try expect(restored.isSidebarVisible && restored.sidebarMode == .worktree &&
                   restored.window.firstResponder === scratches.outline && restoredOutline.isHiddenOrHasHiddenAncestor &&
                   restoredSplit.splitViewItems[0].viewController.view === restoredSidebar,
                   "closing the folder keeps focus in the same sidebar on its remaining outline")
        try await waitUntil("the folderless Worktree offers its global scratches") {
            ScratchTreeCheck.row(named: global.name, in: scratches.outline) != nil
        }
        let scratchRow = try require(ScratchTreeCheck.row(named: global.name, in: scratches.outline), "global scratch row")
        scratches.outline.selectRowIndexes(IndexSet(integer: scratchRow), byExtendingSelection: false)
        scratches.activateSelection()
        try await waitUntil("opening the global scratch from Worktree focuses its buffer") {
            restored.scratchFile?.id == global.id && restored.window.firstResponder === restored.editor
        }

        document.setFolder(nil)
        let currentMenu = try sidebarMenu(in: window, showsTitle: true).menu
        try expect(currentMenu.item(withTitle: "Worktree")?.isEnabled == true &&
                   currentMenu.item(withTitle: "Worktree")?.isHidden == false,
                   "the folderless sidebar keeps Worktree available for global scratches")
        document.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        try checkHeader()
    }

    private static func sidebarMenu(in window: NSWindow, showsTitle: Bool = false) throws -> SidebarMenuItem {
        let header = window.documentHeader?.sidebarMenu
        return try require(showsTitle ? header : header?.options, "the sidebar header contains a native menu")
    }

    private static func dragDivider(_ splitView: NSSplitView, sidebar: NSView, in window: NSWindow, by distance: CGFloat) throws {
        let divider = splitView.convert(
            NSPoint(x: sidebar.frame.maxX + splitView.dividerThickness / 2, y: splitView.bounds.midY), to: nil
        )
        func mouse(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: NSPoint(x: divider.x + offset, y: divider.y),
                                         modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                        "native divider event")
        }
        let down = try mouse(.leftMouseDown, offset: 0)
        for offset in [distance / 3, 2 * distance / 3, distance] {
            NSApplication.shared.postEvent(try mouse(.leftMouseDragged, offset: offset), atStart: false)
        }
        NSApplication.shared.postEvent(try mouse(.leftMouseUp, offset: distance), atStart: false)
        splitView.mouseDown(with: down)
    }

    private static func checkMatcher() throws {
        let original = "ID:24 ID:51"
        let options = FindOptions(regularExpression: true)
        guard case .matches(let hits) = FindSearch.match("(?P<key>[A-Z]+):(\\d+)", in: original, options: options) else {
            throw Failure("match regex")
        }
        try expect(hits.count == 2, "separate matches on the same line")
        let captures = "$2/$0/" + "$" + "{key}/$$/" + "$" + "{absent}"
        let replacement = hits.first?.replacement(using: captures, in: original as NSString, isRegex: true)
        try expect(replacement == "24/ID:24/ID/$/", "numbered and named regex captures")
        guard case .invalidExpression = FindSearch.match("[", in: original, options: options) else {
            throw Failure("invalid regex is reported")
        }
        guard case .matches(let words) = FindSearch.match("кот", in: "Кот котик _кот кошка-кот",
                                                         options: FindOptions(caseSensitive: false, wholeWord: true)) else {
            throw Failure("whole-word search")
        }
        try expect(words.count == 2, "Unicode whole-word search is case insensitive")

        let focused = "xID:24y\nprotected\nzID:51w"
        let source = focused as NSString
        let scope = [source.range(of: "ID:24"), source.range(of: "ID:51")]
        guard case .matches(let scoped) = FindSearch.match(
            "^(?P<key>[A-Z]+):(\\d+)$", in: focused, options: options, ranges: scope
        ) else { throw Failure("match inside focused ranges") }
        try expect(scoped.map(\.range) == scope, "focused anchors match independently and return source offsets")
        try expect(scoped.last?.replacement(using: "$" + "{key}:$2", in: source, isRegex: true) == "ID:51",
                   "focused named and numbered captures read the corresponding source substring")
        guard case .matches(let outside) = FindSearch.match(
            "(?<=x)ID", in: focused, options: options, ranges: scope
        ) else { throw Failure("evaluate a scoped lookbehind") }
        try expect(outside.isEmpty, "focused lookbehind cannot inspect protected text")
        guard case .matches(let scopedWords) = FindSearch.match(
            "ID", in: focused, options: FindOptions(wholeWord: true), ranges: scope
        ) else { throw Failure("evaluate focused whole words") }
        try expect(scopedWords.map(\.range.location) == scope.map(\.location),
                   "focused whole-word matching uses the fragment boundaries")

        let lines = "xfirst\nsecondx"
        let lineRanges = [(lines as NSString).range(of: "first"), (lines as NSString).range(of: "second")]
        let combined = NSUnionRange(lineRanges[0], lineRanges[1])
        guard case .matches(let joined) = FindSearch.match("first\nsecond", in: lines, options: FindOptions(), ranges: [combined]),
              case .matches(let separated) = FindSearch.match(
                "first\nsecond", in: lines, options: FindOptions(), ranges: lineRanges
              ) else { throw Failure("evaluate multiline literals in Focus") }
        try expect(joined.map(\.range) == [combined] && separated.isEmpty,
                   "a real line break is matchable only inside the same focused range")
    }

    private static func descendant<T: NSView>(of root: NSView?, type: T.Type, where predicate: (T) -> Bool = { _ in true }) -> T? {
        guard let root else { return nil }
        if let view = root as? T, predicate(view) { return view }
        for child in root.subviews {
            if let view = descendant(of: child, type: type, where: predicate) { return view }
        }
        return nil
    }

    private static func waitUntil(_ description: String, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(condition(), description)
    }

    private static func expect(_ condition: Bool, _ description: String) throws {
        if !condition { throw Failure(description) }
    }

    private static func require<T>(_ value: T?, _ description: String) throws -> T {
        guard let value else { throw Failure(description) }
        return value
    }

    private struct Failure: LocalizedError {
        let description: String
        init(_ description: String) { self.description = description }
        var errorDescription: String? { "Failed Find check for \(description)." }
    }
}
