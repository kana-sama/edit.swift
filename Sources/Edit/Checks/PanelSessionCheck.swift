import AppKit
import Carbon
import SwiftTerm

@MainActor
enum PanelSessionCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ details: String) { errorDescription = "Panel spaces: " + details }
    }

    static func run(in app: Edit, captureOverview: (NSWindow) throws -> Void = { _ in }) async throws {
        try await checkSpaceStrip(in: app)
        try await PanelSpaceSwipeCheck.run(in: app)
        try PanelSpaceOverviewCheck.run()
        try await PanelSpaceZoomCheck.run()
        try await PanelPreviewFreshnessCheck.run(in: app)
        try await checkInlineOverview(in: app, capture: captureOverview)
        try checkContentButtons()
        try checkLeanFrame(in: app)
        try await checkSpaceManagement(in: app)
        try await checkFrameCloseShortcut(in: app)
        try checkSpaceCloseOrder(in: app)
        let root = FileManager.default.temporaryDirectory.appending(path: "panel-spaces-\(UUID())", directoryHint: .isDirectory)
        let first = root.appending(path: "First", directoryHint: .isDirectory)
        let second = root.appending(path: "Second", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for url in [first, second] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try checkLegacySession(in: app, directory: root)
        let document = app.makeDocument()
        defer { if app.documents.contains(where: { $0 === document }) { document.window.close() } }
        document.setFolder(first)

        document.togglePanel(.right)
        let host = try panelView(.right, in: document.window)
        try fill(.terminal, in: document)
        try createSpace(in: host)
        try fill(.preview, in: document)
        let game = first.appending(path: "First.pdx")
        document.playdateSession?.select(game)
        try checkPlaydateHeader(in: host, game: game)
        let control = ControlPanel(app: app)
        let window = document.window
        for activationKey in [kVK_Return, kVK_Space] {
            try select(0, in: host)
            guard let shell = window.firstResponder as? LocalProcessTerminalView,
                  let panel = PanelFrameView.containing(shell)?.panel,
                  let canvas = find("Edit.Panel.Canvas", in: host) as? PanelSpaceCanvas else {
                throw Failure("Focus the shell in this panel.")
            }
            let origin = window.frame.origin
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            window.showPanelControlFocusForCheck = true
            defer {
                window.orderOut(nil)
                window.setFrameOrigin(origin)
                window.showPanelControlFocusForCheck = false
            }
            guard window.isVisible, window.alphaValue == 0, window.ignoresMouseEvents else {
                throw Failure("Isolate the ordered overview fixture.")
            }
            try control.checkTerminalCommands(in: document, expected: true, executing: "panel.show-all-spaces")
            guard panel.overviewForCheck != nil, !canvas.isTransitioning,
                  let card = window.firstResponder as? NSButton, showsOverviewFocus(card) else {
                throw Failure("Open the focused panel from Command Mode immediately with its keyboard outline.")
            }
            try pressPanelKey(activationKey, in: window)
            guard window.firstResponder === shell, panel.overviewForCheck == nil, !canvas.isTransitioning else {
                throw Failure("Return to the same shell synchronously with Return or Space.")
            }
            if activationKey == kVK_Return {
                guard let header = window.documentHeader?.rightHeader,
                      let allSpaces = header.content as? NSButton else { throw Failure("Find the inspector's All spaces button.") }
                try activate(allSpaces)
                guard let pointerCard = window.firstResponder as? NSButton, !showsOverviewFocus(pointerCard),
                      canvas.isTransitioning != NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                    throw Failure("Open from All spaces with pointer motion and no keyboard outline.")
                }
                let deadline = ContinuousClock.now + .seconds(2)
                while canvas.isTransitioning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(8)) }
                window.displayIfNeeded()
                guard !canvas.isTransitioning, !showsOverviewFocus(pointerCard),
                      pointerCard.subviews.contains(where: { $0 is NSImageView && !$0.isHidden }) else {
                    throw Failure("Keep the selected checkmark and no focus outline when the pointer overview settles.")
                }
                try pressPanelKey(kVK_RightArrow, in: window)
                try pressPanelKey(kVK_LeftArrow, in: window)
                guard window.firstResponder === pointerCard, showsOverviewFocus(pointerCard) else {
                    throw Failure("Restore the outline through keyboard navigation after opening with the toolbar.")
                }
                try pressPanelKey(kVK_Space, in: window)
                guard window.firstResponder === shell, !canvas.isTransitioning else {
                    throw Failure("Open the keyboard target immediately after entering from the toolbar.")
                }
            }
        }
        let terminal = document.window.firstResponder as? LocalProcessTerminalView
        let toggle = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                      windowNumber: document.window.windowNumber, context: nil, characters: "`",
                                      charactersIgnoringModifiers: "`", isARepeat: false, keyCode: TerminalShortcuts.toggleKeyCode)
        guard let toggle, let terminal, document.handleTerminalKey(toggle), !document.isPanelVisible(.right),
              document.handleTerminalKey(toggle), document.window.firstResponder === terminal else {
            throw Failure("Return to the same shell when reopening the panel.")
        }
        try select(1, in: host)
        let before = try saved(.right, in: document)
        try control.checkTerminalCommands(in: document, expected: true, executing: "terminal.split-down")
        let after = try saved(.right, in: document)
        guard before.spaces.count == 2, after.selectedSpace == before.spaces[1].id,
              after.spaces[0] == before.spaces[0], case .split(.down, _, _, _) = after.spaces[1].layout,
              let choice = document.window.firstResponder as? NSButton,
              ["Edit.Panel.Choose.terminal", "Edit.Panel.ChooseMenu"].contains(choice.identifier?.rawValue ?? ""),
              !choice.isHiddenOrHasHiddenAncestor else {
            throw Failure("Execute Split Frame Down in the selected preview while the shell keeps its own space and layout.")
        }
        try fill(.tests, in: document)
        document.playdateSession?.device.onLog?("Building First.pdx")
        document.playdateSession?.device.onFrame?(Data(repeating: 0xAA, count: 12_000))
        let overview = try openOverview(in: host)
        guard case let .split(.down, fraction, .frame(.preview, title, lines, image), .frame(.tests, _, _, _)) = overview.spaces[1].layout,
              (0..<1).contains(fraction), title == game.lastPathComponent, image?.width == 400, lines.contains("Building First.pdx") else {
            throw Failure("Show the actual screen above its log in the space miniature.")
        }
        try select(1, in: host)
        let original = try saved(.right, in: document)
        document.togglePanel(.right)
        guard !document.isPanelVisible(.right), try saved(.right, in: document) == original else {
            throw Failure("Retain the selected space while its panel is hidden.")
        }

        document.setFolder(second)
        guard !document.isPanelVisible(.right), document.playdateSession == nil else { throw Failure("Start the new folder with its own panel.") }
        document.togglePanel(.right)
        try fill(.preview, in: document)
        try createSpace(in: panelView(.right, in: window))
        try fill(.terminal, in: document)
        let secondRight = try saved(.right, in: document)
        let store = SessionStore(url: root.appending(path: "session.json"))
        try store.write(.init(documents: [document.sessionDocument()], activeIndex: 0, lastWindow: nil))
        document.window.close()
        guard let session = try store.read() else { throw Failure("Read the saved window from disk.") }
        let reopened = app.makeDocument()
        defer { reopened.window.close() }
        await app.restore(session, reusing: reopened)
        guard reopened.isPanelVisible(.right), reopened.window.firstResponder is LocalProcessTerminalView,
              reopened.playdateSession?.game == nil, try saved(.right, in: reopened) == secondRight else {
            throw Failure("Reopen the active folder with its spaces and terminal focus.")
        }
        reopened.setFolder(first)
        guard !reopened.isPanelVisible(.right), reopened.playdateSession?.game == game,
              try saved(.right, in: reopened) == original else { throw Failure("Restore the previous folder's layout and game.") }
        reopened.togglePanel(.right)
        guard try saved(.right, in: reopened).selectedSpace == original.selectedSpace else {
            throw Failure("Reveal the saved split in the selected space.")
        }
    }

    private static func checkContentButtons() throws {
        let frame = PanelFrameView(id: UUID())
        let window = EditorDocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 150),
                                          styleMask: .borderless, backing: .buffered, defer: false)
        window.connectEditorBehavior()
        window.showPanelControlFocusForCheck = true
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = frame
        defer { window.close() }
        let kinds = PanelFrameKind.choices
        let buttons = try kinds.map { kind -> NSButton in
            guard let button = find("Edit.Panel.Choose.\(kind.rawValue)", in: frame) as? NSButton,
                  button.title == kind.title, button.image != nil, button.imagePosition == .imageAbove,
                  button.accessibilityLabel() == kind.title else {
                throw Failure("Label each content choice with its name and symbol.")
            }
            return button
        }
        guard let compact = find("Edit.Panel.ChooseMenu", in: frame) as? NSPopUpButton,
              let chooser = compact.superview as? PanelFrameChooser else {
            throw Failure("Provide a content menu when the buttons cannot fit.")
        }
        var chosen: PanelFrameKind?
        frame.onChoose = { chosen = $0 }
        for (width, height, rows) in [(800, 110, 1), (800, 200, 2), (310, 200, 2), (180, 280, 2), (130, 420, 4)] {
            window.setContentSize(NSSize(width: width, height: height))
            window.layoutIfNeeded()
            let rects = buttons.map { $0.convert($0.bounds, to: frame) }
            let area = NSRect(x: 0, y: 0, width: frame.bounds.width, height: frame.header.frame.minY)
            guard buttons.allSatisfy({ !$0.isHidden && $0.bounds.width >= $0.intrinsicContentSize.width &&
                $0.bounds.height >= $0.intrinsicContentSize.height && $0.title.replacingOccurrences(of: "\n", with: " ") == $0.accessibilityLabel() }),
                  rects.allSatisfy({ area.contains($0) && $0.size == rects[0].size }),
                  Set(rects.map(\.midY)).count == rows,
                  rects.indices.allSatisfy({ index in rects.dropFirst(index + 1).allSatisfy { !rects[index].intersects($0) } })
            else { throw Failure("Fit all content choices in \(rows) rows.") }
            let grid = rects.reduce(NSRect.null) { $0.union($1) }
            guard abs(grid.midX - area.midX) <= 1, abs(grid.midY - area.midY) <= 1 else {
                throw Failure("Center the content tiles in the available pane.")
            }
        }
        frame.focusChooser()
        guard window.firstResponder === buttons[0], chooser.focusRingForCheck == nil,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                           isARepeat: false, keyCode: 125) else { throw Failure("Focus the first visible choice.") }
        buttons[0].keyDown(with: event)
        guard window.firstResponder === buttons[1], chooser.focusRingForCheck != nil else {
            throw Failure("Move to the next row with the Down arrow and reveal the chooser's outline.")
        }
        try activate(buttons[1])
        guard chosen == kinds[1] else { throw Failure("Open the selected frame type.") }

        for (width, height) in [(72, 60), (72, 32), (150, 32), (400, 32)] {
            window.setContentSize(NSSize(width: width, height: height))
            window.layoutIfNeeded()
            let rect = compact.convert(compact.bounds, to: frame)
            let controls = frame.header.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
            let center = compact.convert(NSPoint(x: compact.bounds.midX, y: compact.bounds.midY), to: frame.superview)
            guard window.firstResponder === compact, !compact.isHiddenOrHasHiddenAncestor,
                  let ring = chooser.focusRingForCheck, ring.frame.contains(compact.frame), compact.focusRingType == .none,
                  controls.allSatisfy({ !rect.intersects($0.convert($0.bounds, to: frame)) }),
                  frame.hitTest(center) === compact, frame.bounds.contains(rect), rect.width >= 24, rect.height >= 18,
                  (height == 32 || rect.maxY <= frame.header.frame.minY) else {
                throw Failure("Keep the compact content menu clickable and clear of the header controls at \(width) × \(height).")
            }
            guard let item = compact.itemArray.last, item.title == kinds.last?.title,
                  let action = item.action, NSApp.sendAction(action, to: item.target, from: item),
                  chosen == kinds.last else { throw Failure("Choose the last frame type through the compact native menu.") }
        }
        window.setContentSize(NSSize(width: 800, height: 150))
        window.layoutIfNeeded()
        guard window.firstResponder === buttons[0] else { throw Failure("Restore keyboard access as the frame grows.") }
    }

    static func checkLeanFrame(in app: Edit) throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        document.togglePanel(.right)
        try fill(.leanInfoview, in: document)
        guard let info = document.window.firstResponder as? LeanInfoviewView,
              PanelFrameView.containing(info)?.panel?.hasVisibleLeanInfoview == true else {
            throw Failure("Choose a Lean Infoview in the inspector and focus its contents.")
        }
        let saved = document.sessionDocument().terminal
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.restoreTerminal(saved)
        guard let other = restored.window.firstResponder as? LeanInfoviewView else {
            throw Failure("Restore the Lean frame and its keyboard focus in the saved inspector.")
        }

        func field(_ key: String) -> NSTextField? { find("Edit.Lean." + key, in: info) as? NSTextField }
        func button(_ key: String) throws -> NSButton {
            guard let button = find("Edit.Lean." + key, in: info) as? NSButton else { throw Failure("Find the Lean control " + key) }
            return button
        }
        func title(_ key: String) throws -> String { try button(key + ".Title").title }
        let model = document.leanInfoview.model
        let position = LSPPosition(line: 7, character: 3)
        let localPosition = LSPPosition(line: 7, character: 1)
        let otherPosition = LSPPosition(line: 2, character: 0)
        guard let local = LeanMessage(.init(range: .init(start: localPosition, end: localPosition), severity: 3, message: "Nat")),
              let earlier = LeanMessage(.init(range: .init(start: otherPosition, end: otherPosition), severity: 1, message: "unknown identifier"))
        else { throw Failure("Construct Lean check and error messages.") }
        let goal = LeanGoal(name: "intro", hypotheses: [.init(names: ["x"], type: "Nat")], target: "x = x")
        model.sourceRevision = 1
        model.display(.result(fileName: "Proof.lean", position: position, goals: [goal], expectedType: .init(target: "Prop"), messages: [earlier, local]))
        guard field("Current.Title")?.stringValue == "Proof.lean:8:3",
              field("Current.Tactic.Goal.0")?.stringValue == "case intro\nx : Nat\n⊢ x = x",
              field("Current.Expected.Goal.0") == nil, field("Current.Messages.7.1.0.Body") == nil,
              find("Edit.Lean.Current.Tactic", in: info) == nil,
              find("Edit.Lean.Current.Title", in: other) == nil else {
            throw Failure("Show the current goals directly while leaving the secondary sections closed.")
        }
        let expected = try button("Current.Expected")
        let messages = try button("Current.Messages")
        let all = try button("AllMessages")
        guard expected.bezelStyle == .disclosure, expected.state == .off, messages.state == .off, all.state == .off,
              expected.accessibilityLabel() == "Expected type" else {
            throw Failure("Expose the secondary sections as named native disclosure buttons.")
        }
        expected.performClick(nil)
        messages.performClick(nil)
        guard field("Current.Expected.Goal.0")?.stringValue == "⊢ Prop",
              try title("Current.Messages.7.1.0") == "8:1", field("Current.Messages.7.1.0.Body")?.stringValue == "Nat" else {
            throw Failure("Show the expected type and local messages when their categories are opened.")
        }
        expected.performClick(nil)
        guard expected.state == .off, field("Current.Expected.Goal.0") == nil, field("Current.Tactic.Goal.0") != nil else {
            throw Failure("Collapse only the Expected type section and update its disclosure state.")
        }
        expected.performClick(nil)
        all.performClick(nil)
        guard expected.state == .on, field("Current.Expected.Goal.0") != nil, all.state == .on,
              try title("AllMessages.2.0.0") == "3:0",
              field("AllMessages.2.0.0.Body")?.stringValue == "unknown identifier" else {
            throw Failure("Expand all messages and show each source location as line and column.")
        }
        let message = try button("AllMessages.2.0.0")
        message.performClick(nil)
        guard message.state == .off, field("AllMessages.2.0.0.Body") == nil, field("AllMessages.7.1.1.Body") != nil else {
            throw Failure("Collapse one message with its native disclosure, preserving the other message.")
        }
        message.performClick(nil)
        var revealed: LeanMessage?
        model.onRevealMessage = { revealed = $0 }
        let jump = try button("AllMessages.2.0.0.Action.0")
        model.setLocationsCurrent(false)
        guard !jump.isEnabled else { throw Failure("Disable stale diagnostic locations.") }
        // An edit can leave the rendered proof and all diagnostic strings unchanged.
        model.sourceRevision = 2
        model.display(model.state)
        guard jump.isEnabled else { throw Failure("Refresh message targets even for an identical proof in a new revision.") }
        try activate(jump)
        guard revealed == earlier else { throw Failure("Navigate from the message to its reported source location.") }

        let gear = try button("Current.Action.2")
        guard let item = gear.menu?.item(withTitle: "Display target before assumptions"), let action = item.action,
              NSApp.sendAction(action, to: item.target, from: item), field("Current.Tactic.Goal.0")?.stringValue == "case intro\n⊢ x = x\nx : Nat",
              gear.menu?.item(withTitle: item.title)?.state == .on else { throw Failure("Change goal presentation from its settings gear.") }
        guard let frame = PanelFrameView.containing(info),
              let options = find("Edit.Panel.FrameMenu", in: frame.header) as? NSButton,
              let menu = options.menu else { throw Failure("Find the Lean frame actions.") }
        frame.header.menuNeedsUpdate(menu)
        let sizeCommands = ["Increase Text Size", "Decrease Text Size", "Reset Text Size"]
        guard menu.item(withTitle: "Pause Updating") != nil, sizeCommands.allSatisfy({ menu.item(withTitle: $0) == nil }),
              find("Edit.Lean.ZoomOut", in: frame.header) == nil, find("Edit.Lean.ZoomIn", in: frame.header) == nil else {
            throw Failure("Keep text-size controls out of the Infoview header and frame menu.")
        }
        let base = info.pointSize
        for (key, code, modifiers, offset): (String, UInt16, NSEvent.ModifierFlags, CGFloat) in [
            ("+", 24, [.command, .shift], 1), ("-", 27, .command, 0), ("-", 27, .command, -1), ("0", 29, .command, 0),
        ] {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: document.window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code), app.routeWindowEvent(event) == nil,
                  info.pointSize == base + offset, other.pointSize == base else {
                throw Failure("Route Command-\(key) to the focused Infoview frame.")
            }
        }

        try activate(button("Current.Action.0"))
        try activate(button("Current.Action.1"))
        model.display(.result(fileName: "Proof.lean", position: .init(line: 8, character: 0), goals: [], expectedType: nil, messages: []))
        guard field("Current.Title")?.stringValue == "Proof.lean:8:3 (paused)", field("Current.Tactic.Goal.0") != nil else {
            throw Failure("Keep the filename together with the paused proof position.")
        }
        try activate(button("Current.Action.1"))
        guard info.previewLines.starts(with: ["Proof.lean:9:0", "No goals", "Proof.lean:8:3 (pinned)"]),
              field("Current.Tactic.Count")?.stringValue == "No goals", field("Current.Tactic.Goal.0") == nil else {
            throw Failure("Resume at the current proof state.")
        }
        model.display(.result(fileName: "Proof.lean", position: position, goals: nil, expectedType: .init(target: "Prop"), messages: [local]))
        guard info.previewLines.starts(with: ["Proof.lean:8:3", "⊢ Prop"]),
              find("Edit.Lean.Current.Expected", in: info) == nil,
              try button("Current.Action.2").menu?.item(withTitle: "Display target before assumptions")?.state == .off else {
            throw Failure("Promote the expected type and keep its own display settings.")
        }
        let second = LeanMessage(.init(range: .init(start: position, end: position), severity: 2, message: "another message"))
        guard let second else { throw Failure("Construct a second message at the caret.") }
        model.display(.result(fileName: "Proof.lean", position: position, goals: nil, expectedType: nil, messages: [local, second]))
        guard info.previewLines.starts(with: ["Proof.lean:8:3", "Nat"]),
              field("Current.Messages.7.1.0.Body") == nil, field("Current.Messages.7.3.1.Body")?.stringValue == second.message else {
            throw Failure("Show the first local message directly and keep the remaining messages in their category.")
        }
        try activate(button("Current.Action.2"))
        guard revealed == local else { throw Failure("Navigate to the source of the promoted message.") }
        model.reset()
        guard !info.isPaused, field("Current")?.stringValue.contains("Open a Lean file") == true else {
            throw Failure("Clear proof data on document change.")
        }
        document.togglePanel(.right)
        guard !model.isPresented else { throw Failure("Release demand for Lean requests when the last frame is hidden.") }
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
              case .frame(_, .preview, _) = restored.spaces[1].layout else {
            throw Failure("Migrate an existing right-docked Playdate session, its selected game and its hidden terminal history.")
        }

        let preview = UUID(), log = UUID(), standalone = UUID()
        let combined = TerminalLayoutState.split(direction: .down, firstFraction: 0.6,
            first: .frame(id: preview, content: .preview, directory: nil),
            second: .frame(id: log, content: .legacyLog, directory: nil))
        let oldSpaces = [
            TerminalSpaceState(id: UUID(), name: "", layout: combined, lastPane: log),
            TerminalSpaceState(id: UUID(), name: "", layout: .frame(id: standalone, content: .legacyLog, directory: nil), lastPane: standalone),
        ]
        let old = TerminalPanelState(dock: .right, spaces: oldSpaces, selectedSpace: oldSpaces[0].id, nextSpaceNumber: 3)
        let previous = app.makeDocument()
        defer { previous.window.close() }
        previous.restoreTerminal(.init(panel: old, sizes: .init(), isVisible: true, wasFocused: true))
        let merged = try saved(.right, in: previous)
        guard merged.spaces.count == 2, merged.spaces[0].lastPane == preview,
              case .frame(preview, .preview, _) = merged.spaces[0].layout,
              case .frame(standalone, .preview, _) = merged.spaces[1].layout else {
            throw Failure("Merge the old log with its preview and upgrade a log-only space in place.")
        }
    }

    private static func saved(_ dock: TerminalDock, in document: DocumentWindow) throws -> TerminalPanelState {
        guard let panel = document.sessionDocument().terminal?.panels.first(where: { $0.panel.dock == dock }) else {
            throw Failure("Find the persisted \(dock) panel.")
        }
        return panel.panel
    }

    static func find(_ identifier: String, in root: NSView?) -> NSView? {
        guard let root else { return nil }
        if root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let match = find(identifier, in: child) { return match }
        }
        return nil
    }

    private static func checkSpaceLens(_ strip: PanelSpaceStrip, canvas: PanelSpaceCanvas) async throws {
        let tiles = strip.reorderTiles
        guard tiles.count == 2, canvas.beginSwipe() else { throw Failure("Prepare two diagrams for the lens.") }
        let first = tiles[0].button.frame, second = tiles[1].button.frame
        let center = (first.midX + second.midX) / 2
        let travel = canvas.slideDistance(spaceCount: 2)
        let width = Int(strip.bounds.width * 2), height = Int(strip.bounds.height * 2)
        func pixels() throws -> Data {
            strip.displayIfNeeded()
            guard let layer = strip.layer,
                  let image = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = image.data else { throw Failure("Read the space diagrams.") }
            image.scaleBy(x: 2, y: 2)
            layer.render(in: image)
            return Data(bytes: bytes, count: height * width * 4)
        }
        let resting = try pixels()
        canvas.updateSwipe(distance: -travel / 2)
        try await Task.sleep(for: .milliseconds(180))
        let held = try pixels()
        var rim = false, left = 0, right = 0, outside = 0
        for y in 0..<height {
            for x in Int(first.minX * 2)..<Int(second.maxX * 2) {
                let i = (y * width + x) * 4
                let distance = (CGFloat(x) + 0.5) / 2 - center
                if abs(y - height / 2) > 28, held[i + 3] > 10 { rim = true }
                let rgb = held[i...i + 2]
                guard rgb.max()! - rgb.min()! > 25 else { continue }
                if abs(distance) > first.width / 2 + 3.5 { outside += 1 }
                else if distance < 0 { left += 1 }
                else { right += 1 }
            }
        }
        guard rim, outside == 0, (left + right == 0 || (left > 50 && right > 50)),
              tiles[0].button.state == .on, tiles[1].button.state == .off else {
            throw Failure("Show both split fragments through the raised lens and keep the rest neutral.")
        }
        canvas.updateSwipe(distance: -travel / 4)
        guard try pixels() != held else { throw Failure("Follow the finger back toward the current space.") }
        canvas.updateSwipe(distance: -travel / 2)
        try await Task.sleep(for: .milliseconds(80))
        guard try pixels() == held else { throw Failure("Hold the same lens through a reversal and pause.") }
        canvas.endSwipe(commit: false)
        try await Task.sleep(for: .milliseconds(100))
        let returning = try pixels()
        guard returning != held, returning != resting else { throw Failure("Collapse the lens continuously on release.") }
    }

    private static func checkSpaceStrip(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -12_000, y: -12_000, width: 1080, height: 690), display: false)
        let id = UUID()
        let nested = TerminalLayoutState.split(direction: .right, firstFraction: 0.4,
            first: .frame(id: UUID(), content: .empty, directory: nil),
            second: .frame(id: UUID(), content: .empty, directory: nil))
        let layout = TerminalLayoutState.split(direction: .down, firstFraction: 0.36,
            first: .frame(id: id, content: .tests, directory: nil), second: nested)
        let first = TerminalSpaceState(id: UUID(), name: "", layout: layout, lastPane: id)
        let other = UUID()
        let next = TerminalSpaceState(id: UUID(), name: "", layout: .frame(id: other, content: .tests, directory: nil), lastPane: other)
        let state = TerminalPanelState(dock: .right, spaces: [first, next], selectedSpace: first.id, nextSpaceNumber: 3)
        document.restoreTerminal(.init(panel: state, sizes: .init(), isVisible: true, wasFocused: true))
        window.orderBack(nil)
        try resizeInspector(in: window, to: 390)
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive,
              let frame = window.focusedPanelFrame, let panel = frame.panel,
              let canvas = find("Edit.Panel.Canvas", in: panel.view) as? PanelSpaceCanvas,
              let strip = document.titleBar.rightHeader?.spaceStrip else { throw Failure("Prepare the isolated space strip.") }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func settle(checkFrame: () throws -> Void = {}) async throws {
            let end = ContinuousClock.now + .seconds(2)
            while canvas.isTransitioning {
                guard ContinuousClock.now < end else { throw Failure("Finish the inspector transition.") }
                try await Task.sleep(for: .milliseconds(8))
                try checkFrame()
            }
            window.layoutIfNeeded()
        }
        func clickSpace(_ number: Int) throws {
            guard let button = strip.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.toolTip == "Space \(number)" }),
                  button.visibleRect.contains(button.bounds.insetBy(dx: 5, dy: 3)) else {
                let buttons = strip.subviews.map { "\($0.toolTip ?? "?") \($0.frame) visible \($0.visibleRect)" }
                throw Failure("Expose diagram \(number) in \(strip.frame) with \(buttons).")
            }
            let rect = button.convert(button.bounds, to: nil)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            guard window.contentView?.superview?.hitTest(point) === button else { throw Failure("Hit diagram \(number) at \(point).") }
            try TerminalCheck.click(at: point, in: window)
        }
        let usesLens = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if usesLens {
            try await checkSpaceLens(strip, canvas: canvas)
            try await settle()
            guard !strip.showingLens, window.focusedPanelFrame === frame else {
                throw Failure("Restore selection and focus after cancelling the lens.")
            }
        }
        try clickSpace(2)
        guard !animated || canvas.stagedSwipeID == next.id && (canvas.swipeDestinationOffsetForCheck ?? 0) > 0,
              !usesLens || strip.showingLens, canvas.zoomPlaneForCheck == nil else {
            throw Failure("Slide the second live layout and its lens in the header.")
        }
        try await settle()
        guard window.focusedPanelFrame?.id == other else { throw Failure("Focus the space selected in the header.") }
        try clickSpace(1)
        try clickSpace(2)
        try await settle()
        guard window.focusedPanelFrame?.id == other else { throw Failure("Reverse a click without committing the staged space.") }
        func checkZoom(from tile: CGRect) throws {
            guard animated else {
                guard !canvas.isTransitioning else { throw Failure("Open immediately with Reduce Motion.") }
                return
            }
            guard canvas.zoomPlaneForCheck?.animation(forKey: "spaceZoom") != nil, canvas.stagedSwipeID == nil,
                  let outline = canvas.zoomOutlineForCheck?.animation(forKey: "spaceZoom") as? CAAnimationGroup,
                  let start = (outline.animations?.first as? CABasicAnimation)?.fromValue as? CGPoint,
                  hypot(start.x - tile.midX, start.y - tile.midY) < 1 else {
                throw Failure("Expand the corresponding overview tile from its on-screen position on a header click.")
            }
        }
        for (number, space) in [(2, next), (1, first)] {
            panel.showAllSpacesFromKeyboard()
            guard let tile = canvas.overview?.thumbnailRect(for: space.id, in: canvas) else { throw Failure("Find the overview tile.") }
            try clickSpace(number)
            try checkZoom(from: tile)
            try await settle()
            guard canvas.overview == nil, window.focusedPanelFrame?.id == space.lastPane else {
                throw Failure("Focus the space chosen in the header after its overview zoom.")
            }
        }
        let start = frame.convert(frame.bounds, to: canvas)
        try press("Edit.Panel.FrameExpand", in: frame.header)
        let expanded = panel.snapshot(.layout)
        guard expanded.spaces.count == 3, expanded.spaces[1].id == expanded.selectedSpace,
              expanded.spaces[0].layout == nested, window.focusedPanelFrame === frame,
              strip.subviews.filter({ $0.identifier?.rawValue == "Edit.Inspector.Space" }).count == 3 else {
            throw Failure("Insert the expanded frame beside its original space.")
        }
        func checkSlide(returning: Bool) throws {
            guard animated else { return }
            let direction: CGFloat = returning ? -1 : 1
            guard let layers = canvas.frameSlide?.view.layer?.sublayers,
                  let actor = layers.first(where: { $0.name == id.uuidString }),
                  let path = actor.animation(forKey: "position") as? CAKeyframeAnimation,
                  let positions = path.values as? [CGPoint], positions.allSatisfy({ $0.x == start.midX }),
                  actor.affineTransform().isIdentity else { throw Failure("Keep a full-width frame horizontally fixed at native scale.") }
            guard let resize = actor.animation(forKey: "bounds") as? CAKeyframeAnimation,
                  let sizes = resize.values as? [CGRect], sizes.count > 2, sizes.allSatisfy({ $0.width == start.width }),
                  let pan = layers.first?.animation(forKey: "position") as? CAKeyframeAnimation,
                  let offsets = pan.values as? [CGPoint], offsets.count == sizes.count, pan.duration == resize.duration,
                  sizes.indices.dropFirst().allSatisfy({ i in
                      (sizes[i].height - sizes[i - 1].height) * direction > 0 &&
                      (offsets[i - 1].x - offsets[i].x) * direction > 0
                  }) else { throw Failure("Resize the frame and slide the spaces together throughout the transition.") }
        }
        try checkSlide(returning: false)
        try await settle()
        try press("Edit.Panel.FrameExpand", in: frame.header)
        try checkSlide(returning: true)
        panel.finishClickTransition()
        guard !canvas.isTransitioning, panel.snapshot(.layout).spaces.first?.layout == layout,
              window.focusedPanelFrame === frame else { throw Failure("Finish the return with the original focus and proportions.") }
        try press("Edit.Panel.FrameClose", in: frame.header)
        guard !animated || canvas.frameSlide != nil, panel.snapshot(.layout).spaces.first?.layout == nested else {
            throw Failure("Close locally and reflow the nested sibling.")
        }
        try await settle()
        try clickSpace(2)
        try await settle()
        guard let last = window.focusedPanelFrame, last.id == other,
              let survivor = strip.subviews.first(where: { $0.toolTip == "Space 1" }),
              let plus = find("Edit.Inspector.NewSpace", in: strip) else { throw Failure("Select the remaining Tests space.") }
        let originalX = survivor.frame.midX
        let rowCenter = (originalX + plus.frame.midX) / 2
        try press("Edit.Panel.FrameClose", in: last.header)
        guard panel.snapshot(.layout).selectedSpace == first.id, !animated || canvas.frameSlide != nil else {
            throw Failure("Slide back to the previous space when closing the only frame.")
        }
        var sawMotion = false
        try await settle {
            guard animated, let layers = strip.layer?.presentation()?.sublayers,
                  let border = survivor.layer?.presentation()?.frame, let add = plus.layer?.presentation()?.frame,
                  let outline = layers.first(where: { $0.zPosition == 2 })?.frame else { return }
            let split = layers.filter { $0.zPosition == 1 }.reduce(CGRect.null) { $0.union($1.frame) }
            guard !split.isNull, split.midX > originalX + 1, split.midX < survivor.frame.midX - 1 else { return }
            sawMotion = true
            guard abs(border.midX - split.midX) < 0.5, abs(outline.midX - split.midX) < 0.5,
                  abs((border.midX + add.midX) / 2 - rowCenter) < 0.5 else {
                throw Failure("Keep both outlines on the surviving split and recenter the plus with it during close.")
            }
        }
        guard !animated || sawMotion else { throw Failure("Observe the strip while the space closes.") }
        for count in 2...3 {
            guard let plus = find("Edit.Inspector.NewSpace", in: strip),
                  let last = strip.subviews.first(where: { $0.toolTip == "Space \(count - 1)" }),
                  plus.frame.size == last.frame.size, plus.frame.minX == last.frame.maxX else {
                throw Failure("Keep a matching plus tile immediately after the last diagram.")
            }
            let point = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
            guard window.contentView?.superview?.hitTest(point) === plus else { throw Failure("Hit the plus tile.") }
            let plusX = plus.frame.midX
            let before = panel.snapshot(.layout)
            try TerminalCheck.click(at: point, in: window)
            let staged = canvas.stagedSwipeID
            guard let incoming = strip.subviews.first(where: { $0.toolTip == "Space \(count)" }) as? NSButton,
                  incoming.state == .on, (plus as? NSButton)?.state == .off, plus.frame.minX == incoming.frame.maxX,
                  !animated || (staged != nil && staged != strip.newSpaceID && (canvas.swipeDestinationOffsetForCheck ?? 0) > 0
                                && panel.snapshot(.layout) == before) else {
                throw Failure("Stage the actual new diagram before committing the space, keeping the plus separate.")
            }
            var opening = false
            try await settle {
                guard let add = plus.layer?.presentation()?.frame, add.midX > plusX + 1, add.midX < plus.frame.midX - 1,
                      let new = incoming.layer?.presentation()?.frame, let layers = strip.layer?.presentation()?.sublayers,
                      let active = layers.first(where: { $0.zPosition == 2 })?.frame else { return }
                opening = true
                guard new.width < incoming.frame.width, abs(active.midX - new.midX) < 0.5, active.maxX < add.minX else {
                    throw Failure("Unfold the new diagram with its outline while the plus moves to the right.")
                }
            }
            let saved = panel.snapshot(.layout)
            guard !animated || (opening && saved.selectedSpace == staged), incoming.superview === strip, plus.superview === strip,
                  saved.spaces.count == count, saved.selectedSpace == saved.spaces.last?.id,
                  let chooser = window.focusedPanelFrame, chooser.kind == .empty, chooser.id == saved.spaces.last?.lastPane
            else { throw Failure("Append and focus a fresh empty space even when the previous one is empty.") }
        }
        if animated {
            let before = panel.snapshot(.layout)
            let originalPlus = plus.frame
            let point = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
            try TerminalCheck.click(at: point, in: window)
            try clickSpace(3)
            try await settle()
            guard panel.snapshot(.layout) == before, plus.frame == originalPlus,
                  !strip.subviews.contains(where: { $0.toolTip == "Space 4" }) else {
                throw Failure("Reverse creation without saving a space or leaving a temporary diagram in the header.")
            }
        }
        try checkReordering(in: document, panel: panel, app: app)
        guard let tile = canvas.overview?.newTileRect(in: canvas) else { throw Failure("Find the overview plus after reordering.") }
        try TerminalCheck.click(at: plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil), in: window)
        try checkZoom(from: tile)
        try await settle()
        guard panel.snapshot(.layout).spaces.count == 4, window.focusedPanelFrame?.kind == .empty else {
            throw Failure("Open one new space from the header plus while the overview is open.")
        }
    }

    private static func checkReordering(in document: DocumentWindow, panel: TerminalPanel, app: Edit) throws {
        let window = document.window
        let strip = panel.spaceStrip
        let before = panel.snapshot(.layout)
        let ids = before.spaces.map(\.id)
        let focus = window.firstResponder
        func drag(_ tiles: [PanelSpaceReorder.Tile], from: Int, to: Int, cancel: Bool = false) throws {
            guard tiles.count == 3, let host = tiles[from].button.superview else { throw Failure("Find all three spaces.") }
            func mouse(_ type: NSEvent.EventType, _ index: Int) throws -> NSEvent {
                let point = host.convert(tiles[index].center, to: nil)
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1) else { throw Failure("Create a space drag event.") }
                return event
            }
            let down = try mouse(.leftMouseDown, from)
            let dragged = try mouse(.leftMouseDragged, to)
            let up = try mouse(.leftMouseUp, to)
            guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)),
                  window.contentView?.superview?.hitTest(down.locationInWindow) === tiles[from].button else {
                throw Failure("Hit the dragged space at its center.")
            }
            let original = panel.snapshot(.layout)
            var previewed = false
            let sample: @MainActor () -> Void = {
                let tile = tiles[from]
                let destination = tiles[to].center
                let neighbor = tiles[from + (from < to ? 1 : -1)]
                let live = tile.button.layer?.presentation()?.frame ?? .zero
                previewed = tile.layers.allSatisfy { layer in
                    let point = tile.center.applying(layer.affineTransform())
                    return hypot(point.x - destination.x, point.y - destination.y) < 1
                } && hypot(live.midX - destination.x, live.midY - destination.y) < 1 &&
                    neighbor.button.layer?.affineTransform().isIdentity == false && panel.snapshot(.layout) == original
                NSApp.postEvent(cancel ? escape : up, atStart: true)
            }
            let timer = Timer(timeInterval: 0.08, repeats: false) { _ in
                MainActor.assumeIsolated { sample() }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            NSApp.postEvent(dragged, atStart: true)
            window.sendEvent(down)
            timer.invalidate()
            guard previewed else { throw Failure("Lift the whole diagram before committing the new order.") }
        }
        try drag(strip.reorderTiles, from: 0, to: 2)
        let order = [ids[1], ids[2], ids[0]]
        guard panel.snapshot(.layout).spaces.map(\.id) == order, window.firstResponder === focus,
              strip.reorderTiles.last?.button.toolTip == "Space 3" else {
            throw Failure("Move a background diagram past the selection without opening it.")
        }
        panel.showAllSpacesFromKeyboard()
        window.layoutIfNeeded()
        guard let gallery = panel.overviewForCheck, gallery.spaces.map(\.id) == order else {
            throw Failure("Open the overview in header order.")
        }
        let card = window.firstResponder
        try drag(gallery.reorderTiles, from: 1, to: 2, cancel: true)
        guard gallery.spaces.map(\.id) == order, panel.overviewForCheck === gallery else {
            throw Failure("Escape cancels the reorder and keeps the overview open.")
        }
        try drag(gallery.reorderTiles, from: 1, to: 2)
        let final = [ids[1], ids[0], ids[2]]
        guard strip.reorderTiles.map(\.id) == final, gallery.spaces.map(\.id) == final, window.firstResponder === card,
              panel.snapshot(.layout).selectedSpace == before.selectedSpace, panel.snapshot(.layout).spaceRecency == before.spaceRecency,
              let session = document.sessionDocument().terminal else {
            throw Failure("Keep both orders, selection, focus and visit history after a move across rows.")
        }
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.restoreTerminal(session)
        guard try saved(.right, in: restored).spaces.map(\.id) == final else { throw Failure("Restore the reordered spaces.") }
    }

    static func resizeInspector(in window: NSWindow, to width: CGFloat) throws {
        guard let host = window.contentViewController as? NSSplitViewController,
              let inspector = host.splitViewItems.firstIndex(where: { $0.behavior == .inspector }), inspector > 0 else {
            throw Failure("Find the inspector divider.")
        }
        let split = host.splitView
        split.setPosition(split.bounds.maxX - split.dividerThickness - width, ofDividerAt: inspector - 1)
        window.layoutIfNeeded()
    }

    static func panelView(_ dock: TerminalDock, in window: NSWindow) throws -> NSView {
        let inspector = (window.contentViewController as? NSSplitViewController)?.splitViewItems.first { $0.behavior == .inspector }
        let host = inspector?.viewController.view
        guard let panel = find("Edit.Terminal.Panel", in: host) else { throw Failure("Find the visible \(dock) panel.") }
        return panel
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

    private static func frame(in host: NSView) throws -> PanelFrameView {
        if let focused = PanelFrameView.containing(host.window?.firstResponder), focused.isDescendant(of: host) { return focused }
        guard let frame = find("Edit.Panel.Frame", in: host) as? PanelFrameView else { throw Failure("Find a panel frame.") }
        return frame
    }

    private static func checkPlaydateHeader(in host: NSView, game: URL) throws {
        let frame = try frame(in: host)
        host.window?.layoutIfNeeded()
        guard frame.kind == .preview, frame.accessibilityLabel() == game.lastPathComponent,
              frame.header.toolTip?.contains(game.path) == true,
              let browse = find("Edit.Playdate.ChooseGame", in: frame.header) as? NSButton,
              !browse.isHiddenOrHasHiddenAncestor, browse.image != nil, browse.action != nil,
              let options = find("Edit.Panel.FrameMenu", in: frame.header) as? NSButton,
              let menu = options.menu else {
            throw Failure("Show the selected game path and folder button in the Playdate frame header.")
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        let original = PlaydatePreviewView.integerScaling
        let savedSetting = UserDefaults.standard.object(forKey: PlaydatePreviewView.scalingPreference)
        defer {
            PlaydatePreviewView.integerScaling = original
            if savedSetting == nil { UserDefaults.standard.removeObject(forKey: PlaydatePreviewView.scalingPreference) }
        }
        guard menu.item(withTitle: "Choose Game…")?.action == browse.action else {
            throw Failure("Keep the game chooser available in the title menu.")
        }
        guard let scaling = menu.item(withTitle: "Integer Scaling"), scaling.state == (original ? .on : .off),
              let action = scaling.action, NSApp.sendAction(action, to: scaling.target, from: scaling),
              PlaydatePreviewView.integerScaling != original else {
            throw Failure("Toggle global LCD scaling directly from the frame actions.")
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        guard menu.item(withTitle: "Integer Scaling")?.state == (original ? .off : .on) else {
            throw Failure("Reflect the selected LCD scaling when reopening the frame menu.")
        }
    }

    static func frameAction(_ title: String, in host: NSView) throws {
        let frame = try frame(in: host)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: frame.header.convert(.zero, to: nil),
                                             modifierFlags: [], timestamp: 0, windowNumber: host.window?.windowNumber ?? 0,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let menu = frame.header.menu(for: event) else { throw Failure("Find the contextual frame actions.") }
        menu.delegate?.menuNeedsUpdate?(menu)
        guard let item = menuCommand(title, in: menu), let action = item.action,
              NSApp.sendAction(action, to: item.target, from: item) else { throw Failure("Perform \(title) from the frame menu.") }
    }

    static func menuCommand(_ title: String, in menu: NSMenu) -> NSMenuItem? {
        if let item = menu.item(withTitle: title) { return item }
        return menu.items.lazy.compactMap(\.submenu).first { $0.presentationStyle == .palette }?.item(withTitle: title)
    }

    static func openOverview(in host: NSView) throws -> PanelSpaceOverviewController {
        guard let panel = try frame(in: host).panel else { throw Failure("Find the panel containing the frame.") }
        if panel.overviewForCheck == nil { try frameAction("Show All Spaces", in: host) }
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

    private static func checkInlineOverview(in app: Edit, capture: (NSWindow) throws -> Void) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 820, height: 530))
        document.editor.string = "const std = @import(\"std\");\n\npub fn main() void {\n    std.debug.print(\"Hello, Playdate!\\n\", .{});\n}\n"
        document.togglePanel(.right)
        let host = try panelView(.right, in: document.window)
        try fill(.terminal, in: document)
        guard let terminal = window.firstResponder as? LocalProcessTerminalView,
              let panel = PanelFrameView.containing(terminal)?.panel,
              let canvas = find("Edit.Panel.Canvas", in: panel.view) as? PanelSpaceCanvas,
              let original = panel.snapshot().selectedSpace else { throw Failure("Find the panel canvas.") }
        try frameAction("Split Right", in: host)
        try fill(.preview, in: document)
        window.layoutIfNeeded()
        // The fixture window is unordered. Let SwiftTerm publish frames exactly as it does in a visible window.
        terminal.suspendsRenderingWhenNotVisible = false
        let directory = FileManager.default.temporaryDirectory.path
        terminal.startProcess(executable: "/bin/sh",
            args: ["-c", "printf '\\033[2J\\033[H$ zig build test\\n\\033[48;2;210;32;164m  8 tests passed  \\033[0m\\n'; exec /bin/cat"],
            environment: ["HOME=\(directory)", "TERM=xterm-256color", "PATH=/usr/bin:/bin"], currentDirectory: directory)
        document.playdateSession?.device.onLog?("Build complete.\nReady for device.")
        let outputDeadline = ContinuousClock.now + .seconds(5)
        func showsStatus(_ bitmap: NSBitmapImageRep, width: Int) -> Bool {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                var samples = 0
                for x in stride(from: 0, to: width, by: 4) {
                    if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.redComponent > 0.65,
                       c.blueComponent > 0.45, c.greenComponent < 0.32 {
                        samples += 1
                        if samples >= 13 { return true }
                    }
                }
            }
            return false
        }
        while true {
            if terminal.terminalStateSnapshot().visibleRows.contains(where: { $0.text.hasPrefix("  8 tests passed") }),
               let probe = terminal.bitmapImageRepForCachingDisplay(in: terminal.visibleRect) {
                terminal.cacheDisplay(in: terminal.visibleRect, to: probe)
                if showsStatus(probe, width: probe.pixelsWide) { break }
            }
            guard ContinuousClock.now < outputDeadline else { throw Failure("Wait for the visible shell status before capturing its space.") }
            try await Task.sleep(for: .milliseconds(16))
        }
        try createSpace(in: host)
        try fill(.preview, in: document)
        var screen = Data(count: 12_000)
        for y in 0..<240 {
            for byte in 0..<50 {
                screen[y * 50 + byte] = ((byte / 3) + (y / 24)).isMultiple(of: 2) ? 0 : 255
            }
        }
        document.playdateSession?.device.onFrame?(screen)
        // Pinch inward from the live panel and stop before crossing the commit threshold.
        window.layoutIfNeeded()
        let center = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        canvas.magnify(state: .began, amount: 0, at: center)
        canvas.magnify(state: .changed, amount: -0.12, at: center)
        guard let overview = panel.overviewForCheck, overview.view.isDescendant(of: canvas),
              overview.view.window === window, overview.view.frame == canvas.bounds,
              overview.spaces.contains(where: { $0.id == original }),
              let current = panel.snapshot().selectedSpace else { throw Failure("Present both space previews inside the active panel.") }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard let zoom = canvas.zoomFrameForCheck, let target = overview.thumbnailRect(for: current, in: canvas),
                  zoom.width > target.width, zoom.width < canvas.bounds.width,
                  abs(zoom.width / zoom.height - canvas.bounds.width / canvas.bounds.height) < 0.01 else {
                throw Failure("Follow the pinch partway to the selected thumbnail with the panel aspect.")
            }
            guard let outline = canvas.zoomOutlineForCheck, let color = outline.borderColor, color.alpha > 0,
                  abs(outline.frame.minX - zoom.minX) < 0.01, abs(outline.frame.maxX - zoom.maxX) < 0.01,
                  abs(outline.frame.minY - zoom.minY) < 0.01, abs(outline.frame.maxY - zoom.maxY) < 0.01,
                  outline.borderWidth == PanelFrameBorder.width else {
                throw Failure("Keep the one-point outline around the shrinking space.")
            }
        }
        canvas.magnify(state: .cancelled, amount: -0.12, at: center)
        guard panel.overviewForCheck == nil, panel.snapshot().selectedSpace == current, canvas.zoomOutlineForCheck == nil
        else { throw Failure("Cancel a partial pinch and return to the live frame divider.") }
        canvas.magnify(state: .began, amount: 0, at: center)
        canvas.magnify(state: .changed, amount: -0.38, at: center)
        canvas.magnify(state: .ended, amount: -0.38, at: center)
        guard let shown = panel.overviewForCheck, let tile = shown.thumbnailRect(for: original, in: canvas),
              !shown.view.isHiddenOrHasHiddenAncestor, !window.isVisible else { throw Failure("Commit an inward pinch in place.") }
        let captureDeadline = ContinuousClock.now + .seconds(5)
        while true {
            if let bitmap = shown.spaces.first(where: { $0.id == original })?.snapshot?.representations.first as? NSBitmapImageRep,
               showsStatus(bitmap, width: bitmap.pixelsWide / 2),
               shown.spaces.first(where: { $0.id == current })?.snapshot != nil { break }
            guard ContinuousClock.now < captureDeadline else {
                throw Failure("Show the shell's visible colored status in the captured layout.")
            }
            try await Task.sleep(for: .milliseconds(32))
        }
        let currentID = current.uuidString
        window.showPanelControlFocusForCheck = true
        guard let card = find("Edit.Panel.SpaceCard." + currentID, in: shown.view) as? NSButton,
              let close = find("Edit.Panel.DeleteSpace." + currentID, in: shown.view) as? NSButton,
              window.firstResponder === card, !showsOverviewFocus(card), !close.isHidden else {
            throw Failure("Show the close button and no focus outline after an inward pinch.")
        }
        try pressPanelKey(kVK_LeftArrow, in: window)
        try pressPanelKey(kVK_RightArrow, in: window)
        guard window.firstResponder === card, showsOverviewFocus(card) else {
            throw Failure("Reveal the overview outline with the arrows after an inward pinch.")
        }
        func pixel(in view: NSView, at point: NSPoint) throws -> NSColor {
            let rect = shown.view.convert(NSRect(origin: point, size: NSSize(width: 1, height: 1)), from: view)
            guard let bitmap = shown.view.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure("Capture the overview.") }
            shown.view.cacheDisplay(in: rect, to: bitmap)
            guard let color = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else { throw Failure("Read the overview pixel.") }
            return color
        }
        let covered = try pixel(in: card, at: NSPoint(x: 9, y: 1))
        let buttonFill = try pixel(in: close, at: NSPoint(x: 8, y: 5))
        let outline = try pixel(in: card, at: NSPoint(x: card.bounds.midX, y: 2))
        guard abs(covered.redComponent - buttonFill.redComponent) < 0.06,
              abs(covered.greenComponent - buttonFill.greenComponent) < 0.06,
              abs(covered.blueComponent - buttonFill.blueComponent) < 0.06,
              abs(outline.redComponent - covered.redComponent) + abs(outline.greenComponent - covered.greenComponent)
                  + abs(outline.blueComponent - covered.blueComponent) > 0.2 else {
            throw Failure("Cover the visible focus outline with the close button's opaque fill.")
        }
        try capture(window)
        let point = NSPoint(x: tile.midX, y: tile.midY)
        canvas.magnify(state: .began, amount: 0, at: point)
        canvas.magnify(state: .changed, amount: 0.4, at: point)
        canvas.magnify(state: .ended, amount: 0.4, at: point)
        guard panel.overviewForCheck == nil, panel.snapshot().selectedSpace == original,
              terminal.window === window, !terminal.isHiddenOrHasHiddenAncestor else {
            throw Failure("Open the space beneath an outward pinch and restore its running layout.")
        }
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        guard window.alphaValue == 0, window.ignoresMouseEvents, window.isVisible else {
            throw Failure("Isolate the ordered panel animation.")
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            canvas.magnify(state: .began, amount: 0, at: center)
            canvas.magnify(state: .changed, amount: -0.18, at: center)
            window.displayIfNeeded()
            try checkPaintedZoomOutline(in: canvas)
            canvas.magnify(state: .cancelled, amount: -0.18, at: center)
            let returnDeadline = ContinuousClock.now + .seconds(2)
            while canvas.isTransitioning && ContinuousClock.now < returnDeadline {
                try await Task.sleep(for: .milliseconds(16))
            }
            guard panel.overviewForCheck == nil, !canvas.isTransitioning else {
                throw Failure("Return to the live panel after checking the held pinch.")
            }
        }
        let gallery = try openOverview(in: host)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           !canvas.isTransitioning { throw Failure("Animate from the live panel on click.") }
        // Select another space before the opening animation finishes.
        try press("Edit.Panel.SpaceCard.\(current.uuidString)", in: gallery.view)
        let deadline = ContinuousClock.now + .seconds(2)
        while canvas.isTransitioning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(16))
        }
        guard panel.snapshot().selectedSpace == current, canvas.subviews.count == 1,
              canvas.subviews.first?.isHidden == false else { throw Failure("Finish an interrupted zoom on the chosen space.") }
        _ = try openOverview(in: host)
        document.togglePanel(.right)
        guard window.firstResponder === document.editor else { throw Failure("Return typing to the editor when hiding the overview.") }
    }

    static func checkPaintedZoomOutline(in canvas: PanelSpaceCanvas) throws {
        guard let outline = canvas.zoomOutlineForCheck, let zoom = canvas.zoomFrameForCheck,
              let host = sequence(first: canvas as NSView, next: \.superview).first(where: { $0.layer != nil }),
              let compositor = host.layer else { throw Failure("Locate the actual panel compositor during a held pinch.") }
        let width = PanelFrameBorder.width
        let bands: [(String, CGRect)] = [
            ("top", NSRect(x: zoom.midX - 4, y: zoom.maxY - width, width: 8, height: width)),
            ("bottom", NSRect(x: zoom.midX - 4, y: zoom.minY, width: 8, height: width)),
            ("left", NSRect(x: zoom.minX, y: zoom.midY - 4, width: width, height: 8)),
            ("right", NSRect(x: zoom.maxX - width, y: zoom.midY - 4, width: width, height: 8)),
        ]
        func pixels(in rect: CGRect) throws -> [UInt8] {
            let band = host.convert(rect, from: canvas)
            guard let bitmap = CGContext(data: nil, width: Int(band.width * 2), height: Int(band.height * 2),
                                         bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else {
                throw Failure("Sample the composed pixels along the zooming space.")
            }
            bitmap.scaleBy(x: 2, y: 2)
            bitmap.translateBy(x: -band.minX, y: -band.minY)
            compositor.render(in: bitmap)
            return Array(UnsafeBufferPointer(start: data, count: bitmap.height * bitmap.bytesPerRow))
        }
        let visible = try bands.map { try pixels(in: $0.1) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.isHidden = true
        defer {
            outline.isHidden = false
            CATransaction.commit()
        }
        var expectedAlpha: CGFloat = 0
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
            expectedAlpha = PanelFrameBorder.restingDividerColor.cgColor.alpha
        }
        // A line crossing the backing pixel grid can share its coverage across rows.
        let minimum = Int((expectedAlpha * 255 * 0.67).rounded())
        for ((side, band), withOutline) in zip(bands, visible) {
            let exposed = try pixels(in: band)
            let strongestPixel = zip(withOutline, exposed).map { abs(Int($0) - Int($1)) }.max() ?? 0
            guard strongestPixel >= minimum, minimum > 0 else {
                throw Failure("Paint the \(side) side of the held zoom. Pixel difference \(strongestPixel), expected at least \(minimum).")
            }
        }
    }

    private static func checkSpaceManagement(in app: Edit) async throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        document.togglePanel(.right)
        let host = try panelView(.right, in: document.window)
        try fill(.terminal, in: document)
        guard let shell = document.window.firstResponder as? LocalProcessTerminalView,
              let frame = PanelFrameView.containing(shell), let panel = frame.panel,
              let original = panel.snapshot().selectedSpace else { throw Failure("Open a terminal in the first space.") }
        shell.startProcess(executable: "/bin/sh", args: ["-c", "/bin/sleep 20 & /bin/cat; wait"])
        try await TerminalCheck.waitFor("start foreground and background jobs in the first terminal") {
            TerminalForegroundProcess.runningPrograms(shellPID: shell.process.shellPid, shellName: "sh").sorted() == ["cat", "sleep"]
        }
        shell.feed(text: "OverviewMarker")
        try createSpace(in: host)
        try fill(.terminal, in: document)
        guard let second = panel.snapshot().selectedSpace, let idle = document.window.firstResponder as? LocalProcessTerminalView else {
            throw Failure("Create a second space with an idle shell.")
        }
        idle.startProcess(executable: "/bin/sh", args: ["-c", "printf 'Ready\\n'; read line"])
        try await TerminalCheck.waitFor("start an idle shell") {
            idle.terminalStateSnapshot().visibleRows.contains { $0.text.hasPrefix("Ready") }
        }
        let overview = try openOverview(in: host)
        guard overview.spaces.map(\.id) == [original, second],
              case let .frame(.terminal, _, lines, _) = overview.spaces[0].layout,
              lines.contains(where: { $0.contains("OverviewMarker") }),
              let firstCard = find("Edit.Panel.SpaceCard.\(original.uuidString)", in: overview.view),
              firstCard.accessibilityHelp()?.contains(frame.accessibilityLabel() ?? "Terminal") == true else {
            throw Failure("Describe the hidden shell in its own card.")
        }
        var response: NSApplication.ModalResponse = .alertFirstButtonReturn
        var confirmation: NSAlert?
        panel.confirmForCheck = { alert in
            confirmation = alert
            return response
        }
        func close(_ id: UUID) throws {
            try press("Edit.Panel.DeleteSpace.\(id.uuidString)", in: openOverview(in: host).view)
        }
        try close(original)
        guard confirmation?.messageText == "Stop 2 running processes?", confirmation?.informativeText == "cat, sleep",
              panel.snapshot().spaces.count == 2, panel.snapshot().selectedSpace == second, shell.process.running else {
            throw Failure("List both jobs without the shell and cancel closing the background space.")
        }
        try select(0, in: host)
        guard document.window.firstResponder === shell else { throw Failure("Restore the same terminal after cancellation.") }
        confirmation = nil
        try close(second)
        guard confirmation == nil, panel.snapshot().selectedSpace == original, panel.snapshot().spaces.count == 1 else {
            throw Failure("Close an idle shell without asking about jobs in another space.")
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
        guard confirmation?.messageText == "Replace Terminal with Tests?", frame.body != nil, shell.window === document.window else {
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
        confirmation = nil
        try close(moved)
        guard panel.snapshot().spaces.count == 1, panel.snapshot().selectedSpace == original,
              confirmation == nil else { throw Failure("Close idle Tests output without asking.") }
    }

    private static func activate(_ control: NSControl) throws {
        guard let action = control.action, control.sendAction(action, to: control.target) else {
            throw Failure("Activate \(control.identifier?.rawValue ?? "control").")
        }
    }

    private static func showsOverviewFocus(_ button: NSButton) -> Bool {
        button.layer?.sublayers?.contains { $0 is CAShapeLayer && !$0.isHidden } == true
    }

    private static func pressPanelKey(_ code: Int, in window: NSWindow) throws {
        let text = code == kVK_Return ? "\r" : code == kVK_Space ? " " : ""
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: text,
                                           charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)) else {
            throw Failure("Create the panel key event.")
        }
        window.firstResponder?.keyDown(with: event)
    }

    private static func checkFrameCloseShortcut(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { if app.documents.contains(where: { $0 === document }) { window.close() } }
        guard let file = NSApp.mainMenu?.item(withTitle: "File")?.submenu,
              let close = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "w",
                                           charactersIgnoringModifiers: "w", isARepeat: false, keyCode: UInt16(kVK_ANSI_W)),
              let reopen = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: "T",
                                            charactersIgnoringModifiers: "t", isARepeat: false, keyCode: UInt16(kVK_ANSI_T))
        else { throw Failure("Prepare Close and Reopen.") }

        document.togglePanel(.right)
        let host = try panelView(.right, in: window)
        let first = try frame(in: host)
        try frameAction("Split Down", in: host)
        try fill(.terminal, in: document)
        guard let split = window.focusedPanelFrame, split !== first, let panel = split.panel,
              let terminal = window.firstResponder as? LocalProcessTerminalView else { throw Failure("Focus a terminal split.") }
        terminal.startProcess(executable: "/bin/sh", args: ["-c", "exec /bin/sleep 20"])
        try await TerminalCheck.waitFor("replace the shell with sleep") {
            TerminalForegroundProcess.inspect(shellPID: terminal.process.shellPid)?.command == "sleep"
        }
        terminal.feed(text: "ReopenMarker\r\n")
        let original = panel.snapshot(.leavingFolder).spaces[0]
        var prompt: NSAlert?
        panel.confirmForCheck = { prompt = $0; return .alertFirstButtonReturn }
        guard file.performKeyEquivalent(with: close), prompt?.informativeText == "sleep",
              window.focusedPanelFrame === split, terminal.process.running, panel.lastClose == nil else {
            throw Failure("Cancel Command-W on a running program without closing the terminal.")
        }
        panel.confirmForCheck = { _ in .alertSecondButtonReturn }
        guard file.performKeyEquivalent(with: close),
              split.window == nil, window.focusedPanelFrame === first else {
            throw Failure("Command-W closes the focused terminal and focuses its sibling.")
        }
        panel.confirmForCheck = nil
        guard file.performKeyEquivalent(with: close), !document.isPanelVisible(.right),
              window.firstResponder === document.editor, app.documents.contains(where: { $0 === document }) else {
            throw Failure("Command-W on the last empty frame returns focus to the open document.")
        }
        guard file.performKeyEquivalent(with: reopen), document.isPanelVisible(.right),
              let sibling = window.focusedPanelFrame, sibling.id == first.id else {
            throw Failure("Reopen the last space after focus returned to the editor.")
        }
        guard file.performKeyEquivalent(with: reopen), sibling.window === window,
              window.focusedPanelFrame?.id == split.id, panel.lastClose == nil,
              let restored = window.firstResponder as? LocalProcessTerminalView, restored !== terminal else {
            throw Failure("Reopen and focus the terminal beside the same sibling.")
        }
        window.layoutIfNeeded()
        let reopened = panel.snapshot(.leavingFolder).spaces[0]
        guard reopened == original else { throw Failure("Expected \(original), reopened \(reopened).") }
        guard !restored.process.running else { throw Failure("Keep the stopped job stopped.") }
        try await TerminalCheck.waitFor("display the restored terminal transcript") {
            restored.terminalStateSnapshot().visibleRows.contains { $0.text.contains("ReopenMarker") }
        }
        try createSpace(in: host)
        let added = panel.snapshot(.layout).selectedSpace
        let overview = try openOverview(in: host)
        try press("Edit.Panel.DeleteSpace.\(original.id.uuidString)", in: overview.view)
        guard panel.snapshot(.layout).selectedSpace == added, file.performKeyEquivalent(with: reopen),
              panel.overviewForCheck == nil, panel.snapshot(.leavingFolder).spaces.first == original,
              window.focusedPanelFrame?.id == split.id else {
            throw Failure("Reopen a background space at its old index with the whole split and focus intact.")
        }
        document.focusContent()
        guard file.performKeyEquivalent(with: close), !app.documents.contains(where: { $0 === document }) else {
            throw Failure("Command-W in the editor closes the document even with the panel visible.")
        }
    }

    private static func checkSpaceCloseOrder(in app: Edit) throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        document.togglePanel(.right)
        let host = try panelView(.right, in: document.window)
        let firstFrame = try frame(in: host)
        guard let panel = firstFrame.panel, let first = panel.snapshot().selectedSpace else {
            throw Failure("Create an initial panel space.")
        }
        try fill(.tests, in: document)
        try createSpace(in: host)
        guard let second = panel.snapshot().selectedSpace else { throw Failure("Create a second panel space.") }
        try createSpace(in: host)
        try select(0, in: host)
        try select(2, in: host)

        guard let stored = document.sessionDocument().terminal else { throw Failure("Save the visited spaces.") }
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.restoreTerminal(stored)
        let restoredHost = try panelView(.right, in: restored.window)
        let selected = try frame(in: restoredHost)
        guard let restoredPanel = selected.panel else { throw Failure("Restore the panel spaces.") }
        try frameAction("Close Frame", in: restoredHost)
        let previous = try frame(in: restoredHost)
        guard restoredPanel.snapshot().selectedSpace == first, restoredPanel.snapshot().spaces.count == 2,
              selected.window == nil, previous.id == firstFrame.id, previous.kind == .tests,
              PanelFrameView.containing(restored.window.firstResponder) === previous else {
            throw Failure("Show and focus the last visited space after closing the sole frame, even after a restore.")
        }
        try frameAction("Close Frame", in: restoredHost)
        guard restoredPanel.snapshot().selectedSpace == second else { throw Failure("Return to the next visited space.") }
        let gallery = try openOverview(in: restoredHost)
        try press("Edit.Panel.DeleteSpace.\(second.uuidString)", in: gallery.view)
        guard restoredPanel.snapshot().spaces.isEmpty, !restored.isPanelVisible(.right) else {
            throw Failure("Hide only the panel whose final space closed.")
        }
        restored.togglePanel(.right)
        let reopened = try frame(in: panelView(.right, in: restored.window))
        guard reopened.kind == .empty, restoredPanel.snapshot().selectedSpace != second else {
            throw Failure("Start with a fresh frame when reopening the empty panel.")
        }
    }
}
