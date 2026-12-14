import AppKit

@MainActor
enum ScratchTreeCheck {
    static func run(in app: Edit) async throws {
        guard app.isAgentCheck else { return }
        let root = FileManager.default.temporaryDirectory.appending(path: "scratch-tree-check-\(UUID())", directoryHint: .isDirectory)
        let source = root.appending(path: "Scratch Tree Source", directoryHint: .isDirectory)
        let destination = root.appending(path: "Scratch Tree Destination", directoryHint: .isDirectory)
        for folder in [source, destination] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }

        try await checkDelayedScratchRows(in: app, folder: root.appending(path: "Delayed"))
        let store = app.scratchStore
        let members = try await [
            store.create(name: "Alpha.txt", text: "Alpha", format: FileFormat(), in: source).0,
            store.create(name: "Beta.txt", text: "Beta", format: FileFormat(), in: source).0,
            store.create(name: "Gamma.txt", text: "Gamma", format: FileFormat(), in: source).0,
        ]
        let (dotFile, _) = try await store.create(name: ".Dest.txt", text: "Destination", format: FileFormat(), in: destination)
        let (global, _) = try await store.create(name: "Global Tree Test.txt", text: "Global", format: FileFormat(), in: nil)
        let window = app.makeDocument()
        let other = app.makeDocument()
        defer { window.window.close(); other.window.close() }
        let regular = source.appending(path: "Regular.txt")
        try Data("Source".utf8).write(to: regular)
        let destRegular = destination.appending(path: "Working.txt")
        try Data("Another file".utf8).write(to: destRegular)
        _ = try await app.openFile(source, in: window)
        _ = try await app.openFile(destination, in: other)
        window.toggleSidebarFocus(.worktree)
        other.toggleSidebarFocus(.worktree)
        let panel = try require(window.sidebar.worktreePanel, "the project Worktree is available")
        let destPanel = try require(other.sidebar.worktreePanel, "the second Worktree is available")
        let files = panel.files.outline
        let tree = panel.scratches.outline
        let destTree = destPanel.scratches.outline
        let destFiles = destPanel.files.outline
        try await waitFor("the project files and scratches appear in separate outlines") {
            row(named: regular.lastPathComponent, in: files) != nil && row(named: dotFile.name, in: destTree) != nil &&
                members.allSatisfy { row(named: $0.name, in: tree) != nil }
        }
        let options = try require(window.window.documentHeader?.sidebarMenu?.options,
                                  "the Worktree toolbar menu is available")
        try expect(options.menu.item(withTitle: "Reconnect Project Scratches…") != nil, "Worktree offers project recovery")
        try checkSections(in: window, panel: panel, menu: options.menu, app: app)
        try expect(row(named: global.name, in: tree) == nil && row(named: dotFile.name, in: tree) == nil &&
                   row(named: members[0].name, in: destTree) == nil, "the outline contains only this project's scratches")
        let folderless = app.makeDocument()
        folderless.toggleSidebarFocus(.worktree)
        let globalPanel = try require(folderless.sidebar.worktreePanel, "open a folderless Worktree")
        try await waitFor("show only the global scratch outline without a project") {
            globalPanel.files.view.isHidden && folderless.window.firstResponder === globalPanel.scratches.outline &&
                row(named: global.name, in: globalPanel.scratches.outline) != nil &&
                row(named: members[0].name, in: globalPanel.scratches.outline) == nil
        }
        folderless.window.close()
        let alpha = try require(row(named: members[0].name, in: tree), "Alpha is visible")
        try expect(tree.level(forRow: alpha) == 0, "scratch files are top-level rows")

        try click(alpha, in: tree)
        try await waitFor("plain click opens its scratch and keeps focus in the outline") {
            window.scratchFile?.id == members[0].id && window.window.firstResponder === tree
        }
        try await waitFor("plain click selects Alpha before extending selection") {
            selection(in: tree) == [members[0].name]
        }
        let baselineRow = try require(row(named: members[0].name, in: tree), "Alpha is still visible")
        let beta = try require(row(named: members[1].name, in: tree), "Beta is visible")
        try SidebarFileTreeCheck.checkNameWidths(in: tree, rows: [baselineRow, beta])
        try click(beta, in: tree, modifiers: .command)
        try expect(tree.selectedRowIndexes.contains(beta) && window.scratchFile?.id == members[0].id &&
                   window.window.firstResponder === tree, "Command-click changes selection without opening Beta")
        // Synthetic events leave the system modifier state clear in both native outlines.
        tree.selectRowIndexes(IndexSet([baselineRow, beta]), byExtendingSelection: false)
        try expect(selection(in: tree) == [members[0].name, members[1].name], "the outline retains a multiple selection")
        try click(baselineRow, in: tree)
        let gamma = try require(row(named: members[2].name, in: tree), "Gamma is visible")
        try click(gamma, in: tree, modifiers: .shift)
        try expect(window.scratchFile?.id == members[0].id, "Shift-click keeps the current scratch open")
        tree.selectRowIndexes(IndexSet(integersIn: baselineRow...gamma), byExtendingSelection: false)

        let fileMenu = try require(menu(at: alpha, in: tree), "the file has a context menu")
        for command in ["Show in Finder", "Open With", "Copy", "Copy Relative Path", "Copy Absolute Path", "Rename…", "Move to", "Move to Trash"] {
            try expect(fileMenu.item(withTitle: command) != nil, "the file menu offers \(command)")
        }
        try expect(fileMenu.item(withTitle: "Hide") == nil && fileMenu.item(withTitle: "Unhide") == nil,
                   "the scratch file menu has no hidden-file commands")
        let categoryMenu = try require(panel.scratches.menu(at: -1), "blank space in the scratch tree has a context menu")
        try expect(categoryMenu.item(withTitle: "New File…") != nil && categoryMenu.item(withTitle: "New Folder…") == nil,
                   "the category permits new scratches and omits folder creation")

        tree.selectRowIndexes(IndexSet(integer: gamma), byExtendingSelection: false)
        let space = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.window.windowNumber, context: nil, characters: " ",
                                                 charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49),
                                "the Scratches Space event is available")
        tree.keyDown(with: space)
        try await waitFor("Space opens the selected scratch and focuses its buffer") {
            window.scratchFile?.id == members[2].id && window.window.firstResponder === window.editor
        }
        try click(beta, in: tree)
        try await waitFor("opening a different scratch changes the active document") { window.scratchFile?.id == members[1].id }
        let toggle = try disclosure("Scratches", in: panel)
        toggle.performClick(nil)
        try await ControlPanel(app: app).checkScratches(in: window, scratch: members[0], global: global)
        let activeRow = try require(row(named: members[0].name, in: tree), "the scratch opened from Control is visible")
        try expect(toggle.isAccessibilityExpanded() && tree.selectedRowIndexes == IndexSet(integer: activeRow) &&
                   window.window.firstResponder === window.editor,
                   "Control highlights the opened scratch while the editor keeps focus")

        try click(activeRow, in: tree)
        let lastRow = try require(row(named: members[2].name, in: tree), "the last scratch can be selected for dragging")
        tree.selectRowIndexes(IndexSet(integersIn: activeRow...lastRow), byExtendingSelection: false)
        let dataSource = try require(tree.dataSource, "the outline has a data source")
        let writers = try tree.selectedRowIndexes.map { row in
            let item = try require(tree.item(atRow: row), "a selected scratch has an outline item")
            return try require(dataSource.outlineView?(tree, pasteboardWriterForItem: item), "each selected scratch has a drag writer")
        }
        try expect(writers.count == members.count, "the drag contains the entire scratch selection")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try expect(pasteboard.writeObjects(writers), "write selected scratch URLs to a disposable drag pasteboard")
        let drag = CheckDraggingInfo(source: tree, location: .zero, pasteboard: pasteboard)
        drag.numberOfValidItemsForDrop = writers.count
        let destData = try require(destTree.dataSource, "the drop target has a data source")
        drag.draggingSourceOperationMask = .copy
        try expect(destData.outlineView?(destTree, validateDrop: drag, proposedItem: nil,
                                         proposedChildIndex: NSOutlineViewDropOnItemIndex) == .copy,
                   "honor a copy-only scratch drag without sampling the physical keyboard")
        drag.draggingSourceOperationMask = .move
        let operation = destData.outlineView?(destTree, validateDrop: drag, proposedItem: nil,
                                              proposedChildIndex: NSOutlineViewDropOnItemIndex)
        try expect(operation == .move, "dropping on another project accepts a move")
        try expect(destData.outlineView?(destTree, acceptDrop: drag, item: nil, childIndex: NSOutlineViewDropOnItemIndex) == true,
                   "the other project's Worktree accepts the selected scratches")
        let destinationPath = ScratchStore.folderPath(for: destination)
        let ids = Set(members.map(\.id))
        try await waitFor("all selected scratches move to the destination and retain identity") {
            let moved = try await store.files().filter { ids.contains($0.id) && $0.folderPath == destinationPath }
            return moved.count == members.count
        }
        try expect(window.scratchFile?.id == members[0].id && window.editor.string == "Alpha",
                   "moving the active scratch keeps its editor open")
        try await waitFor("moving removes source rows and publishes them in the destination only") {
            row(named: members[0].name, in: tree) == nil && row(named: members[0].name, in: destTree) != nil
        }
        try expect(panel.scratches.view.isHidden && window.window.firstResponder === files,
                   "moving the last scratch returns focus to project files")
        let sidebarMenu = options.menu
        for _ in 0..<2 { sidebarMenu.performActionForItem(at: sidebarMenu.indexOfItem(withTitle: "Show Scratches")) }
        try expect(sidebarMenu.item(withTitle: "Show Scratches")?.state == .on && panel.files.view.frame == panel.panes.bounds,
                   "enabling Scratches leaves the empty section hidden")
        sidebarMenu.performActionForItem(at: sidebarMenu.indexOfItem(withTitle: "New Scratch…"))
        let draft = try require(window.window.firstResponder as? NSTextView, "edit the first scratch inline")
        try expect(draft.isFieldEditor && !tree.isHiddenOrHasHiddenAncestor && tree.numberOfRows == 1,
                   "show the provisional first scratch")
        draft.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try expect(panel.scratches.view.isHidden && window.window.firstResponder === files,
                   "cancelling the first scratch restores the full file tree")
        let movedRow = try require(row(named: members[0].name, in: destTree), "the moved scratch can be renamed")
        try click(movedRow, in: destTree)
        try await waitFor("the destination opens the moved scratch") { other.scratchFile?.id == members[0].id }
        let renameMenu = try require(menu(at: movedRow, in: destTree), "the moved scratch has a menu")
        renameMenu.performActionForItem(at: renameMenu.indexOfItem(withTitle: "Rename…"))
        let field = try require(other.window.firstResponder as? NSTextView, "rename uses the Worktree field editor")
        try expect(field.isFieldEditor, "rename edits the scratch name in its row")
        field.insertText("Renamed.swift", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        let enter = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: other.window.windowNumber, context: nil, characters: "\r",
                                                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                                "the inline Return event is available")
        field.keyDown(with: enter)
        try await waitFor("renaming updates the active file and its row") {
            window.scratchFile?.name == "Renamed.swift" && row(named: "Renamed.swift", in: destTree) != nil
        }
        try expect(window.scratchFile?.id == members[0].id && window.resolvedSyntaxLanguage == .swift,
                   "rename keeps the scratch identity and updates syntax detection")
        try expect(destTree.tryToPerform(Selector(("undo:")), with: nil), "undo dispatches through the Worktree outline")
        try await waitFor("undo restores the original name") { window.scratchFile?.name == members[0].name }
        let regularRow = try require(row(named: destRegular.lastPathComponent, in: destFiles), "a project file remains in the upper outline")
        let regularMenu = try require(menu(at: regularRow, in: destFiles), "the project file can be renamed")
        regularMenu.performActionForItem(at: regularMenu.indexOfItem(withTitle: "Rename…"))
        let name = try require(other.window.firstResponder as? NSTextView, "the project file name editor")
        name.insertText("Changed.txt", replacementRange: NSRange(location: 0, length: name.string.utf16.count))
        name.keyDown(with: enter)
        try await waitFor("the file rename reaches disk") { row(named: "Changed.txt", in: destFiles) != nil }
        try expect(other.worktreeSidebar?.undoActionName(redo: true) == nil, "a file edit clears the previously undone scratch redo")
        try expect(destTree.tryToPerform(Selector(("undo:")), with: nil), "Undo routes across the two project outlines")
        try await waitFor("one Undo reverts the latest file action across the two outlines") {
            row(named: destRegular.lastPathComponent, in: destFiles) != nil && other.scratchFile?.name == members[0].name
        }

        let movedFolder = root.appending(path: "Renamed Project", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: destination, to: movedFolder)
        let originalPath = try require(destinationPath, "the previous project has a path")
        let movedPath = try require(ScratchStore.folderPath(for: movedFolder), "the moved project has a path")
        other.setFolder(movedFolder)
        try await waitFor("switching folders removes the previous group's rows") { row(named: members[0].name, in: destTree) == nil }
        ScratchWorktreeActions(document: other, app: app).reconnect(from: originalPath, to: movedPath)
        try await waitFor("reconnecting restores the entire group and updates the open scratch") {
            other.scratchFile?.folderPath == movedPath && row(named: members[1].name, in: destTree) != nil
        }
        let stored = ScratchStore(root: store.url(for: members[0]).deletingLastPathComponent().deletingLastPathComponent())
        let afterRestart = try await stored.files()
        let content = try FileBuffer.read(stored.url(for: members[0])).text
        try expect(Set(afterRestart.filter { $0.folderPath == movedPath }.map(\.id)) == ids.union([dotFile.id]) &&
                   afterRestart.first(where: { $0.id == global.id })?.folderPath == nil &&
                   content == "Alpha",
                   "reopening the index preserves project membership, contents and identity after the directory moved")
        let betaRow = try require(row(named: members[1].name, in: destTree), "a second reconnected scratch can open")
        let (pending, release) = AsyncStream<Void>.makeStream()
        var staged = false
        other.beforeInstallFileForCheck = { file in
            guard file.url == FileBuffer.canonicalURL(stored.url(for: members[1])) else { return }
            staged = true
            for await _ in pending { break }
        }
        defer { release.finish(); other.beforeInstallFileForCheck = nil }
        let title = other.window.title
        try click(betaRow, in: destTree)
        try await waitFor("hold the incoming scratch before its first frame") { staged }
        try expect(other.editor.string == "Alpha" && other.window.title == title, "the pending scratch retains the outgoing contents and title")
        other.setFolder(source)
        release.finish()
        try await waitFor("finish the obsolete open request after switching projects") { !other.isBusy }
        try expect(other.scratchFile?.id == members[0].id && other.editor.string == "Alpha",
                   "a delayed scratch cannot replace the buffer: \(other.scratchFile?.name ?? "nil") / \(other.editor.string)")
        try expect(other.window.title == "\(source.lastPathComponent) — \(members[0].name)",
                   "the switched project title still names the outgoing scratch: \(other.window.title)")
        try expect(row(named: members[1].name, in: destTree) == nil, "remove the previous project's scratch rows on switching")
        let legacy = try JSONDecoder().decode(SidebarMode.self, from: Data(#""scratches""#.utf8))
        try expect(legacy == .worktree, "legacy scratch sidebars restore into Worktree")
    }

    private static func disclosure(_ title: String, in panel: WorktreeSidebar) throws -> SidebarDisclosure {
        try require(panel.panes.subviews.flatMap(\.subviews).compactMap { $0 as? SidebarDisclosure }
            .first { $0.title == title }, "find the \(title) section button")
    }

    private static func checkSections(in document: DocumentWindow, panel: WorktreeSidebar, menu: NSMenu, app: Edit) throws {
        let window = document.window
        window.layoutIfNeeded()
        let files = panel.files.outline
        let tree = panel.scratches.outline
        let top = try disclosure("Worktree", in: panel)
        let bottom = try disclosure("Scratches", in: panel)
        let divider = try require(panel.panes.subviews.compactMap { $0 as? SidebarDivider }.first, "find the movable split")
        let initial = panel.scratches.view.frame.height
        try expect(files !== tree && files.numberOfRows == 1 && tree.numberOfRows == 3 && divider.isMovable &&
                   panel.files.view.frame.maxY < panel.scratches.view.frame.minY, "draw a separate tree below Worktree")
        divider.onDrag?(-24)
        try expect(panel.scratches.view.frame.height == initial + 24, "grow the lower section with the divider")
        top.performClick(nil)
        try expect(panel.files.view.isHidden && !panel.scratches.view.isHidden && !divider.isMovable,
                   "collapse Worktree independently")
        bottom.performClick(nil)
        try expect(panel.files.view.isHidden && panel.scratches.view.isHidden, "collapse both trees independently")
        bottom.performClick(nil)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "New File…"))
        let field = try require(window.firstResponder as? NSTextView, "edit a project file name inline")
        try expect(top.isAccessibilityExpanded() && field.isFieldEditor && files.numberOfRows == 2 &&
                   files.selectedRow == 1 && tree.numberOfRows == 3 && panel.scratches.view.frame.height == initial + 24,
                   "place the draft inside Worktree, above the split, retaining the scratches and divider")
        let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53), "cancel a provisional row")
        field.keyDown(with: escape)
        try expect(files.numberOfRows == 1, "remove only the provisional file")
        bottom.performClick(nil)
        let option = "Show Scratches"
        try expect(menu.item(withTitle: option)?.state == .on, "offer to hide scratches")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: option))
        try expect(menu.item(withTitle: option)?.state == .off && bottom.isHiddenOrHasHiddenAncestor && divider.isHidden &&
                   panel.files.view.frame == panel.panes.bounds, "use the entire panel for files when scratches are hidden")
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.setFolder(document.folderURL)
        restored.restoreSidebar(document.sessionDocument())
        let saved = try require(restored.sidebar.worktreePanel, "restore the Worktree panel")
        try expect(!saved.showsScratches && !saved.layout.scratchesExpanded && saved.layout.scratchHeight == initial + 24,
                   "remember visibility, collapse state and divider height")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: option))
        bottom.performClick(nil)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "New Scratch…"))
        let scratchField = try require(window.firstResponder as? NSTextView, "edit a scratch name inline")
        try expect(bottom.isAccessibilityExpanded() && scratchField.isFieldEditor && files.numberOfRows == 1 &&
                   tree.numberOfRows == 4, "create a scratch only in its own section")
        scratchField.keyDown(with: escape)
        try expect(tree.numberOfRows == 3, "cancel the scratch draft")
    }

    private static func checkDelayedScratchRows(in app: Edit, folder: URL) async throws {
        let branch = folder.appending(path: "Branch", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: branch, withIntermediateDirectories: true)
        try Data().write(to: branch.appending(path: "Child.txt"))
        let document = app.makeDocument()
        defer { document.window.close() }
        document.setFolder(folder)
        let panel = WorktreeSidebar(document: document, app: app, layout: SessionWorktreeLayout())
        let browser = panel.files
        let host = try require(document.window.contentView, "host a native Worktree")
        panel.panes.frame = host.bounds
        host.addSubview(panel.panes)
        document.window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        document.window.orderBack(nil)
        document.window.layoutIfNeeded()
        browser.update(folder: folder, currentFile: nil)
        panel.setActive(true)
        let tree = browser.outline
        let top = try disclosure("Worktree", in: panel)
        let bottom = try disclosure("Scratches", in: panel)
        let divider = try require(panel.panes.subviews.compactMap { $0 as? SidebarDivider }.first, "find the divider")
        func filesOnly() -> Bool {
            top.isHiddenOrHasHiddenAncestor && bottom.isHiddenOrHasHiddenAncestor && divider.isHidden &&
                panel.scratches.view.isHidden && browser.view.frame == panel.panes.bounds
        }
        try expect(filesOnly(), "omit both headers and the divider while waiting for the first scratch list")
        try await waitFor("show the project before its first scratch result") { row(named: "Branch", in: tree) != nil }
        let branchRow = try require(row(named: "Branch", in: tree), "the first folder can expand")
        browser.toggleFolder(at: branchRow, animated: true)
        try await waitFor("begin the first disclosure with the scratch result still pending") { row(named: "Child.txt", in: tree) != nil }
        let reloads = browser.fullReloadCountForCheck
        panel.scratches.updateScratches([], current: nil)
        try expect(filesOnly() && browser.fullReloadCountForCheck == reloads && row(named: "Child.txt", in: tree) != nil &&
                   row(named: "Scratches", in: tree) == nil, "a delayed empty group preserves the native outline during disclosure")

        let path = ScratchStore.folderPath(for: folder)
        let first = ScratchFile(name: "First.txt", folderPath: path)
        panel.scratches.updateScratches([first], current: nil)
        let scratchTree = panel.scratches.outline
        try expect(!top.isHiddenOrHasHiddenAncestor && !bottom.isHiddenOrHasHiddenAncestor && !divider.isHidden &&
                   row(named: first.name, in: scratchTree) != nil, "show both headers and the divider with the first scratch")
        let second = ScratchFile(name: "Second.txt", folderPath: path)
        panel.scratches.updateScratches([first, second], current: nil)
        try expect(browser.fullReloadCountForCheck == reloads && row(named: second.name, in: scratchTree) != nil &&
                   row(named: "Child.txt", in: tree) != nil, "refresh only the scratch outline")
        panel.scratches.updateScratches([], current: nil)
        try expect(filesOnly() && scratchTree.numberOfRows == 0 && browser.fullReloadCountForCheck == reloads &&
                   row(named: "Child.txt", in: tree) != nil, "keep the open branch after removing the last scratch")
    }

    private static func click(_ row: Int, in tree: NSOutlineView, modifiers: NSEvent.ModifierFlags = []) throws {
        let window = try require(tree.window, "the tree belongs to a window")
        window.layoutIfNeeded()
        window.makeFirstResponder(tree)
        let down = try mouseEvent(.leftMouseDown, row: row, in: tree, modifiers: modifiers)
        let up = try mouseEvent(.leftMouseUp, row: row, in: tree, modifiers: modifiers)
        NSApp.postEvent(up, atStart: true)
        NSApp.postEvent(down, atStart: true)
        let queued = try require(NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast,
                                                 inMode: .default, dequeue: true), "the native mouse-down is queued")
        tree.mouseDown(with: queued)
    }

    private static func menu(at row: Int, in tree: NSOutlineView) throws -> NSMenu? {
        tree.menu(for: try mouseEvent(.rightMouseDown, row: row, in: tree))
    }

    private static func mouseEvent(_ type: NSEvent.EventType, row: Int, in tree: NSOutlineView,
                                   modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let window = try require(tree.window, "the event has a window")
        let frame = tree.frameOfCell(atColumn: 0, row: row)
        let location = tree.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        return try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                              clickCount: 1, pressure: 1), "the outline mouse event is available")
    }

    static func row(named name: String, in tree: NSOutlineView) -> Int? {
        (0..<tree.numberOfRows).first { title(at: $0, in: tree) == name }
    }

    private static func selection(in tree: NSOutlineView) -> [String] {
        tree.selectedRowIndexes.compactMap { title(at: $0, in: tree) }
    }

    private static func title(at row: Int, in tree: NSOutlineView) -> String? {
        (tree.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
    }

    private static func waitFor(_ detail: String, until condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        throw Failure(detail)
    }

    private static func require<T>(_ value: T?, _ detail: String) throws -> T {
        guard let value else { throw Failure(detail) }
        return value
    }

    private static func expect(_ condition: Bool, _ detail: String) throws {
        guard condition else { throw Failure(detail) }
    }

    private struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { "Scratch tree check: \(detail)" }
    }
}
