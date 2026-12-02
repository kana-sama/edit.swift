import AppKit
import Carbon

@MainActor
enum PlaydateDevicePanelCheck {
    static func run(in window: NSWindow) async throws {
        guard let host = window.contentView else { throw Failure("Missing test window") }
        let originalResponder = window.firstResponder
        let directory = URL(filePath: "/tmp/playdate-panel-project", directoryHint: .isDirectory)
        let device = PlaydateDevice(availablePorts: { [] })
        let session = PlaydatePanelSession(device: device, directory: directory)
        guard let panel = session.makeView(for: .preview) as? PlaydatePreviewView else {
            throw Failure("Create the preview frame")
        }
        let log = session.makeView(for: .log)
        log.frame = NSRect(x: 0, y: 0, width: 240, height: 180)
        host.addSubview(panel)
        host.addSubview(log)
        session.setPresented(panel, true)
        session.setPresented(log, true)
        defer {
            session.close()
            log.removeFromSuperview()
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
              let logs = descendants(log).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "Playdate device logs" }),
              let lcd = views.first(where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }) else {
            throw Failure("Show the game controls in the preview and the transcript in its own frame")
        }
        let sizes = [NSSize(width: 240, height: 510), NSSize(width: 610, height: 186),
                     NSSize(width: 420, height: 430), NSSize(width: 610, height: 220), NSSize(width: 360, height: 72)]
        for size in sizes {
            panel.setFrameSize(size)
            panel.needsLayout = true
            panel.layoutSubtreeIfNeeded()
            for view in [restart, field, lcd] {
                let rect = panel.convert(view.bounds, from: view)
                guard !rect.isEmpty, panel.bounds.contains(rect) else {
                    throw Failure("Show the controls and display at \(size)")
                }
            }
        }
        log.layoutSubtreeIfNeeded()
        guard let scroll = logs.enclosingScrollView, log.bounds == log.convert(scroll.bounds, from: scroll) else {
            throw Failure("Let the log scroll throughout its own frame")
        }
        let pattern = Data(repeating: 0x55, count: 12_000)
        device.onFrame?(pattern)
        device.onFrame?(Data([0]))
        guard let pixels = lcd.layer?.sublayers?.first, let contents = pixels.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { throw Failure("Keep the last complete LCD frame") }
        let image = contents as! CGImage
        guard image.width == 400, image.height == 240, image.dataProvider?.data as Data? == pattern else {
            throw Failure("Show the original one-bit LCD pixels")
        }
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

        device.onLog?(String(repeating: "x", count: 140_000))
        session.setPresented(panel, false)
        device.onLog?("hello from Playdate")
        guard logs.isSelectable, logs.string.utf16.count <= 131_072, logs.string.hasSuffix("hello from Playdate\n") else {
            throw Failure("Keep recent game output readable and bounded")
        }

        let other = session.makeView(for: .log)
        guard let otherText = descendants(other).compactMap({ $0 as? NSTextView }).first,
              otherText.string == logs.string else { throw Failure("Restore earlier output into a second log") }
        logs.setSelectedRange(NSRange(location: 2, length: 3))
        device.onLog?("next line")
        guard logs.selectedRange() == NSRange(location: 2, length: 3), otherText.selectedRange().length == 0,
              otherText.string.hasSuffix("next line\n") else {
            throw Failure("Keep each log selection independent while appending shared output")
        }

        let anotherPreview = session.makeView(for: .preview)
        guard let otherLCD = descendants(anotherPreview).first(where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }),
              let lastImage = otherLCD.layer?.sublayers?.first?.contents as? NSObject,
              lastImage === image else { throw Failure("Open a preview with the last complete device frame") }
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
}
