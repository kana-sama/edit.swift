import AppKit

@MainActor
enum SourceControlCheck {
    private static let workingSubject = "feat(editor)!: Working change"
    private static let reviewURL = "https://example.com/review/very-long-thread-identifier-747f-bde0-fe7e80dc69da"

    static func run(in app: Edit, render: (NSWindow) throws -> Void) async throws {
        guard let executable = await JJRepository.executable else { return }
        let fixture = FileManager.default.temporaryDirectory.appending(path: "Edit Jujutsu \(UUID())")
        let folder = fixture.appending(path: "Project")
        let nested = folder.appending(path: "Notes")
        let plain = fixture.appending(path: "Plain")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: false)
        let file = nested.appending(path: "Tracked.txt")
        let binary = nested.appending(path: "Shader.spv")
        let liveFile = nested.appending(path: "Live.txt")
        let removed = folder.appending(path: "Removed.txt")
        let original = (1...18).map { "Line \($0)\n" }.joined()
        let removedText = String(repeating: "Removed from the working change. ", count: 10) + "\n"
        try await command(executable, folder, ["git", "init", "--colocate"])
        try original.write(to: file, atomically: true, encoding: .utf8)
        try "Clean working file\n".write(to: liveFile, atomically: true, encoding: .utf8)
        try removedText.write(to: removed, atomically: true, encoding: .utf8)
        try await command(executable, folder, ["describe", "-m", "Base"])
        let now = Date.now
        let historicalCreated = now.addingTimeInterval(-50 * 3600).ISO8601Format()
        try await command(executable, folder, ["--config", #"debug.commit-timestamp="\#(historicalCreated)""#,
                                               "new", "-m", "Historical change\n\nAcknowledgement-For-Historical-Revision: Accepted"])
        let historical = original.replacingOccurrences(of: "Line 8\n", with: "Historical line\n")
        try historical.write(to: file, atomically: true, encoding: .utf8)
        try Data([3, 2, 35, 7, 0, 255, 0, 0]).write(to: binary)
        let description = "\(workingSubject)\n\nA long description starts with [Guide](https://example.com/guide) and https://example.com/plain.\n"
            + "\n- First item\n  continues onto a second source line.\n  * Nested item\n\n"
            + "1. First numbered item\n2. Second numbered item\n10. Tenth numbered item\n\n"
            + "Co-authored-by: Example in the body <example@example.com>\nThis is a quoted example.\n"
            + String(repeating: "A long description stays in the popover.\n", count: 150)
            + "Remaining: one task\n  - The end of the working description.\n"
            + "Co-authored-by: Ada Finch <ada@example.com>\nSigned-off-by: Reviewer <reviewer@example.com>\n"
            + "Reviewed-on: \(reviewURL)\n  Review continued.\n"
            + "co-authored-by: Casey Chen <casey@example.com>\n"
        let historicalModified = now.addingTimeInterval(-(2 * 3600 + 5 * 60)).ISO8601Format()
        try await command(executable, folder, ["--config", #"debug.commit-timestamp="\#(historicalModified)""#,
                                               "new", "-m", description])
        try await command(executable, folder, ["bookmark", "create", "review/jj-sidebar-layout-with-a-long-bookmark", "-r", "@"])
        try await command(executable, folder, ["bookmark", "create", "zz-review", "-r", "@"])
        try await command(executable, folder, ["new", "--no-edit", "-m", "Side branch", "@--"])
        let working = historical.replacingOccurrences(of: "Line 3\n", with: "Working line 3\n")
            .replacingOccurrences(of: "Line 14\n", with: "Working line 14\n")
        try working.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: removed)
        try await command(executable, folder, ["util", "snapshot"])
        guard let workspace = await JJRepository.discover(at: nested) else { throw Failure("resolve the enclosing workspace") }
        let head = try await JJRepository.operation(in: workspace)

        let document = app.makeDocument()
        defer { document.window.close() }
        guard let menu = NSApplication.shared.mainMenu,
              let viewMenu = menu.item(withTitle: "View")?.submenu,
              let focus = viewMenu.item(withTitle: "Open Jujutsu"),
              let previous = menu.items.compactMap(\.submenu).lazy.compactMap({ $0.item(withTitle: "Find Previous") }).first,
              let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                             windowNumber: document.window.windowNumber, context: nil, characters: "G",
                                             charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5) else {
            throw Failure("find the Focus Jujutsu command and its shortcut")
        }
        try expect(!app.validateUserInterfaceItem(focus) && previous.keyEquivalent.isEmpty,
                   "leave Shift-Command-G unassigned without an open folder")
        _ = try await app.openFile(nested, in: document)
        try expect(app.validateUserInterfaceItem(focus) && focus.keyEquivalent == "g" &&
                   focus.keyEquivalentModifierMask == [.command, .shift] && previous.keyEquivalent.isEmpty,
                   "assign Shift-Command-G to Focus Jujutsu in a nested workspace folder")
        try expect(app.routeWindowEvent(shortcut) != nil && viewMenu.performKeyEquivalent(with: shortcut), "dispatch Shift-Command-G through the View menu")
        guard let panel = document.sourceControlSidebar else { throw Failure("open Jujutsu from the shortcut, current mode \(document.sidebarMode.title)") }
        document.window.layoutIfNeeded()
        guard let sidebarMenu = document.window.toolbar?.items.compactMap({ $0 as? SidebarMenuItem }).first(where: { $0.modePicker != nil }) else {
            throw Failure("install the Jujutsu sidebar switcher")
        }
        try expect(document.sidebarMode.title == "Jujutsu" && sidebarMenu.modePicker?.selectedItem?.title == "Jujutsu",
                   "show the Jujutsu title in the switcher")
        try await waitFor("show the working change and both changed paths") {
            panel.selection?.isWorkingCopy == true && panel.detail?.files.count == 2
        }
        try expect(document.window.firstResponder === panel.graphView.table, "move keyboard focus to the graph when it loads")
        try expect(viewMenu.performKeyEquivalent(with: shortcut) && document.isSidebarVisible &&
                   document.window.firstResponder === document.contentResponder, "return focus to the document without closing Jujutsu")
        try expect(viewMenu.performKeyEquivalent(with: shortcut) && document.window.firstResponder === panel.graphView.table,
                   "focus the graph again with the same shortcut")
        document.window.layoutIfNeeded()
        try expect(panel.graphView.revisions.contains { $0.subject == "Historical change" }, "show multiple revisions in the graph")
        try expect(panel.graphView.revisions.filter(\.isWorkingCopy).count == 1, "mark exactly one working-copy graph node")
        try checkLayout(in: document, panel: panel)
        try await checkRevisionHover(panel.graphView.revisions, in: document, app: app)
        try await checkRevsets(in: document, panel: panel, workspace: workspace, app: app)

        let tree = panel.fileTree.outline
        try open("Tracked.txt", in: panel.fileTree)
        do {
            try await waitFor("open and expand both working-file hunks") {
                guard document.editor.isEditable, document.fileURL == FileBuffer.canonicalURL(file),
                      let diff = document.editor.jjInlineDiff, document.editor.jjLineMarks.count == 2 else { return false }
                return document.editor.jjLineMarks.allSatisfy { diff.expandedRegion(for: $0) != nil }
            }
        } catch {
            let expanded = document.editor.jjInlineDiff?.hasExpandedHunks == true
            let marks = document.editor.jjLineMarks
            throw Failure("\(error.localizedDescription) (file \(document.fileURL?.path ?? "none"), editable \(document.editor.isEditable), marks \(marks), expanded \(expanded))")
        }
        try expect(document.sourceControlRevisionBanner == nil, "leave the ordinary editor free of a revision banner")
        try expect(try await JJRepository.operation(in: workspace) == head, "leave repository history unchanged by inspection")
        let fileUndo = try await JJSourceControlOperations.preview(.undo, in: workspace)
        try expect(fileUndo.fileEffects.count == 2, "preview both working-copy file effects for Undo")
        try SourceControlPopoverCheck.run(preview: fileUndo)
        guard let currentFileRow = row(named: "Tracked.txt", in: tree) else { throw Failure("find a working file for the context menu") }
        guard let removedFileRow = row(named: "Removed.txt", in: tree) else { throw Failure("find the unselected deleted file") }
        try SidebarFileTreeCheck.checkNameWidths(in: tree, rows: [currentFileRow, removedFileRow])
        try expect(panel.fileTree.menu(at: currentFileRow)?.item(withTitle: "Discard File Changes…")?.isEnabled == true,
                   "offer to discard changes to a file in @")
        try open("Removed.txt", in: panel.fileTree)
        try await waitFor("open the deleted working-copy file as read-only") {
            document.sourceControlRevisionBanner != nil && !document.editor.isEditable &&
                document.editor.jjInlineDiff?.hasExpandedHunks == true
        }
        try expect(row(named: "Removed.txt", in: tree) != nil, "keep a deleted row in the shared outline")
        guard let wordWrap = viewMenu.item(withTitle: "Toggle Word Wrap"), let wrapAction = wordWrap.action,
              let wrapCommand = ControlCommand.fromMenu(menu).first(where: { $0.item === wordWrap }),
              let deletion = JJLineDiff.analyze(base: removedText, current: "", isConflicted: false, recordedConflict: nil).hunks.first,
              let removedDiff = document.editor.jjInlineDiff else { throw Failure("find word wrap and the deleted text") }
        try expect(app.validateUserInterfaceItem(wordWrap) && wordWrap.state == .off &&
                   NSApp.sendAction(wrapAction, to: wordWrap.target, from: wordWrap),
                   "toggle word wrap from View for a deleted revision file")
        document.window.layoutIfNeeded()
        removedDiff.layout()
        guard let firstRemoved = removedDiff.removedCaretRect(key: deletion.baseRange, offset: 0),
              let lastRemoved = removedDiff.removedCaretRect(key: deletion.baseRange, offset: removedText.utf16.count - 2) else {
            throw Failure("lay out both ends of the removed line")
        }
        try expect(app.validateUserInterfaceItem(wordWrap) && wordWrap.state == .on &&
                   !document.editor.isEditable && !document.scrollView.hasHorizontalScroller &&
                   lastRemoved.minY > firstRemoved.minY,
                   "the read-only removed line wraps into selectable rows")
        try render(document.window)

        guard let historyRow = panel.graphView.revisions.firstIndex(where: { $0.subject == "Historical change" }) else {
            throw Failure("find the history row")
        }
        let history = panel.graphView.revisions[historyRow]
        guard let badge = changeBadge(in: panel) else { throw Failure("find the selected change badge") }
        let workingLabel = badge.accessibilityLabel()
        let contextMenu = panel.graphView.table.menuForRow?(historyRow)
        try expect(contextMenu?.item(withTitle: "Squash into Parent")?.isEnabled == true && contextMenu?.item(withTitle: "Abandon Change…")?.isEnabled == true,
                   "offer change actions when opening the context menu on an unselected row")
        document.window.layoutIfNeeded()
        let previousTitle = button(in: panel.view, where: { $0.title == workingSubject })
        try expect(previousTitle?.isAccessibilityEnabled() == false &&
                   !panel.fileTree.view.isHidden && row(named: "Removed.txt", in: tree) != nil && !tree.isEnabled &&
                   badge.accessibilityLabel() == workingLabel && badge.badgeFillColor == NSColor.systemBlue.withAlphaComponent(0.20),
                   "keep the complete previous Change pane visible while the next detail loads")
        try await waitFor("browse a historical change while keeping the working-copy pointer") {
            panel.selection?.subject == "Historical change" && panel.detail?.files.count == 2
        }
        try expect(panel.graph?.workingCopy.subject == workingSubject, "keep @ distinct from graph selection")
        try expect(badge.accessibilityLabel() == history.shortID && badge.badgeFillColor == NSColor.labelColor.withAlphaComponent(0.10),
                   "show the historical change in a neutral badge when its details appear")
        try open("Tracked.txt", in: panel.fileTree)
        try await waitFor("open historical text with a revision banner and expanded diff") {
            document.sourceControlRevisionBanner != nil && !document.editor.isEditable &&
                document.editor.string == historical && document.editor.jjInlineDiff?.hasExpandedHunks == true
        }
        try render(document.window)
        let viewport = document.scrollView.contentView.bounds
        try expect(viewport.width > 100 && viewport.height > 100 && !document.scrollView.isHiddenOrHasHiddenAncestor,
                   "give historical text a visible editor viewport (\(viewport), \(document.scrollView.frame))")
        try checkReadOnlyStatus(in: document, over: document.scrollView)
        try expect(!document.editor.wrapsWords && wrapCommand.isAvailable(in: document, focus: document.editor),
                   "the historical file has its own setting and offers wrap in Command Mode")
        wrapCommand.run(in: document)
        try expect(document.editor.wrapsWords && !document.editor.isEditable && document.editor.string == historical,
                   "Command Mode changes the presentation of a historical file")
        if let historicalFileRow = row(named: "Tracked.txt", in: tree) {
            try expect(panel.fileTree.menu(at: historicalFileRow) == nil, "keep historical file rows free of working-copy mutations")
        }
        try open("Shader.spv", in: panel.fileTree)
        try await waitFor("show an explanation in the binary revision preview") {
            document.sourceControlRevisionBanner != nil && document.isShowingFilePreview &&
                descendant(of: document.contentResponder) { (label: NSTextField) in
                    label.stringValue == "A text diff is unavailable for this file."
                } != nil
        }
        try checkReadOnlyStatus(in: document, over: document.contentResponder)
        try expect(!app.validateUserInterfaceItem(wordWrap), "word wrap requires a text buffer")
        try open("Tracked.txt", in: panel.fileTree)
        try await waitFor("restore the historical text after a binary preview") {
            !document.isShowingFilePreview && document.editor.string == historical && document.editor.wrapsWords
        }

        try await command(executable, folder, ["describe", "-m", "Renamed at the terminal"])
        try await waitFor("refresh the external operation without changing the selected revision") {
            panel.graph?.workingCopy.subject == "Renamed at the terminal" && panel.selection?.subject == "Historical change"
        }
        let changedHead = try await JJRepository.operation(in: workspace)
        let undo = try await JJSourceControlOperations.preview(.undo, in: workspace)
        try expect(undo.fileEffects.isEmpty && !undo.revisionEffects.isEmpty, "preview a description-only operation as a graph change")
        try expect(try await JJRepository.operation(in: workspace) == changedHead, "leave the operation head unchanged while previewing Undo")
        try await checkOperationDirection(in: document.window, panel: panel)

        guard let previousWorking = panel.graph?.workingCopy, let activate = panel.graphView.onEdit else {
            throw Failure("find the working copy before activating the historical file")
        }
        activate(history)
        try await waitFor("activate a mutable change immediately and promote its open file with hunks expanded") {
            document.window.attachedSheet == nil && document.editor.isEditable &&
                document.sourceControlRevisionBanner == nil && document.editor.string == historical &&
                document.fileURL == FileBuffer.canonicalURL(file) && document.editor.jjInlineDiff?.hasExpandedHunks == true &&
                document.editor.wrapsWords
        }
        try await command(executable, folder, ["edit", previousWorking.changeID])
        try await waitFor("demote the open file to its historical revision after a terminal checkout") {
            !document.editor.isEditable && document.sourceControlRevisionBanner != nil &&
                document.editor.string == historical && document.editor.jjInlineDiff?.hasExpandedHunks == true &&
                panel.graph?.workingCopy.changeID == previousWorking.changeID
        }

        guard let currentRow = panel.graphView.revisions.firstIndex(where: \.isWorkingCopy) else {
            throw Failure("find the working copy after Redo")
        }
        panel.graphView.table.selectRowIndexes(IndexSet(integer: currentRow), byExtendingSelection: false)
        try await waitFor("return to the working change’s tree") { panel.selection?.isWorkingCopy == true && panel.detail != nil }
        try open("Tracked.txt", in: panel.fileTree)
        try await waitFor("return from the revision preview to the live editor") {
            document.editor.isEditable && document.sourceControlRevisionBanner == nil && document.editor.string == working
        }
        try expect(document.editor.wrapsWords, "working-copy and historical views use the same file setting")
        wrapCommand.run(in: document)
        _ = try await app.openFile(liveFile, in: document)
        let beforeTyping = try await JJRepository.operation(in: workspace)
        let typedAt = ContinuousClock.now
        document.editor.insertText("Unsaved\n", replacementRange: NSRange(location: 0, length: 0))
        try await waitFor("show an unsaved edit in the changed-file outline") { row(named: "Live.txt", in: tree) != nil }
        print("Jujutsu unsaved file row: \(typedAt.duration(to: .now)).")
        try expect(try await JJRepository.operation(in: workspace) == beforeTyping, "leave history untouched while showing a buffer edit")
        document.editor.undoManager?.undo()
        try await waitFor("remove the working file from the outline after undoing its buffer edit") { row(named: "Live.txt", in: tree) == nil }

        let external = folder.appending(path: "External.txt")
        let savedAt = ContinuousClock.now
        try "Saved outside the editor\n".write(to: external, atomically: true, encoding: .utf8)
        try await waitFor("show a disk change without a terminal command") {
            row(named: "External.txt", in: tree) != nil && tree.isEnabled
        }
        print("Jujutsu on-disk file row: \(savedAt.duration(to: .now)).")
        guard let externalRow = row(named: "External.txt", in: tree),
              let discard = panel.fileTree.menu(at: externalRow)?.item(withTitle: "Discard File Changes…")?.representedObject as? SourceControlFileRestore else {
            throw Failure("offer a path-scoped restore for an added file")
        }
        try await discard.discardChanges()
        try await waitFor("remove only the discarded path from the changed-file outline") {
            row(named: "External.txt", in: tree) == nil && row(named: "Tracked.txt", in: tree) != nil && tree.isEnabled
        }
        try expect(!FileManager.default.fileExists(atPath: external.path) && (try? String(contentsOf: file, encoding: .utf8)) == working,
                   "discard the selected added file and preserve unrelated changes")
        try await command(executable, folder, ["tag", "set", "read-only-description", "-r", history.changeID])
        try await waitFor("mark the historical change immutable for the description check") {
            panel.graphView.revisions.contains { $0.changeID == history.changeID && $0.isImmutable } &&
                panel.selection?.isWorkingCopy == true && panel.detail != nil && panel.graphView.table.isEnabled
        }
        try await checkDescription(in: document.window, panel: panel)
        try await command(executable, folder, ["tag", "delete", "read-only-description"])
        try await checkDetailTransitions(panel, executable: executable, folder: folder)
        document.setFolder(plain)
        try expect(document.isSidebarVisible && document.sidebarMode == .worktree && sidebarMenu.menu.item(withTitle: "Jujutsu")?.isEnabled == false,
                   "leave Jujutsu and disable its switcher item when leaving the workspace")
        try expect(!app.validateUserInterfaceItem(focus) && focus.keyEquivalent.isEmpty && previous.keyEquivalent.isEmpty,
                   "keep Shift-Command-G reserved for Jujutsu after leaving the workspace")
        app.focusJujutsu(nil)
        try expect(document.sidebarMode == .worktree, "ignore a direct focus command outside a workspace")
        try await checkImmutableActivation(executable: executable, workspace: workspace, changeID: history.changeID, file: file)
        try await checkPublishedLinks(executable: executable, folder: fixture.appending(path: "Origin links"))
        try await checkConflicts(in: app, executable: executable, folder: fixture.appending(path: "Conflicts"), render: render)
        try await checkModeSelector()
    }

    private static func checkConflicts(in app: Edit, executable: URL, folder: URL, render: (NSWindow) throws -> Void) async throws {
        try checkPendingConflictFragments()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await command(executable, folder, ["git", "init", "--colocate"])
        let file = folder.appending(path: "Conflict.swift")
        let finalLine = folder.appending(path: "End.txt")
        let literal = folder.appending(path: "Marker Example.txt")
        let prefixes = folder.appending(path: "Diff Prefixes.txt")
        let repeatedInsertion = folder.appending(path: "Repeated Insertion.txt")
        func source(_ value: String) -> String {
            "let first = \"\(value)\"\nlet commentTarget = true\n" + (1...9).map { "// Unchanged \($0)\n" }.joined() +
                "let last = (x: \(value == "Alpha" ? 1 : 0), y: \(value == "Beta" ? 2 : 0), z: \(value == "Gamma" ? 3 : 0))\n"
        }
        try source("Base").write(to: file, atomically: true, encoding: .utf8)
        try "Base".write(to: finalLine, atomically: true, encoding: .utf8)
        try "line 2\n".write(to: repeatedInsertion, atomically: true, encoding: .utf8)
        func contextDiff(_ side: String) -> String {
            side == "Alpha" ? "    replacement version\n    and another row\n    ends differently\n" :
                "    first := \(side)\n    context stays 🧭\n\n    last := \(side)\n"
        }
        try contextDiff("base").write(to: prefixes, atomically: true, encoding: .utf8)
        let example = "<<<<<<< example\n+++++++ First\na\n%%%%%%% diff from: Base\n-b\n+c\n context\n>>>>>>> example ends\n"
        try example.write(to: literal, atomically: true, encoding: .utf8)
        try await command(executable, folder, ["bookmark", "create", "base"])
        for (side, line) in [("Alpha", "line 22"), ("Beta", "LINE 2"), ("Gamma", "my line 2")] {
            try await command(executable, folder, ["new", "base", "-m", side])
            try source(side).write(to: file, atomically: true, encoding: .utf8)
            try (side == "Alpha" ? side + "\n" : side).write(to: finalLine, atomically: true, encoding: .utf8)
            try (line + "\n").write(to: repeatedInsertion, atomically: true, encoding: .utf8)
            try contextDiff(side).write(to: prefixes, atomically: true, encoding: .utf8)
            try await command(executable, folder, ["bookmark", "create", side])
        }
        try await command(executable, folder, ["new", "Alpha", "Beta", "Gamma", "-m", "Conflicting merge"])
        guard let workspace = await JJRepository.discover(at: folder) else { throw Failure("discover the conflict fixture") }
        let graph = try await JJSourceControlRepository.graph(in: workspace, revset: "all()")
        func blocks(_ text: String) -> [JJConflict] {
            JJLineDiff.analyze(base: nil, current: text, isConflicted: true, recordedConflict: text).conflicts
        }
        let noFinalNewline = try String(contentsOf: finalLine, encoding: .utf8)
        guard let end = blocks(noFinalNewline).first, let snapshot = end.rendered(as: .snapshot),
              let back = blocks(snapshot).first?.rendered(as: .diff) else { throw Failure("convert a conflict at EOF") }
        try expect(end.sides.map(\.text) == ["Alpha\n", "Beta", "Gamma"] && blocks(back).first?.sides == end.sides,
                   "preserve all sides and their final newlines when changing format")
        try back.write(to: finalLine, atomically: true, encoding: .utf8)
        try await command(executable, folder, ["util", "snapshot"])
        let snapshotOperation = try await JJRepository.operation(in: workspace)
        let preserved = try await JJRepository.read(workspace, at: snapshotOperation)
        try expect(preserved.commitID == graph.workingCopy.id, "keep the same jj commit after a marker-only rewrite")

        var cachedOperation: String?
        let warmObserver = app.jjChanges.subscribe(to: workspace) { cachedOperation = $0?.repository.operationID }
        defer { app.jjChanges.unsubscribe(warmObserver) }
        try await waitFor("warm the repository observer cache") { cachedOperation == snapshotOperation }
        var validatedOperation: String?
        let validatedObserver = app.jjChanges.subscribe(to: workspace, openingOperation: String(repeating: "0", count: 128)) {
            validatedOperation = $0?.repository.operationID
        }
        defer { app.jjChanges.unsubscribe(validatedObserver) }
        try expect(validatedOperation == nil, "avoid applying a different cached operation to the opening presentation")
        try await waitFor("deliver the current operation after validating the observer cache") { validatedOperation == snapshotOperation }

        let document = app.makeDocument()
        defer { document.window.close() }
        var wideFrame = document.window.frame
        wideFrame.size.width = 1040 + (try HeaderCheck.panelControlWidth(in: document.window)) + 8
        document.window.setFrame(wideFrame, display: false)
        _ = try await app.openFile(folder, in: document)
        document.toggleSidebarFocus(.sourceControl)
        _ = try await app.openFile(literal, in: document)
        try expect(document.editor.string == example && document.conflictPanel == nil &&
                   document.scrollView.additionalSafeAreaInsets.top == 0,
                   "open a regular jj file containing literal markers without conflict controls")
        document.editor.insertText("x", replacementRange: NSRange(location: 0, length: 1))
        try expect(document.editor.string == "x" + String(example.dropFirst()), "allow edits to literal markers in an ordinary file")
        document.editor.undoManager?.undo()
        try expect(document.editor.string == example, "restore the literal-marker example with ordinary Undo")
        guard case .text(let buffer) = try await Edit.readForOpening(file) else {
            throw Failure("read the conflicted text fixture")
        }
        try expect(await document.open(.buffer(buffer)) { true }, "open the working-copy conflict through the editor")
        guard let panel = document.conflictPanel,
              let format: ModeSelector = descendant(of: panel, where: { $0.identifier?.rawValue == "JujutsuConflictFormat" }),
              let sidebar = document.sourceControlSidebar else {
            throw Failure("install the conflict controls before presenting the opened buffer")
        }
        try checkDocumentHeader([panel], over: document.scrollView, in: document)
        func firstLineY() -> CGFloat? {
            guard let firstLine = document.editor.laidOutLineBounds(at: 0) else { return nil }
            return document.editor.convert(firstLine, to: document.editorContentView).midY
        }
        guard let openingLineY = firstLineY() else { throw Failure("lay out the conflict text in its first frame") }
        try await waitFor("install live editor marks after opening the conflict") {
            document.editor.isEditable && document.editor.jjLineMarks.contains { $0.kind == .conflict }
        }
        try expect(document.conflictPanel === panel && firstLineY().map { abs($0 - openingLineY) < 1 } == true,
                   "keep the original conflict controls and line position when the live analysis arrives")
        try await waitFor("show the conflict cross next to the selected change ID") {
            guard let identity = changeBadge(in: sidebar),
                  let icon: NSImageView = descendant(of: identity, where: { $0.identifier?.rawValue == "JujutsuConflictIcon" }) else {
                return false
            }
            identity.layoutSubtreeIfNeeded()
            return !icon.isHiddenOrHasHiddenAncestor && icon.frame.width >= 10
        }
        let editor = document.editor
        guard let undo = editor.undoManager else { throw Failure("find the conflict editor's undo manager") }
        let original = editor.string
        let originalBlocks = document.displayedConflicts
        try expect(document.textWithConflictPrefixes == buffer.text && !document.window.isDocumentEdited,
                   "keep the newly projected conflict clean and reconstruct its original materialized text")
        try expect(originalBlocks.count == 2 && originalBlocks.allSatisfy { $0.sides.count == 3 && $0.style == .diff },
                   "read every block and every side from a jj diff conflict")
        let commentTarget = (original as NSString).range(of: "let commentTarget = true")
        let scroll = document.scrollView
        func gutterIsAligned() throws -> Bool {
            guard let start = document.displayedConflicts.last?.range.location, start > 0 else { return false }
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            func hasPurpleStripe(at offset: Int) throws -> Bool {
                guard let row = editor.laidOutLineBounds(at: offset) else { throw Failure("lay out the conflict gutter row") }
                let gutterX = editor.convert(scroll.visibleContentOrigin, to: scroll).x
                let rect = NSRect(x: max(gutterX, scroll.contentView.frame.minX) + 2,
                                  y: scroll.convert(row, from: editor).midY - 3, width: 3, height: 6)
                guard let bitmap = scroll.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure("capture the conflict gutter") }
                scroll.cacheDisplay(in: rect, to: bitmap)
                return (0..<bitmap.pixelsHigh).contains { y in
                    (0..<bitmap.pixelsWide).contains { x in
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                        return min(color.redComponent, color.blueComponent) > color.greenComponent + 0.22
                    }
                }
            }
            return try !hasPurpleStripe(at: start - 1) && hasPurpleStripe(at: start)
        }
        func unchangedCommentColor() -> NSColor? {
            let range = (editor.string as NSString).range(of: "// Unchanged 1")
            guard range.location != NSNotFound, let manager = editor.textLayoutManager else { return nil }
            return SyntaxCheck.renderingForeground(at: range.upperBound - 1, in: manager)
        }
        try expect(commentTarget.location != NSNotFound, "find the line to comment out between conflict blocks")
        editor.scrollRangeToVisible(commentTarget)
        try await waitFor("paint the unchanged Swift comment before the edit") {
            unchangedCommentColor() == SyntaxColor.comment.nativeColor
        }
        let originBeforeGutterCheck = scroll.visibleContentOrigin
        editor.scrollRangeToVisible(NSRange(location: originalBlocks[1].range.location, length: 0))
        try expect(try gutterIsAligned(), "paint the stripe starting on the opening conflict marker")
        editor.setSelectedRange(NSRange(location: commentTarget.location, length: 0))
        editor.toggleLineComments(nil)
        let alignedAfterComment = try gutterIsAligned()
        if !alignedAfterComment { try render(document.window) }
        try expect(alignedAfterComment, "keep the first frame of the purple gutter aligned after Toggle Line Comments")
        let keptCommentColor = unchangedCommentColor() == SyntaxColor.comment.nativeColor
        if !keptCommentColor { try render(document.window) }
        try expect(keptCommentColor && editor.string.contains("// let commentTarget = true"),
                   "keep the following comment colored at its new text offsets in the first frame")
        undo.undo()
        try expect(editor.string == original && unchangedCommentColor() == SyntaxColor.comment.nativeColor,
                   "preserve the following comment color on Undo before reanalysis")
        try expect(try gutterIsAligned(), "keep the purple gutter aligned on Undo before reanalysis")
        undo.removeAllActions()
        scroll.scrollToVisibleContentOrigin(originBeforeGutterCheck)
        guard let navigation: NSView = descendant(of: panel, where: { $0.identifier?.rawValue == "JujutsuConflictNavigation" }),
              let next: NSButton = descendant(of: navigation, where: { $0.identifier?.rawValue == "JujutsuNextConflict" }),
              let menu: NSPopUpButton = descendant(of: panel, where: { $0.identifier?.rawValue == "JujutsuConflictFormatMenu" }) else {
            throw Failure("find the conflict navigation")
        }
        guard let pending: NSButton = descendant(of: panel, where: { $0.identifier?.rawValue == "JujutsuPendingChanges" }),
              let pendingCell = pending.cell as? NSButtonCell else {
            throw Failure("find Pending Changes beside the format control")
        }
        func checkDimPadding() throws {
            let icon = pendingCell.imageRect(forBounds: pending.bounds)
            if pending.title.isEmpty {
                try expect(!icon.isEmpty && abs(icon.midX - pending.bounds.midX) < 0.5,
                           "center the dim icon when the label is hidden")
            } else {
                let title = pendingCell.titleRect(forBounds: pending.bounds)
                let content = icon.union(title)
                let left = content.minX - pending.bounds.minX
                let right = pending.bounds.maxX - content.maxX
                let gap = max(title.minX - icon.maxX, icon.minX - title.maxX)
                try expect(left >= 6 && abs(right - left) < 0.5 && abs(gap - 5) < 0.5,
                           "give the dim icon and title even padding and a compact gap (\(left), \(right))")
            }
        }
        try expect(pending.state == .off && pending.isEnabled, "offer Pending Changes as an optional diff view")
        try checkDimPadding()
        try expect(format.isHidden == false && menu.isHidden && menu.itemTitles == ["Diff", "Snapshot"],
                   "show the wide segments and keep only the two format choices in the compact menu")
        var narrowFrame = wideFrame
        narrowFrame.size.width = 580
        document.window.setFrame(narrowFrame, display: false)
        document.titleBar.resize()
        guard let inspector = document.window.toolbar?.items.first(where: {
            $0.itemIdentifier == DocumentTitleBar.rightPanelItemIdentifier
        })?.view as? PanelToolbarControls else { throw Failure("find the right panel toggle") }
        try checkDocumentHeader([panel, document.languageFeatures.statusButton, inspector.toggle], over: scroll, in: document)
        try expect(format.isHidden && !menu.isHidden && menu.titleOfSelectedItem == "Diff" &&
                   next.isEnabled && !next.isHiddenOrHasHiddenAncestor,
                   "keep navigation inline beside the selected format in a narrow header")
        try expect(panel.convert(pending.bounds, from: pending).maxX <= panel.convert(menu.bounds, from: menu).minX,
                   "place the dim toggle immediately before the active format control")
        try checkDimPadding()
        try render(document.window)
        document.window.setFrame(wideFrame, display: false)
        document.titleBar.resize()
        document.window.layoutIfNeeded()
        try expect(!format.isHidden && menu.isHidden && format.selectedSegment == 0,
                   "restore the segments and keep the selected format when room returns")
        try render(document.window)
        func actionBars() -> [JJConflictActions] { editor.subviews.compactMap { $0 as? JJConflictActions } }
        func headerBounds(_ anchor: NSRange) -> NSRect? {
            guard let first = editor.laidOutLineBounds(at: anchor.location),
                  let last = editor.laidOutLineBounds(at: NSMaxRange(anchor) - 1) else { return nil }
            return first.union(last)
        }
        func actionBars(on anchor: NSRange) -> [NSView] {
            guard let band = headerBounds(anchor) else { return [] }
            return actionBars().filter { abs($0.frame.midY - band.midY) < 0.5 }
        }
        func button(_ label: String, on anchor: NSRange) -> NSButton? {
            actionBars(on: anchor).lazy.compactMap { view in
                let match: NSButton? = descendant(of: view, where: { $0.title == label })
                return match
            }.first
        }
        func snapshotAnchor(_ conflict: JJConflict) throws -> NSRange {
            guard let anchor = conflict.segments.first(where: { $0.kind == .snapshot(side: conflict.resultSide) })?.anchor else {
                throw Failure("find the editable snapshot marker")
            }
            return anchor
        }
        func checkActions(_ conflict: JJConflict) throws {
            let primary = try snapshotAnchor(conflict)
            var expected = [(anchor: primary, title: "Mark Resolved")]
            for segment in conflict.segments {
                if case .diff = segment.kind { expected.append((segment.anchor, "Apply Diff")) }
            }
            guard let block = headerBounds(conflict.range) else { throw Failure("lay out the entire conflict") }
            let inBlock = actionBars().filter { $0.frame.midY >= block.minY && $0.frame.midY <= block.maxY }
            try expect(inBlock.count == expected.count, "show only one action for the editable snapshot and each diff")
            for (anchor, title) in expected {
                try expect(actionBars(on: anchor).count == 1 && button(title, on: anchor) != nil,
                           "center \(title) vertically across its entire marker band")
            }
        }
        func markerCount(_ anchor: NSRange) -> Int {
            (editor.string as NSString).substring(with: anchor).filter(\.isNewline).count + 1
        }
        func checkActionScrolling(on anchor: NSRange) throws {
            guard let band = headerBounds(anchor), let action = actionBars(on: anchor).first,
                  let control = button("Apply Diff", on: anchor) else { throw Failure("find the scrolling diff action") }
            if let parent = scroll.superview {
                let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
                try expect(scroll.hitTest(parent.convert(center, from: control)) === control,
                           "route native pointer events to the button over the text view")
            }
            let original = scroll.visibleContentOrigin
            let before = scroll.convert(action.bounds, from: action)
            let textBefore = scroll.convert(band, from: editor)
            defer { scroll.scrollToVisibleContentOrigin(original) }
            scroll.scrollToVisibleContentOrigin(NSPoint(x: original.x, y: original.y + 24))
            let after = scroll.convert(action.bounds, from: action)
            let textAfter = scroll.convert(band, from: editor)
            try expect(abs(textAfter.midY - textBefore.midY) > 1 && abs(after.midY - textAfter.midY) < 0.5 && before.minX == after.minX,
                       "move the action with its text in the same scroll update, without waiting for a layout pass")
        }
        func reveal(_ range: NSRange) {
            let caret = NSRange(location: range.location, length: 0)
            editor.setCaretSelections([caret])
            editor.scrollRangeToVisible(caret)
        }
        func click(_ label: String, on anchor: NSRange) async throws {
            reveal(anchor)
            try await waitFor("enable \(label) at the conflict row") { button(label, on: anchor)?.isEnabled == true }
            button(label, on: anchor)?.performClick(nil)
        }
        func edit(_ range: NSRange, with text: String, actionName: String) throws {
            let caret = NSRange(location: range.location + text.utf16.count, length: 0)
            try expect(editor.applyMultiEdits([EditorTextEdit(range: range, text: text)], selections: [caret], actionName: actionName),
                       "edit conflict fixture text for \(actionName)")
        }
        try expect(format.buttonForCheck(at: 0).title == "Diff" && format.buttonForCheck(at: 1).title == "Snapshot",
                   "keep two direct format choices in the top panel")
        guard let firstDiff = originalBlocks[0].segments.first(where: { if case .diff = $0.kind { true } else { false } }),
              let firstResult = originalBlocks[0].resultRange else { throw Failure("find the first diff and result rows") }
        let firstSnapshot = try snapshotAnchor(originalBlocks[0])
        reveal(firstSnapshot)
        try await waitFor("show actions on the diff and editable snapshot markers") {
            button("Apply Diff", on: firstDiff.anchor) != nil && button("Mark Resolved", on: firstSnapshot) != nil
        }
        try expect(markerCount(firstSnapshot) == 2 && markerCount(firstDiff.anchor) == 2,
                   "cover both the opening and snapshot markers, and both lines of a diff header")
        try checkActions(originalBlocks[0])
        try checkActionScrolling(on: firstDiff.anchor)
        let openingMarker = NSRange(location: originalBlocks[0].range.location, length: 1)
        editor.insertText("x", replacementRange: openingMarker)
        try expect(editor.string == original, "reject typing over a structural marker")
        editor.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0), replacementRange: openingMarker)
        try expect(editor.string == original && !editor.hasMarkedText(), "reject input composition on a structural marker")
        let spanningMarker = NSRange(location: NSMaxRange(firstResult) - 1, length: 2)
        editor.insertText("", replacementRange: spanningMarker)
        try expect(editor.string == original, "protect the newline separating the editable snapshot from the next marker")
        let outside = (original as NSString).range(of: "// Unchanged 1")
        let mixed = [EditorTextEdit(range: openingMarker, text: ""), EditorTextEdit(range: outside, text: "// Not applied")]
        try expect(!editor.applyMultiEdits(mixed, selections: [openingMarker], actionName: "Replace Across Conflict") &&
                   editor.string == original, "reject a batch that touches a protected marker without applying its other edits")
        let parts = Set(originalBlocks[0].highlights.flatMap(\.changes).map { (original as NSString).substring(with: $0) })
        try expect(parts == ["Base", "Beta", "Gamma"], "highlight only the changed words in the conflict diff lines")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            document.window.appearance = NSAppearance(named: appearance)
            document.window.layoutIfNeeded()
            try checkDocumentHeader([panel], over: scroll, in: document)
            try expect(panel.convert(navigation.bounds, from: navigation).maxX <= panel.convert(pending.bounds, from: pending).minX &&
                       panel.convert(pending.bounds, from: pending).maxX <= panel.convert(format.bounds, from: format).minX,
                       "follow inline navigation with the dim toggle and format segments")
            try checkConflictColors(originalBlocks[0], in: editor)
        }
        next.performClick(nil)
        try expect(editor.selectedRange().location == originalBlocks[1].range.location, "navigate to the next conflict")
        reveal(firstDiff.anchor)
        try await waitFor("show the overlapping diff action") { button("Apply Diff", on: firstDiff.anchor)?.isEnabled == true }
        guard let failedButton = button("Apply Diff", on: firstDiff.anchor) else { throw Failure("find the overlapping diff action") }
        let buttonFrame = scroll.convert(failedButton.bounds, from: failedButton)
        let viewportBeforeClick = scroll.visibleContentOrigin
        failedButton.performClick(nil)
        try await waitFor("report the overlap on the original button") {
            button("Can't Apply", on: firstDiff.anchor) === failedButton
        }
        try expect(failedButton.isEnabled && failedButton.contentTintColor == .systemRed && editor.string == original &&
                   scroll.convert(failedButton.bounds, from: failedButton) == buttonFrame &&
                   scroll.visibleContentOrigin == viewportBeforeClick,
                   "show the failure in place and keep the same button available for a retry")
        try expect(document.window.firstResponder === editor && editor.selectedRange().location == firstResult.location,
                   "focus the editable snapshot when it is visible")
        try render(document.window)
        let manual = "let first = \"Manual merge\""
        editor.insertText(manual, replacementRange: firstResult)
        editor.breakUndoCoalescing()
        try expect(document.displayedConflicts.first?.startingResult == manual + "\n" && document.displayedConflicts.count == 2,
                   "edit the snapshot directly in the buffer without resolving the conflict")
        guard let updatedAnchor = document.displayedConflicts.first?.segments.first(where: { $0.kind == firstDiff.kind })?.anchor else {
            throw Failure("find the diff after editing the snapshot")
        }
        try await waitFor("clear the button failure after editing the snapshot") {
            button("Apply Diff", on: updatedAnchor) === failedButton
        }

        let outsideDraft = (editor.string as NSString).range(of: "// Unchanged 1")
        let savedComment = "// Saved outside the draft"
        try edit(outsideDraft, with: savedComment, actionName: "Edit Outside Conflict")
        let expectedDisk = buffer.text.replacingOccurrences(of: "// Unchanged 1", with: savedComment)
        try expect(await document.save(), "save ordinary edits while the conflict has an inline draft")
        try expect(try String(contentsOf: file, encoding: .utf8) == expectedDisk &&
                   document.displayedConflicts.first?.startingResult == manual + "\n",
                   "save the ordinary edit and preserve the original conflict on disk")
        let record = try JSONDecoder().decode(SessionDocument.self, from: JSONEncoder().encode(document.sessionDocument()))
        guard let draft = record.draft, let conflictDrafts = record.conflictDrafts else {
            throw Failure("record the unfinished inline result in the saved session")
        }
        guard let restored = await JJConflictEdit.restore(conflictDrafts, in: draft) else {
            throw Failure("restore the saved conflict draft")
        }
        try expect(restored.text == editor.string && document.textWithConflictPrefixes == draft &&
                   restored.edits.first?.displayed(in: restored.text as NSString)?.startingResult == manual + "\n" &&
                   JJConflictEdit.textForSaving(restored.text, edits: restored.edits) == expectedDisk,
                   "restore the visible inline result and keep the original conflict in the disk projection")

        guard let editedConflict = document.displayedConflicts.first else {
            throw Failure("find the edited conflict")
        }
        let editedSnapshot = try snapshotAnchor(editedConflict)
        reveal(editedSnapshot)
        try await waitFor("show the inline draft and its resolve action") {
            button("Mark Resolved", on: editedSnapshot)?.isEnabled == true
        }
        try expect(!format.isEnabled, "keep the draft in its current format until it is resolved or undone")
        try await click("Mark Resolved", on: editedSnapshot)
        try await waitFor("use the manual snapshot to replace just its conflict") {
            editor.string.hasPrefix(manual + "\n") && document.displayedConflicts.count == 1
        }
        try expect(await document.save(), "save the accepted result")
        let resolved = try String(contentsOf: file, encoding: .utf8)
        try expect(resolved.hasPrefix(manual + "\n") && resolved.contains(savedComment) && blocks(resolved).count == 1,
                   "persist the accepted result alongside the surviving conflict")
        undo.undo()
        try await waitFor("restore the manual snapshot and its protected block with Undo") {
            document.displayedConflicts.count == 2 && document.displayedConflicts.first?.startingResult == manual + "\n"
        }
        let restoredDraft = editor.string
        editor.insertText("x", replacementRange: openingMarker)
        try expect(editor.string == restoredDraft, "protect marker text immediately after undoing resolution")
        undo.undo()
        undo.undo()
        try await waitFor("undo the ordinary and inline edits before replaying diffs") { editor.string == original && format.isEnabled }
        try expect(await document.save(), "restore the original conflicted file for the replay checks")

        // The second jj block has independent word changes on one line.
        let replayBlock = originalBlocks[1]
        let patches = replayBlock.segments.filter { if case .diff = $0.kind { true } else { false } }
        guard patches.count == 2, let partial = replayBlock.applyingDiff(for: patches[1], onto: replayBlock.startingResult) else {
            throw Failure("find both replayable diffs on the second conflict")
        }
        func currentSecondBlock() throws -> JJConflict {
            let current = document.displayedConflicts
            guard current.count == 2 else { throw Failure("keep the unresolved second conflict visible") }
            return current[1]
        }
        func currentPatches() throws -> [JJConflict.Segment] {
            let block = try currentSecondBlock()
            let diffs = block.segments.filter { if case .diff = $0.kind { true } else { false } }
            guard diffs.count == 2 else { throw Failure("locate both diffs in the edited conflict") }
            return diffs
        }
        func opacity(ofDiff index: Int) -> CGFloat? {
            guard let block = document.displayedConflicts.last else { return nil }
            let diffs = block.segments.filter { $0.kind.diffSide != nil }
            guard diffs.indices.contains(index),
                  let row = diffs[index].runs.first?.addedRows.first,
                  let change = block.highlights[row].changes.first else { return nil }
            return editor.jjConflictDecorations?.foregrounds(in: NSRange(location: change.location, length: 1))
                .first?.color.usingColorSpace(.sRGB)?.alphaComponent
        }
        guard let result = replayBlock.resultRange else { throw Failure("find the editable snapshot for Pending Changes") }
        pending.performClick(nil)
        try expect(pending.state == .on && opacity(ofDiff: 1) == 1, "keep unapplied edits bright when enabling Pending Changes")
        try edit(result, with: replayBlock.displayedResult(partial), actionName: "Manually Apply Diff")
        try await waitFor("dim only the edit incorporated by hand") {
            opacity(ofDiff: 1).map { $0 < 0.6 } == true && opacity(ofDiff: 0) == 1
        }
        try expect(pending.isEnabled && !format.isEnabled, "allow Pending Changes to toggle while editing a snapshot")
        pending.performClick(nil)
        try expect(opacity(ofDiff: 1) == 1, "restore ordinary diff colors when turning Pending Changes off")
        pending.performClick(nil)
        undo.undo()
        try await waitFor("bring back the bright fragment after undoing the manual edit") {
            editor.string == original && opacity(ofDiff: 1) == 1
        }
        undo.redo()
        try await waitFor("dim the manually incorporated fragment again after redo") { opacity(ofDiff: 1).map { $0 < 0.6 } == true }
        undo.undo()
        try await waitFor("restore the original snapshot before applying the patch") { editor.string == original && opacity(ofDiff: 1) == 1 }
        reveal(patches[1].anchor)
        try await waitFor("show the second diff action before applying it") {
            button("Apply Diff", on: patches[1].anchor)?.isEnabled == true
        }
        guard let secondApply = button("Apply Diff", on: patches[1].anchor) else {
            throw Failure("find the second Apply Diff button")
        }
        let originalButtonFrame = scroll.convert(secondApply.bounds, from: secondApply)
        secondApply.performClick(nil)
        try await waitFor("apply the second diff to the existing editor text") {
            document.displayedConflicts.last?.startingResult == partial && !secondApply.isEnabled && opacity(ofDiff: 1).map { $0 < 0.6 } == true
        }
        try expect(button("Apply Diff", on: try currentPatches()[1].anchor) === secondApply &&
                   scroll.convert(secondApply.bounds, from: secondApply) == originalButtonFrame,
                   "keep the same button in the same place when applying a same-width diff")
        try await click("Apply Diff", on: try currentPatches()[0].anchor)
        let combined = "let last = (x: 1, y: 2, z: 3)\n"
        try await waitFor("combine both diffs in the visible snapshot") { document.displayedConflicts.last?.startingResult == combined }
        try await waitFor("dim both patches together once both are in the snapshot") {
            opacity(ofDiff: 0).map { $0 < 0.6 } == true && opacity(ofDiff: 1).map { $0 < 0.6 } == true
        }
        let combinedPatches = try currentPatches()
        guard let firstApply = button("Apply Diff", on: combinedPatches[0].anchor), !firstApply.isEnabled,
              button("Apply Diff", on: combinedPatches[1].anchor)?.isEnabled == false else {
            throw Failure("disable both Apply Diff buttons after applying them")
        }
        firstApply.performClick(nil)
        secondApply.performClick(nil)
        try expect(document.displayedConflicts.last?.startingResult == combined, "leave the snapshot unchanged when pressing applied diffs again")
        let replayRecord = try JSONDecoder().decode(SessionDocument.self, from: JSONEncoder().encode(document.sessionDocument()))
        guard let replayDraft = replayRecord.draft, let replayDrafts = replayRecord.conflictDrafts else {
            throw Failure("record which diffs have been applied to the inline result")
        }
        let restoredReplay = await JJConflictEdit.restore(replayDrafts, in: replayDraft)
        try expect(restoredReplay?.edits.last?.appliedSides.count == 2, "retain applied sides across session restoration")
        undo.undo()
        try await waitFor("undo just the last applied diff with ordinary editor Undo") {
            document.displayedConflicts.last?.startingResult == partial
        }
        let undoPatches = try currentPatches()
        try await waitFor("enable only the diff undone most recently") {
            button("Apply Diff", on: undoPatches[0].anchor)?.isEnabled == true &&
                button("Apply Diff", on: undoPatches[1].anchor)?.isEnabled == false
        }
        try await click("Apply Diff", on: undoPatches[0].anchor)
        try await waitFor("reapply the first diff to the snapshot") { document.displayedConflicts.last?.startingResult == combined }
        let autosavedComment = "// Autosaved outside the draft"
        let beforeReplay = (editor.string as NSString).range(of: "// Unchanged 2")
        try edit(beforeReplay, with: autosavedComment, actionName: "Edit Before Replay")
        document.requestAutosave()
        let autosaved = buffer.text.replacingOccurrences(of: "// Unchanged 2", with: autosavedComment)
        try await waitFor("autosave ordinary text while keeping the unfinished snapshot off disk") {
            (try? String(contentsOf: file, encoding: .utf8)) == autosaved
        }
        try expect(document.displayedConflicts.last?.startingResult == combined, "keep the inline result visible after autosaving its surroundings")
        let replaySnapshot = try snapshotAnchor(currentSecondBlock())
        try await click("Mark Resolved", on: replaySnapshot)
        try await waitFor("resolve with both applied diffs and the original snapshot change") {
            editor.string.hasSuffix(combined) && editor.string.contains(autosavedComment) && document.displayedConflicts == [originalBlocks[0]]
        }
        undo.undo()
        try await waitFor("undo resolution and restore the combined inline draft") {
            document.displayedConflicts.count == 2 && document.displayedConflicts.last?.startingResult == combined
        }
        undo.undo()
        undo.undo()
        undo.undo()
        try await waitFor("undo the ordinary edit and both diff applications before changing format") {
            editor.string == original && format.isEnabled
        }
        reveal(originalBlocks[0].range)
        let diffFrame = format.segmentFrame(at: 0)
        let diffPoint = format.convert(NSPoint(x: diffFrame.midX, y: diffFrame.midY), to: nil)
        try expect(EditApplication.clickCursor(in: document.window, at: diffPoint) === NSCursor.pointingHand,
                   "show the pointing hand over a conflict format")
        func checkDimSlide(to style: JJConflict.Style, select: () throws -> Void) async throws {
            let window = document.window
            let frame = window.frame
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            defer {
                window.orderOut(nil)
                window.setFrame(frame, display: false)
            }
            window.layoutIfNeeded()
            CATransaction.flush()
            let formatX = format.convert(format.bounds, to: nil).minX
            let navigationX = navigation.convert(navigation.bounds, to: nil).minX
            let startWidth = panel.intrinsicContentSize.width
            let showing = style == .diff
            try select()
            try await waitFor("switch both conflict blocks to \(style)") {
                let current = document.displayedConflicts
                return current.count == 2 && current.allSatisfy { $0.style == style }
            }
            window.layoutIfNeeded()
            let previous = showing ? JJConflict.Style.snapshot : .diff
            try expect(format.isEnabled && format.selectedSegment == style.rawValue &&
                       format.hasLocalSlideForCheck(from: previous.rawValue, to: style.rawValue),
                       "slide the selection within the control as the conflict text updates")
            try expect(pending.isEnabled == showing, "disable Dim as soon as Snapshot appears")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                guard let clip = pending.superview, let layer = pending.layer,
                      let animation = layer.animation(forKey: "dimSlide") as? CABasicAnimation,
                      let displacement = animation.fromValue as? CGFloat else {
                    throw Failure("start a native Dim slide when the new format appears")
                }
                let edge = panel.convert(format.bounds, from: format).minX
                try expect(abs(animation.duration - 0.160) < 0.001 &&
                           abs(displacement - clip.bounds.width * (showing ? 1 : -1)) < 0.5 &&
                           clip.clipsToBounds && abs(clip.frame.maxX - edge) < 0.5,
                           "slide Dim for 160 ms and clip it at the format control's edge")
                CATransaction.flush()
                var sawPartialButton = false
                let deadline = ContinuousClock.now + .milliseconds(450)
                repeat {
                    if let painted = layer.presentation()?.frame {
                        let exposed = clip.bounds.intersection(painted).width
                        sawPartialButton = sawPartialButton || (exposed > 1 && exposed < pending.bounds.width - 1)
                    }
                    try expect(abs(format.convert(format.bounds, to: nil).minX - formatX) < 1,
                               "keep the active format control anchored while Dim slides")
                    if sawPartialButton && layer.animation(forKey: "dimSlide") == nil { break }
                    try await Task.sleep(for: .milliseconds(12))
                } while ContinuousClock.now < deadline
                try expect(sawPartialButton, "paint a partially revealed Dim button during the slide")
            }
            try await waitFor("settle Dim and release its space in Snapshot") { pending.isHidden == !showing }
            window.layoutIfNeeded()
            let endWidth = panel.intrinsicContentSize.width
            let endNavigationX = navigation.convert(navigation.bounds, to: nil).minX
            try expect(showing ? endWidth > startWidth : endWidth < startWidth,
                       "reserve Dim's width only in Diff after the slide")
            try expect(abs(format.convert(format.bounds, to: nil).minX - formatX) < 1 &&
                       abs(endNavigationX - navigationX - (startWidth - endWidth)) < 1,
                       "move only navigation to make room beside the anchored format control")
        }
        try await checkDimSlide(to: .snapshot) {
            format.buttonForCheck(at: 1).performClick(nil)
            try expect(format.selectedSegment == 0 && editor.string == original && !pending.isHidden,
                       "keep Diff text and its controls together while preparing Snapshot")
        }
        let snapshotBlocks = document.displayedConflicts
        try checkConflictColors(snapshotBlocks[0], in: editor)
        try expect(zip(snapshotBlocks, originalBlocks).allSatisfy { $0.sides == $1.sides },
                   "retain each side when changing the editable representation")
        editor.setCaretSelections([NSRange(location: snapshotBlocks[0].range.location, length: 0)])
        editor.scrollRangeToVisible(editor.selectedRange())
        let primarySnapshot = try snapshotAnchor(snapshotBlocks[0])
        let primaryResult = snapshotBlocks[0].startingResult
        reveal(primarySnapshot)
        try await waitFor("attach only Mark Resolved to the editable snapshot") {
            button("Mark Resolved", on: primarySnapshot)?.isEnabled == true
        }
        try checkActions(snapshotBlocks[0])
        try await click("Mark Resolved", on: primarySnapshot)
        try await waitFor("resolve only the selected block with the editable snapshot") {
            editor.string.hasPrefix(primaryResult) && document.displayedConflicts.count == 1
        }
        undo.undo()
        try await waitFor("undo a resolution and recover all three sides") { document.displayedConflicts == snapshotBlocks }
        try await checkDimSlide(to: .diff) { undo.undo() }
        try expect(editor.string == original, "restore the Diff text after undoing the format switch")
        try expect(pending.isEnabled && pending.state == .on, "restore the toggle when returning to Diff")
        pending.performClick(nil)
        reveal(originalBlocks[0].range)
        try checkConflictColors(originalBlocks[0], in: editor)
        try expect(await document.save(), "save the restored conflict before opening its history")

        try await command(executable, folder, ["new", "-m", "Review child"])
        let history = try await JJSourceControlRepository.graph(in: workspace, revset: "all()")
        guard let historical = history.revisions.first(where: { $0.subject == "Conflicting merge" }) else {
            throw Failure("find the historical conflict")
        }
        let details = try await JJSourceControlRepository.detail(for: historical, in: workspace, at: history.operationID)
        guard let prefixPath = details.files.first(where: { $0.path == "Diff Prefixes.txt" }) else {
            throw Failure("list the prefix fixture in the historical conflict")
        }
        try expect(await document.openSourceControlFile(prefixPath, in: historical, workspace: workspace,
                                                        operationID: history.operationID) { true },
                   "open the historical diff prefix fixture")
        let historicalText = document.textWithConflictPrefixes
        guard let rawHistorical = blocks(historicalText).first, let visibleHistorical = document.displayedConflicts.first else {
            throw Failure("find both representations of the historical conflict")
        }
        try expect(!editor.isEditable && actionBars().isEmpty, "keep the projected historical conflict read-only")
        try checkDiffPrefixSelection(rawHistorical, in: historicalText, displayed: visibleHistorical, editor: editor)
        guard let path = details.files.first(where: { $0.path == "Conflict.swift" }) else { throw Failure("list the conflicted file") }
        try expect(await document.openSourceControlFile(path, in: historical, workspace: workspace, operationID: history.operationID) { true },
                   "open the historical conflict as a read-only file")
        let disk = try Data(contentsOf: file)
        var compactHistoryFrame = wideFrame
        compactHistoryFrame.size.width = 580
        document.window.setFrame(compactHistoryFrame, display: false)
        document.titleBar.resize()
        document.window.layoutIfNeeded()
        guard let historyControls = document.conflictPanel,
              let historyMenu: NSPopUpButton = descendant(of: historyControls, where: { $0.identifier?.rawValue == "JujutsuConflictFormatMenu" }),
              let action = historyMenu.action, !historyMenu.isHidden, historyMenu.isEnabled else {
            throw Failure("offer the format menu for a narrow historical conflict")
        }
        historyMenu.selectItem(at: 1)
        historyMenu.sendAction(action, to: historyMenu.target)
        try await waitFor("show Snapshot in a read-only revision") {
            !editor.isEditable && actionBars().isEmpty && document.displayedConflicts.first?.style == .snapshot
        }
        try expect(try Data(contentsOf: file) == disk, "leave the working file untouched when switching a historical preview")
        guard let banner = document.sourceControlRevisionBanner, let conflictPanel = document.conflictPanel else {
            throw Failure("keep both status and navigation in a historical conflict header")
        }
        // The working-copy frame fits the conflict controls. A historical file also shows its revision badge.
        var historicalFrame = wideFrame
        historicalFrame.size.width += banner.width(for: .full)
        document.window.setFrame(historicalFrame, display: false)
        document.titleBar.resize()
        try checkDocumentHeader([banner, conflictPanel], over: document.scrollView, in: document)
        try checkHeaderCompaction(banner, conflict: conflictPanel, in: document)
        try checkStatusWithDetachedToolbar([banner, conflictPanel], in: document)
        guard let historicalFormat: ModeSelector = descendant(of: conflictPanel, where: { $0.identifier?.rawValue == "JujutsuConflictFormat" }) else {
            throw Failure("find the historical format selector")
        }
        historicalFormat.buttonForCheck(at: 0).performClick(nil)
        try expect(historicalFormat.selectedSegment == 1, "hold Snapshot while preparing historical Diff")
        try await waitFor("commit Diff within the existing historical selector") {
            document.conflictPanel === conflictPanel && historicalFormat.selectedSegment == 0 &&
                document.displayedConflicts.first?.style == .diff
        }
        document.window.layoutIfNeeded()
        let unchangedDisk = try Data(contentsOf: file) == disk
        try expect(historicalFormat.hasLocalSlideForCheck(from: 1, to: 0) && !editor.isEditable &&
                   unchangedDisk, "slide from Snapshot inside the same read-only control and keep disk contents")

        let oneLine = back.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.first != "\\" }.joined(separator: "\n")
        try oneLine.write(to: finalLine, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(finalLine, in: document) != nil && document.textWithConflictPrefixes == oneLine,
                   "open the fixture with legacy one-line diff markers")
        guard let compact = document.displayedConflicts.first,
              let diff = compact.segments.first(where: { $0.kind.diffSide != nil }) else { throw Failure("open a one-line diff marker") }
        try expect(markerCount(diff.anchor) == 1, "use one line for a legacy diff header")
        try await waitFor("center Apply Diff on a single marker row") { button("Apply Diff", on: diff.anchor)?.isEnabled == true }
        try checkActions(compact)

        let rawPrefixes = try String(contentsOf: prefixes, encoding: .utf8)
        try expect(try await app.openFile(prefixes, in: document) != nil, "open the fixture with all three diff row prefixes")
        guard let sourceBlock = blocks(rawPrefixes).first, let visibleBlock = document.displayedConflicts.first else {
            throw Failure("find the raw and displayed forms of the prefix fixture")
        }
        try checkDiffPrefixSelection(sourceBlock, in: rawPrefixes, displayed: visibleBlock, editor: editor)
        try expect(document.textWithConflictPrefixes == rawPrefixes && document.textForSaving == rawPrefixes,
                   "retain diff prefixes, indentation, and blank rows when serializing the file")

        // Once capitalization changes the token next to the insertion, replaying the same
        // insertion onto the merged text would insert a second "my" without the per-side guard.
        _ = try await app.openFile(repeatedInsertion, in: document)
        guard let repeated = document.displayedConflicts.first, repeated.startingResult == "line 22\n",
              let uppercase = repeated.segments.first(where: { segment in
                  if case let .diff(_, side) = segment.kind { return repeated.sides[side].text == "LINE 2\n" }
                  return false
              }) else { throw Failure("open the repeatable prefix insertion fixture") }
        guard let repeatedPanel = document.conflictPanel,
              let repeatedPending: NSButton = descendant(of: repeatedPanel, where: { $0.identifier?.rawValue == "JujutsuPendingChanges" }) else {
            throw Failure("find Pending Changes for the capitalization conflict")
        }
        if repeatedPending.state == .off { repeatedPending.performClick(nil) }
        func capitalizationOpacity() -> [CGFloat] {
            guard let block = document.displayedConflicts.first,
                  let run = block.segments.first(where: { $0.kind == uppercase.kind })?.runs.first else { return [] }
            return (run.removedRows + run.addedRows).compactMap { index in
                guard let span = block.highlights[index].changes.first else { return nil }
                let glyph = NSRange(location: span.location, length: 1)
                return editor.jjConflictDecorations?.foregrounds(in: glyph).first?.color.usingColorSpace(.sRGB)?.alphaComponent
            }
        }
        try expect(capitalizationOpacity() == [1, 1], "keep both sides of an unapplied replacement bright")
        try await click("Apply Diff", on: uppercase.anchor)
        try await waitFor("apply capitalization before the prefix insertion") {
            document.displayedConflicts.first?.startingResult == "LINE 22\n"
        }
        guard let capitalized = document.displayedConflicts.first,
              let prepend = capitalized.segments.first(where: { segment in
                  if case let .diff(_, side) = segment.kind { return capitalized.sides[side].text == "my line 2\n" }
                  return false
              }) else { throw Failure("find the prefix insertion after capitalization") }
        try await click("Apply Diff", on: prepend.anchor)
        func prefixButton() -> NSButton? {
            guard let anchor = document.displayedConflicts.first?.segments.first(where: { $0.kind == prepend.kind })?.anchor else {
                return nil
            }
            return button("Apply Diff", on: anchor)
        }
        try await waitFor("insert the prefix exactly once and disable its action") {
            document.displayedConflicts.first?.startingResult == "my LINE 22\n" && prefixButton()?.isEnabled == false
        }
        try await waitFor("keep both sides of the capitalization dim after a neighboring word is added") {
            let colors = capitalizationOpacity()
            return colors.count == 2 && colors.allSatisfy { $0 < 0.6 }
        }
        try await waitFor("keep the inserted word dim alongside capitalization") {
            guard let block = document.displayedConflicts.first,
                  let row = block.segments.first(where: { $0.kind == prepend.kind })?.runs.first?.addedRows.first,
                  let span = block.highlights[row].changes.first else { return false }
            let glyph = NSRange(location: span.location, length: 1)
            return editor.jjConflictDecorations?.foregrounds(in: glyph).first?.color.usingColorSpace(.sRGB)
                .map { $0.alphaComponent < 0.6 } == true
        }
        try render(document.window)
        guard let disabled = prefixButton() else {
            throw Failure("find the disabled prefix insertion")
        }
        for _ in 0..<3 { disabled.performClick(nil) }
        try expect(document.displayedConflicts.first?.startingResult == "my LINE 22\n", "reject repeated attempts to insert the same prefix")
    }

    private static func checkDiffPrefixSelection(
        _ raw: JJConflict, in materialized: String, displayed: JJConflict, editor: EditorTextView
    ) throws {
        guard let context = raw.highlights.firstIndex(where: { $0.role == .context }),
              let headerIndex = raw.highlights[..<context].lastIndex(where: { $0.role == .marker }) else {
            throw Failure("find a diff with context")
        }
        let firstIndex = headerIndex + 1
        let diffRows = raw.highlights[firstIndex...].prefix { $0.role != .marker }
        try expect(diffRows.contains { $0.role == .addition } && diffRows.contains { $0.role == .removal },
                   "exercise addition, removal, and context prefixes together")
        let expected = diffRows.map { row in
            let range = NSRange(location: row.range.location + 1, length: row.range.length - 1)
            return (materialized as NSString).substring(with: range)
        }.joined(separator: "\n")
        let lastIndex = firstIndex + diffRows.count - 1
        guard displayed.highlights.indices.contains(lastIndex) else { throw Failure("find the displayed diff rows") }
        let start = displayed.highlights[firstIndex].range.location
        let end = NSMaxRange(displayed.highlights[lastIndex].range)
        let selected = NSRange(location: start, length: end - start)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        editor.setCaretSelections([selected])
        try expect(editor.selectedRange() == selected,
                   "select consecutive diff rows (editable: \(editor.isEditable), selected: \(editor.selectedRange()), expected: \(selected))")
        let visible = (editor.string as NSString).substring(with: selected)
        try expect(visible == expected,
                   "project the original text with indentation and blank rows (visible: \(visible.debugDescription), expected: \(expected.debugDescription))")
        let supported = editor.writablePasteboardTypes
        let legacyString = NSPasteboard.PasteboardType("NSStringPboardType")
        guard let stringType = [.string, legacyString].first(where: supported.contains) else {
            throw Failure("find a native plain text copy type in \(supported)")
        }
        pasteboard.declareTypes([stringType], owner: nil)
        let wrote = editor.writeSelection(to: pasteboard, type: stringType)
        let copied = pasteboard.string(forType: stringType)
        try expect(wrote && copied == expected,
                   "copy the selected diff rows (editable: \(editor.isEditable), type: \(stringType), wrote: \(wrote), copied: \(copied?.debugDescription ?? "nil"), expected: \(expected.debugDescription))")
        try expect(expected.hasPrefix("    first :=") && expected.contains("    context stays 🧭\n\n"),
                   "retain the original indentation, Unicode, and blank context lines")
    }

    private static func checkPendingConflictFragments() throws {
        let source = """
        <<<<<<< conflict 1 of 1
        +++++++ snapshot
        let config = (batch: 8, timeout: 30)
        separate()
        obsolete()
        let boundary = 1
        let suffix = 1
        announce()
        %%%%%%% diff from: base
        -let config = (batch: 8, timeout: 30)
        +let config = (batch: 13, timeout: 19)
         separate()
        -obsolete()
         let boundary = 1
        +newRecord()
         let suffix = 1
        >>>>>>> conflict 1 of 1 ends

        """
        let analysis = JJLineDiff.analyze(base: nil, current: source, isConflicted: true, recordedConflict: source)
        guard let block = analysis.conflicts.first else { throw Failure("read the Pending Changes fixture") }
        let text = source as NSString
        func pending(_ result: String, on row: String) throws -> [String] {
            var budget = JJLineDiff.Budget()
            let confirmed = try block.confirmedChanges(in: result, budget: &budget)
            let highlights = block.highlightingPendingChanges(confirmed: confirmed)
            guard let highlight = highlights.first(where: { text.substring(with: $0.range) == row }),
                  let ranges = highlight.pending else { throw Failure("find the highlighted diff row \(row)") }
            return ranges.map { text.substring(with: $0) }
        }
        let partial = block.startingResult.replacingOccurrences(of: "batch: 8", with: "batch: 13")
        try expect(try pending(partial, on: "+let config = (batch: 13, timeout: 19)") == ["19"] &&
                   pending(partial, on: "-let config = (batch: 8, timeout: 30)") == ["30"],
                   "dim just one verified replacement on both sides of a diff row")
        try expect(try pending(partial, on: " separate()").isEmpty, "dim an unchanged diff context row")
        try expect(try pending(partial + "newRecord()\n", on: "+newRecord()") == ["+newRecord()"],
                   "keep an insertion pending when its text only appears at a different site")
        let finished = partial.replacingOccurrences(of: "obsolete()\n", with: "")
            .replacingOccurrences(of: "let boundary = 1\n", with: "let boundary = 1\nnewRecord()\n")
        try expect(try pending(finished, on: "-obsolete()").isEmpty && pending(finished, on: "+newRecord()").isEmpty,
                   "dim complete deletions and insertions at their aligned locations")
        let editedNeighbors = finished.replacingOccurrences(of: "let boundary = 1", with: "let boundary = 2")
            .replacingOccurrences(of: "let suffix = 1", with: "let suffix = 3")
        try expect(try pending(editedNeighbors, on: "+newRecord()").isEmpty,
                   "keep an insertion dim when other diffs change the lines on either side")

        let combinedTerms = """
        <<<<<<< conflict 1 of 1
        +++++++ snapshot
        let transferPenalty = count * 5 + elevatorPenalty
        %%%%%%% diff from: base
        -let transferPenalty = count * 5
        +let transferPenalty = count * 5 + uncoveredTransfers * 6
        >>>>>>> conflict 1 of 1 ends

        """
        let terms = JJLineDiff.analyze(base: nil, current: combinedTerms, isConflicted: true, recordedConflict: combinedTerms)
        guard let termBlock = terms.conflicts.first else { throw Failure("read the combined-term conflict") }
        func pendingTerm(weight: String) throws -> [String] {
            var budget = JJLineDiff.Budget()
            let result = "let transferPenalty = count * 5 + uncoveredTransfers * \(weight) + elevatorPenalty\n"
            let confirmed = try termBlock.confirmedChanges(in: result, budget: &budget)
            let insertion = termBlock.highlightingPendingChanges(confirmed: confirmed).first { $0.role == .addition }
            return (insertion?.pending ?? []).map((combinedTerms as NSString).substring(with:))
        }
        try expect(try pendingTerm(weight: "6").isEmpty, "dim an applied term when another additive term shares its insertion")
        for weight in ["60", "6.5", "6 * adjustment"] {
            try expect(try pendingTerm(weight: weight) == [" + uncoveredTransfers * 6"],
                       "keep an insertion pending when the requested term changed to \(weight)")
        }

        let prefixed = """
        <<<<<<< conflict 1 of 1
        +++++++ destination
        my line 2
        %%%%%%% diff from: base
        -line 2
        +LINE 2
        >>>>>>> conflict 1 of 1 ends

        """
        let words = JJLineDiff.analyze(base: nil, current: prefixed, isConflicted: true, recordedConflict: prefixed)
        guard let wordBlock = words.conflicts.first, let patch = wordBlock.segments.first(where: { $0.kind.diffSide != nil }),
              let applied = wordBlock.applyingDiff(for: patch, onto: wordBlock.startingResult) else {
            throw Failure("apply the capitalization on top of a separate prefix word")
        }
        try expect(applied == "my LINE 2\n", "reproduce the merged snapshot with the prefix word")
        func pendingWords(in result: String) throws -> [String] {
            var budget = JJLineDiff.Budget()
            let confirmed = try wordBlock.confirmedChanges(in: result, budget: &budget)
            return wordBlock.highlightingPendingChanges(confirmed: confirmed).flatMap { row in
                (row.pending ?? []).map((prefixed as NSString).substring(with:))
            }
        }
        for result in [applied, "LINE ready 2\n", "my LINE ready 2\n", "my LINE 22\n"] {
            try expect(try pendingWords(in: result).isEmpty, "dim a replacement surrounded by additional whole words")
        }
        for result in ["my LINEAR 2\n", "my line LINE 2\n", "my LINE LINE 2\n", "LINE * factor 2\n", "line 2\nLINE 2\n"] {
            try expect(try pendingWords(in: result) == ["line", "LINE"],
                       "keep a replacement pending for a partial, ambiguous, operator-adjacent, or displaced match")
        }
    }

    private static func checkConflictColors(_ block: JJConflict, in editor: EditorTextView) throws {
        func capture(_ rect: NSRect) throws -> NSBitmapImageRep {
            guard let bitmap = editor.bitmapImageRepForCachingDisplay(in: rect) else {
                throw Failure("capture the conflict row")
            }
            editor.cacheDisplay(in: rect, to: bitmap)
            return bitmap
        }

        let highlights = Dictionary(uniqueKeysWithValues: block.highlights.map { ($0.range.location, $0) })
        let source = editor.string as NSString
        var offset = block.range.location
        while offset < NSMaxRange(block.range) {
            let range = source.lineRange(for: NSRange(location: offset, length: 0))
            guard let line = editor.laidOutLineBounds(at: offset) else { throw Failure("lay out the conflict text") }
            let highlight = highlights[offset]
            let sample = NSRect(x: editor.visibleRect.maxX - 28, y: line.midY - 1, width: 2, height: 2)
            guard let color = try capture(sample).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB) else {
                throw Failure("read the conflict row background")
            }
            let (red, green, blue) = (color.redComponent, color.greenComponent, color.blueComponent)
            let marker = highlight?.role == .marker
            let backgroundMatches = marker ? blue > green + 0.045 && red > green + 0.015
                                          : abs(blue - green) < 0.025 && abs(red - green) < 0.025
            try expect(backgroundMatches, "keep full-width violet backgrounds on marker rows only at \(source.substring(with: range).trimmingCharacters(in: .newlines)) (\(red), \(green), \(blue); marker: \(marker))")

            if let highlight, highlight.role == .addition || highlight.role == .removal {
                let glyphs = NSRect(x: editor.textContainerInset.width + 4, y: line.minY, width: 65, height: line.height)
                let bitmap = try capture(glyphs)
                let hasDiffColor = (0..<bitmap.pixelsWide).contains { x in
                    (0..<bitmap.pixelsHigh).contains { y in
                        guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                        if highlight.role == .addition {
                            return pixel.greenComponent > pixel.redComponent + 0.18 && pixel.greenComponent > pixel.blueComponent + 0.13
                        }
                        return pixel.redComponent > pixel.greenComponent + 0.22 && pixel.redComponent > pixel.blueComponent + 0.20
                    }
                }
                try expect(hasDiffColor, "paint \(highlight.role) glyphs in the diff color")

                if let layout = editor.textLayoutManager,
                   let detail = JJInlineDiffLayout.detailRects(for: highlight.changes, in: highlight.range, editor: editor, manager: layout).first {
                    let bitmap = try capture(detail.insetBy(dx: 1, dy: 2))
                    let hasTint = (0..<bitmap.pixelsWide).contains { x in
                        (0..<bitmap.pixelsHigh).contains { y in
                            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                            let tint = highlight.role == .addition ? pixel.greenComponent - pixel.redComponent
                                                                   : pixel.redComponent - pixel.greenComponent
                            return tint > 0.03 && tint < 0.14
                        }
                    }
                    try expect(hasTint, "tint the changed span of a \(highlight.role) line")
                }
            }
            offset = NSMaxRange(range)
        }
    }

    private static func checkPublishedLinks(executable: URL, folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await command(executable, folder, ["git", "init", "--colocate"])
        try await command(executable, folder, ["describe", "-m", "Published ancestor"])
        try await command(executable, folder, ["new", "-m", "Published tip"])
        try await command(executable, folder, ["new", "-m", "Local draft"])
        guard let workspace = await JJRepository.discover(at: folder) else { throw Failure("open the origin fixture") }
        let tip = try await JJSourceControlRepository.read(workspace, arguments: ["log", "--no-graph", "-r", "@-", "-T", "commit_id"])
        let git = URL(filePath: "/usr/bin/git")
        try await command(git, folder, ["remote", "add", "origin", "git@codeberg.org:edit/example.git"], usesJJOptions: false)
        try await command(git, folder, ["update-ref", "refs/remotes/origin/main", tip], usesJJOptions: false)
        try await command(executable, folder, ["git", "import"])
        let graph = try await JJSourceControlRepository.graph(in: workspace, revset: "all()")
        guard let ancestor = graph.revisions.first(where: { $0.subject == "Published ancestor" }),
              let link = await JJSourceControlCommitLink.lookup(for: ancestor, in: workspace, at: graph.operationID) else {
            throw Failure("link a commit in the known history of origin")
        }
        try expect(link.url.absoluteString == "https://codeberg.org/edit/example/commit/\(ancestor.id)",
                   "open Codeberg by exact commit ID, including published ancestors")
        let draftLink = await JJSourceControlCommitLink.lookup(for: graph.workingCopy, in: workspace, at: graph.operationID)
        try expect(draftLink == nil, "leave local-only commits without a hosting button")
        var opened: [URL] = []
        let card = SourceControlRevisionCard(revision: ancestor) { opened.append($0) }
        card.setCommitLink(link)
        guard let button = button(in: card, where: { $0.identifier?.rawValue == "JujutsuRevisionCardOpenCommit" }) else {
            throw Failure("find the hosting button in the card")
        }
        try expect(!button.isHidden && button.attributedTitle.string == "Open on Codeberg", "name the origin service on the button")
        button.performClick(nil)
        try expect(opened == [link.url], "dispatch the commit URL from the hosting button")
        card.setCommitLink(nil)
        try expect(button.isHidden, "hide the hosting button without a published commit")
    }

    private static func checkImmutableActivation(executable: URL, workspace: JJWorkspace, changeID: String, file: URL) async throws {
        try await command(executable, workspace.root, ["tag", "set", "protected-change", "-r", changeID])
        let graph = try await JJSourceControlRepository.graph(in: workspace, revset: "all()")
        guard let change = graph.revisions.first(where: { $0.changeID == changeID && $0.isImmutable }) else {
            throw Failure("find a non-root immutable change")
        }
        let buttons = SourceControlSidebar.changeActivationAlert(for: change).buttons
        try expect(buttons.map(\.title) == ["Edit Change", "New Change Here", "Cancel"] && buttons[0].isEnabled &&
                   buttons[1].keyEquivalent == "\r", "allow explicitly overriding protection and default to creating a child")

        try await JJSourceControlRepository.mutate(.edit(change.id, ignoreImmutable: true), in: workspace,
                                                   expectedOperation: graph.operationID)
        try "Saved in the explicitly edited immutable change\n".write(to: file, atomically: true, encoding: .utf8)
        try await JJRepository.snapshot(workspace)
        let saved = try await JJSourceControlRepository.graph(in: workspace, revset: "all()")
        try expect(saved.workingCopy.changeID == changeID && saved.workingCopy.id != change.id,
                   "snapshot a file edit in the explicitly chosen immutable change")

        try await JJSourceControlRepository.mutate(.new(saved.workingCopy.id), in: workspace,
                                                   expectedOperation: saved.operationID)
        let child = try await JJSourceControlRepository.graph(in: workspace, revset: "all()")
        try expect(child.workingCopy.parents == [saved.workingCopy.id] && child.workingCopy.changeID != changeID,
                   "create a separate working-copy child of the immutable change")
    }

    private static func checkRevsets(in document: DocumentWindow, panel: SourceControlSidebar, workspace: JJWorkspace, app: Edit) async throws {
        let picker = panel.revsetPickerForCheck
        let content = picker.checkView
        guard let open = button(in: panel.view, where: { $0.identifier?.rawValue == "JujutsuRevsets" }),
              let workingCopy = button(in: panel.view, where: { $0.toolTip == "Go to Working Copy" }),
              let sidebar = document.documentSplitView.arrangedSubviews.first else {
            throw Failure("find the revset and working-copy controls")
        }
        let window = document.window
        defer { picker.close() }
        func showPicker() async throws {
            try await waitFor("finish closing the revset picker") { !picker.isShownForCheck }
            open.performClick(nil)
            try expectQuietPopover(content, anchoredTo: window)
        }
        func press(_ title: String) throws {
            let scope: NSView
            if let row = picker.entriesForCheck.firstIndex(where: { "Edit \($0.name)" == title }) {
                let list = try table()
                // An unordered window does not automatically draw and instantiate visible table rows.
                guard let cell = list.view(atColumn: 0, row: row, makeIfNecessary: true) else {
                    throw Failure("lay out the revset row for \(title)")
                }
                scope = cell
            } else {
                scope = content
            }
            guard let control = button(in: scope, where: { $0.title == title || $0.accessibilityLabel() == title }),
                  !control.isHiddenOrHasHiddenAncestor, control.isEnabled else { throw Failure("find \(title) in the revset picker") }
            control.performClick(nil)
        }
        func table() throws -> NSTableView {
            content.layoutSubtreeIfNeeded()
            guard let table = descendant(of: content, where: { (view: NSTableView) in view.accessibilityLabel() == "Revsets" }) else {
                throw Failure("find the revset table")
            }
            return table
        }
        func key(_ characters: String, code: UInt16, in list: NSTableView) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: list.window?.windowNumber ?? 0, context: nil,
                                              characters: characters, charactersIgnoringModifiers: characters,
                                              isARepeat: false, keyCode: code) else {
                throw Failure("dispatch a revset picker key")
            }
            list.keyDown(with: event)
        }
        func row(_ id: String) throws -> Int {
            guard let row = picker.entriesForCheck.firstIndex(where: { $0.id == id }) else {
                throw Failure("find revset \(id)")
            }
            return row
        }
        func choose(_ id: String) throws {
            let list = try table()
            list.selectRowIndexes(IndexSet(integer: try row(id)), byExtendingSelection: false)
            try key("\r", code: 36, in: list)
        }
        func hover(_ id: String) throws {
            let list = try table()
            let rect = list.rect(ofRow: try row(id))
            let point = list.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                                windowNumber: list.window?.windowNumber ?? 0, context: nil,
                                                eventNumber: 0, clickCount: 0, pressure: 0) else {
                throw Failure("dispatch a pointer move over a revset row")
            }
            list.mouseMoved(with: event)
        }
        try await showPicker()
        guard let field = descendant(of: content, where: { (_: EditorTextView) in true }),
              let codeScroll = field.enclosingScrollView else { throw Failure("find the shared revset code area") }
        try expect(picker.currentIDForCheck == SourceControlRevset.defaultLog.id, "start with the configured log")
        try await waitFor("show the configured default expression on opening") {
            !field.isEditable && !field.string.isEmpty
        }
        let defaultExpression = field.string
        let normalSize = content.bounds.size
        try expect(normalSize.width <= 318 && codeScroll.frame.height > 55, "make room for several lines in a compact popover")
        try hover(SourceControlRevset.allChanges.id)
        try await waitFor("preview a row on hover") { field.string == "all()" }
        try expect(!field.isEditable && content.bounds.size == normalSize &&
                   picker.currentIDForCheck == SourceControlRevset.defaultLog.id,
                   "preview all() without changing the active graph or resizing the popover")
        let initialTable = try table()
        let defaultCell = initialTable.view(atColumn: 0, row: try row(SourceControlRevset.defaultLog.id), makeIfNecessary: true)
        let hoveredCell = initialTable.view(atColumn: 0, row: try row(SourceControlRevset.allChanges.id), makeIfNecessary: true)
        try expect(defaultCell?.accessibilityLabel() == "Default Log, current revset" &&
                   hoveredCell?.accessibilityLabel() == "All Changes",
                   "mark the applied revset independently of the hover highlight")
        try key("\u{f700}", code: 126, in: initialTable)
        try expect(field.string == defaultExpression && picker.currentIDForCheck == SourceControlRevset.defaultLog.id,
                   "preview the previous row on Up")
        try key("\u{f701}", code: 125, in: initialTable)
        try expect(field.string == "all()" && picker.currentIDForCheck == SourceControlRevset.defaultLog.id,
                   "preview the next row on Down")
        try press("Edit All Changes")
        guard let builtInName = descendant(of: content, where: { (field: NSTextField) in field.placeholderString == "Revset name" }) else {
            throw Failure("find the built-in revset editor")
        }
        let removeBuiltIn = button(in: content, where: { $0.title == "Delete" })
        try expect(builtInName.isDescendant(of: initialTable) && !field.isEditable &&
                   removeBuiltIn?.isHiddenOrHasHiddenAncestor != false,
                   "rename a built-in in its row while protecting the expression")
        builtInName.stringValue = "Everything"
        try press("Save")
        try await waitFor("rename a built-in without changing its expression or selecting it") {
            picker.entriesForCheck.contains { $0.name == "Everything" && $0.expression == "all()" } &&
                picker.currentIDForCheck == SourceControlRevset.defaultLog.id
        }
        try choose(SourceControlRevset.allChanges.id)
        try await waitFor("show all() in the graph") {
            picker.currentIDForCheck == SourceControlRevset.allChanges.id &&
                panel.graphView.table.isEnabled && panel.graphView.revisions.contains(where: \.isWorkingCopy)
        }

        try await showPicker()
        try press("New Revset…")
        guard let name = descendant(of: content, where: { (field: NSTextField) in field.placeholderString == "Revset name" }),
              let save = button(in: content, where: { $0.title == "Save" }) else { throw Failure("find the revset form") }
        try expect(!save.isEnabled && field.isEditable && field.enclosingScrollView === codeScroll,
                   "edit in the preview area and require both a name and an expression")
        let newName = "Repository root with a deliberately long display name"
        name.stringValue = newName
        field.insertText("all(", replacementRange: NSRange(location: 0, length: 0))
        save.performClick(nil)
        try await waitFor("keep an invalid revset in the editor with an error") {
            save.isEnabled && descendant(of: content, where: { (field: NSTextField) in
                !field.isHidden && field.stringValue.contains("Error:")
            }) != nil
        }
        try expect(!picker.entriesForCheck.contains { $0.name == newName }, "keep invalid revsets out of the list")
        let multiline = "root() &\n  all()"
        field.insertText(multiline, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        save.performClick(nil)
        try await waitFor("apply the new multiline revset to the real graph") {
            panel.graphView.table.isEnabled && panel.graphView.revisions.count == 1 &&
                panel.graphView.revisions.first?.isRoot == true
        }
        guard let rootCell = panel.graphView.table.view(atColumn: 0, row: 0, makeIfNecessary: true),
              let rootSubject: NSTextField = descendant(of: rootCell, where: { $0.identifier?.rawValue == "JujutsuRevisionSubject" })
        else { throw Failure("find the repository root graph cell") }
        try expect(rootSubject.isHidden && rootCell.accessibilityLabel() == "Repository Root" &&
                   descendant(of: rootCell, where: { (_: NSImageView) in true }) == nil,
                   "draw only the graph node for the repository root and name it for accessibility")
        panel.graphView.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        try await waitFor("display the root details") { panel.selection?.isRoot == true && panel.detail != nil }
        try expect(button(in: panel.view, where: { $0.title == "Repository Root" })?.isEnabled == false,
                   "identify the root in the details without offering a description editor")
        guard let custom = picker.entriesForCheck.first(where: { $0.name == newName }) else {
            throw Failure("find the saved multiline revset")
        }

        _ = try table()
        let editPositions = try ["Default Log", "Everything", newName].map { title in
            guard let edit = button(in: content, where: { $0.accessibilityLabel() == "Edit \(title)" }) else {
                throw Failure("find each row’s edit action")
            }
            return content.convert(edit.bounds, from: edit).maxX
        }
        try expect(editPositions.allSatisfy { abs($0 - editPositions[0]) < 1 && $0 > content.bounds.maxX - 65 },
                   "align the edit buttons in a fixed trailing column")
        try hover(SourceControlRevset.allChanges.id)
        try await waitFor("browse another revset after creating one") { field.string == "all()" }
        try hover(custom.id)
        try await waitFor("show the new multiline expression on hover") { field.string == multiline }
        guard let layout = field.textLayoutManager else { throw Failure("use TextKit for the revset preview") }
        layout.ensureLayout(for: layout.documentRange)
        let firstLine = layout.textLayoutFragment(for: layout.documentRange.location)?.textElement as? NSTextParagraph
        let functionColor = firstLine?.attributedString.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        try expect(field.string == multiline && !field.isEditable && functionColor == SyntaxColor.function.nativeColor,
                   "show the complete highlighted and selectable expression")

        let list = try table()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        guard let from = picker.entriesForCheck.firstIndex(where: { $0.id == custom.id }),
              let item = picker.tableView(list, pasteboardWriterForRow: from),
              pasteboard.writeObjects([item]) else { throw Failure("drag the custom revset") }
        let drag = CheckDraggingInfo(source: list, location: .zero, pasteboard: pasteboard)
        try expect(picker.tableView(list, validateDrop: drag, proposedRow: 0, proposedDropOperation: .above) == .move &&
                   picker.tableView(list, acceptDrop: drag, row: 0, dropOperation: .above) &&
                   picker.entriesForCheck.first?.id == custom.id && picker.currentIDForCheck == custom.id,
                   "reorder the rows without changing the graph selection")

        let width = sidebar.frame.width
        PanelLayout.withoutAnimation {
            document.documentSplitView.setPosition(211, ofDividerAt: 0)
            window.layoutIfNeeded()
        }
        let pickerFrame = panel.view.convert(open.bounds, from: open)
        let jumpFrame = panel.view.convert(workingCopy.bounds, from: workingCopy)
        let fits = !open.isHiddenOrHasHiddenAncestor && pickerFrame.maxX <= jumpFrame.minX && pickerFrame.width > 20
        PanelLayout.withoutAnimation {
            document.documentSplitView.setPosition(width, ofDividerAt: 0)
            window.layoutIfNeeded()
        }
        try expect(fits && open.toolTip?.contains(newName) == true, "fit a long revset name alongside the graph actions")

        try choose(SourceControlRevset.allChanges.id)
        try await showPicker()
        try press("Edit \(newName)")
        try expect(name.isDescendant(of: list) && name.stringValue == newName && field.string == multiline && field.isEditable,
                   "edit the name in its row and the expression in its preview")
        try hover(SourceControlRevset.allChanges.id)
        try expect(field.string == multiline && picker.currentIDForCheck == SourceControlRevset.allChanges.id,
                   "leave the inline draft alone while hovering another row")
        name.stringValue = "Discard this draft"
        try press("Cancel")
        try expect(!field.isEditable && picker.entriesForCheck.first?.name == newName, "cancel editing without saving the name")
        try press("Edit \(newName)")
        name.stringValue = "Repository Root"
        save.performClick(nil)
        try await waitFor("keep the other revset selected after editing") {
            picker.entriesForCheck.first?.name == "Repository Root" && picker.currentIDForCheck == SourceControlRevset.allChanges.id
        }
        try choose(custom.id)
        try await waitFor("apply the reordered revset") {
            picker.currentIDForCheck == custom.id && panel.graphView.table.isEnabled && panel.graphView.revisions.count == 1
        }
        let otherProject = JJWorkspace(root: workspace.root.deletingLastPathComponent(), repository: workspace.repository)
        let otherSettings = try SourceControlRevsetStore(url: app.sourceControlRevsets.url).read(for: otherProject)
        try expect(otherSettings.selected == .defaultLog && otherSettings.custom.isEmpty, "scope saved revsets to the workspace root")
        let reopened = app.makeDocument()
        defer { reopened.window.close() }
        _ = try await app.openFile(workspace.root, in: reopened)
        reopened.toggleSidebarFocus(.sourceControl)
        guard let restored = reopened.sourceControlSidebar else { throw Failure("reopen Jujutsu from the workspace root") }
        try await waitFor("restore the selected revset and the reordered list") {
            restored.revsetPickerForCheck.entriesForCheck.first?.id == custom.id &&
                restored.revsetPickerForCheck.currentIDForCheck == custom.id &&
                restored.graphView.revisions.count == 1 && restored.graphView.revisions.first?.isWorkingCopy == false
        }

        workingCopy.performClick(nil)
        try await waitFor("reveal the working copy without changing the revset") {
            picker.currentIDForCheck == custom.id && panel.selection?.isWorkingCopy == true && panel.graphView.table.isEnabled
        }
        try await showPicker()
        try press("Edit Repository Root")
        try press("Delete")
        try await waitFor("return to the configured log after deleting the active revset") {
            !picker.entriesForCheck.contains { $0.id == custom.id } && picker.currentIDForCheck == SourceControlRevset.defaultLog.id &&
                panel.graphView.table.isEnabled && panel.detail?.files.count == 2
        }
    }

    private static func checkDescription(in window: NSWindow, panel: SourceControlSidebar) async throws {
        defer { panel.closeDescriptionForCheck() }
        let content = panel.descriptionViewForCheck
        guard let revision = panel.selection,
              let open = button(in: panel.view, where: { $0.toolTip == "Edit change description" }),
              let save = button(in: content, where: { $0.title == "Save" }),
              let scroll = descendant(of: content, where: { (_: NSScrollView) in true }),
              let editor = scroll.documentView as? EditorTextView,
              let layout = editor.textLayoutManager else { throw Failure("find the change description and its editor") }
        func checkViewport() throws {
            content.layoutSubtreeIfNeeded()
            let size = scroll.contentSize
            let cellWidth = ("0" as NSString).size(withAttributes: [.font: EditorTextView.defaultFont]).width
            let padding = editor.textContainerInset.width + (editor.textContainer?.lineFragmentPadding ?? 0)
            try expect(abs(size.width - 2 * padding - 72 * cellWidth) < 1.1 && size.height >= 220,
                       "open the description with a 72-column viewport (\(size.width) × \(size.height))")
        }
        func paragraph(at offset: Int) throws -> NSAttributedString {
            guard let location = layout.location(layout.documentRange.location, offsetBy: offset),
                  let paragraph = layout.textLayoutFragment(for: location)?.textElement as? NSTextParagraph else {
                throw Failure("lay out the description paragraph at \(offset)")
            }
            return paragraph.attributedString
        }

        open.performClick(nil)
        try expectQuietPopover(content, anchoredTo: window)
        try checkViewport()
        try expect(editor.string == revision.description && editor.isEditable && content.window?.firstResponder === editor &&
                   editor.selectedRange() == NSRange(location: 0, length: revision.subject.utf16.count),
                   "open the complete description and select the editable subject")

        let prefix = "Keep the full change description visible in Edit e\u{301}"
        let subject = prefix + " with more detail"
        let body = "Show the complete description and keep the subject easy to edit."
        let edited = subject + "\n\n" + String(repeating: body + "\n", count: 16)
        editor.insertText(edited, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        layout.ensureLayout(for: layout.documentRange)
        let rendered = try paragraph(at: 0)
        let bold = rendered.attribute(.font, at: prefix.utf16.count - 1, effectiveRange: nil) as? NSFont
        let excess = rendered.attribute(.font, at: prefix.utf16.count, effectiveRange: nil) as? NSFont
        let red = rendered.attribute(.foregroundColor, at: prefix.utf16.count, effectiveRange: nil) as? NSColor
        let second = try paragraph(at: subject.utf16.count + 2)
        try expect(bold.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true &&
                   excess.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == false &&
                   red == .systemRed && second.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != .systemRed,
                   "emphasize 50 complete characters and color only the subject overflow")
        // TextKit fits the text view to its content during the window's display pass.
        content.window?.displayIfNeeded()
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 0, y: editor.bounds.maxY))
        try expect(scroll.documentVisibleRect.minY > 0 && scroll.documentVisibleRect.maxY >= editor.bounds.maxY - 1,
                   "reach the end of a long description inside the popover")
        editor.undoManager?.undo()
        try expect(editor.string == revision.description, "undo edits in the description editor")
        editor.undoManager?.redo()
        try expect(editor.string == edited, "redo the complete description edit")
        save.performClick(nil)
        try await waitFor("save only the description text through Jujutsu") {
            panel.selection?.description == edited && panel.detail != nil &&
                content.window == nil && panel.graphView.table.isEnabled
        }

        open.performClick(nil)
        try await waitFor("reopen the saved description at the subject") {
            content.window != nil && editor.selectedRange() == NSRange(location: 0, length: subject.utf16.count)
        }
        try expectQuietPopover(content, anchoredTo: window)
        try checkViewport()
        try expect(scroll.visibleContentOrigin.y < 2, "start the long description at the top of its viewport")

        guard let index = panel.graphView.revisions.firstIndex(where: { $0.isImmutable && !$0.isRoot }) else {
            throw Failure("find an immutable change to read")
        }
        let immutable = panel.graphView.revisions[index]
        panel.graphView.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        try await waitFor("present the immutable change") { panel.selection?.id == immutable.id && panel.detail != nil }
        guard let badge = changeBadge(in: panel) else { throw Failure("find the immutable change badge") }
        let lock: NSImageView? = descendant(of: badge, where: { $0.identifier?.rawValue == "JujutsuImmutableIcon" })
        try expect(lock?.isHiddenOrHasHiddenAncestor == false, "show the lock in the immutable change badge")
        guard let view = button(in: panel.view, where: { $0.toolTip == "View change description" }) else {
            throw Failure("find the read-only description action")
        }
        view.performClick(nil)
        try expectQuietPopover(content, anchoredTo: window)
        try checkViewport()
        try expect(!editor.isEditable && editor.isSelectable && save.title == "Done" &&
                   editor.string == (immutable.description.isEmpty ? "No description" : immutable.description),
                   "show a full read-only description that can be copied")
        save.performClick(nil)
    }

    private static func checkDetailTransitions(_ panel: SourceControlSidebar, executable: URL, folder: URL) async throws {
        let first = "First empty change"
        let second = "Second empty change"
        let historical = "Historical change"
        for subject in [first, second] { try await command(executable, folder, ["new", "-m", subject]) }
        try await waitFor("load both empty changes") {
            panel.graph?.workingCopy.subject == second && panel.graphView.table.isEnabled
        }

        func select(_ subject: String) throws {
            guard let row = panel.graphView.revisions.firstIndex(where: { $0.subject == subject }) else {
                throw Failure("find \(subject) in the graph")
            }
            panel.graphView.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }

        func shows(_ subject: String, _ message: String) -> Bool {
            button(in: panel.view, where: { $0.title == subject }) != nil &&
                descendant(of: panel.view, where: { (label: NSTextField) in
                    label.stringValue == message && !label.isHiddenOrHasHiddenAncestor
                }) != nil
        }
        try select(first)
        try await waitFor("present the first empty change") { shows(first, "No changed files") && panel.detail != nil }
        try select(second)
        try expect(panel.selection?.subject == second && shows(first, "No changed files") && panel.detail == nil,
                   "keep the empty presentation complete as the graph selection moves")
        try await waitFor("present the second empty change without a loading frame") {
            shows(second, "No changed files") && panel.detail != nil
        }

        panel.detailReadDelayForCheck = .seconds(2)
        defer { panel.detailReadDelayForCheck = nil }
        try select(first)
        try await Task.sleep(for: .milliseconds(500))
        try select(historical)
        let switchedAgain = ContinuousClock.now
        try await waitFor("show stable loading for the final selection after the grace period") {
            shows(historical, "Loading changed files…") && panel.detail == nil
        }
        try expect(switchedAgain.duration(to: .now) < .milliseconds(650), "expire the previous pane on its original deadline")
        try await waitFor("publish only the final selection when the slow read finishes") {
            panel.selection?.subject == historical && panel.detail?.files.count == 2 &&
                button(in: panel.view, where: { $0.title == historical }) != nil &&
                !panel.fileTree.view.isHidden && row(named: "Tracked.txt", in: panel.fileTree.outline) != nil
        }
    }

    private static func checkOperationDirection(in window: NSWindow, panel: SourceControlSidebar) async throws {
        let operations = panel.operationsViewForCheck
        guard let open = button(in: panel.view, where: { $0.toolTip == "Repository Operations" }),
              let apply = button(in: operations, where: { $0.title == "Undo Operation" }),
              let directions = descendant(of: operations, where: { (_: NSSegmentedControl) in true }) else {
            throw Failure("find the operation popover controls")
        }
        defer { panel.closeOperationsForCheck() }
        open.performClick(nil)
        try expectQuietPopover(operations, anchoredTo: window)
        try await waitFor("preview Undo in the popover") { apply.isEnabled && directions.selectedSegment == 0 }
        apply.performClick(nil)
        try await waitFor("show the applied Undo") {
            directions.isEnabled && panel.graph?.workingCopy.subject == workingSubject
        }
        try expect(directions.selectedSegment == 0 && apply.title == "Undo Operation", "keep Undo selected after applying it")
        try await waitFor("preview the previous operation in the same Undo tab") { apply.isEnabled }

        directions.selectedSegment = 1
        _ = directions.sendAction(directions.action, to: directions.target)
        try await waitFor("preview Redo in the popover") { apply.isEnabled && apply.title == "Redo Operation" }
        apply.performClick(nil)
        try await waitFor("show the applied Redo") {
            directions.isEnabled && panel.graph?.workingCopy.subject == "Renamed at the terminal"
        }
        try expect(directions.selectedSegment == 1 && apply.title == "Redo Operation", "keep Redo selected after applying it")
        try await waitFor("show the end of Redo history in the same tab") {
            !apply.isEnabled && descendant(of: operations, where: { (field: NSTextField) in
                field.stringValue == "There is no operation to redo."
            }) != nil
        }
    }

    private static func expectQuietPopover(_ content: NSView, anchoredTo anchor: NSWindow) throws {
        guard let window = content.window else { throw Failure("open the popover content in a check window") }
        try expect(window !== anchor && !window.isVisible && window.alphaValue == 0 && window.ignoresMouseEvents &&
                   !anchor.isVisible && !NSApp.isActive, "keep the popover and its anchor offscreen without activation")
    }

    private static func row(named name: String, in outline: NSOutlineView) -> Int? {
        (0..<outline.numberOfRows).first { index in
            (outline.view(atColumn: 0, row: index, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == name
        }
    }

    private static func changeBadge(in panel: SourceControlSidebar) -> SourceControlRevisionBadge? {
        descendant(of: panel.view, where: { $0.identifier?.rawValue == "JujutsuSelectedChangeID" })
    }

    private static func checkLayout(in document: DocumentWindow, panel: SourceControlSidebar) throws {
        let split = document.documentSplitView
        guard let sidebar = split.arrangedSubviews.first,
              let graph = button(in: panel.view, where: { $0.title == "Changes" }),
              let graphCell = graph.cell,
              let detail = button(in: panel.view, where: { $0.title == "Change" }),
              let detailCell = detail.cell,
              let identity = changeBadge(in: panel),
              let revsets = button(in: panel.view, where: { $0.identifier?.rawValue == "JujutsuRevsets" }),
              let actions = button(in: panel.view, where: { $0.toolTip == "Change Actions" }),
              let create = button(in: panel.view, where: { $0.toolTip == "New Change" }) else {
            throw Failure("find the Source Control section controls")
        }
        let width = sidebar.frame.width
        PanelLayout.withoutAnimation {
            split.setPosition(211, ofDividerAt: 0)
            document.window.layoutIfNeeded()
        }
        defer {
            PanelLayout.withoutAnimation {
                split.setPosition(width, ofDividerAt: 0)
                document.window.layoutIfNeeded()
            }
        }
        try expect(!create.isHiddenOrHasHiddenAncestor && panel.view.convert(create.bounds, from: create).maxX <= panel.view.bounds.maxX,
                   "fit the graph controls at minimum sidebar width")
        for (toggle, firstAction) in [(graph, revsets), (detail, actions)] {
            try expect(toggle.imagePosition == .imageTrailing && toggle.isAccessibilityExpanded() &&
                       panel.view.convert(firstAction.bounds, from: firstAction).minX -
                       panel.view.convert(toggle.bounds, from: toggle).maxX >= 10,
                       "place the \(toggle.title) chevron after the title and separate it from the actions")
        }
        guard let title = button(in: panel.view, where: { $0.title == workingSubject }) else {
            throw Failure("find the compact description action")
        }
        try expect(title.cell?.usesSingleLineMode == true && title.bounds.height <= 24 && title.image == nil,
                   "make the compact change title a one-line description action")
        let actionGap = panel.view.convert(actions.bounds, from: actions).minX - panel.view.convert(identity.bounds, from: identity).maxX
        try expect(!identity.isHiddenOrHasHiddenAncestor && identity.superview === detail.superview &&
                   identity.frame.minX > detail.frame.maxX && abs(identity.frame.midY - detail.frame.midY) < 1 &&
                   (4...8).contains(actionGap),
                   "place the change ID to the left of the actions menu (gap \(actionGap))")
        let statusIcon: NSImageView? = descendant(of: identity, where: { _ in true })
        try expect(identity.badgeFillColor == NSColor.systemBlue.withAlphaComponent(0.20) && statusIcon == nil &&
                   identity.accessibilityLabel()?.contains("Working copy") == true,
                   "identify the working copy with a blue fill and an accessibility label")
        try checkGraphRows(in: panel)
        let graphTitle = graphCell.titleRect(forBounds: graph.bounds)
        let graphChevron = graphCell.imageRect(forBounds: graph.bounds)
        let changeTitle = detailCell.titleRect(forBounds: detail.bounds)
        let changeChevron = detailCell.imageRect(forBounds: detail.bounds)
        graph.performClick(nil)
        document.window.layoutIfNeeded()
        try expect(panel.graphView.view.isHiddenOrHasHiddenAncestor && !panel.fileTree.view.isHiddenOrHasHiddenAncestor,
                   "keep the file tree visible when the graph collapses")
        try expect(!graph.isAccessibilityExpanded() && graphTitle == graphCell.titleRect(forBounds: graph.bounds) &&
                   graphChevron == graphCell.imageRect(forBounds: graph.bounds) && !create.isHiddenOrHasHiddenAncestor,
                   "keep the Changes title, chevron slot and actions in place when the graph collapses")
        graph.performClick(nil)
        detail.performClick(nil)
        document.window.layoutIfNeeded()
        try expect(!panel.graphView.view.isHiddenOrHasHiddenAncestor && panel.fileTree.view.isHiddenOrHasHiddenAncestor,
                   "keep the graph visible when change details collapse")
        try expect(!detail.isAccessibilityExpanded() && changeTitle == detailCell.titleRect(forBounds: detail.bounds) &&
                   changeChevron == detailCell.imageRect(forBounds: detail.bounds) && !actions.isHiddenOrHasHiddenAncestor &&
                   !identity.isHiddenOrHasHiddenAncestor,
                   "keep the Change title, chevron slot, ID and actions in place when the details collapse")
        detail.performClick(nil)
        document.window.layoutIfNeeded()
    }

    private static func checkGraphRows(in panel: SourceControlSidebar) throws {
        func row(_ matches: (JJSourceControlRevision) -> Bool) throws -> NSView {
            guard let index = panel.graphView.revisions.firstIndex(where: matches),
                  let view = panel.graphView.table.view(atColumn: 0, row: index, makeIfNecessary: true) else {
                throw Failure("find a graph row in the fixture")
            }
            view.layoutSubtreeIfNeeded()
            return view
        }
        func subject(in row: NSView) throws -> NSTextField {
            guard let label = descendant(of: row, where: { (label: NSTextField) in
                label.identifier?.rawValue == "JujutsuRevisionSubject"
            }) else { throw Failure("find the graph subject label") }
            return label
        }

        let working = try row(\.isWorkingCopy)
        let historical = try row { $0.subject == "Historical change" }
        let branch = try row { $0.subject == "Side branch" }
        let workingSubject = try subject(in: working)
        let branchSubject = try subject(in: branch)
        try expect(workingSubject.frame.minX != branchSubject.frame.minX,
                   "reclaim graph width when a row has fewer occupied lanes")
        guard let active = panel.graphView.revisions.first(where: \.isWorkingCopy),
              let bookmarks: NSTextField = descendant(of: working, where: { $0.identifier?.rawValue == "JujutsuRevisionBookmarks" }),
              let count: NSTextField = descendant(of: working, where: { $0.identifier?.rawValue == "JujutsuRevisionBookmarkCount" })
        else { throw Failure("show the graph bookmark and overflow count") }
        let subjectFrame = working.convert(workingSubject.bounds, from: workingSubject)
        let bookmarkFrame = working.convert(bookmarks.bounds, from: bookmarks)
        let countFrame = working.convert(count.bounds, from: count)
        let countAlignment = working.convert(count.alignmentRect(forFrame: count.frame), from: count.superview)
        let name = "review/jj-sidebar-layout-with-a-long-bookmark"
        let authorStart = (active.subject as NSString).length + 1
        try expect(workingSubject.stringValue == "\(active.subject)\u{2002}\(active.author)" &&
                   workingSubject.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor !=
                   workingSubject.attributedStringValue.attribute(.foregroundColor, at: authorStart, effectiveRange: nil) as? NSColor,
                   "combine the subject and muted author into one truncating line without the change ID")
        try expect(panel.graphView.table.rowHeight == 24 && bookmarks.stringValue == name &&
                   count.stringValue == "+1" && !count.isHiddenOrHasHiddenAncestor &&
                   bookmarkFrame.width > subjectFrame.width && subjectFrame.maxX <= bookmarkFrame.minX &&
                   bookmarkFrame.maxX <= countFrame.minX && abs(bookmarkFrame.midY - subjectFrame.midY) < 2 &&
                   abs(working.bounds.maxX - countAlignment.maxX - 12) < 1,
                   "give the bookmark and overflow count priority at the right of the compact row (row \(working.bounds), "
                   + "subject \(subjectFrame), bookmark \(bookmarks.stringValue) \(bookmarkFrame), "
                   + "count \(count.stringValue) \(countFrame), hidden \(count.isHiddenOrHasHiddenAncestor))")
        try expect(working.toolTip == nil && working.accessibilityLabel()?.contains(name) == true &&
                   working.accessibilityLabel()?.contains("zz-review") == true &&
                   branch.accessibilityHelp()?.contains("Created ·") == true &&
                   historical.accessibilityHelp()?.contains("Modified ·") == true,
                   "expose full bookmarks and dates to accessibility without the plain-text tooltip")
    }

    private static func checkHoverBadge(in content: NSView, revision: JJSourceControlRevision) throws {
        guard let badge: SourceControlRevisionBadge = descendant(of: content, where: { $0.identifier?.rawValue == "JujutsuRevisionCardID" }),
              let id: NSTextField = descendant(of: badge, where: { $0.stringValue == revision.shortID }) else {
            throw Failure("show the Change badge in the revision card")
        }
        let fill = revision.isWorkingCopy ? NSColor.systemBlue.withAlphaComponent(0.20) : NSColor.labelColor.withAlphaComponent(0.10)
        let symbol: NSImageView? = descendant(of: badge, where: { _ in true })
        try expect(badge.badgeFillColor == fill && symbol == nil && id.isSelectable && badge.toolTip == nil &&
                   abs(badge.frame.width - badge.intrinsicContentSize.width) < 1 &&
                   !badge.trackingAreas.contains { $0.owner === badge },
                   "use the compact, selectable badge without @ or a nested hover for \(revision.shortID)")
    }

    private static func checkRevisionHover(_ revisions: [JJSourceControlRevision], in document: DocumentWindow, app: Edit) async throws {
        guard let working = revisions.firstIndex(where: \.isWorkingCopy),
              let historical = revisions.firstIndex(where: { $0.subject == "Historical change" }),
              let branch = revisions.first(where: { $0.subject == "Side branch" }) else {
            throw Failure("find the hover card fixture changes")
        }
        let graph = SourceControlGraphView()
        let bounds = NSRect(x: -10000, y: -10000, width: 260, height: 140)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = graph.view
        window.orderBack(nil)
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeFirstResponder(graph.table)
        graph.install(revisions, selected: revisions[historical].id)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(220))

        func pointer(at row: Int) throws -> NSEvent {
            let rect = graph.table.rect(ofRow: row)
            let point = graph.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            return try pointer(inWindowAt: point)
        }
        func pointer(inWindowAt point: NSPoint) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 0, pressure: 0) else { throw Failure("create a hover event") }
            return event
        }
        func card() -> NSWindow? {
            window.childWindows?.first { $0.contentView?.identifier?.rawValue == "JujutsuRevisionHoverCard" }
        }
        func text(_ name: String, in root: NSView) -> NSTextView? {
            descendant(of: root) { $0.identifier?.rawValue == "JujutsuRevisionCard\(name)" }
        }

        graph.table.mouseMoved(with: try pointer(at: historical))
        graph.table.mouseMoved(with: try pointer(at: working))
        try expect(card() == nil, "wait for the pointer to settle on a graph row")
        try await waitFor("show the hovered revision card") { card()?.isVisible == true }
        guard let preview = card(), let content = preview.contentView else { throw Failure("find the native hover surface") }
        try expect(preview.canBecomeKey && !preview.isKeyWindow && preview.ignoresMouseEvents && window.firstResponder === graph.table &&
                   graph.table.selectedRow == historical,
                   "preview a different row without moving selection or keyboard focus")
        guard let subject = text("Subject", in: content), let description = text("Description", in: content),
              let authorValue = text("Author", in: content) else { throw Failure("find the selectable revision text") }
        let bookmarks: NSTextField? = descendant(of: content) { $0.identifier?.rawValue == "JujutsuRevisionCardBookmarks" }
        let author = revisions[working]
        try checkHoverBadge(in: content, revision: author)
        try expect(subject.string == workingSubject &&
                   authorValue.string == "\(author.author) \(author.authorEmail)" &&
                   bookmarks?.stringValue.contains("review/jj-sidebar-layout-with-a-long-bookmark") == true &&
                   description.string.hasPrefix("A long description"),
                   "show the subject, author, full bookmark name, and body as distinct parts of the card")
        var subjectStyle = NSRange()
        let subjectFont = subject.textStorage?.attribute(.font, at: 0, effectiveRange: &subjectStyle) as? NSFont
        try expect(subjectFont == .systemFont(ofSize: 14, weight: .semibold) &&
                   subjectStyle.length == subject.string.utf16.count &&
                   subject.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor,
                   "use one ordinary title style for a conventional commit subject")
        guard let grid = descendant(of: content, where: { (_: NSGridView) in true }) else {
            throw Failure("show a grid for revision metadata")
        }
        let labels = (0..<grid.numberOfRows).compactMap { (grid.cell(atColumnIndex: 0, rowIndex: $0).contentView as? NSTextField)?.stringValue }
        let values = (0..<grid.numberOfRows).compactMap { grid.cell(atColumnIndex: 1, rowIndex: $0).contentView as? NSTextView }
        try expect(Array(labels.prefix(4)) == ["Author", "Co-author", "Co-author", "Created"] &&
                   Array(labels.suffix(2)) == ["Signed-off-by", "Reviewed-on"] &&
                   values.map(\.string).dropFirst().prefix(2).elementsEqual(["Ada Finch ada@example.com", "Casey Chen casey@example.com"]) &&
                   values.last?.string == "\(reviewURL) Review continued." &&
                   Set(values.map { grid.convert($0.bounds, from: $0).maxX }).count == 1 &&
                   values.allSatisfy { ($0.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment == .right },
                   "preserve trailer order, join continuations, and right-align all metadata values")
        guard let review = values.last as? SourceControlRevisionCardText, let reviewLayout = review.layoutManager,
              let reviewContainer = review.textContainer else { throw Failure("show the long metadata link") }
        try expect(values.allSatisfy { abs($0.frame.height - values[3].frame.height) < 1 } &&
                   reviewLayout.truncatedGlyphRange(inLineFragmentForGlyphAt: 0).length > 0,
                   "keep metadata values on a single line and truncate the long review link")
        let firstLinkGlyph = reviewLayout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: reviewContainer)
        try expect(review.hasLink(at: NSPoint(x: firstLinkGlyph.midX + review.textContainerOrigin.x,
                                             y: firstLinkGlyph.midY + review.textContainerOrigin.y)) &&
                   (review.textStorage?.attribute(.link, at: 0, effectiveRange: nil) as? URL)?.absoluteString == reviewURL,
                   "keep the visible part of a truncated link clickable with the full destination")
        try expect(!description.string.contains("Ada Finch") && !description.string.contains("Casey Chen") &&
                   description.string.contains("Co-authored-by: Example in the body example@example.com") &&
                   description.string.contains("Remaining: one task") && !description.string.contains("Signed-off-by: Reviewer"),
                   "move all trailing metadata and preserve header-like lines in the body")
        let body = description.string as NSString
        let list = "•\tFirst item continues onto a second source line.\n◦\tNested item"
        let nested = body.range(of: "Nested item")
        let bullet = body.range(of: "First item")
        guard let layout = description.layoutManager, let container = description.textContainer else {
            throw Failure("lay out the card’s lists and links")
        }
        try expect(description.string.contains(list) && nested.location != NSNotFound && bullet.location != NSNotFound &&
                   (description.textStorage?.attribute(.paragraphStyle, at: nested.location, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent == 6 &&
                   (description.textStorage?.attribute(.paragraphStyle, at: bullet.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 17 < 12,
                   "keep bullets close to the text and wrap source continuations with their item")
        let numbers = ["1.", "2.", "10."].compactMap { number -> NSRect? in
            let range = body.range(of: "\t\(number)\t")
            guard range.location != NSNotFound else { return nil }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: range.location + 1, length: number.utf16.count),
                                           actualCharacterRange: nil)
            return layout.boundingRect(forGlyphRange: glyphs, in: container)
        }
        try expect(numbers.count == 3 && numbers[2].minX < numbers[0].minX &&
                   numbers.allSatisfy { abs($0.maxX - numbers[0].maxX) < 0.75 },
                   "right-align different-width list numbers to the same column")
        try expect(description.isSelectable && !description.isEditable && description.needsPanelToBecomeKey,
                   "allow text selection and keyboard copy without editing the description")
        let guide = (description.string as NSString).range(of: "Guide")
        guard guide.location != NSNotFound,
              let guideURL = description.textStorage?.attribute(.link, at: guide.location, effectiveRange: nil) as? URL else {
            throw Failure("give the rendered Markdown link its destination")
        }
        let plain = (description.string as NSString).range(of: "https://example.com/plain")
        try expect(guideURL.absoluteString == "https://example.com/guide" && plain.location != NSNotFound &&
                   (description.textStorage?.attribute(.link, at: plain.location, effectiveRange: nil) as? URL)?.absoluteString == "https://example.com/plain",
                   "detect both Markdown and plain web links")
        func link(for address: String, in view: NSTextView) -> URL? {
            let range = (view.string as NSString).range(of: address)
            guard range.location != NSNotFound else { return nil }
            return view.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) as? URL
        }
        try expect(link(for: author.authorEmail, in: authorValue)?.scheme == "mailto" &&
                   link(for: "ada@example.com", in: values[1])?.absoluteString == "mailto:ada@example.com" &&
                   link(for: "example@example.com", in: description)?.absoluteString == "mailto:example@example.com",
                   "make author, co-author, and description email addresses clickable")

        func cursor(over range: NSRange) -> NSCursor? {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let frame = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let origin = description.textContainerOrigin
            let point = description.convert(NSPoint(x: frame.midX + origin.x, y: frame.midY + origin.y), to: nil)
            return EditApplication.clickCursor(in: preview, at: point)
        }
        let ordinary = (description.string as NSString).range(of: "starts")
        try expect(cursor(over: guide) === NSCursor.pointingHand && cursor(over: ordinary) === NSCursor.iBeam,
                   "show a pointing hand exactly on the link and a text cursor beside it")
        let exampleRow = NSRect(x: 0, y: 100, width: 240, height: 38)
        let exampleCard = NSRect(x: 248, y: 9, width: 332, height: 220)
        let crossing = SourceControlRevisionCorridor(anchor: exampleRow, card: exampleCard)
        let start = NSPoint(x: 120, y: 119)
        try expect(crossing.contains(NSPoint(x: 242, y: 20)) && crossing.contains(NSPoint(x: 242, y: 220)) &&
                   crossing.isApproach(NSPoint(x: 180, y: 68), from: start) &&
                   crossing.isApproach(NSPoint(x: 180, y: 170), from: start) &&
                   !crossing.isApproach(NSPoint(x: 120, y: 170), from: start) &&
                   !crossing.contains(NSPoint(x: 242, y: 270)),
                   "allow diagonal approaches to both ends while distinguishing vertical browsing and leaving the card")
        let screenFrame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let badge = NSRect(x: 900, y: 650, width: 80, height: 23)
        guard let rowPlacement = SourceControlRevisionHoverPlacement(size: exampleCard.size, anchor: exampleRow, screen: screenFrame),
              let badgePlacement = SourceControlRevisionHoverPlacement(size: exampleCard.size, anchor: badge,
                                                                   screen: screenFrame, prefersVertical: true) else {
            throw Failure("place a revision card beside a row and below a badge")
        }
        try expect(rowPlacement.tip == NSPoint(x: exampleRow.maxX, y: exampleRow.midY) &&
                   rowPlacement.frame.minX == exampleRow.maxX && rowPlacement.body.minX > rowPlacement.tip.x &&
                   badgePlacement.tip == NSPoint(x: badge.midX, y: badge.minY) && badgePlacement.frame.maxY == badge.minY &&
                   badgePlacement.body.maxY < badgePlacement.tip.y && screenFrame.contains(badgePlacement.frame),
                   "keep the arrow between the revision card body and its anchor when the card shifts to fit the screen")
        let cardBody: NSView? = descendant(of: content, where: { $0.identifier?.rawValue == "JujutsuRevisionHoverBody" })
        try expect(cardBody != nil && cardBody?.bounds.size != content.bounds.size,
                   "give the native card arrow its own space outside the rounded body")

        let anchor = window.convertToScreen(graph.table.convert(graph.table.rect(ofRow: working), to: nil))
        let gap = NSPoint(x: (anchor.maxX + preview.frame.minX) / 2, y: (anchor.midY + preview.frame.midY) / 2)
        try expect(SourceControlRevisionCorridor(anchor: anchor, card: preview.frame).contains(gap),
                   "connect the row and the card across their gap")
        let row = graph.table.rect(ofRow: working)
        let adjacent = NSPoint(x: row.midX + 15, y: working + 1 < revisions.count ? row.maxY + 2 : row.minY - 2)
        let adjacentRow = graph.table.row(at: adjacent)
        try expect(revisions.indices.contains(adjacentRow), "find the neighboring graph row")
        graph.table.hoverRowChanged?(adjacentRow, window.convertPoint(toScreen: graph.table.convert(adjacent, to: nil)))
        try expect(card() === preview, "keep the card when the diagonal approach crosses a neighboring row")
        graph.table.hoverPointerLeft?(gap)
        try expect(card() === preview, "keep the card during pointer travel across the gap")
        let inside = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        guard let arrival = NSEvent.mouseEvent(with: .mouseMoved, location: content.convert(inside, to: nil),
                                                modifierFlags: [], timestamp: 0, windowNumber: preview.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else {
            throw Failure("create a card entry event")
        }
        content.mouseEntered(with: arrival)
        description.setSelectedRange(guide)
        try await Task.sleep(for: .milliseconds(250))
        try expect(card() === preview && description.selectedRange() == guide && graph.table.selectedRow == historical,
                   "keep the card and text selection after crossing into the card")
        try expect(SourceControlRevisionCard.creationDates(for: revisions[historical]).count == 2 &&
                   SourceControlRevisionCard.creationDates(for: branch).count == 1,
                   "show both creation times only when they differ")

        let clip = graph.view.contentView
        guard let scroll = descendant(of: content, where: { (_: NSScrollView) in true }),
              let cardDocument = scroll.documentView, let screen = preview.screen ?? NSScreen.main else {
            throw Failure("scroll long descriptions within the hover card")
        }
        try expect(screen.visibleFrame.contains(preview.frame) &&
                   abs(scroll.documentVisibleRect.maxY - cardDocument.bounds.maxY) < 1,
                   "keep the tall card on screen and start at its top")
        scroll.contentView.scroll(to: .zero)
        let end = (description.string as NSString).range(of: "The end of the working description.")
        try expect(end.location != NSNotFound, "keep the full long description")
        let endGlyphs = layout.glyphRange(forCharacterRange: end, actualCharacterRange: nil)
        let endFrame = layout.boundingRect(forGlyphRange: endGlyphs, in: container)
        try expect(!endFrame.isEmpty && scroll.documentVisibleRect.contains(description.convert(endFrame, to: cardDocument)),
                   "scroll all the way to the final rendered line")
        clip.scroll(to: NSPoint(x: 0, y: graph.table.rowHeight))
        try expect(card() == nil, "dismiss the card when its graph scrolls")
        clip.scroll(to: .zero)
        graph.table.scrollRowToVisible(historical)
        graph.view.reflectScrolledClipView(clip)
        window.layoutIfNeeded()
        await Task.yield()
        do {
            try await waitFor("show both creation dates in the historical card") {
                if let content = card()?.contentView, let created = text("Created", in: content)?.string,
                   let modified = text("Modified", in: content)?.string, created != modified { return true }
                // Keep sending pointer movement while AppKit settles the post-scroll viewport.
                if let event = try? pointer(at: historical) { graph.table.mouseMoved(with: event) }
                return false
            }
        } catch {
            let subject = card()?.contentView.flatMap { text("Subject", in: $0)?.string } ?? "none"
            let row = graph.table.rect(ofRow: historical)
            throw Failure("show both historical creation dates (card \(subject), row \(row), viewport \(graph.table.visibleRect), key \(window.isKeyWindow))")
        }
        guard let historicalCard = card()?.contentView else { throw Failure("find the historical revision card") }
        let historicalRevision = revisions[historical]
        try checkHoverBadge(in: historicalCard, revision: historicalRevision)
        let referenceDate = Date.now
        let relative = RelativeDateTimeFormatter()
        let absolute = Date.FormatStyle.dateTime.year().month(.abbreviated).day().hour().minute().second()
        for (label, date) in [("Created", historicalRevision.authorDate), ("Modified", historicalRevision.committerDate)] {
            guard let value = text(label, in: historicalCard), let layout = value.layoutManager else {
                throw Failure("find the historical \(label) timestamp")
            }
            let age = relative.localizedString(for: date, relativeTo: referenceDate)
            try expect(value.string == "\(age) (\(date.formatted(absolute)))" &&
                       layout.truncatedGlyphRange(inLineFragmentForGlyphAt: 0).length == 0,
                       "show the relative \(label) time and the full local timestamp in parentheses on one line")
        }
        // An adjacent row can still be inside the active card's diagonal approach.
        let titleBar = window.convertPoint(fromScreen: NSPoint(x: window.frame.minX + 2, y: window.frame.maxY - 2))
        graph.table.mouseExited(with: try pointer(inWindowAt: titleBar))
        try await waitFor("dismiss the card after leaving the row and its corridor") { card() == nil }
        graph.table.mouseMoved(with: try pointer(at: working))
        window.simulatedKeyStatus = false
        try await Task.sleep(for: .milliseconds(500))
        try expect(card() == nil && !NSApp.isActive, "cancel a pending card when the editor window loses key status")

        window.simulatedKeyStatus = true
        let analysis = JJLineDiff.analyze(base: nil, current: "", isConflicted: false, recordedConflict: nil)
        let revision = SourceControlRevisionPreview(url: URL(fileURLWithPath: "/Revision.txt"), revision: author,
            isDeleted: false, content: .text("", FileFormat(), analysis, baseline: nil))
        let status = SourceControlRevisionBanner(revision, ownerWindow: window)
        let host = NSView(frame: graph.view.bounds)
        window.contentView = host
        host.addSubview(status)
        status.frame = NSRect(origin: NSPoint(x: 24, y: 48), size: status.intrinsicContentSize)
        window.layoutIfNeeded()
        func enter(_ view: NSView) throws {
            window.layoutIfNeeded()
            let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            view.mouseEntered(with: try pointer(inWindowAt: view.convert(center, to: nil)))
        }
        try enter(status)
        try await waitFor("show the same full revision card on the passive read-only badge") {
            guard let content = card()?.contentView else { return false }
            return text("Subject", in: content)?.string == author.subject && text("Author", in: content)?.string == authorValue.string &&
                text("Description", in: content)?.string == description.string
        }
        status.presentation = .icon
        try expect(card() == nil, "dismiss an anchored revision card when its badge is compacted")

        let sidebar = SourceControlSidebar(document: document, app: app)
        window.setContentSize(NSSize(width: 290, height: 460))
        window.contentView = sidebar.view
        sidebar.update(folder: document.folderURL)
        sidebar.setActive(true)
        defer { sidebar.setActive(false) }
        try await waitFor("load the Change header in an isolated sidebar") {
            sidebar.selection?.isWorkingCopy == true && sidebar.detail != nil
        }
        guard let change = changeBadge(in: sidebar), let toggle = button(in: sidebar.view, where: { $0.title == "Change" }),
              let next = sidebar.graphView.revisions.firstIndex(where: { $0.id == historicalRevision.id }) else {
            throw Failure("find the Change badge and a second revision")
        }
        toggle.performClick(nil)
        window.makeFirstResponder(sidebar.graphView.table)
        try enter(change)
        try await waitFor("hover the collapsed Change header to see the working-copy metadata") {
            guard let content = card()?.contentView else { return false }
            return text("Subject", in: content)?.string == author.subject &&
                text("Author", in: content)?.string == authorValue.string &&
                text("Description", in: content)?.string == description.string
        }
        try expect(!toggle.isAccessibilityExpanded() && window.firstResponder === sidebar.graphView.table &&
                   sidebar.selection?.id == author.id && change.toolTip == nil,
                   "keep the collapsed Change section, selection and keyboard focus untouched")
        sidebar.detailReadDelayForCheck = .milliseconds(250)
        sidebar.graphView.table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        try expect(sidebar.selection?.id == historicalRevision.id && sidebar.detail == nil &&
                   change.accessibilityLabel()?.contains(author.shortID) == true &&
                   card()?.contentView.flatMap { text("Subject", in: $0)?.string } == author.subject,
                   "keep the card tied to the displayed ID during a pending detail read")
        try await waitFor("swap the Change header and retire its previous hover") { sidebar.detail != nil }
        try expect(card() == nil && change.accessibilityLabel() == historicalRevision.shortID,
                   "dismiss the outdated card when the historical badge appears")
        toggle.performClick(nil)
        try enter(change)
        try await waitFor("hover the expanded Change header for the selected historical revision") {
            guard let content = card()?.contentView else { return false }
            return text("Subject", in: content)?.string == historicalRevision.subject && text("Modified", in: content) != nil
        }
        sidebar.setActive(false)
        try expect(card() == nil, "close the badge hover with the sidebar")
    }

    private static func checkReadOnlyStatus(in document: DocumentWindow, over body: NSView) throws {
        guard let status = document.sourceControlRevisionBanner else { throw Failure("find the read-only status") }
        try checkDocumentHeader([status], over: body, in: document)
        try expect(status.accessibilityRole() == .staticText && status.accessibilityLabel()?.contains("Read-only") == true,
                   "expose the read-only badge as a passive status")
    }

    private static func checkDocumentHeader(_ controls: [NSView], over body: NSView, in document: DocumentWindow) throws {
        document.window.layoutIfNeeded()
        let content = document.editorContentView
        let toolbar = document.titleBar.toolbar
        guard let title = toolbar.items.first(where: { $0.itemIdentifier == DocumentTitleBar.fileItemIdentifier })?.view,
              let scroll = body as? NSScrollView ?? descendant(of: body, where: { (_: NSScrollView) in true }) else {
            throw Failure("find the revision scroll surface")
        }
        let scrollFrame = content.convert(scroll.bounds, from: scroll)
        for control in controls {
            let item = toolbar.visibleItems?.first { item in
                guard let view = item.view else { return false }
                return view === control || control.isDescendant(of: view)
            }
            let frame = control.convert(control.bounds, to: nil)
            let titleFrame = title.convert(title.bounds, to: nil)
            try expect(item != nil && control.window === document.titleBar.toolbarWindow && !control.isHiddenOrHasHiddenAncestor &&
                       abs(frame.midY - titleFrame.midY) < 2 && control.visibleRect.width + 0.5 >= control.bounds.width,
                       "place \(control.identifier?.rawValue ?? "document controls") within the visible native header row (\(frame), title \(titleFrame))")
        }
        try expect(scroll.automaticallyAdjustsContentInsets && abs(scrollFrame.maxY - content.bounds.maxY) < 1,
                   "keep the scroll surface extending behind the native toolbar")
        try expect(body.additionalSafeAreaInsets.top == 0 &&
                   abs(scrollFrame.maxY - scroll.contentInsets.top - content.safeAreaRect.maxY) < 1,
                   "use only the native toolbar inset for the scrolling document")
    }

    private static func checkHeaderCompaction(_ status: SourceControlRevisionBanner, conflict: JJConflictPanel,
                                              in document: DocumentWindow) throws {
        let window = document.window
        let wideFrame = window.frame
        defer {
            window.setFrame(wideFrame, display: false)
            document.titleBar.resize()
            window.layoutIfNeeded()
        }
        guard let title = window.toolbar?.items.first(where: { $0.itemIdentifier == DocumentTitleBar.fileItemIdentifier })?.view,
              let file: NSTextField = descendant(of: title, where: { $0.stringValue == document.displayName }),
              let project = HeaderCheck.folderButton(in: window) else {
            throw Failure("find the document names for header compaction")
        }
        var observed: [Int] = []
        for width in stride(from: wideFrame.width, through: 440, by: -8) {
            var frame = wideFrame
            frame.size.width = width
            window.setFrame(frame, display: false)
            document.titleBar.resize()
            window.layoutIfNeeded()
            let fileCompacted = file.frame.width + 0.5 < file.intrinsicContentSize.width
            let projectCompacted = project.isHidden || project.frame.width + 0.5 < project.intrinsicContentSize.width
            let compactStatus = status.presentation != .full
            let compactFormat = conflict.presentation != .segments
            if fileCompacted { try expect(project.isHidden, "hide the project before truncating the filename") }
            if projectCompacted { try expect(status.presentation == .icon, "compact Read-only before shortening the project") }
            if compactStatus { try expect(compactFormat, "use the format menu before compacting Read-only") }
            observed.append([compactFormat, compactStatus, projectCompacted, fileCompacted].filter { $0 }.count)
        }
        try expect(observed.first == 0 && observed.contains(2) && observed.contains(3),
                   "exercise the full, format menu, read-only, and project presentations (\(Set(observed)))")
    }

    private static func checkStatusWithDetachedToolbar(_ controls: [NSView], in document: DocumentWindow) throws {
        let window = document.window
        guard let toolbar = window.toolbar else { throw Failure("find the native editor toolbar") }
        let frame = NSRect(x: -10_000, y: -10_000, width: window.frame.width, height: 180)
        let companion = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        companion.isReleasedWhenClosed = false
        companion.alphaValue = 0
        companion.ignoresMouseEvents = true
        companion.collectionBehavior = [.fullScreenAuxiliary]
        companion.titleVisibility = window.titleVisibility
        companion.toolbarStyle = window.toolbarStyle
        defer {
            companion.toolbar = nil
            window.toolbar = toolbar
            window.layoutIfNeeded()
            document.titleBar.fullScreenTransitionDidFinish()
            companion.close()
        }
        window.toolbar = nil
        companion.toolbar = toolbar
        companion.orderBack(nil)
        companion.setFrame(frame, display: false)
        companion.layoutIfNeeded()
        document.titleBar.fullScreenTransitionDidFinish()
        try expect(document.titleBar.toolbarWindow === companion && !NSApp.isActive,
                   "test the header with the toolbar in an inactive full-screen companion")
        // The titlebar may reach its destination before the document. Keep its panel actions and revision controls reachable.
        guard let sidebar = toolbar.items.compactMap({ $0 as? SidebarMenuItem }).first?.modePicker else {
            throw Failure("find the sidebar title beside the revision controls")
        }
        try expect(sidebar.window === companion && sidebar.visibleRect.contains(sidebar.bounds),
                   "keep the visible sidebar title in the detached toolbar before the windows align")
        try checkDocumentHeader(controls, over: document.scrollView, in: document)
    }

    private static func checkModeSelector() async throws {
        let frame = NSRect(x: -10_000, y: -10_000, width: 320, height: 70)
        let window = EditorFocusCheckWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        let picker = ModeSelector(["Current Buffer", "Workspace"], equalWidths: true)
        picker.frame = NSRect(x: 20, y: 24, width: 260, height: ModeSelector.height)
        picker.setSelection(0)
        picker.onSelect = { [weak picker] in picker?.setSelection($0) }
        view.addSubview(picker)
        window.contentView = view
        window.orderBack(nil)
        window.layoutIfNeeded()

        func click(_ point: NSPoint, segment: Int) throws {
            guard let hit = view.hitTest(picker.convert(point, to: view.superview)),
                  hit === picker.buttonForCheck(at: segment) else { throw Failure("hit the mode button outside its label") }
            let location = picker.convert(point, to: nil)
            let stamp = ProcessInfo.processInfo.systemUptime
            func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: stamp,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                   clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            }
            guard let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) else {
                throw Failure("synthesize a click on the segment padding")
            }
            NSApp.postEvent(up, atStart: true)
            hit.mouseDown(with: down)
            _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
            try expect(picker.selectedSegment == segment, "select a mode by clicking its padding")
        }

        let left = picker.segmentFrame(at: 0)
        let right = picker.segmentFrame(at: 1)
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(25))
        try click(NSPoint(x: right.minX + 3, y: right.minY + 3), segment: 1)
        try expect(picker.hasLocalSlideForCheck(from: 0, to: 1), "start the spring in the previous segment")

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            CATransaction.flush()
            var positions: [CGFloat] = []
            let deadline = ContinuousClock.now + .milliseconds(450)
            repeat {
                try await Task.sleep(for: .milliseconds(15))
                let rendered = picker.indicatorPresentationFrameForCheck
                try expect(abs(rendered.midY - right.midY) < 0.5, "keep the moving highlight vertically aligned")
                positions.append(rendered.midX)
            } while ContinuousClock.now < deadline
            try expect(positions.contains { $0 > left.midX + 10 && $0 < right.midX - 10 } &&
                       positions.contains { $0 > right.midX + 0.5 && $0 < right.midX + 5 } &&
                       positions.last.map { abs($0 - right.midX) < 0.5 } == true,
                       "draw intermediate positions, a small overshoot, and the settled selection")
        }

        try click(NSPoint(x: left.maxX - 3, y: left.maxY - 3), segment: 0)
        try expect(picker.hasLocalSlideForCheck(from: 1, to: 0), "start the reverse spring in the other segment")
    }

    private static func button(in view: NSView, where test: (NSButton) -> Bool) -> NSButton? {
        descendant(of: view, where: test)
    }

    private static func descendant<T: NSView>(of view: NSView, where test: (T) -> Bool) -> T? {
        if let candidate = view as? T, test(candidate) { return candidate }
        for subview in view.subviews {
            if let match = descendant(of: subview, where: test) { return match }
        }
        return nil
    }

    private static func open(_ name: String, in tree: SidebarFileTree) throws {
        guard let index = row(named: name, in: tree.outline) else { throw Failure("find \(name) in the changed-file outline") }
        tree.outline.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tree.activateClickedRow(index)
    }

    @concurrent
    private static func command(_ executable: URL, _ folder: URL, _ arguments: [String], usesJJOptions: Bool = true) async throws {
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = folder
        process.arguments = usesJJOptions ? ["--no-pager", "--color=never"] + arguments : arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw Failure(String(decoding: data, as: UTF8.self)) }
    }

    private static func waitFor(_ message: String, _ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            if test() { return }
            try await Task.sleep(for: .milliseconds(35))
        } while ContinuousClock.now < deadline
        throw Failure(message)
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Source Control: \(message)" }
    }
}
