import AppKit
import Carbon

@MainActor
enum PlaydateCheck {
    static func run(in document: DocumentWindow, capture: (NSPanel) throws -> Void = { _ in }) async throws {
        try await PlaydateLCDCheck.run()
        let title = "Open Playdate Simulator (Prototype)"
        guard let menu = NSApp.mainMenu, let item = menu.item(withTitle: "View")?.submenu?.item(withTitle: title),
              let action = item.action, let command = ControlCommand.fromMenu(menu).first(where: { $0.item === item }),
              command.isAvailable(in: document, focus: document.editor),
              NSApp.sendAction(action, to: item.target, from: item),
              let simulator = PlaydateSimulatorWindow.current else {
            throw Failure("Open the simulator from the View menu in an empty editor")
        }
        defer { PlaydateSimulatorWindow.current?.panel.close() }
        let panel = simulator.panel
        guard panel.parent === document.window, panel.collectionBehavior.contains(.fullScreenAuxiliary),
              !panel.isVisible, !NSApp.isActive else {
            throw Failure("Attach the hidden simulator panel to the originating editor for full-screen use")
        }
        command.run(in: document)
        guard PlaydateSimulatorWindow.current === simulator else {
            throw Failure("Reuse the open simulator from Command Mode")
        }
        panel.layoutIfNeeded()
        try capture(panel)

        let controls = simulator.controls
        guard let upButton = button(named: "Up", in: controls), let downButton = button(named: "Down", in: controls),
              upButton.convert(upButton.bounds, to: nil).minY > downButton.convert(downButton.bounds, to: nil).maxY else {
            throw Failure("Place Up above Down on the D-pad")
        }
        var events: [CGKeyCode: [Bool]] = [:]
        controls.onKey = { code, down in events[code, default: []].append(down) }
        let bindings = [
            ("Up", kVK_UpArrow), ("Down", kVK_DownArrow), ("Left", kVK_LeftArrow), ("Right", kVK_RightArrow),
            ("A", kVK_ANSI_S), ("B", kVK_ANSI_A), ("Menu", kVK_Escape)
        ]
        for (label, code) in bindings {
            guard let control = button(named: label, in: controls), control.isEnabled,
                  !control.isHiddenOrHasHiddenAncestor, control.window === panel else {
                throw Failure("Find the visible \(label) button inside the simulator panel")
            }
            control.performClick(nil)
            guard events[CGKeyCode(code)]?.first == true else { throw Failure("Press \(label) by clicking its button") }
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1)
        while events.values.contains(where: { $0.last == true }) && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        for (label, code) in bindings where events[CGKeyCode(code)] != [true, false] {
            throw Failure("Release \(label) after a click")
        }

        events.removeAll()
        let right = CGKeyCode(kVK_RightArrow)
        guard let down = key(.keyDown, code: right, in: panel), let up = key(.keyUp, code: right, in: panel) else {
            throw Failure("Create arrow key events in the simulator panel")
        }
        guard panel.makeFirstResponder(controls) else { throw Failure("Focus the simulator keyboard controls") }
        panel.sendEvent(down)
        guard events[right] == [true] else { throw Failure("Hold Right while its key is down") }
        panel.sendEvent(up)
        guard events[right] == [true, false] else { throw Failure("Release Right on key-up") }

        panel.close()
        guard PlaydateSimulatorWindow.current == nil, panel.parent == nil else {
            throw Failure("Release the simulator and detach its closed panel")
        }
        command.run(in: document)
        guard let reopened = PlaydateSimulatorWindow.current, reopened !== simulator,
              reopened.panel.parent === document.window, !reopened.panel.isVisible else {
            throw Failure("Reopen the simulator from Command Mode")
        }
    }

    private static func button(named name: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityLabel() == name { return button }
        for child in view.subviews {
            if let button = button(named: name, in: child) { return button }
        }
        return nil
    }

    private static func key(_ type: NSEvent.EventType, code: CGKeyCode, in window: NSWindow) -> NSEvent? {
        let characters = "\u{F703}"
        return NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                windowNumber: window.windowNumber, context: nil, characters: characters,
                                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Playdate simulator: \(message)" }
    }
}
