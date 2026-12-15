import AppKit
import Carbon
import UniformTypeIdentifiers

@MainActor
enum PlaydateDevicePanelCheck {
    static func run(in window: NSWindow) async throws {
        guard let host = window.contentView else { throw Failure("Missing test window") }
        let originalResponder = window.firstResponder
        let directory = FileManager.default.temporaryDirectory.appending(path: "Playdate Panel-\(UUID())", directoryHint: .isDirectory)
        let game = directory.appending(path: "out/test.pdx", directoryHint: .isDirectory)
        let file = directory.appending(path: "file.pdx", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: file)
        let device = PlaydateDevice(availablePorts: { [] })
        let session = PlaydatePanelSession(device: device, directory: directory)
        let panel = session.makeView()
        let log = panel.log
        host.addSubview(panel)
        session.setPresented(panel, true)
        defer {
            session.close()
            panel.removeFromSuperview()
            window.makeFirstResponder(originalResponder)
        }
        var transitions: [String] = []
        panel.onButton = { transitions.append("\($0.rawValue) \($1)") }
        let views = descendants(panel)
        guard !panel.canRestart, !views.contains(where: { $0 is NSButton || ($0 as? NSTextField)?.isEditable == true }),
              let status = views.compactMap({ $0 as? NSTextField }).first(where: { $0.identifier?.rawValue == "Edit.Playdate.Status" }),
              let indicator = views.compactMap({ $0 as? NSImageView }).first(where: { $0.identifier?.rawValue == "Edit.Playdate.Activity" }),
              let logs = descendants(log).compactMap({ $0 as? NSTextView }).first(where: { $0.accessibilityLabel() == "Playdate device logs" }),
              let lcd = views.first(where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }) else {
            throw Failure("Include a selectable transcript in the preview")
        }
        guard !indicator.isHidden, indicator.image != nil, !status.isHiddenOrHasHiddenAncestor else {
            throw Failure("Show the disconnected state on the LCD")
        }
        let picker = panel.makeGamePanel()
        guard picker.delegate === panel, picker.canChooseFiles, picker.canChooseDirectories, !picker.treatsFilePackagesAsDirectories,
              picker.allowedContentTypes.isEmpty || picker.allowedContentTypes.contains(.item),
              panel.panel(picker, shouldEnable: game), panel.panel(picker, shouldEnable: directory),
              !panel.panel(picker, shouldEnable: file) else { throw Failure("Browse folders and enable the compiled PDX package") }
        try panel.panel(picker, validate: game)
        for other in [directory, file] {
            do {
                try panel.panel(picker, validate: other)
                throw Failure("Accept only compiled game directories when confirming a selection")
            } catch is PlaydateBuildError { }
        }
        let key = PlaydatePreviewView.scalingPreference
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            PlaydatePreviewView.integerScaling = original as? Bool ?? true
            if original == nil { UserDefaults.standard.removeObject(forKey: key) }
        }
        let sizes = [NSSize(width: 240, height: 510), NSSize(width: 610, height: 186),
                     NSSize(width: 420, height: 430), NSSize(width: 610, height: 220), NSSize(width: 360, height: 72)]
        for size in sizes {
            panel.setFrameSize(size)
            for integer in [true, false] {
                PlaydatePreviewView.integerScaling = integer
                panel.layoutSubtreeIfNeeded()
                let label = status.alignmentRect(forFrame: status.frame)
                guard label.width >= status.intrinsicContentSize.width else {
                    throw Failure("Show the whole short device status when there is room")
                }
                let backing = window.backingScaleFactor
                let fit = min((size.width - 18) / 400, (size.height - 18) / 240) * backing
                let scale = integer && fit >= 1 ? floor(fit) : fit
                guard panel.bounds.contains(lcd.frame), abs(lcd.frame.width * backing - 400 * scale) < 0.01,
                      abs(lcd.frame.height * backing - 240 * scale) < 0.01,
                      lcd.frame.contains(indicator.frame) else { throw Failure("Fit the display at \(size) using the selected scaling") }
                let spare = size.height - lcd.frame.height - 18
                guard spare < 24 ? log.isHidden :
                        !log.isHidden && log.frame.minY == 0 && abs(log.frame.height - spare) < 1 &&
                        abs(lcd.frame.minY - log.frame.maxY - 9) < 1 && log.frame.width == size.width else {
                    throw Failure("Use only spare height below the LCD for the embedded log at \(size).")
                }
            }
        }
        panel.setFrameSize(NSSize(width: 400, height: 430))
        panel.layoutSubtreeIfNeeded()
        guard UserDefaults.standard.object(forKey: key) as? Bool == false else { throw Failure("Persist the selected LCD scaling") }
        log.layoutSubtreeIfNeeded()
        guard let scroll = logs.enclosingScrollView, log.bounds == log.convert(scroll.bounds, from: scroll) else {
            throw Failure("Let the log scroll independently below the LCD")
        }
        let row = [UInt8](repeating: 0, count: 25) + [UInt8](repeating: 255, count: 25)
        let pattern = Data((0..<240).flatMap { _ in row })
        device.onFrame?(pattern)
        device.onFrame?(Data([0]))
        guard let pixels = lcd.layer?.sublayers?.first, let contents = pixels.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { throw Failure("Keep the last complete LCD frame") }
        let image = contents as! CGImage
        guard image.width == 400, image.height == 240, image.dataProvider?.data as Data? == pattern else {
            throw Failure("Show the original one-bit LCD pixels")
        }
        try checkContinuousResize(panel, lcd: lcd)
        var titleUpdates = 0
        panel.onGameTitleChange = { titleUpdates += 1 }
        session.select(game)
        guard titleUpdates == 1, panel.gameTitle == "out/test.pdx", panel.gamePath == game.path else {
            throw Failure("Present the chosen game path relative to its project")
        }

        panel.setStatus(.init(message: "Running test.pdx", activity: .ready), ready: true, canRestart: true)
        guard indicator.isHidden, status.isHiddenOrHasHiddenAncestor else { throw Failure("Leave a healthy display clear") }
        let keys: [(Int, String)] = [(kVK_UpArrow, "up"), (kVK_DownArrow, "down"), (kVK_LeftArrow, "left"),
                                     (kVK_RightArrow, "right"), (kVK_ANSI_A, "b"), (kVK_ANSI_S, "a"), (kVK_Escape, "menu")]
        func event(_ type: NSEvent.EventType, _ code: Int, repeat repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: "",
                             charactersIgnoringModifiers: "", isARepeat: repeated, keyCode: UInt16(code))!
        }
        panel.focusControls()
        guard window.firstResponder === panel, panel.focusRingType == .none, panel.focusRingMaskBounds.isEmpty else {
            throw Failure("Focus the game controls without outlining the display")
        }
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
        panel.restartGame()
        guard restarts == 1, window.firstResponder === panel else { throw Failure("Restart once and return focus to the game") }
        for activity: PlaydateStatus.Activity in [.connecting, .uploading, .downloading, .starting, .warning] {
            panel.setStatus(.init(message: "Device status", activity: activity), ready: false, canRestart: false)
            guard !indicator.isHidden, indicator.image != nil, !status.isHiddenOrHasHiddenAncestor else {
                throw Failure("Give each transfer, connection or problem its own visible LCD status")
            }
        }
        panel.restartGame()
        guard restarts == 1 else { throw Failure("Keep restart disabled during upload") }

        device.onLog?(String(repeating: "x", count: 140_000))
        session.setPresented(panel, false)
        device.onLog?("hello from Playdate")
        guard logs.isSelectable, logs.string.utf16.count <= 131_072, logs.string.hasSuffix("hello from Playdate\n") else {
            throw Failure("Keep recent game output readable and bounded")
        }

        let other = session.makeView()
        guard let otherText = descendants(other.log).compactMap({ $0 as? NSTextView }).first,
              otherText.string == logs.string else { throw Failure("Restore earlier output into a second log") }
        logs.setSelectedRange(NSRange(location: 2, length: 3))
        device.onLog?("next line")
        guard logs.selectedRange() == NSRange(location: 2, length: 3), otherText.selectedRange().length == 0,
              otherText.string.hasSuffix("next line\n") else {
            throw Failure("Keep each log selection independent while appending shared output")
        }

        let anotherPreview = other
        guard let otherLCD = descendants(anotherPreview).first(where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }),
              let lastImage = otherLCD.layer?.sublayers?.first?.contents as? NSObject,
              lastImage === image else { throw Failure("Open a preview with the last complete device frame") }
        host.addSubview(anotherPreview)
        defer { anotherPreview.removeFromSuperview() }
        for preview in [panel, anotherPreview] { preview.setFrameSize(NSSize(width: 540, height: 430)) }
        var widths: [CGFloat] = []
        for integer in [false, true] {
            PlaydatePreviewView.integerScaling = integer
            for preview in [panel, anotherPreview] { preview.layoutSubtreeIfNeeded() }
            guard lcd.frame.size == otherLCD.frame.size else { throw Failure("Share the selected scaling across previews") }
            widths.append(lcd.frame.width)
        }
        guard widths[0] > widths[1] else { throw Failure("Switch two existing LCDs between continuous and integer scale") }
    }

    private static func checkContinuousResize(_ panel: PlaydatePreviewView, lcd: NSView) throws {
        panel.focusControls()
        // A one-point change in width changes the LCD height by 0.6 points.
        for step in 0..<40 {
            panel.setFrameSize(NSSize(width: 320 + CGFloat(step % 2), height: 324))
            panel.layoutSubtreeIfNeeded()
        }
        let screen = lcd.frame
        guard let bitmap = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) else {
            throw Failure("Capture the resized preview")
        }
        panel.cacheDisplay(in: panel.bounds, to: bitmap)
        guard let rendered = bitmap.cgImage,
              let sample = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let rgba = sample.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure("Sample the resized preview") }
        sample.interpolationQuality = .none
        sample.setBlendMode(.copy)
        func color(atX x: CGFloat, y: CGFloat) -> [Int] {
            sample.saveGState()
            sample.translateBy(x: 0.5 - x, y: 0.5 - y)
            sample.draw(rendered, in: panel.bounds)
            sample.restoreGState()
            return (0..<4).map { Int(rgba[$0]) }
        }
        let margin = color(atX: screen.midX, y: screen.maxY + 8)
        let corner = color(atX: screen.minX - 4, y: screen.maxY + 4)
        let yellow = color(atX: screen.midX, y: screen.maxY + 3.5)
        let black = color(atX: screen.midX, y: screen.maxY + 1)
        let dark = color(atX: screen.midX - screen.width / 4, y: screen.midY)
        let light = color(atX: screen.midX + screen.width / 4, y: screen.midY)
        func matches(_ actual: [Int], _ expected: [Int]) -> Bool {
            // AppKit can round a channel while converting the captured bitmap to sRGB.
            zip(actual, expected).allSatisfy { abs($0.0 - $0.1) <= 1 }
        }
        guard margin[3] == 0, corner[3] == 0,
              yellow[0] > 230, yellow[1] > 155, yellow[2] < 80, matches(black, [0, 0, 0, 255]),
              matches(dark, [49, 47, 42]), matches(light, [214, 212, 204]),
              lcd.layer?.sublayers?.first?.frame == lcd.bounds else {
            throw Failure("Keep both rings around the LCD and the panel clear after fractional resizes: \(margin), \(corner), \(yellow), \(black), \(dark), \(light)")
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
