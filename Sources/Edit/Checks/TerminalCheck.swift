import AppKit
import Darwin
import EditHost
import SwiftTerm

@MainActor
enum TerminalCheck {
    static func run(in app: Edit, captureOverview: (NSWindow) throws -> Void = { _ in },
                    capture: (NSWindow) throws -> Void = { _ in }) async throws {
        try await checkShellProjectFlow(in: app)
        try await checkAppearance(in: app)
        try await checkShellDescriptorInheritance(in: app)
        try await checkLiveSessionAdoption(in: app)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        var roomyFrame = window.frame
        roomyFrame.size.width = 1024
        window.setFrame(roomyFrame, display: false)
        try checkToolbar(in: window)
        try checkTranscriptStyleBounds()
        try PanelDividerCheck.run(in: app)
        try PanelFrameDragCheck.run(in: app)
        try checkLeanFrameClicks(in: app)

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
        _ = try checkRightSidebar(in: document, panel: panel)
        try expect(terminal.backgroundOpacity == 0, "show glass through the terminal's default background")
        try await checkShell(in: terminal)
        try await checkScrollAndClear(in: document, terminal: terminal,
                                     widthKey: key("Ω", .option, code: 6), clearKey: key("k", .command, code: 40))

        let panelCommands = ControlCommand.terminalCommands(for: document)
        try expect(panelCommands.count == 3 && panelCommands.allSatisfy { $0.isAvailable(in: document, focus: terminal) },
                   "offer split and space commands from a terminal")
        let control = ControlPanel(app: app)
        try control.checkTerminalCommands(in: document, expected: true)
        try await control.checkTerminalCommandOrder(in: document)
        document.focusContent()
        try expect(panelCommands.allSatisfy { !$0.isAvailable(in: document, focus: window.firstResponder) },
                   "hide panel-specific commands from the buffer")
        try control.checkTerminalCommands(in: document, expected: false)
        try expect(document.handleTerminalKey(toggle) && window.firstResponder === terminal && document.isTerminalVisible,
                   "focus the visible terminal from the editor")
        try expect(document.handleTerminalKey(toggle) && !document.isTerminalVisible && window.firstResponder === document.editor,
                   "hide the terminal from its focused pane")
        try expect(document.scrollView.superview === buffer, "restore the standalone editor layout")
        try expect(document.handleTerminalKey(toggle) && window.firstResponder === terminal,
                   "recover the same terminal when reopening")

        let rightPanel = panel
        let controller = try panelController(in: rightPanel)
        try PanelFramePresentationCheck.run(in: document, responder: terminal)
        try PanelSessionCheck.frameAction("Split Right", in: rightPanel)
        let right = try chooseTerminal(in: rightPanel)
        try expect(right !== terminal && windowPosition(of: terminal).maxX < windowPosition(of: right).minX,
                   "fill an empty split to the right (source \(windowPosition(of: terminal)), destination \(windowPosition(of: right)))")
        try PanelSessionCheck.frameAction("Split Down", in: rightPanel)
        window.layoutIfNeeded()
        try capture(window)
        let below = try chooseTerminal(in: rightPanel)
        try expect(below !== right && windowPosition(of: below).maxY < windowPosition(of: right).minY,
                   "nest a split below its source")
        let outer = try require(view("Edit.Terminal.Split", in: rightPanel) as? NSSplitView, "find the left and right split")
        let inner = try require(view("Edit.Terminal.Split", in: outer.arrangedSubviews[1]) as? NSSplitView,
                                "find the nested top and bottom split")
        document.focusContent()
        try checkSharedDivider(outer)
        try checkSharedDivider(inner)
        try checkFocusedHeaders(in: document, terminals: [terminal, right, below])
        try checkSharedDivider(outer)
        try checkSharedDivider(inner)
        try PanelFramePresentationCheck.checkResize(in: document, outer: outer, inner: inner, responder: below)

        let increase = try key("+", [.command, .shift], code: 24)
        let reset = try key("0", .command, code: 29)
        try expect(document.handleTerminalKey(increase) && below.font.pointSize == 13 && right.font.pointSize == 12,
                   "zoom the focused pane only")
        try expect(document.handleTerminalKey(reset) && below.font.pointSize == 12, "reset terminal zoom")
        try expect(below.font.fontName == "MonaspaceNeon-Regular" &&
                   NSFontManager.shared.convert(below.font, toHaveTrait: .boldFontMask).fontName == "MonaspaceNeon-Bold" &&
                   NSFontManager.shared.convert(below.font, toHaveTrait: .italicFontMask).fontName == "MonaspaceNeon-Italic" &&
                   NSFontManager.shared.convert(below.font, toHaveTrait: [.boldFontMask, .italicFontMask]).fontName ==
                        "MonaspaceNeon-BoldItalic",
                   "use the bundled family for terminal text and ANSI font styles")
        let context = try contextMenu(for: below)
        try expect(context.item(withTitle: "Copy")?.target === below && context.item(withTitle: "Paste")?.target === below,
                   "route clipboard actions to the clicked terminal")
        try expect(menuAction("Wrap Lines", in: context) &&
                   contextMenu(for: below).item(withTitle: "Wrap Lines")?.state == .off,
                   "toggle wrapping in the clicked pane")
        try expect(contextMenu(for: right).item(withTitle: "Wrap Lines")?.state == .on && window.firstResponder === right,
                   "keep wrapping enabled after right-clicking another pane")

        _ = try checkRightSidebar(in: document, panel: rightPanel)
        try PanelSessionCheck.createSpace(in: rightPanel)
        let emptyChoice = try require(window.firstResponder as? NSButton, "focus the new empty frame")
        try PanelFramePresentationCheck.run(in: document, responder: emptyChoice)
        try expect(controller.snapshot().spaces.count == 2, "keep the two spaces independently selectable")
        try PanelSessionCheck.select(0, in: rightPanel)
        try expect(window.firstResponder === right && terminal.window === window,
                   "restore the first space's layout and last terminal")
        document.performFind(.toggleSidebar)
        let sidebarSplit = try checkRightSidebar(in: document, panel: rightPanel)
        try checkToolbar(in: window)
        let sidebarItem = try require(sidebarSplit.splitViewItems.first, "find the leading sidebar")
        let sidebar = sidebarItem.viewController.view
        try expect(sidebarSplit.splitViewItems.count == 3 && sidebarItem.behavior == .sidebar && sidebar.bounds.width > 0 &&
                   windowPosition(of: sidebar).maxX < windowPosition(of: rightPanel).minX && document.isTerminalVisible,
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
        try checkRightSidebarFullScreenRoundTrip(in: document, panel: rightPanel, leftSidebar: sidebar)
        try await checkRestoration(in: app, visible: document, controller: controller, pane: right)
        try await PanelSessionCheck.run(in: app, captureOverview: captureOverview)
        try checkFrameMenu(in: app)
        try await checkShellExit(in: app)
        try await checkFrozenShell(in: app)
        try await checkFrameTitlesAndContextActions(in: app)
        try await checkImmediateTerminalToggles(in: app)
        try await checkDetachedInspectorDivider(in: app)
        try expect(!NSApp.isActive && !window.isVisible, "keep the entire terminal check in the background")
    }

    static func checkFolderSessions(in app: Edit) async throws {
        try await checkFileLinks(in: app)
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
        document.window.makeFirstResponder(firstPane)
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

    private static func checkFileLinks(in app: Edit) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "terminal-links-\(UUID())", directoryHint: .isDirectory)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = nested.appending(path: "start here.txt")
        let folderTarget = root.appending(path: "target.txt")
        let compilerTarget = root.appending(path: "src/main.zig")
        let partialMatchTarget = root.appending(path: "src%/main.zig")
        let odinTarget = root.appending(path: "src%/main.odin")
        let absoluteTarget = root.appending(path: "aoc/aoc.zig")
        let sibling = nested.appending(path: "target.txt")
        let compilerPrefix = String(repeating: "// line\n", count: 110)
        let compilerText = compilerPrefix + "// " + String(repeating: "x", count: 40)
        let compilerCaret = NSRange(location: compilerPrefix.utf16.count + 33, length: 0)
        for target in [compilerTarget, partialMatchTarget] {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try compilerText.write(to: target, atomically: true, encoding: .utf8)
        }
        let odinPrefix = "package main\n" + String(repeating: "// line\n", count: 22)
        let odinText = odinPrefix + "// location\n"
        try odinText.write(to: odinTarget, atomically: true, encoding: .utf8)
        let absolutePrefix = String(repeating: "// line\n", count: 218)
        let absoluteText = absolutePrefix + "// " + String(repeating: "y", count: 50)
        let absoluteCaret = NSRange(location: absolutePrefix.utf16.count + 41, length: 0)
        try FileManager.default.createDirectory(at: absoluteTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
        try absoluteText.write(to: absoluteTarget, atomically: true, encoding: .utf8)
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
        let absoluteLink = absoluteTarget.path + ":219:42"
        let generation = document.openRequestGeneration
        try click(absoluteLink, in: terminal, modifiers: [])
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
        try click(absoluteLink, in: terminal)
        try await waitFor("stage the file clicked through an absolute compiler location") { staged }
        try expect(document.window.title.hasSuffix("start here.txt") && document.editor.string == "original",
                   "keep the current title and text while the terminal link opens")
        release.finish()
        try await waitFor("show the absolute target with its title on the first frame") { document.window.title.hasSuffix("aoc.zig") }
        try expect(document.editor.string == absoluteText && document.editor.selectedRange() == absoluteCaret &&
                   document.window.attachedSheet == nil, "open the absolute path with the caret at line 219, column 42")
        document.beforeInstallFileForCheck = nil
        try click("src/main.zig:111:34: error: expected expression", in: terminal)
        try await waitFor("open the folder target at the compiler location") { document.window.title.hasSuffix("main.zig") }
        try expect(document.editor.string == compilerText && document.editor.selectedRange() == compilerCaret,
                   "show the target text and caret together with the title")
        try click("src%/main.zig:111:34", in: terminal, column: 9)
        try await waitFor("recover the relative token when SwiftTerm matches only /main.zig:111:34") {
            document.fileURL == FileBuffer.canonicalURL(partialMatchTarget)
        }
        try expect(document.editor.selectedRange() == compilerCaret && document.window.attachedSheet == nil,
                   "open the complete path at its caret without a SwiftTerm alert")
        try click(odinTarget.path + "(24:3) Syntax Error: expected expression", in: terminal)
        try await waitFor("open the absolute Odin location") {
            document.fileURL == FileBuffer.canonicalURL(odinTarget) && document.window.title.hasSuffix("main.odin")
        }
        try expect(document.editor.string == odinText && document.editor.selectedRange() == NSRange(location: odinPrefix.utf16.count + 2, length: 0)
                   && document.window.attachedSheet == nil, "show the Odin source at line 24, column 3 on the first frame")
        let relativeOdinLink = "src%/main.odin(24:4)"
        try click(relativeOdinLink, in: terminal, column: 9)
        try await waitFor("keep the full Odin location when SwiftTerm matches only the end of the path") {
            document.editor.selectedRange() == NSRange(location: odinPrefix.utf16.count + 3, length: 0)
        }
        try click(relativeOdinLink.replacingOccurrences(of: "24:4", with: "24:5"), in: terminal, column: relativeOdinLink.utf16.count - 2)
        try await waitFor("follow a click on the Odin line and column suffix") {
            document.editor.selectedRange() == NSRange(location: odinPrefix.utf16.count + 4, length: 0)
        }
        try click("./target.txt:2:3", in: terminal)
        try await waitFor("open the dot-relative path at the compiler location") {
            document.window.title.hasSuffix("target.txt") && document.editor.string == "root\nsecond" &&
            document.editor.selectedRange() == NSRange(location: 7, length: 0)
        }
        try click("\u{1b}]8;;\(source.absoluteString):1:4\u{7}source\u{1b}]8;;\u{7}", in: terminal)
        try await waitFor("open a local file URL with an encoded space and a compiler location") {
            document.editor.string == "original" && document.editor.selectedRange() == NSRange(location: 3, length: 0)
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
        try expect(document.editor.string == "original" && !standalone.window.isVisible,
                   "open each terminal link in its own window")
        let missing = try require(TerminalFileLink.reference(for: "../missing.txt"), "recognize a parent-relative link")
        try expect(await missing.resolve(in: nested) == nil, "leave a missing target unopened")
        try expect(TerminalFileLink.reference(for: "https://example.com") == nil &&
                   TerminalFileLink.reference(for: "file://example.com/tmp/file", isExplicit: true) == nil,
                   "delegate web links and remote file URLs to SwiftTerm")
    }

    static func checkShellProjectFlow(in app: Edit) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Shell flow \(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let previousShell = TerminalPanel.shellForCheck
        let previousEnvironment = TerminalPanel.environmentForCheck
        defer {
            TerminalPanel.shellForCheck = previousShell
            TerminalPanel.environmentForCheck = previousEnvironment
        }
        let fish = ProcessInfo.processInfo.environment["EDIT_CHECK_FISH"] ?? "/opt/homebrew/bin/fish"
        for shell in ["/bin/zsh", "/bin/bash", fish] where FileManager.default.isExecutableFile(atPath: shell) {
            let home = root.appending(path: URL(fileURLWithPath: shell).lastPathComponent)
            let project = home.appending(path: "Project")
            let outside = home.appending(path: "Project Two")
            let other = outside.appending(path: "Child")
            for folder in [project.appending(path: "Child"), other] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            TerminalPanel.environmentForCheck = ["HOME": home.path, "ZDOTDIR": home.path, "PATH": "/usr/bin:/bin",
                                                "BASH_SILENCE_DEPRECATION_WARNING": "1", "XDG_CONFIG_HOME": home.path]
            for profile in [".zshrc", ".bash_profile"] {
                let config = #"export EDIT_FIXTURE_RC=loaded; if [ -f "$HOME/change-on-start" ]; then cd "$HOME"; fi"#
                try config.write(to: home.appending(path: profile), atomically: true, encoding: .utf8)
            }
            TerminalPanel.shellForCheck = shell
            let document = app.makeDocument()
            defer { if app.documents.contains(where: { $0 === document }) { document.window.close() } }
            document.setFolder(project)
            document.showTerminal()
            let terminal = try require(document.window.firstResponder as? TerminalSessionView, "start \(shell) in its terminal")
            let pane = try require(PanelFrameView.containing(terminal)?.body as? TerminalPane, "find the shell frame")
            let notice = try require(pane.subviews.compactMap { $0 as? TerminalDirectoryNotice }.first, "find its directory notice")
            func atPrompt(_ expected: URL) -> Bool {
                terminal.promptDirectory.map { WorktreeFileOperations.path($0) == WorktreeFileOperations.path(expected) } ?? false
            }
            do {
                try await waitFor("receive the first authenticated \(shell) prompt") { atPrompt(project) }
            } catch {
                let rows = terminal.terminalStateSnapshot().visibleRows.map(\.text).joined(separator: "\n")
                throw Failure("receive \(shell) prompt in \(project.path) (reported \(terminal.promptDirectory?.path ?? "none"), output \(rows))")
            }
            try expect(notice.isHidden && pane.resumeCommandMenuItem().state == .off, "start without a warning or automatic restart")
            if !shell.hasSuffix("/fish") {
                terminal.send(txt: "printf '%s' \"$EDIT_FIXTURE_RC\" > \"$HOME/profile-result\"\r")
                try await waitFor("preserve the user's login startup file") {
                    (try? String(contentsOf: home.appending(path: "profile-result"), encoding: .utf8)) == "loaded"
                }
            }
            terminal.send(txt: "cd Child\r")
            try await waitFor("treat a project subdirectory as inside") { atPrompt(project.appending(path: "Child")) && notice.isHidden }
            func backgroundSamples() throws -> [NSColor] {
                document.window.layoutIfNeeded()
                let image = try require(pane.bitmapImageRepForCachingDisplay(in: pane.bounds), "capture the terminal and directory notice")
                pane.cacheDisplay(in: pane.bounds, to: image)
                let scale = CGFloat(image.pixelsHigh) / pane.bounds.height
                // The clear left margin contains neither shell text nor notice controls.
                return try [2, TerminalDirectoryNotice.height + 2, pane.bounds.height / 2].map { fromTop in
                    try require(image.colorAt(x: 2, y: Int(fromTop * scale))?.usingColorSpace(.sRGB), "sample the terminal's left margin")
                }
            }
            let insideColors = try backgroundSamples()
            terminal.send(txt: "cd '../../Project Two'\r")
            try await waitFor("show the directory warning only after the outside prompt") { atPrompt(outside) && !notice.isHidden }
            let outsideColors = try backgroundSamples()
            try expect(outsideColors[0] != insideColors[0] && outsideColors.dropFirst() == insideColors.dropFirst(),
                       "tint only the warning strip when the shell leaves the project")
            notice.frame = NSRect(x: 0, y: 0, width: 68, height: TerminalDirectoryNotice.height)
            notice.layoutSubtreeIfNeeded()
            try expect(notice.bounds.contains(notice.go.frame) && notice.bounds.contains(notice.close.frame) &&
                       notice.go.frame.width >= 16 && notice.close.frame.width >= 16,
                       "keep both directory actions accessible in a narrow frame")
            try activate(notice.close)
            terminal.send(txt: "cd Child\r")
            try await waitFor("keep dismissal through another outside prompt") { atPrompt(other) && notice.isHidden }
            terminal.send(txt: "cd ../../Project\r")
            try await waitFor("observe a return to the project") { atPrompt(project) && notice.isHidden }
            terminal.send(txt: "cd '../Project Two'\r")
            try await waitFor("warn again on the next outside excursion") { atPrompt(outside) && !notice.isHidden }
            terminal.send(txt: "printf kept > \"$HOME/pending-input\"")
            try activate(notice.go)
            try await waitFor("return to the project using the line editor") { atPrompt(project) && notice.isHidden }
            terminal.send(txt: "\r")
            try await waitFor("keep pending shell input intact during the directory change") {
                (try? String(contentsOf: home.appending(path: "pending-input"), encoding: .utf8)) == "kept"
            }

            let option = "Restart Running Command on Reopen"
            try expect(menuAction(option, in: pane.makeContextMenu()), "enable restart only for the selected terminal")
            let command = "pwd >> \"$HOME/dirs\"; cd '../Project Two'; echo ran >> \"$HOME/runs\"; /bin/sleep 12"
            terminal.send(txt: command + "\r")
            try await waitFor("capture the compound foreground command in its starting directory") {
                pane.snapshot(includingHistory: false).commandToResume?.line == command &&
                    pane.snapshot(includingHistory: false).commandToResume.map { WorktreeFileOperations.path($0.directory) == WorktreeFileOperations.path(project) } == true
            }
            try expect(notice.isHidden && terminal.promptDirectory == nil, "keep the warning out of a running compound command")
            let panel = try panelController(in: try require(view("Edit.Terminal.Panel", in: document.window.contentView), "find the shell panel"))
            for contents in [TerminalSnapshotContents.leavingFolder, .liveTransfer, .layout] {
                guard case .pane(let saved) = panel.snapshot(contents).spaces.first?.layout else { throw Failure("keep the frame's preference") }
                try expect(saved.restartsRunningCommand == true && saved.commandToResume == nil,
                           "folder changes, shared layouts and live transfers never queue a replay")
            }
            terminal.feed(text: "\u{1b}]133;Edit;incorrect;P;/tmp\u{7}")
            try await Task.sleep(for: .milliseconds(50))
            try expect(notice.isHidden && terminal.runningCommand == command, "ordinary program output cannot arm a shell action")

            let record = try JSONDecoder().decode(SessionDocument.self, from: JSONEncoder().encode(document.sessionDocument()))
            document.window.close()
            try Data().write(to: home.appending(path: "change-on-start"))
            let replacement = app.makeDocument()
            defer { replacement.window.close() }
            await app.restore(.init(documents: [record], activeIndex: 0, lastWindow: nil), reusing: replacement)
            let restored = try require(replacement.window.firstResponder as? TerminalSessionView, "restore the per-frame terminal")
            let restoredPane = try require(PanelFrameView.containing(restored)?.body as? TerminalPane, "restore the terminal frame")
            try await waitFor("restart the saved shell command exactly once") {
                (try? String(contentsOf: home.appending(path: "runs"), encoding: .utf8)) == "ran\nran\n" &&
                    restored.runningCommand == command
            }
            let starts = try String(contentsOf: home.appending(path: "dirs"), encoding: .utf8).split(separator: "\n")
            try expect(starts.count == 2 && starts.allSatisfy { WorktreeFileOperations.path(URL(fileURLWithPath: String($0))) ==
                WorktreeFileOperations.path(project) }, "restart in the saved directory even when the login profile changes directory")
            restored.send(txt: "\u{3}")
            try await waitFor("drop completed commands from the next session") {
                restored.promptDirectory != nil && restoredPane.snapshot(includingHistory: false).commandToResume == nil
            }
        }
    }

    private static func checkFrameTitlesAndContextActions(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Terminal names \(UUID())", directoryHint: .isDirectory)
        let project = folder.appending(path: "Terminal Project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        document.showTerminal()
        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the right panel")
        let terminal = try require(window.firstResponder as? LocalProcessTerminalView, "focus the first terminal")
        let controller = try panelController(in: panel)
        let original = try require(controller.snapshot().selectedSpace, "identify the first space")
        let frame = try require(PanelFrameView.containing(terminal), "find the terminal's titled frame")
        try PanelSessionCheck.createSpace(in: panel)
        let duplicate = try chooseTerminal(in: panel)
        let state = controller.snapshot()
        try expect(state.spaces.map(\.name) == ["Space 1", "Space 2"] && state.selectedSpace != original &&
                   duplicate !== terminal, "distinguish two spaces with terminals in the same directory")
        try expect(menuAction("Kill Terminal", in: contextMenu(for: duplicate)) && duplicate.window === window &&
                   controller.snapshot().spaces.count == 2 && view("Edit.Terminal.RestartShell", in: panel)?.isHidden == false,
                   "keep the second space and its frozen terminal")
        try PanelSessionCheck.select(0, in: panel)
        try expect(controller.snapshot().selectedSpace == original && window.firstResponder === terminal,
                   "select the original space with its running shell")

        terminal.startProcess(executable: "/bin/bash", args: ["--noprofile", "--norc", "-i"],
                              environment: ["HOME=\(folder.path)", "PATH=/usr/bin:/bin", "TERM=xterm-256color", "PS1=EditPrompt> "],
                              currentDirectory: folder.path)
        defer { terminal.terminate() }
        try await waitFor("name the idle terminal frame after its actual folder") {
            frame.accessibilityLabel() == folder.lastPathComponent && containsText("EditPrompt>", in: terminal)
        }
        terminal.send(txt: "cd 'Terminal Project'\r")
        try await waitFor("update the frame on cd without a shell hook") { frame.accessibilityLabel() == project.lastPathComponent }
        terminal.send(txt: "/bin/sleep 30\r")
        try await waitFor("name the frame after its foreground app") { frame.accessibilityLabel() == "sleep" }
        let saved = try require(document.sessionDocument().terminal?.panel.spaces.first, "save the terminal space")
        guard case .pane(let pane) = saved.layout else { throw Failure("save the running terminal frame") }
        try expect(saved.name == "Space 1" && pane.foregroundCommand == "sleep",
                   "save the live process with its frame and keep the space label stable")
        terminal.send(txt: "\u{3}")
        try await waitFor("restore the frame's folder title after the foreground app exits") { frame.accessibilityLabel() == project.lastPathComponent }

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
        try expect(menuAction("Split Frame Right", in: menu), "split the clicked pane to the right")
        let right = try chooseTerminal(in: panel)
        try expect(right !== terminal && windowPosition(of: terminal).maxX < windowPosition(of: right).minX,
                   "place the newly focused pane to the right of the clicked pane")

        let splitMenu = try contextMenu(for: terminal)
        try expect(window.makeFirstResponder(right) && menuAction("Split Frame Down", in: splitMenu),
                   "split the clicked pane even if another terminal has focus")
        let below = try chooseTerminal(in: panel)
        try expect(below !== terminal && below !== right &&
                   windowPosition(of: below).maxY < windowPosition(of: terminal).minY &&
                   windowPosition(of: below).maxX < windowPosition(of: right).minX &&
                   controller.snapshot().spaces.count == 2 && terminal.process.running,
                   "place the new pane below the clicked terminal and keep its space and shell")
        try expect(menuAction("Kill Terminal", in: contextMenu(for: below)) &&
                   menuAction("Kill Terminal", in: contextMenu(for: right)) && terminal.window === window,
                   "stop the added shells while keeping the original terminal")

        let shellPID = terminal.process.shellPid
        try expect(shellPID > 0 && menuAction("Kill Terminal", in: contextMenu(for: terminal)),
                   "kill the clicked pane through the context menu")
        try expect(document.isPanelVisible(.right) && terminal.window === window,
                   "preserve the visible terminal after killing its shell")
        try await waitFor("stop the clicked pane's process") {
            !terminal.process.running && terminal.process.shellPid == 0 && kill(shellPID, 0) == -1 && errno == ESRCH
        }
    }

    private static func checkImmediateTerminalToggles(in app: Edit) async throws {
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
        let terminal = try require(window.firstResponder as? LocalProcessTerminalView, "focus the terminal")
        terminal.linkHighlightMode = .hover
        terminal.linkHighlightMode = .hoverWithModifier
        try expect(window.acceptsMouseMovedEvents, "keep hover delivery after the terminal stops tracking links")
        let frame = window.frame
        let controller = try panelController(in: PanelSessionCheck.panelView(.right, in: window))
        try checkTitleButtonHover(in: window)
        try await checkInspectorToolbar(in: window, document: document, panel: controller)
        let settled = windowPosition(of: controller.view)
        for _ in 0..<3 {
            document.togglePanel(.right)
            let editor = document.editorContentView
            let exposed = editor.convert(editor.safeAreaRect, to: nil)
            try expect(!document.isPanelVisible(.right) && exposed.maxX >= window.contentLayoutRect.maxX - 2 && window.frame == frame,
                       "return the inspector's width to the editor immediately without resizing the window")
            document.togglePanel(.right)
            try expect(document.isPanelVisible(.right) && windowPosition(of: controller.view) == settled,
                       "restore the panel at its saved dimensions")
        }
    }

    private static func spacesButton(in window: NSWindow) -> NSButton? {
        guard let controls = window.toolbar?.items.first(where: { $0.itemIdentifier == DocumentTitleBar.rightPanelItemIdentifier })?.view as? PanelToolbarControls,
              !controls.content.isHiddenOrHasHiddenAncestor else { return nil }
        return controls.content as? NSButton
    }

    private static func click(at point: NSPoint, in host: NSWindow, directlyOn hit: NSView? = nil) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0), "click inside the document window")
        }
        let down = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        if let hit { hit.mouseDown(with: down) } else { host.sendEvent(down) }
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            if let hit { hit.mouseUp(with: up) } else { host.sendEvent(up) }
        }
    }

    private static func checkInspectorToolbar(in host: NSWindow, document: DocumentWindow, panel: TerminalPanel) async throws {
        let spaces = try require(spacesButton(in: host), "find All spaces in the inspector toolbar")
        try expect(spaces.title == "All spaces" && spaces.image == nil, "label the overview with plain All spaces text")
        let spacesFrame = windowPosition(of: spaces)
        for open in [true, false] {
            try click(at: NSPoint(x: spacesFrame.midX, y: spacesFrame.midY), in: host)
            try expect((panel.overviewForCheck != nil) == open, "open and close the overview through All spaces")
        }

        let right = try panelToggle("Edit.Panel.ToggleRight", in: host)
        let openFrame = windowPosition(of: right)
        let inset = host.frame.width - openFrame.maxX
        try expect(right.window === host && (0...22).contains(inset), "keep the sidebar toggle at the window edge (inset \(inset))")
        let point = NSPoint(x: openFrame.midX, y: openFrame.midY)
        for open in [false, true] {
            try click(at: point, in: host)
            try await waitFor("finish the clicked inspector transition") {
                guard let split = document.window.contentViewController as? NSSplitViewController,
                      let pane = split.splitViewItems.last?.viewController.view else { return false }
                if (spacesButton(in: host) != nil) != open { return false }
                guard let layer = pane.layer?.presentation(), let parent = split.splitView.layer?.presentation() else {
                    return !open || !document.window.isVisible
                }
                let rect = layer.convert(layer.bounds, to: parent)
                return open ? rect.minX < parent.bounds.maxX - 2 && abs(rect.maxX - parent.bounds.maxX) < 2
                            : rect.minX >= parent.bounds.maxX - 1
            }
            host.layoutIfNeeded()
            let toggle = try panelToggle("Edit.Panel.ToggleRight", in: host)
            let bounds = windowPosition(of: toggle)
            try expect(document.isPanelVisible(.right) == open && toggle.state == (open ? .on : .off) &&
                       abs(bounds.midX - point.x) <= 1 && abs(bounds.midY - point.y) <= 1,
                       "open and close the sidebar from the same toolbar position (open \(openFrame), now \(bounds))")
            try expect((spacesButton(in: host) != nil) == open, "show All spaces only in the open inspector")
        }
    }

    private static func checkLeanFrameClicks(in app: Edit) throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 1024, height: 620), display: false)
        window.orderBack(nil)
        try expect(window.alphaValue == 0 && !NSApp.isActive, "keep the Lean focus check invisible")
        document.togglePanel(.right)
        try PanelSessionCheck.fill(.leanInfoview, in: document)
        let report = try require(window.firstResponder as? LeanInfoviewView, "focus the new Lean Infoview")
        document.leanInfoview.model.display(.result(fileName: "Proof.lean", position: .init(line: 6, character: 0), goals: nil,
                                                    expectedType: nil, messages: []))
        window.layoutIfNeeded()
        let contents = try require(report.documentView, "find the Lean report contents")
        func clickReport(_ target: NSView, at location: NSPoint, description: String) throws {
            let root = try require(window.contentView?.superview, "find the mouse hit root")
            let point = root.superview?.convert(location, from: nil) ?? location
            let hit = try require(root.hitTest(point), "hit the \(description)")
            try expect(hit === target, "hit the \(description) at \(location), found \(type(of: hit))")
            // The isolated document stays non-key. Deliver the click to its actual hit view
            // so AppKit's first-click window activation does not consume the mouse down.
            try click(at: location, in: window, directlyOn: hit)
            try expect(window.focusedPanelFrame === PanelFrameView.containing(report), "focus the frame by clicking the \(description)")
        }
        try PanelFramePresentationCheck.run(in: document, responder: report) {
            let visible = report.documentVisibleRect
            let blank = contents.convert(NSPoint(x: visible.midX, y: visible.maxY - 10), to: nil)
            try clickReport(contents, at: blank, description: "report background")
        }
        let disclosure = try require(view("Edit.Lean.AllMessages", in: report) as? NSButton, "find the All Messages disclosure")
        try PanelFramePresentationCheck.run(in: document, responder: report) {
            let rect = windowPosition(of: disclosure)
            try clickReport(disclosure, at: NSPoint(x: rect.midX, y: rect.midY), description: "report disclosure")
        }
        try expect(disclosure.state == .on && view("Edit.Lean.Current.Empty", in: report) != nil,
                   "open the category on the same click that focuses it and keep the primary text visible")
        let title = try require(view("Edit.Lean.AllMessages.Title", in: report) as? NSButton, "find the All Messages title")
        let titleFrame = windowPosition(of: title)
        try clickReport(title, at: NSPoint(x: titleFrame.midX, y: titleFrame.midY), description: "report title")
        try expect(disclosure.state == .off && view("Edit.Lean.Current.Empty", in: report) != nil,
                   "close the same category by clicking its title")

        let goals = ["first", "second"].map { LeanGoal(name: $0, hypotheses: [.init(names: ["hyp"], type: "Bool")], target: "True") }
        document.leanInfoview.model.display(.result(fileName: "Proof.lean", position: .init(line: 6, character: 0),
                                                    goals: goals, expectedType: nil, messages: []))
        window.layoutIfNeeded()
        let first = try require(view("Edit.Lean.Current.Tactic.Goal.0", in: report) as? NSTextField, "find the first tactic goal")
        let second = try require(view("Edit.Lean.Current.Tactic.Goal.1", in: report) as? NSTextField, "find the second tactic goal")
        let heading = try require(view("Edit.Lean.Current.Title", in: report) as? NSTextField, "find the current file and position")
        let divider = try require(view("Edit.Lean.SectionDivider", in: report) as? NSBox, "find the divider before the categories")
        let firstFrame = windowPosition(of: first)
        let headingFrame = windowPosition(of: heading)
        let disclosureFrame = windowPosition(of: disclosure)
        let dividerFrame = windowPosition(of: divider)
        try expect(firstFrame.minX == headingFrame.minX && firstFrame.minX > windowPosition(of: report).minX &&
                   (disclosureFrame.minX...disclosureFrame.midX).contains(firstFrame.minX),
                   "align the leading disclosure with the primary proof and filename")
        try expect(!divider.isHidden && disclosureFrame.maxY < dividerFrame.minY && dividerFrame.maxY < windowPosition(of: second).minY,
                   "separate the categories from the primary proof with a divider and space on both sides")
        func checkInk(_ text: NSAttributedString) throws {
            for (token, color) in [("case", NSColor.systemBlue), ("hyp", .systemOrange), ("⊢", .systemBlue)] {
                let offset = (text.string as NSString).range(of: token).location
                guard offset != NSNotFound else { throw Failure("find \(token) in the displayed Lean goal") }
                let ink = text.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
                let font = text.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
                try expect(ink?.usingColorSpace(.sRGB) == color.usingColorSpace(.sRGB)
                           && font?.fontName == "MonaspaceNeon-Regular" && font?.pointSize == report.pointSize,
                           "retain the goal color and monospaced font for \(token)")
            }
        }
        try checkInk(first.attributedStringValue)
        for goal in [first, second] {
            let rect = windowPosition(of: goal)
            // Window dispatch installs the shared field editor before delivering the press.
            try click(at: NSPoint(x: rect.minX + 9, y: rect.maxY - 8), in: window)
            let editor = try require(goal.currentEditor() as? NSTextView, "activate the selectable Lean goal")
            try expect(window.firstResponder === editor && !editor.isEditable, "select read-only goal text")
            try checkInk(editor.attributedString())
        }
        try checkInk(first.attributedStringValue)
        let editor = try require(second.currentEditor() as? NSTextView, "keep the second goal focused")
        editor.selectWord(nil)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let textType = try require([.string, NSPasteboard.PasteboardType("NSStringPboardType")].first(where: editor.writablePasteboardTypes.contains),
                                   "find the goal's plain-text copy type")
        clipboard.declareTypes([textType], owner: nil)
        try expect(editor.writeSelection(to: clipboard, type: textType) && clipboard.string(forType: textType) == "case", "copy the selected goal word")
        let increase = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, characters: "+", charactersIgnoringModifiers: "+",
                                   isARepeat: false, keyCode: 24), "create the goal zoom shortcut")
        let size = report.pointSize
        try expect(document.handleTerminalKey(increase) && report.pointSize == size + 1, "zoom from the focused goal text")
        try checkInk(editor.attributedString())
        document.focusContent()
        try expect(window.firstResponder === document.editor && window.focusedPanelFrame == nil,
                   "clear Lean frame focus when returning to the editor")
    }

    private static func checkTitleButtonHover(in window: NSWindow) throws {
        var cursorImages: [NSCursor] = []
        let tracking = EditApplication.ClickCursorTracking(currentCursor: { cursorImages.last ?? .iBeam },
                                                            setCursor: { cursorImages.append($0) })
        defer { tracking.end() }
        for id in ["Edit.Panel.ToggleLeft", "Edit.Panel.ToggleRight"] {
            let button = try panelToggle(id, in: window)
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
        let inspector = try require((window.contentViewController as? NSSplitViewController)?.splitViewItems.last?.viewController.view, "find the right panel")
        let button = try panelToggle("Edit.Panel.ToggleRight", in: window)
        let freeHeader = NSPoint(x: windowPosition(of: inspector).midX, y: windowPosition(of: button).midY)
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

    private static func checkDetachedInspectorDivider(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_600, width: 1024, height: 600), display: false)
        window.orderBack(nil)
        document.togglePanel(.right)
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
        companion.titleVisibility = window.titleVisibility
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
        // WindowServer can constrain an ordered window's X even while it is transparent.
        // The real full-screen companion is horizontally aligned with the document.
        window.setFrameOrigin(NSPoint(x: companion.frame.minX, y: window.frame.minY))
        document.titleBar.fullScreenTransitionDidFinish()
        companion.layoutIfNeeded()
        try expect(companion.isVisible && !NSApp.isActive && document.titleBar.toolbarWindow === companion,
                   "host the toolbar in a transparent, inactive companion window")
        let right = try panelToggle("Edit.Panel.ToggleRight", in: companion)
        let spaces = try require(spacesButton(in: companion), "find All spaces after detaching")
        // During the handoff the toolbar can still be narrower than the document.
        for width in [frame.width, 540, frame.width] {
            companion.setFrame(NSRect(origin: frame.origin, size: NSSize(width: width, height: frame.height)), display: false)
            document.titleBar.fullScreenTransitionDidFinish()
            let inset = companion.frame.width - windowPosition(of: right).maxX
            try expect(toolbar.visibleItems?.contains { $0.itemIdentifier == DocumentTitleBar.rightPanelItemIdentifier } == true &&
                       (0...22).contains(inset) && [right, spaces].allSatisfy {
                           $0.window === companion && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.contains($0.bounds)
                       }, "keep both inspector actions outside overflow at \(width) pt (inset \(inset), spaces \(spaces.visibleRect), toggle \(right.visibleRect))")
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let mode = try require(toolbar.items.compactMap { $0 as? SidebarMenuItem }.first?.modePicker, "find the detached sidebar title")
            let spaces = try require(spacesButton(in: companion), "find the detached inspector title")
            func presentedX(_ view: NSView) -> CGFloat? {
                guard let layer = view.layer?.presentation(), let root = view.window?.contentView?.superview?.layer?.presentation()
                else { return nil }
                return root.convert(layer.bounds, from: layer).minX
            }
            var images: [NSCursor] = []
            let tracking = EditApplication.ClickCursorTracking(currentCursor: { images.last ?? .arrow },
                                                                setCursor: { images.append($0) })
            defer { tracking.end() }
            for (pane, title, name) in [(sidebar, mode as NSView, "Left"), (inspector, spaces as NSView, "Right")] {
                let toggle = try panelToggle("Edit.Panel.Toggle" + name, in: companion)
                let pinned = windowPosition(of: toggle)
                let openX = windowPosition(of: pane).minX
                let titleX = windowPosition(of: title).minX
                for _ in 0..<2 {
                    let point = NSPoint(x: pinned.midX, y: pinned.midY)
                    tracking.dispatch(.mouseMoved, in: companion, resolve: {
                        EditApplication.clickCursor(in: companion, at: point)
                    }) {}
                    try expect(companion.areCursorRectsEnabled && images == [.pointingHand],
                               "keep native cursor tracking over the detached toolbar button")
                    try click(at: point, in: companion)
                    let end = ContinuousClock.now.advanced(by: .milliseconds(360))
                    var sawSlide = false
                    while ContinuousClock.now < end {
                        tracking.dispatch(.cursorUpdate, in: companion, resolve: {
                            EditApplication.clickCursor(in: companion, at: point)
                        }) {}
                        try expect(companion.areCursorRectsEnabled && images == [.pointingHand],
                                   "keep the hand on the stationary detached toggle throughout the slide")
                        if let paneX = presentedX(pane), let actual = presentedX(title), let buttonX = presentedX(toggle) {
                            let offset = paneX - openX
                            if abs(offset) > 2 && abs(offset) < pane.bounds.width - 2 {
                                sawSlide = true
                                try expect(abs(buttonX - pinned.minX) <= 2, "keep the detached toggle pinned during the slide")
                                let expected = titleX + offset
                                if pane === sidebar ? expected + title.bounds.width > pinned.maxX + 3 : expected < pinned.minX - 5 {
                                    try expect(abs(actual - expected) <= 2, "move the detached title with the visible pane (\(actual), expected \(expected))")
                                }
                            }
                        }
                        try await Task.sleep(for: .milliseconds(8))
                    }
                    try expect(sawSlide, "sample the detached header while its pane moves")
                }
            }
        }
        try await checkInspectorToolbar(in: companion, document: document, panel: panelController(in: inspector))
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
        try expect(strokes.map(\.minX) == [leading, trailing] && strokes.allSatisfy { $0.width == 1 } &&
                   continuation.strokes.allSatisfy { continuation.visibleRect.contains($0) },
                   "continue both sidebar edges at the same one-pixel screen positions in the detached toolbar (strokes \(continuation.strokes), visible \(continuation.visibleRect), windows \(window.frame) and \(companion.frame))")
        let backdrops = continuation.subviews.compactMap { $0 as? NSVisualEffectView }.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
        let edges = continuation.strokes.sorted { $0.minX < $1.minX }
        try expect(backdrops.count == 2 && backdrops.allSatisfy {
            $0.material == .sidebar && $0.blendingMode == .behindWindow && $0.frame.height == continuation.bounds.height
        } && backdrops[0].frame.maxX == edges[0].minX && backdrops[1].frame.minX == edges[1].maxX,
                   "extend each panel's translucent material across the full detached header to its divider")
        // Closing the left sidebar leaves the trailing separator as the only sidebar edge.
        document.performFind(.toggleSidebar)
        companion.layoutIfNeeded()
        document.titleBar.fullScreenTransitionDidFinish()
        let single = continuation.strokes.map { companion.convertToBacking(continuation.convert($0, to: nil)) }
        try expect(single.count == 1 && single[0].minX == trailing &&
                   continuation.visibleRect.contains(continuation.strokes[0]),
                   "continue the detached inspector edge with the left sidebar closed")
        companion.toolbar = nil
        window.toolbar = toolbar
        window.layoutIfNeeded()
        document.titleBar.fullScreenTransitionDidFinish()
        try expect(continuation.superview == nil, "return to native tracking separators when the toolbar rejoins the window")
    }

    private static func checkFocusedHeaders(in document: DocumentWindow,
                                          terminals: [LocalProcessTerminalView]) throws {
        let window = document.window
        window.layoutIfNeeded()
        let panes = try terminals.map {
            try require(PanelFrameView.containing($0), "find the frame surrounding the terminal and its header")
        }
        let frames = terminals.map { windowPosition(of: $0) }
        let grids = terminals.map { $0.terminalInputStateSnapshot()?.dimensions }

        document.focusContent()
        let resting = try panes.map { try PanelFramePresentationCheck.headerColor(of: $0) }

        func check(_ focused: Int?) throws {
            window.layoutIfNeeded()
            for (index, pane) in panes.enumerated() {
                let color = try PanelFramePresentationCheck.headerColor(of: pane)
                let difference = PanelFramePresentationCheck.distance(color, resting[index])
                try expect(index == focused ? difference > 0.1 : difference < 0.05,
                           "emphasize only the focused frame's header")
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
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            "sample the shared divider")
        let graphics = try require(NSGraphicsContext(bitmapImageRep: bitmap), "draw the divider beside a native separator")
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        split.effectiveAppearance.performAsCurrentDrawingAppearance {
            split.drawDivider(in: NSRect(x: 0, y: 0, width: 1, height: 1))
            NSColor.separatorColor.setFill()
            NSRect(x: 1, y: 0, width: 1, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let tint = try require(bitmap.colorAt(x: 0, y: 0)?.alphaComponent, "read the divider opacity")
        let standard = try require(bitmap.colorAt(x: bitmap.pixelsWide - 1, y: 0)?.alphaComponent, "read the native separator opacity")
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let expectedTint = highContrast ? standard : standard * 0.5
        try expect(tint > 0 && abs(tint - expectedTint) < 0.01,
                   "use the subdued separator opacity unless increased contrast is enabled")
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

    private static func checkPaneRegion(in panel: NSView) throws {
        let region = try require(view("Edit.Terminal.Content", in: panel), "find the pane region")
        let frame = windowPosition(of: region)
        let safeFrame = panel.convert(panel.safeAreaRect, to: nil)
        try expect(abs(frame.minX - safeFrame.minX) < 0.5 && abs(frame.maxX - safeFrame.maxX) < 0.5 &&
                   abs(frame.minY - windowPosition(of: panel).minY) < 0.5,
                   "extend the pane region to the available sides and bottom")
        try expect(abs(frame.maxY - windowPosition(of: panel).maxY) <= 1, "use the entire panel for the space layout")
        let layout = try require(region.subviews.first, "find the pane layout")
        try expect(layout.frame == region.bounds, "place the outside borders flush with the pane region")
    }

    private static func checkLeftHeader(in window: NSWindow, sidebar: NSView) throws {
        let toolbar = try require(window.toolbar, "find the toolbar with both sidebars")
        let title = try require(toolbar.items.compactMap { $0 as? SidebarMenuItem }.first,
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
        let spaces = try require(spacesButton(in: window), "find All spaces in the inspector toolbar")
        let right = windowPosition(of: try panelToggle("Edit.Panel.ToggleRight", in: window))
        let overview = windowPosition(of: spaces)
        try expect(tracking.splitView === split.splitView && tracking.dividerIndex == split.splitViewItems.count - 2 &&
                   overview.minX >= sidebar.minX - 1 &&
                   overview.maxX <= right.minX && right.maxX <= sidebar.maxX + 1,
                   "keep All Spaces and the right toggle inside the inspector")
        try expect(window.titlebarAccessoryViewControllers.isEmpty, "keep the right sidebar in the same title bar layout as the editor")
        let editor = document.editorContentView
        let exposedEditor = editor.convert(editor.safeAreaRect, to: nil)
        try expect(exposedEditor.maxX <= sidebar.minX + 2, "keep the exposed editor beside the terminal")
        try checkPaneRegion(in: panel)

        let contentTop = split.splitView.convert(split.splitView.safeAreaRect, to: nil).maxY
        try expect(abs(windowPosition(of: panel).maxY - contentTop) < 1,
                   "start the right panel at the usable top edge beneath the native toolbar")
        return split
    }

    private static func checkRightSidebarFullScreenRoundTrip(in document: DocumentWindow, panel: NSView, leftSidebar: NSView) throws {
        let window = document.window
        let split = try checkRightSidebar(in: document, panel: panel)
        let originalFrame = window.frame
        let originalWidth = panel.frame.width
        let focus = window.firstResponder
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
        try expect(abs(panel.frame.width - originalWidth) <= 1 && window.firstResponder === focus,
                   "preserve the right panel width and focus across the full-screen round trip")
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

    private static func checkFrameMenu(in app: Edit) throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        document.window.setContentSize(NSSize(width: 900, height: 600))
        document.togglePanel(.right)
        let host = try PanelSessionCheck.panelView(.right, in: document.window)
        func actions(in host: NSView) throws -> NSMenu {
            let button = try require(view("Edit.Panel.FrameMenu", in: host) as? NSButton, "find the frame actions")
            let menu = try require(button.menu, "find the frame menu")
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu
        }
        let shell = try chooseTerminal(in: host)
        shell.feed(text: "FrameMoveMarker")
        try PanelSessionCheck.createSpace(in: host)
        try PanelSessionCheck.select(0, in: host)
        let menu = try actions(in: host)
        let destinations = try require(menu.item(withTitle: "Move to Space")?.submenu, "list destination spaces")
        let destination = try require(destinations.items.first, "offer the other space")
        try expect(menuAction(destination.title, in: destinations) && view("Edit.Panel.ChooseContent", in: host) != nil,
                   "leave a chooser where the last frame used to be")
        try PanelSessionCheck.select(1, in: host)
        try expect(shell.window === document.window && containsText("FrameMoveMarker", in: shell),
                   "show the original terminal with its transcript in the other space")
        let frame = try require(PanelFrameView.containing(shell), "find the moved terminal frame")
        let header = frame.header
        let icon = try require(header.subviews.compactMap { $0 as? NSImageView }.first, "find the frame's type icon")
        let pixels = try require(icon.image?.tiffRepresentation, "render the terminal symbol")
        let position = NSPoint(x: icon.bounds.midX, y: icon.bounds.midY)
        let hover = try require(NSEvent.enterExitEvent(with: .mouseEntered, location: icon.convert(position, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: document.window.windowNumber, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil), "enter the frame header")
        header.mouseEntered(with: hover)
        try expect(!icon.isHidden && icon.image?.tiffRepresentation == pixels &&
                   header.hitTest(icon.convert(position, to: header.superview)) === header,
                   "keep the terminal icon visible and draggable while the pointer is over it")
        let overflow = try actions(in: frame)
        let promoted = ["Split Right", "Split Down", "Close Frame"]
        try expect(promoted.allSatisfy { PanelSessionCheck.menuCommand($0, in: overflow) == nil },
                   "keep direct header actions out of the wide frame's overflow")
        let click = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: hover.locationInWindow,
            modifierFlags: [], timestamp: 0, windowNumber: document.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1), "secondary-click the frame title")
        let context = try require(header.menu(for: click), "find the frame context menu")
        context.delegate?.menuNeedsUpdate?(context)
        let row = try require(context.item(withTitle: "Split Frame")?.submenu, "show a native inline split row")
        try expect(row.presentationStyle == .palette && row.items.map(\.title) == ["Split Right", "Split Down"] &&
                   row.items.allSatisfy { $0.image != nil && $0.toolTip == $0.title }, "show both split directions as labeled symbols")
        try expect(promoted.allSatisfy { PanelSessionCheck.menuCommand($0, in: context) != nil },
                   "keep every action in the title's context menu")
        try press("Edit.Panel.FrameSplitRight", in: header)
        let right = try require(PanelFrameView.containing(document.window.firstResponder), "focus the new right frame")
        let outer = try require(view("Edit.Terminal.Split", in: host) as? NSSplitView, "keep the outer split")
        document.window.layoutIfNeeded()
        let inspectorSplit = try require(document.window.contentViewController as? NSSplitViewController, "find the inspector divider")
        inspectorSplit.splitView.setPosition(inspectorSplit.splitView.bounds.width - 600, ofDividerAt: inspectorSplit.splitViewItems.count - 2)
        document.window.layoutIfNeeded()
        let originalSplit = outer.arrangedSubviews[0].frame.maxX
        let close = try require(view("Edit.Panel.FrameClose", in: header) as? NSButton, "find the direct close button")
        try expect(document.window.makeFirstResponder(close), "focus a visible header control")
        for (position, expected) in [(CGFloat(72), promoted), (150, ["Split Right", "Split Down"]),
                                     (175, ["Split Down"]), (originalSplit, [])] {
            outer.setPosition(position, ofDividerAt: 0)
            document.window.layoutIfNeeded()
            let menu = try actions(in: header)
            let hidden = promoted.filter { PanelSessionCheck.menuCommand($0, in: menu) != nil }
            try expect(hidden == expected,
                       "move only the actions that cannot fit into the overflow at \(position) points")
            if hidden == promoted {
                try expect(document.window.firstResponder === view("Edit.Panel.FrameMenu", in: header),
                           "keep keyboard access to an action when its button disappears")
            }
        }
        right.focusChooser()
        try press("Edit.Panel.FrameSplitDown", in: header)
        document.window.layoutIfNeeded()
        let lower = try require(PanelFrameView.containing(document.window.firstResponder), "focus the new lower frame")
        try expect(right.isDescendant(of: outer.arrangedSubviews[1]) && lower.isDescendant(of: outer.arrangedSubviews[0]),
                   "split the clicked terminal even while its right sibling is focused")
        right.focusChooser()
        try press("Edit.Panel.FrameClose", in: lower.header)
        try expect(lower.window == nil && right.window === document.window && shell.window === document.window,
                   "close the clicked frame while preserving its focused sibling")
        try press("Edit.Panel.FrameClose", in: right.header)
        try expect(view("Edit.Terminal.Split", in: host) == nil && shell.window === document.window,
                   "remove an empty frame and expand its sibling")
        try press("Edit.Panel.FrameClose", in: header)
        let remaining = try require(PanelFrameView.containing(document.window.firstResponder), "focus the previous space")
        try expect(shell.window == nil && document.isPanelVisible(.right) && remaining.kind == .empty,
                   "close the terminal space and return to the previous chooser")
        try press("Edit.Panel.FrameClose", in: remaining.header)
        try expect(!document.isPanelVisible(.right) && document.window.firstResponder === document.editor,
                   "hide the panel and restore editor focus after closing its last frame")
    }

    private static func checkShellExit(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        document.showTerminal()
        let left = try require(window.firstResponder as? LocalProcessTerminalView, "find the first pane")
        let panel = try require(view("Edit.Terminal.Panel", in: window.contentView), "find the exit test panel")
        let controller = try panelController(in: panel)

        controller.split(.right)
        let right = try chooseTerminal(in: panel)
        controller.split(.down)
        let lower = try chooseTerminal(in: panel)
        right.startProcess(executable: "/bin/sh", args: ["-c", "printf 'SurvivingShell\n'; exec /bin/sleep 60"])
        try await waitFor("start the surviving shell") { right.process.running && containsText("SurvivingShell", in: right) }

        lower.startProcess(executable: "/bin/sh", args: ["-c", "exit 7"])
        try await waitFor("close a focused pane on shell exit") { lower.window == nil }
        let split = try require(view("Edit.Terminal.Split", in: panel) as? NSSplitView, "keep the outer split")
        try expect(split.isVertical && view("Edit.Panel.ChooseContent", in: split.arrangedSubviews[1]) != nil &&
                   view("Edit.Terminal.Split", in: split.arrangedSubviews[1]) != nil,
                   "keep the nested split and replace the exited shell with its chooser")
        try expect(right.process.running && containsText("SurvivingShell", in: right), "keep the sibling's running shell and output")

        document.focusContent()
        left.startProcess(executable: "/bin/sh", args: ["-c", "exit"])
        try await waitFor("close a pane while the editor has focus") { left.window == nil }
        try expect(window.firstResponder === document.editor && right.window === window &&
                   view("Edit.Terminal.Split", in: panel) === split, "keep the split and editor focus")

        try PanelSessionCheck.createSpace(in: panel)
        let second = try chooseTerminal(in: panel)
        second.startProcess(executable: "/bin/sh", args: ["-c", "exit"])
        try await waitFor("empty the only shell in the selected space") { second.window == nil }
        try expect(controller.snapshot().spaces.count == 2 && view("Edit.Panel.ChooseContent", in: panel) != nil,
                   "preserve the selected space after its last shell exits")

        let single = app.makeDocument()
        defer { single.window.close() }
        single.showTerminal()
        let last = try require(single.window.firstResponder as? LocalProcessTerminalView, "focus the only pane")
        last.startProcess(executable: "/bin/sh", args: ["-c", "exit"])
        try await waitFor("clear the final shell") { last.window == nil }
        try expect(single.isPanelVisible(.right) && view("Edit.Panel.ChooseContent", in: single.window.contentView) != nil,
                   "keep the final chooser visible")
        single.showTerminal()
        try expect(single.window.firstResponder is LocalProcessTerminalView && single.window.firstResponder !== last,
                   "create a fresh pane after reopening the emptied panel")
    }

    private static func checkFrozenShell(in app: Edit) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "terminal-freeze-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = folder.appending(path: "fixture-shell")
        try #"""
        #!/bin/sh
        printf 'Fixture ready\n'
        while IFS= read -r line; do
            if [ "$line" = exit ]; then exit 7; fi
            printf 'Output:%s\n' "$line"
        done
        """#.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        let originalShell = TerminalPanel.shellForCheck
        TerminalPanel.shellForCheck = shell.path
        defer { TerminalPanel.shellForCheck = originalShell }

        let document = app.makeDocument()
        defer { document.window.close() }
        document.showTerminal()
        let terminal = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus the signal test terminal")
        try await waitFor("start the shell before sending a signal") { containsText("Fixture ready", in: terminal) }
        terminal.send(txt: "OriginalHistory\r")
        try await waitFor("write history before sending a signal") { containsText("Output:OriginalHistory", in: terminal) }
        terminal.feed(text: "\u{1B}[?1049h\u{1B}[?1002hFullScreenHistory")
        let pid = terminal.process.shellPid
        try expect(pid > 0 && kill(pid, SIGKILL) == 0, "signal the fixture by PID")
        let pane = try require(PanelFrameView.containing(terminal), "find the frozen terminal frame")
        try await waitFor("freeze the signaled shell in place") {
            let restart = view("Edit.Terminal.RestartShell", in: pane) as? NSButton
            return restart?.isEnabled == true && terminal.window === document.window && !terminal.process.running
        }
        let restart = try require(view("Edit.Terminal.RestartShell", in: pane) as? NSButton, "find Restart below the terminal")
        try expect(windowPosition(of: restart).maxY <= windowPosition(of: terminal.enclosingScrollView ?? terminal).minY,
                   "place Restart below the output without covering it")
        let saved = document.sessionDocument()
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.restoreTerminals(from: saved, useLegacyWorkspaceLayout: false)
        restored.showTerminal()
        let transcript = try require(restored.window.firstResponder as? LocalProcessTerminalView, "restore the frozen terminal")
        let restoredRestart = try require(view("Edit.Terminal.RestartShell", in: restored.window.contentView) as? NSButton,
                                          "restore Restart")
        let history = transcript.terminalContentSnapshot(region: .all)?.rows.map(\.text).joined(separator: "\n") ?? ""
        try expect(!transcript.process.running && !restoredRestart.isHidden && restoredRestart.isEnabled &&
                   history.contains("Output:OriginalHistory") && history.contains("FullScreenHistory"),
                   "restore both normal scrollback and the last alternate screen in the frozen pane")

        try expect(contextMenu(for: terminal).item(withTitle: "Paste")?.isEnabled == false &&
                   contextMenu(for: terminal).item(withTitle: "Clear Terminal")?.isEnabled == false,
                   "protect frozen history from paste and clear")
        terminal.insertText("IgnoredInput\r", replacementRange: NSRange(location: NSNotFound, length: 0))
        restart.performClick(nil)
        try await waitFor("restart a fresh shell in the same terminal") {
            terminal.process.shellPid > 0 && terminal.process.shellPid != pid && restart.isHidden
        }
        terminal.send(txt: "AfterRestart\r")
        try await waitFor("accept new input after Restart") { containsText("Output:AfterRestart", in: terminal) }
        let restartedHistory = terminal.terminalContentSnapshot(region: .all)?.rows.map(\.text).joined(separator: "\n") ?? ""
        try expect(restartedHistory.contains("Output:OriginalHistory") && restartedHistory.contains("FullScreenHistory") &&
                   !restartedHistory.contains("IgnoredInput"), "retain scrollback and discard input typed while frozen")
        terminal.send(txt: "exit\r")
        try await waitFor("empty the frame after exiting from inside the restarted shell") {
            terminal.window == nil && view("Edit.Panel.ChooseContent", in: pane) != nil
        }
        try expect(document.isPanelVisible(.right), "keep the panel open on explicit shell exit")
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

        visible.window.makeFirstResponder(pane)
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
        try expect(abs(saved.sizes.rightWidth - 283) < 2, "save the right panel width")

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
        let restoredController = try panelController(in: PanelSessionCheck.panelView(.right, in: active.window))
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
        try expect(!inactive.isTerminalVisible && !inactive.isPanelVisible(.right),
                   "keep the restored terminal hidden until requested")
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
        try expect(menuAction("Kill Terminal", in: contextMenu(for: restoredPane)),
                   "stop a restored shell through the terminal menu")
        try await waitFor("freeze the restored shell in its frame") {
            !restoredPane.process.running && restoredPane.window === active.window &&
                view("Edit.Terminal.RestartShell", in: restoredPanel) != nil
        }
        try expect(menuAction("Kill Terminal", in: contextMenu(for: reopened)),
                   "stop the restored shell in the previously hidden panel")
        try await waitFor("keep the final terminal frozen in its visible panel") {
            !reopened.process.running && reopened.window === inactive.window && inactive.isPanelVisible(.right) &&
                view("Edit.Terminal.RestartShell", in: inactive.window.contentView) != nil
        }
    }

    private static func paneCount(in layout: TerminalLayoutState) -> Int {
        switch layout {
        case .frame: 0
        case .pane: 1
        case .split(_, _, let first, let second): paneCount(in: first) + paneCount(in: second)
        }
    }

    private static func savedTranscripts(in layout: TerminalLayoutState) -> [String] {
        switch layout {
        case .frame: []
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
                   "keep the document title bar available in full screen")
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

    private static func checkAppearance(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        document.showTerminal()
        let shell = try require(window.firstResponder as? LocalProcessTerminalView, "find the shell for the appearance check")
        try await checkShell(in: shell)
        let pid = shell.process.shellPid
        try PanelSessionCheck.frameAction("Split Down", in: PanelSessionCheck.panelView(.right, in: window))
        try PanelSessionCheck.fill(.tests, in: document)
        let tests = try require(window.firstResponder as? LocalProcessTerminalView, "find the Tests terminal")
        window.layoutIfNeeded()
        let fixture = "\u{1B}[2J\u{1B}[HMMMMMMMM\r\n\u{1B}[38;2;15;200;220mMMMMMMMM\u{1B}[0m\r\n"
        for terminal in [shell, tests] {
            terminal.suspendsRenderingWhenNotVisible = false
            terminal.setCursorStyle(.steadyBlock)
            terminal.feed(text: fixture)
        }

        func renders(_ terminal: LocalProcessTerminalView, dark: Bool) -> Bool {
            // An unordered window has no display link ticks. Prepare the frame as SwiftTerm does on reveal.
            terminal.viewDidUnhide()
            let cursor = terminal.caretFrame
            guard abs(cursor.maxY + 2 * cursor.height - terminal.bounds.maxY) < 1,
                  let layer = terminal.subviews.first(where: { $0.frame == cursor })?.layer,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: Int(ceil(cursor.width)), height: Int(ceil(cursor.height)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            func samples(in bitmap: NSBitmapImageRep, matching predicate: (NSColor) -> Bool) -> Bool {
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              color.alphaComponent > 0.7 else { continue }
                        if predicate(color) { return true }
                    }
                }
                return false
            }
            func isForeground(_ color: NSColor) -> Bool {
                let level = color.redComponent
                return abs(level - color.blueComponent) < 0.03 && (dark ? level > 0.8 : level < 0.2)
            }
            let text = NSRect(x: cursor.minX, y: cursor.minY + 2 * cursor.height,
                              width: 8 * cursor.width, height: cursor.height)
            let coloredText = text.offsetBy(dx: 0, dy: -cursor.height)
            guard let regular = terminal.bitmapImageRepForCachingDisplay(in: text),
                  let colored = terminal.bitmapImageRepForCachingDisplay(in: coloredText) else { return false }
            terminal.cacheDisplay(in: text, to: regular)
            terminal.cacheDisplay(in: coloredText, to: colored)
            // The caret paints through its layer delegate, outside the view bitmap.
            layer.delegate?.draw?(layer, in: context)
            guard let caret = context.makeImage() else { return false }
            return samples(in: regular, matching: isForeground)
                && samples(in: NSBitmapImageRep(cgImage: caret), matching: isForeground)
                && samples(in: colored) { color in
                    let green = color.greenComponent
                    return green - color.redComponent > 0.15 && (dark ? green > 0.65 : green < 0.62)
                }
        }

        for appearance: NSAppearance.Name in [.darkAqua, .aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            for (name, terminal) in [("shell", shell), ("Tests", tests)] {
                try await waitFor("redraw existing \(name) text and cursor in \(appearance.rawValue)") {
                    renders(terminal, dark: appearance == .darkAqua)
                }
            }
        }
        try expect(shell.process.running && shell.process.shellPid == pid && window.firstResponder === tests,
                   "preserve the running shell and Tests focus through both appearance changes")
    }

    private static func checkShellDescriptorInheritance(in app: Edit) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "terminal-descriptors-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = folder.appending(path: "fixture-shell")
        try """
        #!/bin/sh
        test -t 0 && test -t 1 && test -t 2 || exit 1
        printf 'Terminal ready\\n'
        IFS= read -r line
        """.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        TerminalPanel.shellForCheck = shell.path
        defer { TerminalPanel.shellForCheck = nil }

        // Deliberately leave the writer inheritable, like a file opened by copyfile during a USB upload.
        var descriptors: [Int32] = [-1, -1]
        try expect(pipe(&descriptors) == 0, "open a pipe in the editor")
        let reader = descriptors[0]
        var writer = descriptors[1]
        defer {
            close(reader)
            if writer >= 0 { close(writer) }
        }
        try expect(fcntl(reader, F_SETFL, O_NONBLOCK) == 0, "read the pipe without waiting")

        let document = app.makeDocument()
        defer { document.window.close() }
        document.showTerminal()
        let terminal = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus the new shell")
        try await waitFor("start the new shell with all three PTY streams") {
            terminal.process.running && containsText("Terminal ready", in: terminal)
        }
        close(writer)
        writer = -1
        var byte: UInt8 = 0
        try expect(read(reader, &byte, 1) == 0 && terminal.process.running,
                   "reach EOF after Edit closes its writer while the new shell is still running")
    }

    private static func checkLiveSessionAdoption(in app: Edit) async throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        document.showTerminal()
        let terminal = try require(document.window.firstResponder as? LocalProcessTerminalView, "focus the transferable terminal")
        let root = try require(document.window.contentView, "find the terminal's document")
        let panelView = try require(view("Edit.Terminal.Panel", in: root), "find the source terminal panel")
        let oldPanel = try panelController(in: panelView)
        let area = panelView.convert(panelView.bounds, to: root)
        terminal.startProcess(executable: "/bin/sh", args: ["-c", """
            printf '\\033[?1049hBefore transfer\\n'
            IFS= read -r line
            printf 'After transfer: %s\\n' "$line"
            IFS= read -r hold
            """])
        try await waitFor("draw the running command in the alternate screen before moving it") {
            containsText("Before transfer", in: terminal)
                && terminal.terminalInputStateSnapshot()?.isAlternateBuffer == true
        }
        let pid = terminal.process.shellPid
        let pty = terminal.process.childfd
        let views = oldPanel.liveTerminalViews
        let id = try require(views.keys.first, "take the live terminal by its frame ID")
        let replacement = TerminalPanel(dock: .right, directory: { document.relativeFileDirectory },
                                        onFileLink: { _ in }, shell: "/bin/zsh",
                                        restoredState: oldPanel.snapshot(), liveTerminals: views,
                                        leanInfoview: document.leanInfoview.model,
                                        playdateSession: { fatalError("Unexpected Playdate frame") })
        defer { replacement.close() }
        replacement.view.frame = area
        root.addSubview(replacement.view)
        replacement.view.layoutSubtreeIfNeeded()
        replacement.setVisible(true)
        replacement.startSavedShells()
        oldPanel.close()
        try expect(pid > 0 && pty >= 0 && terminal.process.shellPid == pid && terminal.process.childfd == pty &&
                   replacement.liveTerminalViews[id] === terminal && terminal.window === document.window &&
                   terminal.terminalInputStateSnapshot()?.isAlternateBuffer == true &&
                   containsText("Before transfer", in: terminal),
                   "adopt the same terminal and PTY with its alternate screen after retiring the old panel")
        terminal.send(source: terminal, data: Array("alive\n".utf8)[...])
        try await waitFor("send input and receive fresh output from the same process after transfer") {
            containsText("After transfer: alive", in: terminal) && terminal.process.shellPid == pid
        }
        replacement.close()
        try await waitFor("end the adopted session when its replacement panel actually closes") { !terminal.process.running }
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
        guard let item = PanelSessionCheck.menuCommand(title, in: menu), let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    private static func activate(_ control: NSControl) throws {
        try expect(NSApp.sendAction(try require(control.action, "connect the control"), to: control.target, from: control),
                   "perform the control's action")
    }

    private static func press(_ identifier: String, in root: NSView) throws {
        let button = try require(view(identifier, in: root) as? NSButton, "find the button " + identifier)
        try activate(button)
    }

    private static func panelToggle(_ id: String, in window: NSWindow) throws -> NSButton {
        let buttons = window.toolbar?.items.compactMap { view(id, in: $0.view) as? NSButton } ?? []
        try expect(buttons.count == 1, "show exactly one document header toggle " + id)
        return try require(buttons.first, "find the document header toggle " + id)
    }

    private static func panelController(in host: NSView) throws -> TerminalPanel {
        let frame = try require(view("Edit.Panel.Frame", in: host) as? PanelFrameView, "find a frame in the panel")
        return try require(frame.panel, "find the panel that owns the frame")
    }

    private static func chooseTerminal(in panel: NSView) throws -> LocalProcessTerminalView {
        let chooser = try require(view("Edit.Panel.ChooseContent", in: panel), "find an empty frame")
        try PanelSessionCheck.choose(.terminal, in: chooser)
        panel.window?.layoutIfNeeded()
        panel.layoutSubtreeIfNeeded()
        return try require(panel.window?.firstResponder as? LocalProcessTerminalView, "focus the new shell")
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
        if root.identifier?.rawValue == identifier && !root.isHidden { return root }
        for child in root.subviews {
            if let found = view(identifier, in: child) { return found }
        }
        return nil
    }

    private static func expect(_ result: Bool, _ description: String) throws {
        if !result { throw Failure(description) }
    }

    private static func checkToolbar(in window: NSWindow) throws {
        _ = try panelToggle("Edit.Panel.ToggleLeft", in: window)
        _ = try panelToggle("Edit.Panel.ToggleRight", in: window)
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
