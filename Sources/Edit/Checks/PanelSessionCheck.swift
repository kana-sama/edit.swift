import AppKit
import SwiftTerm

@MainActor
enum PanelSessionCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ details: String) { errorDescription = "Panel spaces: " + details }
    }

    static func run(in app: Edit) async throws {
        try checkContentButtons()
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
        try press("Edit.Terminal.NewSpace", in: bottom)
        try fill(.preview, in: document)
        let game = first.appending(path: "First.pdx")
        document.playdateSession?.select(game)
        document.togglePanel(.right)
        let right = try header(.right, in: document)
        try fill(.log, in: document)
        try press("Edit.Terminal.NewSpace", in: right)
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
              choice.identifier?.rawValue == "Edit.Panel.Choose.terminal" else {
            throw Failure("Execute Split Frame Down from the selected bottom preview while the right log keeps its own space and layout.")
        }
        try fill(.log, in: document)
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
        let kinds: [PanelFrameKind] = [.terminal, .preview, .log]
        let buttons = try kinds.map { kind -> NSButton in
            guard let button = find("Edit.Panel.Choose.\(kind.rawValue)", in: frame) as? NSButton,
                  button.imagePosition == .imageOnly, button.image != nil, button.toolTip == kind.title,
                  button.accessibilityLabel() == kind.title, button.acceptsFirstResponder else {
                throw Failure("Show an accessible icon button for \(kind.title).")
            }
            return button
        }
        for size in [NSSize(width: 260, height: 120), NSSize(width: 69, height: 48)] {
            frame.setFrameSize(size)
            frame.needsLayout = true
            frame.layoutSubtreeIfNeeded()
            let area = NSRect(x: 0, y: 0, width: size.width, height: frame.header.frame.minY)
            let rects = buttons.map { $0.convert($0.bounds, to: frame) }
            let group = rects.reduce(NSRect.null) { $0.union($1) }
            guard area.contains(group), abs(group.midX - area.midX) < 0.5, abs(group.midY - area.midY) < 0.5,
                  rects.allSatisfy({ $0.width > 0 && $0.height > 0 }),
                  zip(rects, rects.dropFirst()).allSatisfy({ $0.0.maxX <= $0.1.minX }) else {
                throw Failure("Center the three separate choices below the header, including in narrow frames.")
            }
        }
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

    private static func fill(_ kind: PanelFrameKind, in document: DocumentWindow) throws {
        guard let focused = document.window.firstResponder as? NSButton,
              focused.identifier?.rawValue == "Edit.Panel.Choose.terminal",
              let frame = PanelFrameView.containing(focused), frame.kind == .empty else {
            throw Failure("Focus the first content button in the empty frame.")
        }
        try press("Edit.Panel.Choose.\(kind.rawValue)", in: frame)
    }

    private static func press(_ identifier: String, in root: NSView) throws {
        guard let button = find(identifier, in: root) as? NSButton else { throw Failure("Find \(identifier).") }
        try activate(button)
    }

    private static func select(_ index: Int, in header: NSView) throws {
        guard let picker = find("Edit.Terminal.Spaces", in: header) as? NSPopUpButton, picker.itemArray.indices.contains(index)
        else { throw Failure("Find space \(index) in the picker.") }
        picker.selectItem(at: index)
        try activate(picker)
    }

    private static func activate(_ control: NSControl) throws {
        guard let action = control.action, control.sendAction(action, to: control.target) else {
            throw Failure("Activate \(control.identifier?.rawValue ?? "control").")
        }
    }
}
