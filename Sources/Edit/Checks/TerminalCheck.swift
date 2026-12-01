import AppKit
import Darwin
import SwiftTerm

@MainActor
enum TerminalCheck {
    private static let titleControls = ["Edit.Terminal.Spaces", "Edit.Terminal.NewSpace", "Edit.Terminal.DeleteSpace",
                                        "Edit.Terminal.SplitRight", "Edit.Terminal.SplitDown", "Edit.Terminal.Options"]

    static func run(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        var roomyFrame = window.frame
        roomyFrame.size.width = 1024
        window.setFrame(roomyFrame, display: false)
        try checkToolbar(in: window)
        try checkTranscriptStyleBounds()

        func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags, code: UInt16) throws -> NSEvent {
            try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, characters: characters,
                                        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                        "create a keyboard event")
        }

        let toggle = try key("ё", .control, code: TerminalShortcuts.toggleKeyCode)
        let buffer = document.scrollView.superview
        try expect(document.handleTerminalKey(toggle) && document.isTerminalVisible, "reveal the terminal by physical key")
        let terminal = try require(window.firstResponder as? LocalProcessTerminalView, "focus the first terminal")
        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the native panel")
        let options = try require(view("Edit.Terminal.Options", in: panel) as? NSButton, "find terminal options")
        let controller = try require(options.target as? TerminalPanel, "connect native options")
        let editorFrame = windowPosition(of: document.scrollView)
        let panelFrame = windowPosition(of: panel)
        try expect(abs(panelFrame.minY - editorFrame.minY) < 1 && panelFrame.maxY < editorFrame.maxY,
                   "dock over the bottom of the buffer")
        try checkBottomGlass(in: document, panel: panel)
        let bottomDock = try require(view("Edit.Terminal.Dock", in: window.contentView) as? NSSplitView,
                                     "find the bottom dock divider")
        try checkDividerCursor(bottomDock, index: 0, grip: 1.5)
        try expect(terminal.backgroundOpacity == 0, "show glass through the terminal's default background")
        try await checkShell(in: terminal)
        try await checkScrollAndClear(in: document, terminal: terminal,
                                     widthKey: key("Ω", .option, code: 6), clearKey: key("k", .command, code: 40))

        let split = ControlCommand.terminalCommands(for: document)
        try expect(split.count == 2 && split.allSatisfy { $0.isAvailable(in: document, focus: terminal) },
                   "offer both Control splits from a terminal")
        let control = ControlPanel(app: app)
        try control.checkTerminalCommands(in: document, expected: true)
        document.focusContent()
        try expect(split.allSatisfy { !$0.isAvailable(in: document, focus: window.firstResponder) },
                   "hide terminal splits from the buffer")
        try control.checkTerminalCommands(in: document, expected: false)
        try expect(document.handleTerminalKey(toggle) && window.firstResponder === terminal && document.isTerminalVisible,
                   "focus the visible terminal from the editor")
        try expect(document.handleTerminalKey(toggle) && !document.isTerminalVisible && window.firstResponder === document.editor,
                   "hide the terminal from its focused pane")
        try expect(document.scrollView.superview === buffer, "restore the standalone editor layout")
        try expect(document.handleTerminalKey(toggle) && window.firstResponder === terminal,
                   "recover the same terminal when reopening")

        let splitRight = try require(view("Edit.Terminal.SplitRight", in: panel) as? NSButton, "find the split-right button")
        try expect(splitRight.isEnabled && splitRight.image != nil &&
                   NSApp.sendAction(try require(splitRight.action, "connect the split-right button"),
                                    to: splitRight.target, from: splitRight), "split from the bottom panel header")
        let right = try require(window.firstResponder as? LocalProcessTerminalView, "focus the new split")
        try expect(right !== terminal && windowPosition(of: terminal).maxX < windowPosition(of: right).minX,
                   "split to the right")
        try expect(dockAction(.right, in: controller) && window.firstResponder === right, "dock right before splitting down")
        let dockedHeader = try rightHeader(in: window)
        let splitDown = try require(view("Edit.Terminal.SplitDown", in: dockedHeader) as? NSButton, "find the split-down button")
        try expect(splitDown.isEnabled && splitDown.image != nil &&
                   NSApp.sendAction(try require(splitDown.action, "connect the split-down button"),
                                    to: splitDown.target, from: splitDown), "split from the right sidebar header")
        let below = try require(window.firstResponder as? LocalProcessTerminalView, "focus the lower split")
        try expect(below !== right && windowPosition(of: below).maxY < windowPosition(of: right).minY,
                   "nest a split below its source")
        try expect(dockAction(.below, in: controller) && window.firstResponder === below,
                   "keep the new pane focused when docking below")
        let outer = try require(view("Edit.Terminal.Split", in: panel) as? NSSplitView, "find the left and right split")
        let inner = try require(view("Edit.Terminal.Split", in: outer.arrangedSubviews[1]) as? NSSplitView,
                                "find the nested top and bottom split")
        try checkSharedDivider(outer)
        try checkSharedDivider(inner)
        try checkFocusOutline(in: document, terminals: [terminal, right, below])

        let increase = try key("+", [.command, .shift], code: 24)
        let reset = try key("0", .command, code: 29)
        try expect(document.handleTerminalKey(increase) && below.font.pointSize == 13 && right.font.pointSize == 12,
                   "zoom the focused pane only")
        try expect(document.handleTerminalKey(reset) && below.font.pointSize == 12, "reset terminal zoom")
        let context = try contextMenu(for: below)
        try expect(context.item(withTitle: "Copy")?.target === below && context.item(withTitle: "Paste")?.target === below,
                   "route clipboard actions to the clicked terminal")
        try expect(menuAction("Wrap Lines", in: context) &&
                   contextMenu(for: below).item(withTitle: "Wrap Lines")?.state == .off,
                   "toggle wrapping in the clicked pane")
        try expect(contextMenu(for: right).item(withTitle: "Wrap Lines")?.state == .on && window.firstResponder === right,
                   "keep wrapping enabled after right-clicking another pane")

        try expect(dockAction(.right, in: controller) && window.firstResponder === right,
                   "preserve terminal focus when moving the split layout to the right")
        _ = try checkRightSidebar(in: document, panel: panel)
        let header = try rightHeader(in: window)
        let add = try require(view("Edit.Terminal.NewSpace", in: header) as? NSButton, "find the add-space button")
        let delete = try require(view("Edit.Terminal.DeleteSpace", in: header) as? NSButton, "find the delete-space button")
        try expect(delete.isEnabled && abs(windowPosition(of: delete).minX - windowPosition(of: add).maxX - 2) < 1,
                   "place the delete-space button directly beside the add-space button")
        try expect(NSApp.sendAction(try require(add.action, "connect add-space action"), to: add.target, from: add),
                   "create a second space")
        try expect(window.firstResponder !== right, "focus the shell in the new space")
        let spaces = try require(view("Edit.Terminal.Spaces", in: header) as? NSPopUpButton, "find the space picker")
        try expect(spaces.numberOfItems == 2, "keep the two spaces independently selectable")
        spaces.selectItem(at: 0)
        try expect(NSApp.sendAction(try require(spaces.action, "connect space picker"), to: spaces.target, from: spaces) &&
                   window.firstResponder === right && terminal.window === window,
                   "restore the first space's layout and last terminal")
        document.performFind(.toggleSidebar)
        let sidebarSplit = try checkRightSidebar(in: document, panel: panel)
        try checkToolbar(in: window)
        let sidebarItem = try require(sidebarSplit.splitViewItems.first, "find the leading sidebar")
        let sidebar = sidebarItem.viewController.view
        try expect(sidebarSplit.splitViewItems.count == 3 && sidebarItem.behavior == .sidebar && sidebar.bounds.width > 0 &&
                   windowPosition(of: sidebar).maxX < windowPosition(of: panel).minX && document.isTerminalVisible,
                   "keep the right-docked terminal beside the native left sidebar")
        let inspector = try require(sidebarSplit.splitViewItems.last?.viewController.view, "find the trailing sidebar")
        let windowSplit = sidebarSplit.splitView
        let halfDivider = windowSplit.dividerThickness / 2
        // The editor draws under the sidebars. Use the visible sidebar edges here.
        try checkDividerCursor(windowSplit, index: 0, grip: 1.5,
                               center: windowSplit.convert(sidebar.bounds, from: sidebar).maxX + halfDivider)
        try checkDividerCursor(windowSplit, index: 1, grip: 1.5,
                               center: windowSplit.convert(inspector.bounds, from: inspector).minX - halfDivider)
        try checkLeftHeader(in: window, sidebar: sidebar)
        try checkLeftHeaderAfterFullScreen(in: document, sidebar: sidebar)
        try checkRightSidebarFullScreenRoundTrip(in: document, panel: panel, leftSidebar: sidebar)
        try expect(dockAction(.below, in: controller), "dock below with a sidebar open")
        try checkBottomGlass(in: document, panel: panel)
        try expect(view("Edit.Terminal.Spaces", in: panel) === spaces &&
                   window.toolbar?.items.allSatisfy { !DocumentTitleBar.terminalItemIdentifiers.contains($0.itemIdentifier) } == true &&
                   sidebar.bounds.width > 0 &&
                   windowPosition(of: spaces).minX >= windowPosition(of: sidebar).maxX - 1,
                   "move the same terminal header below the editor")
        try checkBottomHeight(in: app)
        try checkBottomUnderlay(in: app)
        try await checkRestoration(in: app, visible: document, controller: controller, pane: right)
        try await checkShellExit(in: app)
        try await checkSpaceNamesAndContextActions(in: app)
        try checkImmediateTerminalToggles(in: app)
        try checkDockPicker(in: app)
        try checkDetachedTerminalHeader(in: app)
        try expect(!NSApp.isActive && !window.isVisible, "keep the entire terminal check in the background")
    }

    static func checkFolderSessions(in app: Edit) async throws {
        try await checkRelativeFileLinks(in: app)
        let root = FileManager.default.temporaryDirectory.appending(path: "terminal-projects-\(UUID())", directoryHint: .isDirectory)
        let first = root.appending(path: "Project One", directoryHint: .isDirectory)
        let second = root.appending(path: "Project Two", directoryHint: .isDirectory)
        let unvisited = root.appending(path: "Unvisited Project", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [first, second, unvisited] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let shell = root.appending(path: "fixture-shell")
        try """
        #!/bin/sh
        printf 'Shell directory: %s\\n' "${PWD##*/}"
        while IFS= read -r line; do
            printf 'Shell output: %s\\n' "$line"
        done
        """.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        TerminalPanel.shellForCheck = shell.path
        defer { TerminalPanel.shellForCheck = nil }
        let note = first.appending(path: "Note.txt")
        try "Project One text".write(to: note, atomically: true, encoding: .utf8)

        let spare = app.makeDocument()
        let peer = app.makeDocument()
        let document = app.makeDocument()
        defer {
            if app.documents.contains(where: { $0 === spare }) { spare.window.close() }
            document.window.close()
            peer.window.close()
        }
        _ = try await app.openFile(first, in: peer)
        peer.showTerminal()
        let peerPane = try require(peer.window.firstResponder as? LocalProcessTerminalView, "focus the other window's terminal")
        try await waitFor("start the other window's shell in Project One") { containsText("Shell directory: Project One", in: peerPane) }
        peerPane.send(txt: "peer marker\r")
        try await waitFor("read the other window's output") { containsText("Shell output: peer marker", in: peerPane) }

        _ = try await app.openFile(first, in: document)
        try expect(!document.isTerminalVisible && document.sessionDocument().terminal == nil,
                   "start without a terminal even when another window has one in the same project")
        _ = try await app.openFile(note, in: document)
        document.showTerminal()
        let firstPane = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus Project One's terminal")
        try await waitFor("start the independent shell in Project One") { containsText("Shell directory: Project One", in: firstPane) }
        firstPane.send(txt: "first marker\r")
        try await waitFor("read the first project's output") { containsText("Shell output: first marker", in: firstPane) }
        let firstPID = firstPane.process.shellPid
        let firstPanel = try require(view("Edit.Terminal.Panel", in: document.window.contentView), "find the first project's bottom panel")
        let options = try require(view("Edit.Terminal.Options", in: firstPanel) as? NSButton, "find the first project's dock options")
        let controller = try require(options.target as? TerminalPanel, "find the first project's panel controller")
        try expect(dockAction(.right, in: controller), "dock the first project's terminal on the right")

        _ = try await app.openFile(second, in: document)
        try expect(!document.isTerminalVisible && document.sessionDocument().terminal == nil &&
                   firstPane.window == nil, "remove the first project's terminal when switching folders")
        try await waitFor("terminate Project One's shell when switching folders") { !firstPane.process.running }
        document.showTerminal()
        let secondPane = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus Project Two's terminal")
        try await waitFor("start a separate shell in Project Two") { containsText("Shell directory: Project Two", in: secondPane) }
        secondPane.send(txt: "second marker\r")
        try await waitFor("read the second project's output") { containsText("Shell output: second marker", in: secondPane) }

        var launcher = URLComponents()
        launcher.scheme = "dev-edit-swift"
        launcher.host = "open"
        launcher.queryItems = [URLQueryItem(name: "path", value: unvisited.path)]
        let launcherURL = try require(launcher.url, "construct the edit launcher URL")
        app.application(NSApp, open: [launcherURL])
        try await waitFor("open an unvisited worktree in a separate window") {
            spare.folderURL?.path == FileBuffer.canonicalURL(unvisited).path && app.externalOpenIdleForCheck
        }
        try expect(document.isTerminalVisible && secondPane.window === document.window && secondPane.process.running &&
                   containsText("Shell output: second marker", in: secondPane) && !spare.isTerminalVisible,
                   "default launcher routing preserves the original worktree and its running shell")
        spare.window.close()
        launcher.queryItems?.append(URLQueryItem(name: "window", value: "reuse"))
        let reuseURL = try require(launcher.url, "construct the explicit reuse request")
        app.application(NSApp, open: [reuseURL])
        try await waitFor("explicit launcher reuse opens the worktree in the active window") {
            document.window.title == "Unvisited Project"
        }
        try expect(!document.isTerminalVisible && document.sessionDocument().terminal == nil && secondPane.window == nil,
                   "open a new project from the launcher with no terminal")
        try await waitFor("terminate Project Two's shell on a launcher-driven switch") { !secondPane.process.running }
        try expect(peer.isTerminalVisible && peer.window.firstResponder === peerPane &&
                   peerPane.process.running && containsText("Shell output: peer marker", in: peerPane),
                   "leave the other window's shell and output available")
        document.showTerminal()
        let unvisitedPane = try require(document.window.firstResponder as? LocalProcessTerminalView, "open the new project's own terminal")
        try await waitFor("start the launcher project's shell in its own folder") {
            containsText("Shell directory: Unvisited Project", in: unvisitedPane)
        }

        let (pending, release) = AsyncStream<Void>.makeStream()
        var staged = false
        document.beforeInstallFileForCheck = { _ in
            staged = true
            for await _ in pending { break }
        }
        let opening = Task { try await app.openFile(first, in: document) }
        defer {
            opening.cancel()
            release.finish()
            document.beforeInstallFileForCheck = nil
        }
        try await waitFor("hold the remembered file before switching back to Project One") { staged }
        try expect(document.window.title == "Unvisited Project" && document.showsEmptyFolder &&
                   document.isTerminalVisible && document.window.firstResponder === unvisitedPane &&
                   unvisitedPane.window === document.window && unvisitedPane.process.running && firstPane.window == nil,
                   "keep the outgoing title, content, and terminal together while opening")
        release.finish()
        let returned = try await opening.value
        document.beforeInstallFileForCheck = nil
        let reopenedFirst = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus the returned project's terminal")
        let reopenedPanel = try require(view("Edit.Terminal.Panel", in: document.window.contentView), "find the returned project's panel")
        try expect(returned === document && document.window.title == "Project One — Note.txt" &&
                   document.editor.string == "Project One text" && reopenedFirst !== firstPane &&
                   containsText("Shell output: first marker", in: reopenedFirst) &&
                   unvisitedPane.window == nil, "show the returning project's document and saved terminal history together")
        _ = try checkRightSidebar(in: document, panel: reopenedPanel)
        try await waitFor("start a new shell when returning to Project One") {
            reopenedFirst.process.running && reopenedFirst.process.shellPid != firstPID
        }
        try await waitFor("terminate the outgoing shell after the folder opens") { !unvisitedPane.process.running }
        try expect(document.window.firstResponder === reopenedFirst, "keep focus in the returned terminal after the outgoing shell exits")

        document.closeWorkspace()
        try await waitFor("close Project One and its shell with a file open") {
            document.folderURL == nil && !document.isTerminalVisible && !reopenedFirst.process.running
        }

        _ = try await app.openFile(second, in: document)
        let reopenedSecond = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus Project Two's new terminal")
        try expect(reopenedSecond !== secondPane && containsText("Shell output: second marker", in: reopenedSecond),
                   "return to the second project's saved terminal history")
        try await waitFor("restart Project Two's shell") { reopenedSecond.process.running }
        document.toggleTerminal()
        document.closeWorkspace()
        try expect(document.folderURL == nil && !document.isTerminalVisible && document.sessionDocument().terminal == nil,
                   "Close Workspace returns to the standalone session")
        try await waitFor("terminate a hidden shell when closing an empty workspace") { !reopenedSecond.process.running }
        try expect(peerPane.process.running, "keep the other window's shell running through Close Workspace")

        let store = SessionStore(url: root.appending(path: "session.json"))
        try store.write(EditorSession(documents: [document.sessionDocument(), peer.sessionDocument()], activeIndex: 0, lastWindow: nil))
        let saved = try require(store.read(), "load window and folder sessions from disk")
        document.window.close()
        peer.window.close()
        try await waitFor("close the other window's shell when its window closes") { !peerPane.process.running }
        let offset = app.documents.count
        await app.restore(saved)
        let restored = Array(app.documents.dropFirst(offset))
        defer { restored.forEach { $0.window.close() } }
        try expect(restored.count == 2 && !restored[0].isTerminalVisible, "restore the standalone window without a terminal")
        let restoredPeer = try require(restored[1].window.firstResponder as? LocalProcessTerminalView, "restore the other window's terminal")
        _ = try await app.openFile(first, in: restored[0])
        let restoredFirst = try require(restored[0].window.firstResponder as? LocalProcessTerminalView, "restore the first project's terminal on return")
        try expect(restoredFirst !== restoredPeer && containsText("Shell output: first marker", in: restoredFirst) &&
                   containsText("Shell output: peer marker", in: restoredPeer) &&
                   !containsText("Shell output: peer marker", in: restoredFirst), "restore two independent histories for the same folder")
        _ = try await app.openFile(second, in: restored[0])
        try expect(!restored[0].isTerminalVisible, "restore the second project's panel hidden")
        restored[0].showTerminal()
        let restoredSecond = try require(restored[0].window.firstResponder as? LocalProcessTerminalView, "show the restored second project's terminal")
        try expect(containsText("Shell output: second marker", in: restoredSecond), "restore the second project's output")
        print("Edit passed its native terminal folder-session checks without activation.")
    }

    private static func checkRelativeFileLinks(in app: Edit) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "terminal-links-\(UUID())", directoryHint: .isDirectory)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = nested.appending(path: "start here.txt")
        let folderTarget = root.appending(path: "target.txt")
        let compilerTarget = root.appending(path: "src/main.zig")
        let partialMatchTarget = root.appending(path: "src%/main.zig")
        let sibling = nested.appending(path: "target.txt")
        let compilerPrefix = String(repeating: "// line\n", count: 110)
        let compilerText = compilerPrefix + "// " + String(repeating: "x", count: 40)
        let compilerCaret = NSRange(location: compilerPrefix.utf16.count + 33, length: 0)
        for target in [compilerTarget, partialMatchTarget] {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try compilerText.write(to: target, atomically: true, encoding: .utf8)
        }
        try "original".write(to: source, atomically: true, encoding: .utf8)
        try "root\nsecond".write(to: folderTarget, atomically: true, encoding: .utf8)
        try "sibling".write(to: sibling, atomically: true, encoding: .utf8)

        func click(_ output: String, in terminal: LocalProcessTerminalView, column: Int = 2,
                   modifiers: NSEvent.ModifierFlags = .command) throws {
            let window = try require(terminal.window, "attach the terminal to the isolated window")
            window.contentView?.layoutSubtreeIfNeeded()
            terminal.feed(text: "\u{1b}[2J\u{1b}[H" + output)
            let size = terminal.getOptimalFrameSize().size
            let grid = terminal.terminalDimensions
            let point = terminal.convert(NSPoint(x: (CGFloat(column) + 0.5) * size.width / CGFloat(grid.cols),
                                                 y: terminal.bounds.maxY - 0.5 * size.height / CGFloat(grid.rows)), to: nil)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0), "create a terminal click")
                if type == .leftMouseDown { terminal.mouseDown(with: event) } else { terminal.mouseUp(with: event) }
            }
        }

        let document = app.makeDocument()
        defer { document.window.close() }
        _ = try await app.openFile(root, in: document)
        _ = try await app.openFile(source, in: document)
        document.showTerminal()
        let terminal = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus the folder terminal")
        terminal.feed(text: "\u{1b}]7;\(nested.absoluteString)\u{7}")
        let generation = document.openRequestGeneration
        try click("src/main.zig:111:34: error: expected expression", in: terminal, modifiers: [])
        try expect(document.openRequestGeneration == generation, "leave an ordinary terminal click available for selection")
        let (pending, release) = AsyncStream<Void>.makeStream()
        var staged = false
        document.beforeInstallFileForCheck = { _ in
            staged = true
            for await _ in pending { break }
        }
        defer {
            release.finish()
            document.beforeInstallFileForCheck = nil
        }
        try click("src/main.zig:111:34: error: expected expression", in: terminal)
        try await waitFor("stage the clicked file from the project root") { staged }
        try expect(document.window.title.hasSuffix("start here.txt") && document.editor.string == "original",
                   "keep the current title and text while the terminal link opens")
        release.finish()
        try await waitFor("open the folder target at the compiler location") { document.window.title.hasSuffix("main.zig") }
        try expect(document.editor.string == compilerText && document.editor.selectedRange() == compilerCaret,
                   "show the target text and caret together with the title")
        document.beforeInstallFileForCheck = nil
        try click("src%/main.zig:111:34", in: terminal, column: 9)
        try await waitFor("recover the relative token when SwiftTerm matches only /main.zig:111:34") {
            document.fileURL == FileBuffer.canonicalURL(partialMatchTarget)
        }
        try expect(document.editor.selectedRange() == compilerCaret && document.window.attachedSheet == nil,
                   "open the complete path at its caret without a SwiftTerm alert")
        try click("./target.txt:2:3", in: terminal)
        try await waitFor("open the dot-relative path at the compiler location") {
            document.window.title.hasSuffix("target.txt") && document.editor.string == "root\nsecond" &&
            document.editor.selectedRange() == NSRange(location: 7, length: 0)
        }

        let standalone = app.makeDocument()
        defer { standalone.window.close() }
        _ = try await app.openFile(source, in: standalone)
        standalone.showTerminal()
        let pane = try require(standalone.window.firstResponder as? LocalProcessTerminalView, "focus the standalone terminal")
        try click("target.txt", in: pane)
        try await waitFor("open a bare filename beside the standalone file") { standalone.editor.string == "sibling" }
        try click("../target.txt", in: pane)
        try await waitFor("follow a parent-relative link in the same terminal") { standalone.editor.string == "root\nsecond" }
        try click("\u{1b}]8;;nested/start%20here.txt\u{7}source\u{1b}]8;;\u{7}", in: pane)
        try await waitFor("resolve an OSC 8 link from the newly displayed file in the same pane") {
            standalone.editor.string == "original" && standalone.window.title.hasSuffix("start here.txt")
        }
        try expect(document.editor.string == "root\nsecond" && !standalone.window.isVisible,
                   "open each terminal link in its own window")
        let missing = try require(RelativeFileReference("../missing.txt"), "recognize a parent-relative link")
        try expect(await missing.resolve(in: nested) == nil, "leave a missing target unopened")
        try expect(RelativeFileReference("https://example.com") == nil && RelativeFileReference("/tmp/file") == nil,
                   "delegate web links and absolute paths to SwiftTerm")
    }

    private static func checkSpaceNamesAndContextActions(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Terminal names \(UUID())", directoryHint: .isDirectory)
        let project = folder.appending(path: "Terminal Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        document.showTerminal()
        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the named spaces panel")
        var terminal: LocalProcessTerminalView! = try require(window.firstResponder as? LocalProcessTerminalView,
                                                              "focus the first named terminal")
        let picker = try require(view("Edit.Terminal.Spaces", in: panel) as? NSPopUpButton, "find the named spaces picker")
        let add = try require(view("Edit.Terminal.NewSpace", in: panel) as? NSButton, "find the new-space control")
        let initial = try require(picker.titleOfSelectedItem, "show the initial shell folder")
        try expect(NSApp.sendAction(try require(add.action, "connect the new-space control"), to: add.target, from: add) &&
                   picker.itemTitles == [initial, initial], "keep two spaces with the same folder name")
        let duplicate = try require(window.firstResponder as? LocalProcessTerminalView, "focus the duplicate named space")
        try expect(duplicate !== terminal && menuAction("Kill Terminal", in: contextMenu(for: duplicate)) &&
                   duplicate.window == nil && window.firstResponder === terminal && picker.numberOfItems == 1,
                   "kill only the clicked terminal and return to the other space")

        terminal.startProcess(executable: "/bin/bash", args: ["--noprofile", "--norc", "-i"],
                              environment: ["HOME=\(folder.path)", "PATH=/usr/bin:/bin", "TERM=xterm-256color", "PS1=EditPrompt> "],
                              currentDirectory: folder.path)
        defer { terminal?.terminate() }
        try await waitFor("name the idle shell space after its actual folder") {
            picker.titleOfSelectedItem == folder.lastPathComponent && containsText("EditPrompt>", in: terminal)
        }
        terminal.send(txt: "cd 'Terminal Project'\r")
        try await waitFor("rename a shell space on cd without a shell hook") { picker.titleOfSelectedItem == project.lastPathComponent }
        terminal.send(txt: "/bin/sleep 30\r")
        try await waitFor("name the space after its foreground app") { picker.titleOfSelectedItem == "sleep" }
        try expect(document.sessionDocument().terminal?.panel.spaces.first?.name == "sleep", "save the live space title with its history")
        terminal.send(txt: "\u{3}")
        try await waitFor("return to the shell folder title after the foreground app exits") { picker.titleOfSelectedItem == project.lastPathComponent }

        terminal.send(txt: "echo ContextClearMarker\r")
        try await waitFor("populate the context menu test terminal") { containsText("ContextClearMarker", in: terminal) }
        terminal.selectAll(nil)
        let menu = try contextMenu(for: terminal)
        try expect(menu.item(withTitle: "Copy")?.isEnabled == true && menu.item(withTitle: "Paste")?.target === terminal,
                   "offer copy of the selection and paste into the clicked pane")
        try expect(menuAction("Clear Terminal", in: menu), "clear output through the context menu")
        try await waitFor("clear the clicked pane while its shell keeps running") {
            terminal.process.running && !containsText("ContextClearMarker", in: terminal)
        }
        try expect(menuAction("Split Terminal Right", in: menu), "split the clicked pane to the right")
        let right = try require(window.firstResponder as? LocalProcessTerminalView, "focus the right split from the menu")
        try expect(right !== terminal && windowPosition(of: terminal).maxX < windowPosition(of: right).minX,
                   "place the newly focused pane to the right of the clicked pane")

        let splitMenu = try contextMenu(for: terminal)
        try expect(window.makeFirstResponder(right) && menuAction("Split Terminal Down", in: splitMenu),
                   "split the clicked pane even if another terminal has focus")
        let below = try require(window.firstResponder as? LocalProcessTerminalView, "focus the bottom split from the menu")
        try expect(below !== terminal && below !== right &&
                   windowPosition(of: below).maxY < windowPosition(of: terminal).minY &&
                   windowPosition(of: below).maxX < windowPosition(of: right).minX &&
                   picker.numberOfItems == 1 && terminal.process.running,
                   "place the new pane below the clicked terminal and keep its space and shell")
        try expect(menuAction("Kill Terminal", in: contextMenu(for: below)) &&
                   menuAction("Kill Terminal", in: contextMenu(for: right)) && window.firstResponder === terminal,
                   "close both added splits and return to the original terminal")

        let shellPID = terminal.process.shellPid
        try expect(shellPID > 0 && menuAction("Kill Terminal", in: contextMenu(for: terminal)),
                   "kill the clicked pane through the context menu")
        try expect(!document.isTerminalVisible && terminal.window == nil, "close the empty panel after killing its terminal")
        terminal = nil
        try await waitFor("stop the clicked pane's process and close the empty panel") {
            kill(shellPID, 0) == -1 && errno == ESRCH
        }
    }

    private static func checkImmediateTerminalToggles(in app: Edit) throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 1024, height: 620), display: false)
        window.orderBack(nil)
        try expect(window.isVisible && window.alphaValue == 0 && !NSApp.isActive,
                   "exercise terminal visibility in a transparent ordered window")
        try expect(window.acceptsMouseMovedEvents, "enable mouse movement before attaching terminal views")
        document.performFind(.toggleSidebar)
        document.showTerminal()
        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the terminal panel")
        let terminal = try require(window.firstResponder as? LocalProcessTerminalView, "focus the terminal")
        terminal.linkHighlightMode = .hover
        terminal.linkHighlightMode = .hoverWithModifier
        try expect(window.acceptsMouseMovedEvents, "keep hover delivery after the terminal stops tracking links")
        let options = try require(view("Edit.Terminal.Options", in: panel) as? NSButton, "find the terminal dock options")
        let controller = try require(options.target as? TerminalPanel, "find the terminal controller")
        let frame = window.frame

        for dock in [TerminalDock.below, .right] {
            if dock == .right {
                try expect(dockAction(.right, in: controller), "dock the terminal on the right")
                try checkTitleButtonHover(in: window)
            }
            let settledPanel = windowPosition(of: panel)
            let coveredHeight = document.scrollView.contentInsets.bottom
            for _ in 0..<3 {
                document.toggleTerminal()
                try expect(!document.isTerminalVisible && panel.window == nil && window.firstResponder === document.editor &&
                           document.scrollView.contentInsets.bottom == 0 && window.frame == frame,
                           "hide the terminal and restore the editor in the same call")
                try expect(window.toolbar?.items.allSatisfy {
                    !DocumentTitleBar.terminalItemIdentifiers.contains($0.itemIdentifier)
                } == true, "remove the right toolbar section in the same call")
                document.showTerminal()
                try expect(document.isTerminalVisible && panel.window === window && window.firstResponder === terminal &&
                           windowPosition(of: panel) == settledPanel && window.frame == frame &&
                           document.scrollView.contentInsets.bottom == coveredHeight,
                           "show the same terminal at its remembered size and restore focus in the same call")
                if dock == .right {
                    let header = try rightHeader(in: window)
                    try expect(!header.isHiddenOrHasHiddenAncestor &&
                               header.superview?.layer?.animation(forKey: #keyPath(CALayer.transform)) == nil &&
                               header.superview?.layer?.animation(forKey: #keyPath(CALayer.opacity)) == nil,
                               "attach the right header immediately at its normal geometry")
                }
            }
        }
    }

    private static func checkTitleButtonHover(in window: NSWindow) throws {
        let header = try rightHeader(in: window)
        var cursorImages: [NSCursor] = []
        let tracking = EditApplication.ClickCursorTracking(currentCursor: { cursorImages.last ?? .iBeam },
                                                            setCursor: { cursorImages.append($0) })
        defer { tracking.end() }
        for identifier in ["Edit.Terminal.SplitDown", "Edit.Terminal.SplitRight"] {
            let button = try require(view(identifier, in: header) as? NSButton, "find a native titlebar button")
            let frame = windowPosition(of: button)
            for x in [frame.minX + 2, frame.midX, frame.maxX - 2] {
                let location = NSPoint(x: x, y: frame.midY)
                let screenPoint = window.convertPoint(toScreen: location)
                let hover = try require(NSEvent.mouseEvent(with: .mouseMoved, location: screenPoint, modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 0, pressure: 0),
                    "create a hover event with no window")
                let target = EditApplication.cursorWindow(for: hover, at: screenPoint) { point in
                    point == screenPoint ? window : nil
                }
                try expect(hover.window == nil && target === window, "resolve windowless hover over the titlebar")
                var nativeRectsEnabled = false
                tracking.dispatch(hover.type, in: window, resolve: {
                    EditApplication.clickCursor(in: window, at: location)
                }) {
                    nativeRectsEnabled = window.areCursorRectsEnabled
                }
                try expect(nativeRectsEnabled && cursorImages == [.pointingHand],
                           "show one pointing hand on first hover and keep it across titlebar buttons")
            }
        }
        let splitDown = try require(view("Edit.Terminal.SplitDown", in: header), "find the terminal split control")
        let options = try require(view("Edit.Terminal.Options", in: header), "find the terminal options control")
        let splitFrame = windowPosition(of: splitDown)
        let freeHeader = NSPoint(x: (splitFrame.maxX + windowPosition(of: options).minX) / 2, y: splitFrame.midY)
        try expect(freeHeader.y > window.contentLayoutRect.maxY, "sample uncovered titlebar above the terminal")
        let outer = try require(window.contentView?.superview, "find the titlebar tracking host")
        try expect(outer.trackingAreas.contains { area in
            area.owner === window && area.options.contains(.cursorUpdate) &&
                area.rect.contains(outer.convert(freeHeader, from: nil)) &&
                !area.rect.contains(outer.convert(NSPoint(x: freeHeader.x, y: window.contentLayoutRect.midY), from: nil))
        }, "use native tracking over the titlebar and leave ordinary terminal text to AppKit")
        for type in [NSEvent.EventType.mouseMoved, .cursorUpdate, .mouseMoved] {
            tracking.dispatch(type, in: window, resolve: {
                EditApplication.clickCursor(in: window, at: freeHeader)
            }) {}
        }
        try expect(cursorImages == [.pointingHand, .arrow], "switch from a titlebar button to a steady arrow on empty chrome")
    }

    private static func checkDockPicker(in app: Edit) throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        let display = try require(NSScreen.main?.visibleFrame, "find the display for the dock picker")
        window.setFrame(NSRect(x: display.maxX - 1024, y: display.maxY - 620, width: 1024, height: 620), display: false)
        window.orderBack(nil)
        document.showTerminal()
        let terminal = try require(window.firstResponder as? LocalProcessTerminalView, "focus the terminal before picking its dock")
        let body = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the terminal panel")
        let pickerID = "Edit.Terminal.DockPicker"

        for dock in [TerminalDock.below, .right] {
            window.layoutIfNeeded()
            let header = dock == .right ? try rightHeader(in: window) : body
            let options = try require(view("Edit.Terminal.Options", in: header) as? NSButton, "find the dock picker button")
            let action = try require(options.action, "connect the dock picker button")
            try expect(NSApp.sendAction(action, to: options.target, from: options), "open the dock picker from the header")
            let popup = try require(window.childWindows?.first { $0.contentView?.identifier?.rawValue == pickerID },
                                    "show the dock picker as a child of the editor")
            let surface = try require(popup.contentView as? NSVisualEffectView, "draw the dock picker on a popover surface")
            let anchorWindow = try require(options.window, "find the window containing the ellipsis")
            let anchor = anchorWindow.convertToScreen(options.convert(options.bounds, to: nil))
            let shape = TerminalDockPopoverLayout(anchor: anchor,
                                                 size: NSSize(width: 224, height: 100), screen: display,
                                                 preferAbove: dock == .below)
            let outline = shape.outline()
            let tipY = dock == .below ? 1 : shape.frame.height - 1
            try expect(popup.alphaValue == 0 && popup.ignoresMouseEvents && !NSApp.isActive,
                       "keep the dock picker test quiet")
            try expect(surface.maskImage != nil, "mask the popover surface to the outline")
            try expect(dock == .below ? popup.frame.minY > anchor.maxY : popup.frame.maxY < anchor.minY,
                       "open the picker on the appropriate side of the ellipsis (\(dock), \(popup.frame), \(anchor))")
            try expect(popup.frame.maxX <= display.maxX && abs(shape.frame.minX + shape.pointerX - anchor.midX) < 0.5 &&
                       outline.contains(CGPoint(x: shape.pointerX, y: tipY)) &&
                       !outline.contains(CGPoint(x: shape.frame.width - 1, y: tipY)),
                       "point at the ellipsis without filling in the rounded corner (\(dock), \(outline.boundingBoxOfPath), \(shape.pointerX), \(tipY))")

            let selectedID = dock == .below ? "Edit.Terminal.DockBelow" : "Edit.Terminal.DockRight"
            let otherID = dock == .below ? "Edit.Terminal.DockRight" : "Edit.Terminal.DockBelow"
            let selected = try require(view(selectedID, in: surface) as? NSButton, "find the selected dock")
            let other = try require(view(otherID, in: surface) as? NSButton, "find the other dock")
            try expect(selected.state == .on && popup.firstResponder === selected && other.state == .off,
                       "focus and outline the selected miniature")
            try expect(NSApp.sendAction(action, to: options.target, from: options) && popup.parent == nil && !popup.isVisible,
                       "dismiss the picker when the ellipsis is pressed again")
            try expect(NSApp.sendAction(action, to: options.target, from: options), "reopen the dock picker")
            let reopened = try require(window.childWindows?.first { $0.contentView?.identifier?.rawValue == pickerID },
                                       "find the reopened dock picker")
            let choice = try require(view(otherID, in: reopened.contentView) as? NSButton, "find the other dock after reopening")
            let point = choice.convert(NSPoint(x: choice.bounds.maxX - 10, y: choice.bounds.midY), to: nil)
            try expect(!reopened.isKeyWindow && reopened.contentView?.hitTest(point) === choice,
                       "target the visible dock choice while the picker is not key")
            let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: reopened.windowNumber,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                                   "create the dock picker press")
            let up = try require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                                   timestamp: down.timestamp, windowNumber: reopened.windowNumber,
                                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 0),
                                 "create the dock picker release")
            NSApp.postEvent(up, atStart: true)
            reopened.sendEvent(down)
            if let release = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                reopened.sendEvent(release)
            }
            try expect(!reopened.isVisible && document.isTerminalDockedRight == (dock == .below) &&
                       terminal.window === window && window.firstResponder === terminal,
                       "move the live terminal and restore its focus on the first click")
        }
    }

    private static func checkDetachedTerminalHeader(in app: Edit) throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_600, width: 1024, height: 600), display: false)
        document.showTerminal()
        let options = try require(view("Edit.Terminal.Options", in: window.contentView) as? NSButton,
                                  "find the terminal dock options")
        let panel = try require(options.target as? TerminalPanel, "find the terminal controller")
        try expect(dockAction(.right, in: panel), "prepare the right panel's toolbar item")
        document.performFind(.toggleSidebar)
        let split = try require(window.contentViewController as? NSSplitViewController, "find both sidebar edges")
        let sidebar = try require(split.splitViewItems.first?.viewController.view, "find the leading sidebar")
        let inspector = try require(split.splitViewItems.last?.viewController.view, "find the trailing sidebar")
        let toolbar = try require(window.toolbar, "find the document toolbar")
        // Keep the real item in a separate window, as AppKit can do in full screen.
        let frame = NSRect(x: -10_000, y: -10_000, width: 1024, height: 180)
        let companion = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        companion.isReleasedWhenClosed = false
        companion.alphaValue = 0
        companion.ignoresMouseEvents = true
        companion.collectionBehavior = [.fullScreenAuxiliary]
        companion.toolbarStyle = window.toolbarStyle
        window.toolbar = nil
        companion.toolbar = toolbar
        defer {
            if companion.toolbar != nil {
                companion.toolbar = nil
                window.toolbar = toolbar
            }
            companion.close()
        }
        companion.orderBack(nil)
        companion.setFrame(frame, display: false)
        companion.layoutIfNeeded()
        try expect(companion.isVisible && !NSApp.isActive && document.titleBar.toolbarWindow === companion,
                   "host the toolbar in a transparent, inactive companion window")
        document.titleBar.fullScreenTransitionDidFinish()
        let continuation = try require(view("Edit.TitleBar.Dividers", in: companion.contentView?.superview) as? TitleBarDividers,
                                       "continue the sidebar edges in a detached toolbar")
        func backingEdge(_ x: CGFloat) -> CGFloat {
            let screen = window.convertToScreen(NSRect(x: x, y: 0, width: 0, height: 0))
            return companion.convertToBacking(companion.convertFromScreen(screen)).minX.rounded()
        }
        let strokes = continuation.strokes.map {
            companion.convertToBacking(continuation.convert($0, to: nil))
        }.sorted { $0.minX < $1.minX }
        let leading = backingEdge(windowPosition(of: sidebar).maxX) - 1
        let trailing = backingEdge(windowPosition(of: inspector).minX)
        try expect(strokes.map(\.minX) == [leading, trailing] && strokes.allSatisfy { $0.width == 1 },
                   "continue both sidebar edges at the same one-pixel screen positions in the detached toolbar")
        let header = try rightHeader(in: companion)
        try expect(header.window === companion, "attach the right header to the companion window")
        let headerFrame = windowPosition(of: header)
        document.titleBar.setTerminalHeaderVisible(false)
        try expect(header.isHidden && !toolbar.items.contains { $0.itemIdentifier == DocumentTitleBar.terminalItemIdentifier },
                   "remove the native title immediately from the companion window")
        document.titleBar.setTerminalHeaderVisible(true)
        let restored = try rightHeader(in: companion)
        try expect(restored === header && !restored.isHiddenOrHasHiddenAncestor && windowPosition(of: restored) == headerFrame &&
                   restored.superview?.layer?.animation(forKey: #keyPath(CALayer.transform)) == nil &&
                   restored.superview?.layer?.animation(forKey: #keyPath(CALayer.opacity)) == nil,
                   "restore the full-size native title immediately in the companion window")
        companion.toolbar = nil
        window.toolbar = toolbar
        window.layoutIfNeeded()
        document.titleBar.fullScreenTransitionDidFinish()
        try expect(continuation.superview == nil, "return to native tracking separators when the toolbar rejoins the window")
    }

    private static func checkFocusOutline(in document: DocumentWindow,
                                          terminals: [LocalProcessTerminalView]) throws {
        let window = document.window
        window.layoutIfNeeded()
        let panes = try terminals.map {
            try require($0.enclosingScrollView?.superview, "find the pane surrounding the terminal viewport")
        }
        let frames = terminals.map { windowPosition(of: $0) }
        let grids = terminals.map { $0.terminalInputStateSnapshot()?.dimensions }

        func edgeColor(of pane: NSView, leading: Bool) throws -> NSColor {
            let bounds = pane.bounds
            let bitmap = try require(pane.bitmapImageRepForCachingDisplay(in: bounds), "capture a terminal pane")
            pane.cacheDisplay(in: bounds, to: bitmap)
            let offset = Int(0.5 * CGFloat(bitmap.pixelsWide) / bounds.width)
            let x = leading ? offset : bitmap.pixelsWide - offset - 1
            return try require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB),
                               "read the terminal's outer border")
        }

        document.focusContent()
        let resting = try panes.enumerated().map { try edgeColor(of: $0.element, leading: $0.offset == 0) }
        try expect(resting.allSatisfy {
            let brightest = max($0.redComponent, $0.greenComponent, $0.blueComponent)
            let darkest = min($0.redComponent, $0.greenComponent, $0.blueComponent)
            return $0.alphaComponent > 0.02 && brightest - darkest < 0.1
        }, "paint a visible gray border before any terminal takes focus")

        func check(_ focused: Int?) throws {
            window.layoutIfNeeded()
            for (index, pane) in panes.enumerated() {
                let color = try edgeColor(of: pane, leading: index == 0)
                let gray = resting[index]
                let difference = abs(color.alphaComponent - gray.alphaComponent) +
                    abs(color.redComponent - gray.redComponent) + abs(color.greenComponent - gray.greenComponent) +
                    abs(color.blueComponent - gray.blueComponent)
                try expect(index == focused ? difference > 0.1 : difference < 0.05,
                           "accent only the focused pane and keep the other borders gray")
            }
            try expect(terminals.map { windowPosition(of: $0) } == frames &&
                       terminals.map { $0.terminalInputStateSnapshot()?.dimensions } == grids,
                       "keep terminal positions and grid sizes fixed while changing focus")
        }

        for (index, terminal) in terminals.enumerated() {
            try expect(window.makeFirstResponder(terminal), "focus a split terminal")
            try check(index)
        }
        document.focusContent()
        try check(nil)
        try expect(window.makeFirstResponder(terminals.last), "return focus to the lower split")
    }

    private static func checkSharedDivider(_ split: NSSplitView) throws {
        let first = split.arrangedSubviews[0].frame
        let second = split.arrangedSubviews[1].frame
        let drawn = split.isVertical
            ? NSRect(x: first.maxX, y: split.bounds.minY, width: second.minX - first.maxX, height: split.bounds.height)
            : NSRect(x: split.bounds.minX, y: first.maxY, width: split.bounds.width, height: second.minY - first.maxY)
        let width = split.isVertical ? drawn.width : drawn.height
        try expect(abs(width - 1) < 0.5 && split.dividerThickness == 1, "give adjacent panes one shared one-point edge")
        let effective = split.delegate?.splitView?(split, effectiveRect: drawn, forDrawnRect: drawn, ofDividerAt: 0) ?? drawn
        try expect(effective.contains(NSPoint(x: drawn.midX, y: drawn.midY)), "resize panes at their shared edge")
        try checkDividerCursor(split, index: 0, grip: 3.5)
    }

    private static func checkDividerCursor(_ split: NSSplitView, index: Int, grip: CGFloat,
                                           center explicitCenter: CGFloat? = nil) throws {
        let window = try require(split.window, "attach the split view to its window")
        let root = try require(window.contentView?.superview, "find the window's mouse hit root")
        let first = split.arrangedSubviews[index].frame
        let second = split.arrangedSubviews[index + 1].frame
        let center = explicitCenter ?? (split.isVertical ? (first.maxX + second.minX) / 2 : (first.maxY + second.minY) / 2)
        let expected: NSCursor = split.isVertical ? .columnResize : .rowResize
        var cursorImages: [NSCursor] = []
        let tracking = EditApplication.ClickCursorTracking(currentCursor: { cursorImages.last ?? .iBeam },
                                                            setCursor: { cursorImages.append($0) })
        defer { tracking.end() }

        for offset in [-grip, 0, grip] {
            let point = split.isVertical ? NSPoint(x: center + offset, y: split.bounds.midY)
                                         : NSPoint(x: split.bounds.midX, y: center + offset)
            let location = split.convert(point, to: nil)
            let resolve = { EditApplication.clickCursor(in: window, at: location) }
            let native = split.hitTest(split.convert(point, to: split.superview))
            let foreground = root.hitTest(root.superview?.convert(location, from: nil) ?? location)
            let target = "\(split.identifier?.rawValue ?? String(describing: type(of: split))) divider \(index) at offset \(offset)"
            try expect(native === split && resolve() === expected,
                       "show the resize cursor across \(target), in window \(location) with native hit \(native.map { type(of: $0) } as Any), foreground \(foreground.map { type(of: $0) } as Any), cursor \(resolve() as Any), panes \(first), \(second)")
            tracking.dispatch(.mouseMoved, in: window, resolve: resolve) {}
            var nativeCursorUpdate = false
            tracking.dispatch(.cursorUpdate, in: window, resolve: resolve) { nativeCursorUpdate = true }
            try expect(!nativeCursorUpdate && cursorImages == [expected],
                       "keep one resize cursor while moving within the divider grip")
        }
        let outside = split.isVertical ? NSPoint(x: center + 8, y: split.bounds.midY)
                                       : NSPoint(x: split.bounds.midX, y: center + 8)
        try expect(EditApplication.clickCursor(in: window, at: split.convert(outside, to: nil)) !== expected,
                   "leave the adjacent pane's cursor outside the divider grip")
    }

    private static func checkBottomGlass(in document: DocumentWindow, panel: NSView) throws {
        document.window.layoutIfNeeded()
        let dock = try bottomDock(in: document)
        let holder = try require(dock.arrangedSubviews.last, "find the bottom dock's holder")
        let glass = try require(holder.subviews.first { $0 is NSGlassEffectView } as? NSGlassEffectView,
                                "find the dock's glass background")
        let holderFrame = windowPosition(of: holder)
        let glassFrame = windowPosition(of: glass)
        try expect(glass.style == .regular && glass.cornerRadius == 0 && holder.clipsToBounds &&
                   glassFrame.minX < holderFrame.minX && glassFrame.minY < holderFrame.minY &&
                   glassFrame.maxX > holderFrame.maxX && glassFrame.maxY > holderFrame.maxY &&
                   panel.superview === holder && panel.frame == holder.bounds,
                   "fill the bottom dock with glass (panel \(panel.frame), holder \(holder.bounds), glass \(glassFrame))")
        try checkPaneRegion(in: panel)
    }

    private static func bottomDock(in document: DocumentWindow) throws -> TerminalDockView {
        try require(view("Edit.Terminal.Dock", in: document.editorContentView) as? TerminalDockView, "find the bottom dock")
    }

    private static func checkBottomHeight(in app: Edit) throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }

        func resizeWindow(to height: CGFloat) {
            var frame = window.frame
            frame.size.height = height
            window.setFrame(frame, display: false)
            window.layoutIfNeeded()
        }

        resizeWindow(to: 620)
        document.showTerminal()
        let dock = try bottomDock(in: document)
        let buffer = try require(dock.arrangedSubviews.first, "find space above the bottom dock")
        let holder = try require(dock.arrangedSubviews.last, "find the bottom pane")
        let height: CGFloat = 300
        dock.setPosition(dock.bounds.height - dock.dividerThickness - height, ofDividerAt: 0)
        try expect(abs(holder.frame.height - height) < 1 && abs(dock.savedHeight - height) < 1,
                   "remember the divider's chosen terminal height")
        for windowHeight in [CGFloat(740), 515] {
            resizeWindow(to: windowHeight)
            try expect(abs(holder.frame.height - height) < 1, "keep the terminal height when both panes fit")
        }

        resizeWindow(to: 360)
        try expect(holder.frame.height < height && buffer.frame.height >= 109,
                   "compress the terminal to leave room for the buffer")
        try expect(document.sessionDocument().terminal?.sizes.belowHeight == height,
                   "save the chosen height while the terminal is compressed")
        document.toggleTerminal()
        document.showTerminal()
        try expect(holder.frame.height < height, "reopen the compressed terminal in the small window")
        resizeWindow(to: 620)
        try expect(abs(holder.frame.height - height) < 1, "restore the chosen height once both panes fit again")
    }

    private static func checkBottomUnderlay(in app: Edit) throws {
        let document = app.makeDocument()
        let window = document.window
        let scroll = document.scrollView
        let editor = document.editor
        defer { window.close() }
        var frame = window.frame
        frame.size = NSSize(width: 1024, height: 620)
        window.setFrame(frame, display: false)
        let line = String(repeating: "Window text ", count: 22) + "\n"
        editor.string = String(repeating: line, count: 70)
        document.performFind(.toggleSidebar)
        document.showTerminal()
        document.focusContent()
        window.layoutIfNeeded()

        let split = try require(window.contentViewController as? NSSplitViewController, "find the sidebar split")
        let sidebar = try require(split.splitViewItems.first?.viewController.view, "find the leading sidebar")
        let dock = try bottomDock(in: document)
        let holder = try require(dock.arrangedSubviews.last, "find the bottom glass panel")
        let sidebarFrame = windowPosition(of: sidebar)
        let panelFrame = windowPosition(of: holder)
        let clipFrame = windowPosition(of: scroll.contentView)
        try expect(abs(panelFrame.minX - sidebarFrame.maxX) < 2,
                   "stop the bottom panel at the sidebar edge (\(panelFrame), sidebar \(sidebarFrame))")
        try expect(clipFrame.minX <= sidebarFrame.minX + 1 && clipFrame.minY <= panelFrame.minY + 1 &&
                   abs(scroll.contentInsets.bottom - dock.coveredHeight) < 2,
                   "extend the clip behind both panels and inset scrolling above the terminal (clip \(clipFrame), bottom inset \(scroll.contentInsets.bottom), coverage \(dock.coveredHeight))")

        let openArea = NSPoint(x: dock.bounds.midX, y: 100)
        let hostPoint = dock.convert(openArea, to: document.editorContentView)
        try expect(dock.hitTest(hostPoint) == nil, "pass clicks above the divider to the editor")

        scroll.scrollToVisibleContentOrigin(NSPoint(x: 140, y: 0))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        func glyphFrame(_ range: NSRange) -> NSRect {
            window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil))
        }
        let stride = line.utf16.count
        let behindSidebar = glyphFrame(NSRange(location: stride * 3 + 4, length: 1))
        try expect(behindSidebar.height > 0 && sidebarFrame.contains(behindSidebar) && clipFrame.contains(behindSidebar),
                   "scroll editor text underneath the sidebar")
        let lowerGlyph = try require((16..<40).map { NSRange(location: stride * $0 + 30, length: 1) }.first {
            let glyph = glyphFrame($0)
            return glyph.height > 0 && panelFrame.contains(glyph) && clipFrame.contains(glyph)
        }, "lay out editor text underneath the terminal")
        editor.scrollRangeToVisible(lowerGlyph)
        try expect(glyphFrame(lowerGlyph).minY >= panelFrame.maxY - 1,
                   "reveal a glyph above the terminal when navigating to it")
    }

    private static func checkPaneRegion(in panel: NSView) throws {
        let region = try require(view("Edit.Terminal.Content", in: panel), "find the pane region")
        let frame = windowPosition(of: region)
        let safeFrame = panel.convert(panel.safeAreaRect, to: nil)
        try expect(abs(frame.minX - safeFrame.minX) < 0.5 && abs(frame.maxX - safeFrame.maxX) < 0.5 &&
                   abs(frame.minY - windowPosition(of: panel).minY) < 0.5,
                   "extend the pane region to the available sides and bottom")
        let layout = try require(region.subviews.first, "find the pane layout")
        try expect(layout.frame == region.bounds, "place the outside borders flush with the pane region")
    }

    private static func rightHeader(in window: NSWindow) throws -> NSView {
        let items = window.toolbar?.items ?? []
        let headers = items.filter { $0.itemIdentifier == DocumentTitleBar.terminalItemIdentifier }
        try expect(headers.count == 1, "attach one terminal header to the toolbar")
        return try require(headers[0].view, "find the terminal toolbar controls")
    }

    private static func checkLeftHeader(in window: NSWindow, sidebar: NSView) throws {
        let toolbar = try require(window.toolbar, "find the toolbar with both sidebars")
        let title = try require(toolbar.items.first { $0.itemIdentifier.rawValue == "Edit.SidebarTitle" } as? SidebarMenuItem,
                                "find the left sidebar title item")
        let picker = try require(title.modePicker, "find the left sidebar picker")
        let options = try require(title.options?.view, "find the left sidebar options")
        let sidebarFrame = windowPosition(of: sidebar)
        for control in [picker, options] {
            let frame = windowPosition(of: control)
            try expect(control.window === window && !control.isHiddenOrHasHiddenAncestor &&
                       control.visibleRect.contains(control.bounds) && frame.minX >= sidebarFrame.minX &&
                       frame.maxX <= sidebarFrame.maxX + 1,
                       "keep the left sidebar controls visible in its title bar (control \(frame), visible \(control.visibleRect), sidebar \(sidebarFrame))")
        }
        let optionsInset = sidebarFrame.maxX - windowPosition(of: options).maxX
        try expect(abs(optionsInset - 10) <= 0.5,
                   "pin the left sidebar options to the divider inset (got \(optionsInset) pt)")
        let visible = Set(toolbar.visibleItems?.map(\.itemIdentifier) ?? [])
        let expected = toolbar.items.filter { !$0.isHidden && $0.view != nil }.map(\.itemIdentifier)
        try expect(expected.allSatisfy { visible.contains($0) }, "fit the toolbar without an overflow button in a roomy window")
    }

    private static func checkLeftHeaderAfterFullScreen(in document: DocumentWindow, sidebar: NSView) throws {
        let window = document.window
        let toolbar = try require(window.toolbar, "find the toolbar during the full-screen transition")
        let item = try require(toolbar.items.compactMap { $0 as? SidebarMenuItem }.first,
                               "find the leading toolbar item")
        let picker = try require(item.modePicker, "find the leading mode picker")
        let initialLeading = windowPosition(of: picker).minX

        // Change the leading reservation without moving the user's window to a different Space.
        toolbar.insertItem(withItemIdentifier: .space, at: 0)
        window.layoutIfNeeded()
        try expect(toolbar.items.first?.itemIdentifier == .space && windowPosition(of: picker).minX > initialLeading,
                   "move the picker right when the native toolbar reserves space at the leading edge")
        try checkLeftHeader(in: window, sidebar: sidebar)

        toolbar.removeItem(at: 0)
        document.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        try expect(abs(windowPosition(of: picker).minX - initialLeading) <= 0.5,
                   "return the picker to its original position after removing the leading reservation")
        try checkLeftHeader(in: window, sidebar: sidebar)
    }

    private static func checkRightSidebar(in document: DocumentWindow, panel: NSView) throws -> NSSplitViewController {
        let window = document.window
        window.layoutIfNeeded()
        let split = try require(window.contentViewController as? NSSplitViewController, "find the native window split")
        let item = try require(split.splitViewItems.last, "find the trailing terminal item")
        let host = item.viewController.view
        try expect(item.behavior == .inspector && item.allowsFullHeightLayout && !item.isCollapsed &&
                   (panel === host || panel.isDescendant(of: host)), "use a native trailing sidebar for the terminal")

        let sidebar = windowPosition(of: host)
        let frame = windowPosition(of: split.splitView)
        try expect(abs(sidebar.minY - frame.minY) < 2 && abs(sidebar.maxY - frame.maxY) < 2 &&
                   sidebar.maxY > window.contentLayoutRect.maxY,
                   "extend the right terminal from the window bottom into the titlebar")
        let items = window.toolbar?.items ?? []
        let divider = try require(items.firstIndex { $0.itemIdentifier == .inspectorTrackingSeparator },
                                  "continue the inspector divider through the toolbar")
        let tracking = try require(items[divider] as? NSTrackingSeparatorToolbarItem, "use a native inspector separator")
        try expect(tracking.splitView === split.splitView && tracking.dividerIndex == split.splitViewItems.count - 2 &&
                   items.indices.contains(divider + 1) && items[divider + 1].itemIdentifier == DocumentTitleBar.terminalItemIdentifier,
                   "track the active right divider and keep the terminal controls in its toolbar section")
        try expect(window.titlebarAccessoryViewControllers.isEmpty, "keep the right sidebar in the same title bar layout as the editor")
        let editor = document.editorContentView
        let exposedEditor = editor.convert(editor.safeAreaRect, to: nil)
        try expect(exposedEditor.maxX <= sidebar.minX + 2, "keep the exposed editor beside the terminal")
        try checkPaneRegion(in: panel)

        let header = try rightHeader(in: window)
        let file = try require(window.toolbar?.items.first { $0.itemIdentifier == DocumentTitleBar.fileItemIdentifier }?.view,
                               "find the document title row")
        for identifier in titleControls {
            try expect(view(identifier, in: panel) == nil, "keep the terminal title bar controls outside the panel body")
            let control = try require(view(identifier, in: header), "find \(identifier) in the terminal title bar")
            let controlFrame = windowPosition(of: control)
            try expect(control.window === window && !control.isHiddenOrHasHiddenAncestor &&
                       control.visibleRect.contains(control.bounds) && controlFrame.minX >= sidebar.minX - 1 &&
                       controlFrame.maxX <= sidebar.maxX + 1 && abs(controlFrame.midY - windowPosition(of: file).midY) < 4,
                       "place \(identifier) within the right sidebar on the document title row (control \(controlFrame), sidebar \(sidebar), title \(windowPosition(of: file)))")
        }
        return split
    }

    private static func checkRightSidebarFullScreenRoundTrip(in document: DocumentWindow, panel: NSView, leftSidebar: NSView) throws {
        let window = document.window
        let split = try checkRightSidebar(in: document, panel: panel)
        let originalFrame = window.frame
        let originalWidth = panel.frame.width
        let focus = window.firstResponder
        let header = try rightHeader(in: window)
        let inspector = try require(split.splitViewItems.last, "find the right sidebar before resizing")
        let dividerIndex = split.splitViewItems.count - 2
        let availableWidth = split.splitView.bounds.width - split.splitView.dividerThickness
        let originalPosition = availableWidth - originalWidth
        let minimumPosition = availableWidth - inspector.minimumThickness

        split.splitView.setPosition(minimumPosition, ofDividerAt: dividerIndex)
        _ = try checkRightSidebar(in: document, panel: panel)
        try checkLeftHeader(in: window, sidebar: leftSidebar)
        split.splitView.setPosition(originalPosition, ofDividerAt: dividerIndex)
        window.layoutIfNeeded()
        try expect(abs(panel.frame.width - originalWidth) <= 1,
                   "restore the sidebar's original width after dragging the divider (got \(panel.frame.width), expected \(originalWidth), split \(split.splitView.bounds.width), divider \(originalPosition))")

        // Run the native resize and delegate handling without switching the user's macOS Spaces.
        document.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        var expanded = originalFrame
        expanded.size.width += 320
        expanded.size.height += 160
        window.setFrame(expanded, display: false)
        document.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        _ = try checkRightSidebar(in: document, panel: panel)
        try checkLeftHeader(in: window, sidebar: leftSidebar)
        try expect(view("Edit.TitleBar.Dividers", in: window.contentView?.superview) == nil,
                   "keep native tracking separators through a full-screen callback in the shared window")
        try expect(abs(panel.frame.width - originalWidth) <= 1,
                   "preserve the right sidebar width on full-screen entry (got \(panel.frame.width), expected \(originalWidth))")
        try expect(window.firstResponder === focus, "preserve focus on full-screen entry")

        window.setFrame(originalFrame, display: false)
        document.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        _ = try checkRightSidebar(in: document, panel: panel)
        try checkLeftHeader(in: window, sidebar: leftSidebar)
        let restoredHeader = try rightHeader(in: window)
        try expect(restoredHeader === header && abs(panel.frame.width - originalWidth) <= 1 && window.firstResponder === focus,
                   "preserve the terminal header, width and focus across the full-screen round trip")
    }

    private static func checkScrollAndClear(in document: DocumentWindow, terminal: LocalProcessTerminalView,
                                            widthKey: NSEvent, clearKey: NSEvent) async throws {
        let scroll = try require(terminal.enclosingScrollView as? TerminalScrollView, "find the terminal's horizontal viewport")
        let columns = try require(terminal.terminalInputStateSnapshot()?.dimensions.cols, "read the initial PTY width")
        terminal.feed(text: String(repeating: "OldTerminalHistory\r\n", count: 40) +
                      "LongStart" + String(repeating: "x", count: columns * 2) + "LongEnd\r\nPrompt> editing")
        try expect(document.handleTerminalKey(widthKey) && scroll.hasHorizontalScroller &&
                   terminal.frame.width > scroll.contentSize.width, "fit the full output line and enable horizontal scrolling")
        let wide = try require(terminal.terminalContentSnapshot(region: .viewport), "read the widened buffer")
        let lineColumns = columns * 2 + "LongStartLongEnd".count
        try expect(wide.dimensions.cols == lineColumns &&
                   wide.rows.contains { $0.text.hasPrefix("LongStart") && $0.text.hasSuffix("LongEnd") },
                   "reflow the entire long line into one terminal row")

        let point = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        func wheel(horizontal: Int32, vertical: Int32) throws -> NSEvent {
            try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                wheel1: vertical, wheel2: horizontal, wheel3: 0).flatMap(NSEvent.init(cgEvent:)),
                        "make a diagonal scroll event")
        }
        let visibleRow = wide.capturedRange.lowerBound
        try expect(TerminalScrollView.routeWheel(try wheel(horizontal: -180, vertical: 12), in: document.window, at: point),
                   "send a horizontal-dominant gesture to the terminal viewport under the pointer")
        try await waitFor("scroll the terminal horizontally") { scroll.contentView.bounds.minX > 0 }
        try expect(terminal.terminalContentSnapshot(region: .viewport)?.capturedRange.lowerBound == visibleRow,
                   "leave vertical scrollback in place on a horizontal-dominant gesture")
        let vertical = try wheel(horizontal: -12, vertical: 180)
        try expect(!TerminalScrollView.routeWheel(vertical, in: document.window, at: point),
                   "leave a vertical-dominant gesture to the terminal renderer")
        terminal.scrollWheel(with: vertical)
        try await waitFor("scroll the terminal renderer vertically") {
            (terminal.terminalContentSnapshot(region: .viewport)?.capturedRange.lowerBound ?? visibleRow) < visibleRow
        }
        terminal.scrollTo(row: Int.max, notifyAccessibility: false)
        try expect(document.handleTerminalKey(widthKey) && !scroll.hasHorizontalScroller &&
                   scroll.contentView.bounds.minX == 0, "return to the fitted width and left edge")

        document.focusContent()
        try expect(!document.handleTerminalKey(clearKey) && containsText("Prompt> editing", in: terminal),
                   "leave the terminal alone when Command-K is pressed in the editor")
        try expect(document.window.makeFirstResponder(terminal) && document.handleTerminalKey(clearKey),
                   "clear the focused terminal with Command-K")
        let cleared = try require(terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 200)),
                                  "read the cleared terminal")
        try expect(cleared.rows.first?.text == "Prompt> editing" &&
                   cleared.rows.dropFirst().allSatisfy { $0.text.isEmpty } &&
                   cleared.capturedRange.lowerBound == cleared.liveTopRow && terminal.process.running,
                   "keep the shell and its input while clearing prior output and scrollback")

        terminal.feed(text: "\u{1B}[?1049hAlternateScreen")
        try expect(document.handleTerminalKey(clearKey) && !containsText("AlternateScreen", in: terminal),
                   "clear the active alternate screen")
        terminal.feed(text: "\u{1B}[?1049l")
        try expect(containsText("Prompt> editing", in: terminal), "keep the normal buffer when clearing the alternate screen")
    }

    private static func checkShellExit(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        document.showTerminal()
        let left = try require(window.firstResponder as? LocalProcessTerminalView, "find the first pane")
        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the exit test panel")
        let options = try require(view("Edit.Terminal.Options", in: panel) as? NSButton, "find the exit test options")
        let controller = try require(options.target as? TerminalPanel, "find the exit test controller")

        controller.split(.right)
        let right = try require(window.firstResponder as? LocalProcessTerminalView, "find the right pane")
        controller.split(.down)
        let lower = try require(window.firstResponder as? LocalProcessTerminalView, "find the lower pane")
        right.startProcess(executable: "/bin/sh", args: ["-c", "printf 'SurvivingShell\n'; exec /bin/sleep 60"])
        try await waitFor("start the surviving shell") { right.process.running && containsText("SurvivingShell", in: right) }

        lower.startProcess(executable: "/bin/sh", args: ["-c", "exit 7"])
        try await waitFor("close a focused pane on shell exit") { lower.window == nil }
        let split = try require(view("Edit.Terminal.Split", in: panel) as? NSSplitView, "keep the outer split")
        try expect(window.firstResponder === right && split.isVertical &&
                   view("Edit.Terminal.Split", in: split.arrangedSubviews[1]) == nil, "collapse only the inner split and focus its sibling")
        try expect(right.process.running && containsText("SurvivingShell", in: right), "keep the sibling's running shell and output")

        document.focusContent()
        left.startProcess(executable: "/bin/sh", args: ["-c", "exit"])
        try await waitFor("close a pane while the editor has focus") { left.window == nil }
        try expect(window.firstResponder === document.editor && right.window === window &&
                   view("Edit.Terminal.Split", in: panel) == nil, "fill the panel with the remaining pane and keep editor focus")

        let add = try require(view("Edit.Terminal.NewSpace", in: panel) as? NSButton, "find the new-space button")
        let spaces = try require(view("Edit.Terminal.Spaces", in: panel) as? NSPopUpButton, "find the exit test picker")
        try expect(NSApp.sendAction(try require(add.action, "connect the new-space action"), to: add.target, from: add),
                   "create another space")
        let second = try require(window.firstResponder as? LocalProcessTerminalView, "focus the second space")
        second.startProcess(executable: "/bin/sh", args: ["-c", "exit"])
        try await waitFor("remove the selected space when its only shell exits") { spaces.numberOfItems == 1 }
        try expect(window.firstResponder === right && document.isTerminalVisible, "return to the surviving space")

        let single = app.makeDocument()
        defer { single.window.close() }
        single.showTerminal()
        let last = try require(single.window.firstResponder as? LocalProcessTerminalView, "focus the only pane")
        last.startProcess(executable: "/bin/sh", args: ["-c", "exit"])
        try await waitFor("hide the panel after the final shell exits") { !single.isTerminalVisible }
        try expect(single.window.firstResponder === single.editor, "return focus to the editor after the final exit")
        single.showTerminal()
        try expect(single.window.firstResponder is LocalProcessTerminalView && single.window.firstResponder !== last,
                   "create a fresh pane after reopening the emptied panel")
    }

    private static func checkRestoration(in app: Edit, visible: DocumentWindow, controller: TerminalPanel,
                                         pane: LocalProcessTerminalView) async throws {
        let fixture = FileManager.default.temporaryDirectory.appending(path: "terminal-restore-\(UUID())", directoryHint: .isDirectory)
        let hiddenDirectory = fixture.appending(path: "hidden", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hiddenDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let shell = fixture.appending(path: "zsh")
        let launches = fixture.appending(path: "launches")
        try """
        #!/bin/sh
        printf '%s\\n' "$PWD" >> "${0%/*}/launches"
        printf '\\033[?2004hRestoredShell '
        while IFS= read -r line; do printf '%s\\n' "$line"; done
        """.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)

        let dock = try bottomDock(in: visible)
        dock.setPosition(dock.bounds.height - dock.dividerThickness - 172, ofDividerAt: 0)
        try expect(dockAction(.right, in: controller), "set the saved dock side")
        let split = try checkRightSidebar(in: visible, panel: controller.view)
        split.splitView.setPosition(split.splitView.bounds.width - split.splitView.dividerThickness - 283,
                                    ofDividerAt: split.splitViewItems.count - 2)
        controller.zoom(.increase)
        try expect(menuAction("Wrap Lines", in: contextMenu(for: pane)), "change wrap before saving")
        let scrolling = try require(pane.enclosingScrollView, "find the viewport of the saved pane")
        scrolling.contentView.scroll(to: NSPoint(x: 90, y: 0))
        scrolling.reflectScrolledClipView(scrolling.contentView)
        try expect(scrolling.contentView.bounds.minX == 90, "scroll before saving")
        pane.startProcess(executable: "/bin/sh", args: ["-c",
            "printf '\\033]4;1;rgb:22/55/88\\007\\033[31mEditHistory\\033[38;2;17;34;51m色\\033[0m✓\\n\\033]133;A\\007RestoredShell \\033]133;B\\007'; exec /bin/sleep 15",
        ])
        defer { pane.terminate() }
        try await waitFor("save live shell output without the marked prompt") {
            let terminal = visible.sessionDocument().terminal
            let transcripts = terminal?.panel.spaces.flatMap { savedTranscripts(in: $0.layout) } ?? []
            return pane.process.running && containsText("RestoredShell", in: pane) &&
                transcripts.contains { $0.hasSuffix("EditHistory色✓") }
        }

        let hidden = app.makeDocument()
        defer { hidden.window.close() }
        hidden.setFolder(hiddenDirectory)
        hidden.showTerminal()
        let hiddenPane = try require(hidden.window.firstResponder as? LocalProcessTerminalView, "focus the second window's terminal")
        hiddenPane.feed(text: "HiddenHistory\r\n")
        hidden.toggleTerminal()

        let visibleRecord = visible.sessionDocument()
        let hiddenRecord = hidden.sessionDocument()
        let saved = try require(visibleRecord.terminal, "save the visible terminal")
        try expect(saved.isVisible && saved.wasFocused && hiddenRecord.terminal?.isVisible == false, "record both visibility states")
        try expect(abs(saved.sizes.belowHeight - 172) < 2 && abs(saved.sizes.rightWidth - 283) < 2,
                   "save a dock height of 172 and a sidebar width of 283 (got \(saved.sizes.belowHeight), \(saved.sizes.rightWidth))")

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-session-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SessionStore(url: file)
        var fullScreenRecord = visibleRecord
        fullScreenRecord.placement.isFullScreen = true
        try store.write(EditorSession(documents: [visibleRecord, hiddenRecord, fullScreenRecord], activeIndex: 0, lastWindow: nil))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        try expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "save terminal output privately")
        let snapshot = try require(store.read(), "read persisted terminal windows")
        visible.closeTerminalSessions()
        try await waitFor("stop the saved shell process") { !pane.process.running }

        let offset = app.documents.count
        TerminalPanel.shellForCheck = shell.path
        await app.restore(snapshot, reusing: app.makeDocument())
        TerminalPanel.shellForCheck = nil
        let restored = Array(app.documents.dropFirst(offset))
        defer { restored.forEach { $0.window.close() } }
        try expect(restored.count == 3, "reopen all terminal windows")
        let active = restored[0]
        let inactive = restored[1]
        let restoredPane = try require(active.window.firstResponder as? LocalProcessTerminalView, "restore the active pane")
        let restoredPanel = try require(view("Edit.Terminal.Panel", in: active.window.contentView), "restore the visible panel")
        let restoredOptions = try require(view("Edit.Terminal.Options", in: rightHeader(in: active.window)) as? NSButton,
                                          "restore title bar options")
        let restoredController = try require(restoredOptions.target as? TerminalPanel, "recover the panel controller")
        let restoredSplit = try require(view("Edit.Terminal.Split", in: restoredPanel) as? NSSplitView, "restore the split tree")
        let restoredDock = try checkRightSidebar(in: active, panel: restoredPanel)
        let restoredWidth = try require(restoredDock.splitViewItems.last, "restore the trailing terminal item")
            .viewController.view.frame.width
        try expect(active.isTerminalVisible && restoredController.dock == .right &&
                   abs(restoredWidth - saved.sizes.rightWidth) < 2, "restore the visible panel on the right at its saved size")
        try expect(restoredSplit.isVertical &&
                   view("Edit.Terminal.Split", in: restoredSplit.arrangedSubviews[1]) != nil, "restore both split axes")
        try expect(restoredPane.font.pointSize == 13 &&
                   contextMenu(for: restoredPane).item(withTitle: "Wrap Lines")?.state == .off, "restore per-pane zoom and wrap")
        try expect(restoredPane.enclosingScrollView?.contentView.bounds.minX == 90, "restore the horizontal scroll position")
        let savedPaneCount = [visibleRecord, hiddenRecord, fullScreenRecord].reduce(0) { count, record in
            count + (record.terminal?.panel.spaces.reduce(0) { $0 + paneCount(in: $1.layout) } ?? 0)
        }
        try await waitFor("launch every saved shell, including the hidden and unselected panes, before revealing them") {
            let directories = (try? String(contentsOf: launches, encoding: .utf8))?.split(separator: "\n") ?? []
            return directories.count == savedPaneCount && directories.contains(Substring(hiddenDirectory.path))
        }
        try await waitFor("restore history and start a shell in the active pane") {
            restoredPane.process.running && containsText("EditHistory", in: restoredPane) &&
                containsText("RestoredShell", in: restoredPane)
        }
        let rows = try require(restoredPane.terminalContentSnapshot(region: .history(maximumScrollbackRows: 128))?.rows,
                               "read the saved output and the new prompt together")
        let historyRow = try require(rows.firstIndex { $0.text.contains("EditHistory色✓") }, "restore colored text and the wide glyph together")
        let promptRow = try require(rows.firstIndex { $0.text.contains("RestoredShell") }, "record output from the new shell")
        try expect(historyRow < promptRow, "replay history before the new shell writes to the terminal")
        try expect(rows.filter { $0.text.contains("RestoredShell") }.count == 1,
                   "display a single prompt after restoring the marked shell")
        let styledRow = rows[historyRow]
        try expect(styledRow.cells.first { $0.text == "E" }?.attribute.fg == .trueColor(red: 34, green: 85, blue: 136) &&
                   styledRow.cells.first { $0.text == "色" }?.attribute.fg == .trueColor(red: 17, green: 34, blue: 51) &&
                   styledRow.cells.first { $0.text == "✓" }?.attribute.fg == .defaultColor,
                   "restore indexed and RGB color runs and the reset to the default color after reopening")
        try expect(!inactive.isTerminalVisible && view("Edit.Terminal.Panel", in: inactive.window.contentView) == nil,
                   "keep the running hidden panel detached from the window")
        let hiddenAgain = inactive.sessionDocument()
        try expect(hiddenAgain.terminal?.isVisible == false, "retain unopened terminal state for a second quit")
        inactive.showTerminal()
        let reopened = try require(inactive.window.firstResponder as? LocalProcessTerminalView, "show the previously hidden session")
        try await waitFor("reveal the running shell with its saved history") {
            reopened.process.running && containsText("HiddenHistory", in: reopened) && containsText("RestoredShell", in: reopened)
        }
        try await waitFor("omit the recognized unmarked shell prompt on the next save") {
            let terminal = inactive.sessionDocument().terminal
            return terminal?.panel.spaces.flatMap { savedTranscripts(in: $0.layout) } == ["HiddenHistory"]
        }
        reopened.feed(text: "unfinished")
        try expect(inactive.sessionDocument().terminal?.panel.spaces.flatMap { savedTranscripts(in: $0.layout) } ==
                   ["HiddenHistory\nRestoredShell unfinished"], "save input beside a prompt as part of the transcript")
        try expect(view("Edit.Terminal.RestartShell", in: restoredPanel) == nil &&
                   view("Edit.Terminal.CloseShell", in: restoredPanel) == nil,
                   "present the restored terminal without stopped-shell controls")
        try await checkFullScreenRestoration(in: restored[2], saved: saved)
        try expect(menuAction("Kill Terminal", in: contextMenu(for: restoredPane)) && restoredPane.window == nil,
                   "close a restored pane through the terminal menu")
        try expect(active.isTerminalVisible && active.window.firstResponder is LocalProcessTerminalView,
                   "focus a survivor after closing one restored pane")
        try expect(menuAction("Kill Terminal", in: contextMenu(for: reopened)) && reopened.window == nil,
                   "close the restored pane in the previously hidden panel")
        try expect(!inactive.isTerminalVisible && inactive.window.firstResponder === inactive.editor,
                   "hide the panel and return focus to the editor after closing the final pane")
    }

    private static func paneCount(in layout: TerminalLayoutState) -> Int {
        switch layout {
        case .pane: 1
        case .split(_, _, let first, let second): paneCount(in: first) + paneCount(in: second)
        }
    }

    private static func savedTranscripts(in layout: TerminalLayoutState) -> [String] {
        switch layout {
        case .pane(let state): [state.transcript]
        case .split(_, _, let first, let second): savedTranscripts(in: first) + savedTranscripts(in: second)
        }
    }

    private static func checkFullScreenRestoration(in document: DocumentWindow, saved: DocumentTerminalState) async throws {
        let window = document.window
        try expect(!document.isTerminalVisible && view("Edit.Terminal.Panel", in: window.contentView) == nil,
                   "wait for full screen before mounting the restored terminal")
        let pending = try require(document.sessionDocument().terminal, "keep the pending terminal available for another save")
        try expect(pending.sizes == saved.sizes && pending.isVisible && pending.wasFocused &&
                   pending.panel.selectedSpace == saved.panel.selectedSpace,
                   "save the pending presentation alongside the running terminal state")

        // Deliver the layout and callback without switching the user's macOS Spaces.
        let proposed: NSApplication.PresentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideToolbar]
        let presentation = document.window(window, willUseFullScreenPresentationOptions: proposed)
        try expect(presentation.contains(.fullScreen) && !presentation.contains(.autoHideToolbar),
                   "keep the terminal title bar available in full screen")
        var expanded = window.frame
        expanded.size.width += 400
        expanded.size.height += 180
        window.setFrame(expanded, display: false)
        document.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))

        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "mount the terminal after entering full screen")
        let split = try checkRightSidebar(in: document, panel: panel)
        let sidebar = try require(split.splitViewItems.last, "find the restored full-screen sidebar")
        let actualWidth = sidebar.viewController.view.frame.width
        try expect(abs(actualWidth - saved.sizes.rightWidth) < 2 &&
                   sidebar.preferredThicknessFraction == NSSplitViewItem.unspecifiedDimension,
                   "restore the saved sidebar width in the larger frame (got \(actualWidth), expected \(saved.sizes.rightWidth))")
        let layout = try require(view("Edit.Terminal.Split", in: panel) as? NSSplitView, "restore the full-screen split tree")
        let nested = view("Edit.Terminal.Split", in: layout.arrangedSubviews[1]) as? NSSplitView
        try expect(layout.isVertical && nested?.isVertical == false, "restore both full-screen split axes")
        let focused = try require(window.firstResponder as? LocalProcessTerminalView, "focus the restored full-screen pane")
        try await waitFor("show full-screen terminal history and the running shell") {
            focused.process.running && containsText("EditHistory", in: focused) && containsText("RestoredShell", in: focused)
        }
    }

    private static func containsText(_ needle: String, in terminal: LocalProcessTerminalView) -> Bool {
        terminal.terminalStateSnapshot().visibleRows.contains { $0.text.contains(needle) }
    }

    private static func checkTranscriptStyleBounds() throws {
        let transcript = TerminalTranscript(text: "é" + String(repeating: "a", count: 256 * 1024 - 1),
                                            styles: [.init(byteOffset: 0, parameters: "0;31")])
        try expect(transcript.replayText.hasPrefix("\u{1B}[0;31ma") && transcript.replayText.hasSuffix("\u{1B}[0m"),
                   "retain the color active at the clipped UTF-8 boundary and reset it at the end")
        let malformed = TerminalTranscript(text: "é\u{1B}[2J", styles: [
            .init(byteOffset: 1, parameters: "0;31"),
            .init(byteOffset: 2, parameters: "0m\u{1B}[2J"),
        ])
        try expect(malformed.replayText == "é[2J", "play session text without replaying embedded terminal commands")
    }

    private static func checkShell(in terminal: LocalProcessTerminalView) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-pty", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        terminal.startProcess(executable: "/bin/sh",
                              args: ["-c", "test -t 0 && test -t 1 && printf 'edit-pty:%s\n' \"${PWD##*/}\" && exec /bin/sleep 60"],
                              environment: ["HOME=\(folder.path)", "TERM=xterm-256color", "PATH=/usr/bin:/bin"],
                              currentDirectory: folder.path)
        try await waitFor("read a real PTY command’s output in its requested directory") {
            containsText("edit-pty:terminal-pty", in: terminal) && terminal.process.running
        }
    }

    private static func waitFor(_ description: String, interval: Duration = .milliseconds(20), until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try await Task.sleep(for: interval)
        }
        throw Failure(description)
    }

    private static func menuAction(_ title: String, in menu: NSMenu) -> Bool {
        guard let item = menu.item(withTitle: title), let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    private static func dockAction(_ dock: TerminalDock, in panel: TerminalPanel) -> Bool {
        let picker = panel.makeDockPicker()
        let identifier = dock == .below ? "Edit.Terminal.DockBelow" : "Edit.Terminal.DockRight"
        guard let button = view(identifier, in: picker.view) as? NSButton, let action = button.action else { return false }
        return NSApp.sendAction(action, to: button.target, from: button)
    }

    private static func contextMenu(for terminal: LocalProcessTerminalView) throws -> NSMenu {
        let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: terminal.window?.windowNumber ?? 0, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1), "create a contextual click")
        return try require(terminal.menu(for: event), "find the clicked terminal's context menu")
    }

    private static func windowPosition(of view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

    private static func view(_ identifier: String, in root: NSView?) -> NSView? {
        guard let root else { return nil }
        if root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let found = view(identifier, in: child) { return found }
        }
        return nil
    }

    private static func expect(_ result: Bool, _ description: String) throws {
        if !result { throw Failure(description) }
    }

    private static func checkToolbar(in window: NSWindow) throws {
        let toolbar = try require(window.toolbar, "find the document toolbar")
        try expect(!toolbar.items.contains { $0.itemIdentifier.rawValue == "Edit.Terminal" },
                   "keep terminal access out of the document toolbar")
    }

    private static func require<Value>(_ value: Value?, _ description: String) throws -> Value {
        guard let value else { throw Failure(description) }
        return value
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = "Terminal check could not \(description)." }
    }
}
