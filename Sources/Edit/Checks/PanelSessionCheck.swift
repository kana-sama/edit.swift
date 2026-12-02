import AppKit
import SwiftTerm

@MainActor
enum PanelSessionCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ details: String) { errorDescription = "Panel spaces: " + details }
    }

    static func run(in app: Edit, captureOverview: (NSWindow) throws -> Void = { _ in }) async throws {
        try PanelSpaceOverviewCheck.run(capture: captureOverview)
        try checkContentButtons()
        try checkSpaceManagement(in: app)
        let root = FileManager.default.temporaryDirectory.appending(path: "panel-spaces-\(UUID())", directoryHint: .isDirectory)
        let first = root.appending(path: "First", directoryHint: .isDirectory)
        let second = root.appending(path: "Second", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for url in [first, second] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try checkLegacySession(in: app, directory: root)
        let document = app.makeDocument()
        defer { if app.documents.contains(where: { $0 === document }) { document.window.close() } }
        document.setFolder(first)

        document.togglePanel(.below)
        let bottom = try header(.below, in: document)
        try fill(.terminal, in: document)
        try createSpace(in: bottom)
        try fill(.preview, in: document)
        let game = first.appending(path: "First.pdx")
        document.playdateSession?.select(game)
        document.togglePanel(.right)
        let right = try header(.right, in: document)
        try fill(.log, in: document)
        try createSpace(in: right)
        try fill(.terminal, in: document)
        try select(0, in: bottom)
        try select(1, in: right)
        let terminal = document.window.firstResponder as? LocalProcessTerminalView
        let toggle = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                      windowNumber: document.window.windowNumber, context: nil, characters: "`",
                                      charactersIgnoringModifiers: "`", isARepeat: false, keyCode: TerminalShortcuts.toggleKeyCode)
        guard let toggle, let terminal, document.handleTerminalKey(toggle), !document.isPanelVisible(.right),
              document.isPanelVisible(.below), document.handleTerminalKey(toggle), document.window.firstResponder === terminal else {
            throw Failure("Return to the same shell when both panels contain a terminal.")
        }
        try select(1, in: bottom)
        let rightBefore = try saved(.right, in: document)
        let bottomBefore = try saved(.below, in: document)
        try select(0, in: right)
        try select(1, in: bottom)
        let control = ControlPanel(app: app)
        try control.checkTerminalCommands(in: document, expected: true, executing: "terminal.split-down")
        let bottomAfter = try saved(.below, in: document)
        let rightAfter = try saved(.right, in: document)
        guard bottomBefore.spaces.count == 2, rightBefore.spaces.count == 2,
              rightAfter.selectedSpace == rightBefore.spaces[0].id, rightAfter.spaces == rightBefore.spaces,
              bottomAfter.selectedSpace == bottomBefore.spaces[1].id,
              case .split(.down, _, _, _) = bottomAfter.spaces[1].layout,
              let choice = document.window.firstResponder as? NSButton,
              ["Edit.Panel.Choose.terminal", "Edit.Panel.ChooseMenu"].contains(choice.identifier?.rawValue ?? ""),
              !choice.isHiddenOrHasHiddenAncestor else {
            throw Failure("Execute Split Frame Down from the selected bottom preview while the right log keeps its own space and layout.")
        }
        try fill(.log, in: document)
        document.playdateSession?.device.onLog?("Building First.pdx")
        document.playdateSession?.device.onFrame?(Data(repeating: 0xAA, count: 12_000))
        let overview = try openOverview(in: bottom)
        guard case let .split(.down, fraction, .frame(.preview, title, _, image), .frame(.log, _, lines, _)) = overview.spaces[1].layout,
              (0..<1).contains(fraction), title == game.lastPathComponent, image?.width == 400, lines.contains("Building First.pdx") else {
            throw Failure("Show the actual screen above its log in the bottom space miniature.")
        }
        try select(1, in: bottom)
        let originalBottom = try saved(.below, in: document)
        let originalRight = try saved(.right, in: document)
        document.togglePanel(.below)
        guard !document.isPanelVisible(.below), document.isPanelVisible(.right),
              try saved(.right, in: document) == originalRight else { throw Failure("Hide only the bottom panel.") }

        document.setFolder(second)
        guard !document.isPanelVisible(.below), !document.isPanelVisible(.right),
              document.playdateSession == nil else { throw Failure("Start the new folder with its own empty panels.") }
        document.togglePanel(.right)
        try fill(.preview, in: document)
        document.togglePanel(.below)
        try fill(.terminal, in: document)
        let secondBottom = try saved(.below, in: document)
        let secondRight = try saved(.right, in: document)
        let store = SessionStore(url: root.appending(path: "session.json"))
        try store.write(.init(documents: [document.sessionDocument()], activeIndex: 0, lastWindow: nil))
        document.window.close()
        guard let session = try store.read() else { throw Failure("Read the saved window from disk.") }
        let reopened = app.makeDocument()
        defer { reopened.window.close() }
        await app.restore(session, reusing: reopened)
        guard reopened.isPanelVisible(.below), reopened.isPanelVisible(.right),
              reopened.window.firstResponder is LocalProcessTerminalView, reopened.playdateSession?.game == nil,
              try saved(.below, in: reopened) == secondBottom, try saved(.right, in: reopened) == secondRight
        else { throw Failure("Reopen the active folder with both panels visible, independent contents and terminal focus.") }

        reopened.setFolder(first)
        guard !reopened.isPanelVisible(.below), reopened.isPanelVisible(.right), reopened.playdateSession?.game == game,
              try saved(.below, in: reopened) == originalBottom, try saved(.right, in: reopened) == originalRight else {
            throw Failure("Restore both layouts, their selected spaces and the game path for the inactive folder.")
        }
        reopened.togglePanel(.below)
        let revealed = try saved(.below, in: reopened)
        guard revealed.spaces.count == 2, revealed.selectedSpace == originalBottom.selectedSpace,
              reopened.isPanelVisible(.right) else { throw Failure("Reveal the saved split without changing the right panel.") }
    }

    private static func checkContentButtons() throws {
        let frame = PanelFrameView(id: UUID())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 150),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = frame
        defer { window.close() }
        let kinds = PanelFrameKind.allCases.filter { $0 != .empty }
        let buttons = try kinds.map { kind -> NSButton in
            guard let button = find("Edit.Panel.Choose.\(kind.rawValue)", in: frame) as? NSButton,
                  button.title == kind.title, button.image != nil, button.accessibilityLabel() == kind.title else {
                throw Failure("Label each content choice with its name and symbol.")
            }
            return button
        }
        guard let compact = find("Edit.Panel.ChooseMenu", in: frame) as? NSPopUpButton else {
            throw Failure("Provide a content menu when the buttons cannot fit.")
        }
        var chosen: PanelFrameKind?
        frame.onChoose = { chosen = $0 }
        for (width, rows) in [(800, 1), (280, 2), (160, 4)] {
            window.setContentSize(NSSize(width: width, height: 160))
            window.layoutIfNeeded()
            let rects = buttons.map { $0.convert($0.bounds, to: frame) }
            let area = NSRect(x: 0, y: 0, width: frame.bounds.width, height: frame.header.frame.minY)
            guard buttons.allSatisfy({ !$0.isHidden && $0.bounds.width >= $0.intrinsicContentSize.width }),
                  rects.allSatisfy(area.contains), Set(rects.map(\.midY)).count == rows,
                  rects.indices.allSatisfy({ index in rects.dropFirst(index + 1).allSatisfy { !rects[index].intersects($0) } })
            else { throw Failure("Fit four legible, separate choices in \(rows) rows.") }
        }
        frame.focusChooser()
        guard window.firstResponder === buttons[0],
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                           isARepeat: false, keyCode: 125) else { throw Failure("Focus the first visible choice.") }
        buttons[0].keyDown(with: event)
        guard window.firstResponder === buttons[1] else { throw Failure("Move to the next row with the Down arrow.") }
        try activate(buttons[1])
        guard chosen == kinds[1] else { throw Failure("Open the selected frame type.") }

        for height in [48, 32] {
            window.setContentSize(NSSize(width: 72, height: height))
            window.layoutIfNeeded()
            let rect = compact.convert(compact.bounds, to: frame)
            guard let actions = find("Edit.Panel.FrameMenu", in: frame) else { throw Failure("Keep the frame actions reachable.") }
            let menu = actions.convert(actions.bounds, to: frame)
            guard window.firstResponder === compact, !compact.isHiddenOrHasHiddenAncestor,
                  frame.bounds.contains(rect), !rect.intersects(menu), rect.width >= 24, rect.height >= 18,
                  (height == 32 || rect.maxY <= frame.header.frame.minY) else {
                throw Failure("Keep the content menu visible, focused and clear of the frame actions at minimum size.")
            }
            guard let item = compact.itemArray.last, item.title == kinds.last?.title,
                  let action = item.action, NSApp.sendAction(action, to: item.target, from: item),
                  chosen == kinds.last else { throw Failure("Choose Tests through the compact native menu.") }
        }
        window.setContentSize(NSSize(width: 800, height: 150))
        window.layoutIfNeeded()
        guard window.firstResponder === buttons[0] else { throw Failure("Restore keyboard access as the frame grows.") }
    }

    private static func checkLegacySession(in app: Edit, directory: URL) throws {
        let space = UUID()
        let pane = UUID()
        let game = directory.appending(path: "Legacy.pdx")
        let legacy: [String: Any] = [
            "panel": ["dock": "right", "spaces": [
                ["id": space.uuidString, "name": "legacy", "lastPane": pane.uuidString,
                 "layout": ["pane": ["_0": ["id": pane.uuidString, "workingDirectory": directory.absoluteString,
                                             "pointSize": 15, "wrapsLines": false, "transcript": "Legacy output",
                                             "scrollbackOffset": 0]]]]
            ], "selectedSpace": space.uuidString, "nextSpaceNumber": 2, "mode": "Playdate", "playdateGame": game.absoluteString],
            "sizes": ["belowHeight": 205, "rightWidth": 318], "isVisible": true, "wasFocused": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let state = try JSONDecoder().decode(DocumentTerminalState.self, from: data)
        let document = app.makeDocument()
        defer { document.window.close() }
        document.restoreTerminal(state)
        let restored = try saved(.right, in: document)
        guard document.isPanelVisible(.right), !document.isPanelVisible(.below), document.playdateSession?.game == game,
              restored.spaces.count == 2, restored.spaces[0].id == space, restored.selectedSpace == restored.spaces[1].id,
              case .pane(let shell) = restored.spaces[0].layout, shell.id == pane, shell.workingDirectory == directory,
              shell.transcript.contains("Legacy output"), shell.pointSize == 15,
              case let .split(.down, _, .frame(_, first, _), .frame(_, second, _)) = restored.spaces[1].layout,
              first == .preview, second == .log else {
            throw Failure("Migrate an existing right-docked Playdate session, its selected game and its hidden terminal history.")
        }
    }

    private static func saved(_ dock: TerminalDock, in document: DocumentWindow) throws -> TerminalPanelState {
        guard let panel = document.sessionDocument().terminal?.panels.first(where: { $0.panel.dock == dock }) else {
            throw Failure("Find the persisted \(dock) panel.")
        }
        return panel.panel
    }

    private static func find(_ identifier: String, in root: NSView?) -> NSView? {
        guard let root else { return nil }
        if root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let match = find(identifier, in: child) { return match }
        }
        return nil
    }

    private static func header(_ dock: TerminalDock, in document: DocumentWindow) throws -> NSView {
        let window = document.window
        let host = dock == .right ? window.toolbar?.items.first(where: {
            $0.itemIdentifier == DocumentTitleBar.terminalItemIdentifier
        })?.view : find("Edit.Terminal.Dock", in: window.contentView)
        guard let header = find("Edit.Terminal.Header", in: host) else { throw Failure("Find the header in the \(dock) panel.") }
        return header
    }

    static func fill(_ kind: PanelFrameKind, in document: DocumentWindow) throws {
        guard let focused = document.window.firstResponder as? NSButton,
              let frame = PanelFrameView.containing(focused), frame.kind == .empty else {
            throw Failure("Focus the visible content chooser in the empty frame.")
        }
        try choose(kind, in: frame)
    }

    static func choose(_ kind: PanelFrameKind, in frame: NSView) throws {
        if let compact = find("Edit.Panel.ChooseMenu", in: frame) as? NSPopUpButton, !compact.isHiddenOrHasHiddenAncestor {
            guard let item = compact.item(withTitle: kind.title), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item) else { throw Failure("Choose \(kind.title) from the menu.") }
        } else {
            try press("Edit.Panel.Choose.\(kind.rawValue)", in: frame)
        }
    }

    static func press(_ identifier: String, in root: NSView) throws {
        guard let button = find(identifier, in: root) as? NSButton else { throw Failure("Find \(identifier).") }
        try activate(button)
    }

    static func openOverview(in host: NSView) throws -> PanelSpaceOverviewController {
        guard let button = find("Edit.Terminal.Spaces", in: host) as? NSButton,
              let panel = button.target as? TerminalPanel else { throw Failure("Find Show All Spaces.") }
        if panel.overviewForCheck == nil { try activate(button) }
        guard let overview = panel.overviewForCheck else { throw Failure("Show the overview for the chosen panel.") }
        return overview
    }

    static func createSpace(in host: NSView) throws {
        try press("Edit.Panel.NewSpace", in: openOverview(in: host).view)
    }

    static func select(_ index: Int, in host: NSView) throws {
        let overview = try openOverview(in: host)
        guard overview.spaces.indices.contains(index) else { throw Failure("Find space \(index + 1).") }
        try press("Edit.Panel.SpaceCard.\(overview.spaces[index].id.uuidString)", in: overview.view)
    }

    private static func checkSpaceManagement(in app: Edit) throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        document.togglePanel(.below)
        let host = try header(.below, in: document)
        try fill(.terminal, in: document)
        guard let shell = document.window.firstResponder as? LocalProcessTerminalView,
              let frame = PanelFrameView.containing(shell), let panel = frame.panel,
              let original = panel.snapshot().selectedSpace else { throw Failure("Open a terminal in the first space.") }
        shell.feed(text: "OverviewMarker")
        try createSpace(in: host)
        guard let second = panel.snapshot().selectedSpace else { throw Failure("Create a second space.") }
        let overview = try openOverview(in: host)
        guard overview.spaces.map(\.id) == [original, second],
              case let .frame(.terminal, _, lines, _) = overview.spaces[0].layout,
              lines.contains(where: { $0.contains("OverviewMarker") }),
              let firstCard = find("Edit.Panel.SpaceCard.\(original.uuidString)", in: overview.view),
              firstCard.accessibilityHelp()?.contains(frame.accessibilityLabel() ?? "Terminal") == true else {
            throw Failure("Describe the hidden shell in its own card.")
        }
        var response: NSApplication.ModalResponse = .alertFirstButtonReturn
        var confirmation = ""
        panel.confirmForCheck = { alert in
            confirmation = alert.messageText
            return response
        }
        func close(_ id: UUID) throws {
            try press("Edit.Panel.DeleteSpace.\(id.uuidString)", in: openOverview(in: host).view)
        }
        try close(original)
        guard confirmation == "Close Space 1?", panel.snapshot().spaces.count == 2,
              panel.snapshot().selectedSpace == second else { throw Failure("Cancel closing an unselected populated space.") }
        try select(0, in: host)
        guard document.window.firstResponder === shell else { throw Failure("Restore the same terminal after cancellation.") }
        try close(second)
        guard panel.snapshot().selectedSpace == original, panel.snapshot().spaces.count == 1 else {
            throw Failure("Close an empty background space while preserving the selected terminal.")
        }
        try select(0, in: host)

        func actionMenu() throws -> NSMenu {
            guard let button = find("Edit.Panel.FrameMenu", in: frame) as? NSButton, let menu = button.menu else {
                throw Failure("Open the frame action menu.")
            }
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu
        }
        func chooseType(_ kind: PanelFrameKind) throws {
            guard let type = try actionMenu().item(withTitle: "Frame Type")?.submenu?.item(withTitle: kind.title),
                  let action = type.action, NSApp.sendAction(action, to: type.target, from: type) else {
                throw Failure("Change a populated frame to \(kind.title).")
            }
        }
        try chooseType(.tests)
        guard confirmation == "Replace Terminal with Tests?", frame.body != nil, shell.window === document.window else {
            throw Failure("Preserve the terminal after cancelling a type change.")
        }
        response = .alertSecondButtonReturn
        try chooseType(.tests)
        guard frame.kind == .tests, panel.snapshot().spaces.first?.lastPane == frame.id, shell.window == nil else {
            throw Failure("Replace the terminal in place.")
        }
        guard let move = try actionMenu().item(withTitle: "Move to Space")?.submenu?.item(withTitle: "New Space"),
              let action = move.action, NSApp.sendAction(action, to: move.target, from: move),
              let moved = panel.snapshot().selectedSpace, moved != original, frame.window === document.window else {
            throw Failure("Move the same frame into a new space.")
        }
        try select(0, in: host)
        try close(moved)
        guard panel.snapshot().spaces.count == 1, panel.snapshot().selectedSpace == original,
              confirmation == "Close Space 2?" else { throw Failure("Confirm closing the exact background space.") }
    }

    private static func activate(_ control: NSControl) throws {
        guard let action = control.action, control.sendAction(action, to: control.target) else {
            throw Failure("Activate \(control.identifier?.rawValue ?? "control").")
        }
    }
}
