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
        panel.setStatus("Playdate connected", ready: true)
        var transitions: [String] = []
        panel.onButton = { transitions.append("\($0.rawValue) \($1)") }
        let views = descendants(panel)
        guard let button = views.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == "A" }),
              let field = views.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }),
              let logs = views.compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "Playdate device logs" }),
              let lcd = views.first(where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }) else {
            throw Failure("Find the game path, physical controls, display and log transcript")
        }
        for size in [NSSize(width: 240, height: 510), NSSize(width: 610, height: 186)] {
            panel.setFrameSize(size)
            panel.needsLayout = true
            panel.layoutSubtreeIfNeeded()
            for view in [button, field, lcd] {
                let rect = panel.convert(view.bounds, from: view)
                guard !rect.isEmpty, panel.bounds.contains(rect) else {
                    throw Failure("Show the controls and display at \(size)")
                }
            }
            guard let clip = logs.enclosingScrollView, clip.frame.height >= 30,
                  clip.convert(clip.bounds, to: panel).maxY <= lcd.convert(lcd.bounds, to: panel).minY else {
                throw Failure("Keep the logs visible below the display at \(size)")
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

        let keys: [(Int, String)] = [(kVK_UpArrow, "up"), (kVK_DownArrow, "down"), (kVK_LeftArrow, "left"),
                                     (kVK_RightArrow, "right"), (kVK_ANSI_A, "a"), (kVK_ANSI_B, "b"), (kVK_Escape, "menu")]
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

        transitions = []
        guard let mouseDown = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                  clickCount: 1, pressure: 1),
              let mouseUp = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                clickCount: 1, pressure: 0) else { throw Failure("Create mouse press") }
        button.mouseDown(with: mouseDown)
        guard transitions == ["a true"] else { throw Failure("Press A immediately on mouse down") }
        button.mouseUp(with: mouseUp)
        guard transitions == ["a true", "a false"] else { throw Failure("Release A on mouse up") }
        button.performClick(nil)
        try await Task.sleep(for: .milliseconds(100))
        guard transitions.suffix(2) == ["a true", "a false"] else { throw Failure("Activate a button with accessibility") }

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
