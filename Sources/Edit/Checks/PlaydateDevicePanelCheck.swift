import AppKit
import Carbon

@MainActor
enum PlaydateDevicePanelCheck {
    static func run(in window: NSWindow) async throws {
        guard let host = window.contentView else { throw Failure("Missing test window") }
        let originalResponder = window.firstResponder
        let panel = PlaydateDevicePanelView(frame: NSRect(x: 0, y: 0, width: 240, height: 510))
        host.addSubview(panel)
        defer {
            panel.removeFromSuperview()
            window.makeFirstResponder(originalResponder)
        }
        var transitions: [String] = []
        panel.onButton = { transitions.append("\($0.rawValue) \($1)") }
        let views = descendants(panel)
        let buttons = views.compactMap { $0 as? NSButton }
        guard let restart = buttons.first(where: { $0.accessibilityLabel() == "Restart Game" }),
              !restart.isEnabled, buttons.count == 2,
              let field = views.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }),
              let logs = views.compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "Playdate device logs" }),
              let lcd = views.first(where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }) else {
            throw Failure("Show only the game picker and restart action alongside the display and transcript")
        }
        let layouts: [(TerminalDock, NSSize)] = [
            (.right, NSSize(width: 240, height: 510)), (.below, NSSize(width: 610, height: 186)),
            (.below, NSSize(width: 420, height: 430)), (.right, NSSize(width: 610, height: 220)),
        ]
        for (dock, size) in layouts {
            panel.dock = dock
            panel.setFrameSize(size)
            panel.needsLayout = true
            panel.layoutSubtreeIfNeeded()
            for view in [restart, field, lcd] {
                let rect = panel.convert(view.bounds, from: view)
                guard !rect.isEmpty, panel.bounds.contains(rect) else {
                    throw Failure("Show the controls and display at \(size)")
                }
            }
            guard let scroll = logs.enclosingScrollView else { throw Failure("Show a scrollable log") }
            let console = panel.convert(scroll.bounds, from: scroll)
            let screen = panel.convert(lcd.bounds, from: lcd)
            let placed = dock == .below ? console.minX >= screen.maxX : console.maxY <= screen.minY
            guard placed, console.height >= 30, console.width >= 100, panel.bounds.contains(console) else {
                throw Failure("Place the console beside or below the display for the selected dock at \(size)")
            }
        }

        let pattern = Data(repeating: 0x55, count: 12_000)
        panel.showFrame(pattern)
        panel.showFrame(Data([0]))
        guard let pixels = lcd.layer?.sublayers?.first, let contents = pixels.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { throw Failure("Keep the last complete LCD frame") }
        let image = contents as! CGImage
        guard image.width == 400, image.height == 240, image.dataProvider?.data as Data? == pattern else {
            throw Failure("Show the original one-bit LCD pixels")
        }
        panel.projectDirectory = URL(filePath: "/tmp/playdate-panel-project", directoryHint: .isDirectory)
        var picked: [URL?] = []
        panel.onGameChange = { picked.append($0) }
        field.stringValue = "out/test.pdx"
        field.sendAction(field.action, to: field.target)
        guard picked.count == 1, picked[0]?.path == "/tmp/playdate-panel-project/out/test.pdx" else {
            throw Failure("Resolve a build path relative to the selected folder")
        }

        panel.setStatus("Running test.pdx", ready: true, canRestart: true)
        let keys: [(Int, String)] = [(kVK_UpArrow, "up"), (kVK_DownArrow, "down"), (kVK_LeftArrow, "left"),
                                     (kVK_RightArrow, "right"), (kVK_ANSI_A, "b"), (kVK_ANSI_S, "a"), (kVK_Escape, "menu")]
        func event(_ type: NSEvent.EventType, _ code: Int, repeat repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: "",
                             charactersIgnoringModifiers: "", isARepeat: repeated, keyCode: UInt16(code))!
        }
        panel.focusControls()
        guard window.firstResponder === panel else { throw Failure("Focus controls after selecting the game") }
        for (code, name) in keys {
            transitions = []
            window.sendEvent(event(.keyDown, code))
            window.sendEvent(event(.keyDown, code, repeat: true))
            window.sendEvent(event(.keyUp, code))
            guard transitions == ["\(name) true", "\(name) false"] else { throw Failure("Route \(name) once per press") }
        }

        transitions = []
        window.sendEvent(event(.keyDown, kVK_RightArrow))
        window.makeFirstResponder(logs)
        guard transitions == ["right true", "right false"] else { throw Failure("Release a held arrow when logs take focus") }

        var restarts = 0
        panel.onRestart = { restarts += 1 }
        restart.performClick(nil)
        guard restarts == 1, window.firstResponder === panel else { throw Failure("Restart once and return focus to the game") }
        panel.setStatus("Uploading test.pdx…", ready: false, canRestart: false)
        restart.performClick(nil)
        guard restarts == 1 else { throw Failure("Keep restart disabled during upload") }

        panel.appendLog(String(repeating: "x", count: 140_000))
        panel.appendLog("hello from Playdate")
        guard logs.isSelectable, logs.string.utf16.count <= 131_072, logs.string.hasSuffix("hello from Playdate\n") else {
            throw Failure("Keep recent game output readable and bounded")
        }
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
}
