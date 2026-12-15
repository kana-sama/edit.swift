import AppKit
import SwiftTerm

@MainActor
enum PanelPreviewFreshnessCheck {
    private struct Failure: LocalizedError {
        let description: String
        var errorDescription: String? { "Space preview: " + description }
    }

    static func run(in app: Edit) async throws {
        try await checkPreparedOverview(in: app)
        try await checkScrolledTerminals(in: app)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 550))
        document.togglePanel(.right)
        let host = try PanelSessionCheck.panelView(.right, in: window)
        try PanelSessionCheck.fill(.terminal, in: document)
        guard let shell = window.firstResponder as? LocalProcessTerminalView,
              let panel = PanelFrameView.containing(shell)?.panel, let shellID = panel.snapshot().selectedSpace else {
            throw Failure(description: "Create a shell in the first space.")
        }
        // Agent windows stay unordered. Let the native terminal render its pixels in this fixture.
        shell.suspendsRenderingWhenNotVisible = false
        shell.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[48;2;210;30;170m    First result    \u{1b}[0m")
        try PanelSessionCheck.createSpace(in: host)
        try PanelSessionCheck.fill(.preview, in: document)
        guard let device = document.playdateSession?.device, let deviceID = panel.snapshot().selectedSpace else {
            throw Failure(description: "Create a device preview in the second space.")
        }
        device.onConnection = nil
        device.onFrame?(Data(repeating: 0xff, count: 12_000))
        let gallery = try PanelSessionCheck.openOverview(in: host)
        window.layoutIfNeeded()
        let focus = window.firstResponder
        func image(_ id: UUID) -> NSImage? { gallery.spaces.first(where: { $0.id == id })?.snapshot }
        try await wait("Capture the terminal's colored output and the device screen.") {
            guard let terminal = image(shellID), image(deviceID) != nil else { return false }
            return countSamples(in: terminal) { $0.redComponent > 0.6 && $0.blueComponent > 0.4 && $0.greenComponent < 0.3 } > 10
        }
        guard let original = image(deviceID) else { throw Failure(description: "Find the original device image.") }
        let originalDarkSamples = countDarkLCDSamples(in: original)
        shell.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[48;2;22;210;90m    Updated result    \u{1b}[0m")
        device.onFrame?(Data(repeating: 0, count: 12_000))
        let shellBefore = image(shellID)
        var greens = 0, darkSamples = 0
        try await wait("Refresh a background shell (green samples \(greens), updated \(image(shellID) !== shellBefore), bytes \(shell.diagnostics.bytesFed), frames \(shell.diagnostics.frames)) and device screen (dark LCD samples \(originalDarkSamples) → \(darkSamples)) with the gallery open.") {
            guard let terminal = image(shellID), let screen = image(deviceID), screen !== original else { return false }
            greens = countSamples(in: terminal) { $0.greenComponent > 0.65 && $0.redComponent < 0.33 && $0.blueComponent < 0.5 }
            darkSamples = countDarkLCDSamples(in: screen)
            return greens > 10 && darkSamples > originalDarkSamples + 50
        }
        let previous = image(shellID)
        let columns = shell.terminalDimensions.cols
        try await Task.sleep(for: .milliseconds(1250))
        guard image(shellID) === previous else { throw Failure(description: "Reuse unchanged terminal pixels.") }
        window.setContentSize(NSSize(width: 1100, height: 550))
        window.layoutIfNeeded()
        try PanelSessionCheck.resizeInspector(in: window, to: host.bounds.width + 140)
        try await wait("Reflow the shell at the new panel width and capture both spaces at the new aspect.") {
            let bounds = gallery.view.bounds
            return shell.terminalDimensions.cols > columns && image(shellID) !== previous &&
                [shellID, deviceID].allSatisfy { id in
                    guard let size = image(id)?.size else { return false }
                    return abs(size.width / size.height - bounds.width / bounds.height) < 0.04
                }
        }
        guard panel.snapshot().selectedSpace == deviceID, window.firstResponder === focus else {
            throw Failure(description: "Keep the current space and gallery keyboard focus during updates.")
        }
        try PanelSessionCheck.select(0, in: host)
        guard window.firstResponder === shell, shell.window === window else {
            throw Failure(description: "Return to the same live shell after resizing its preview.")
        }

        guard let canvas = panel.view.subviews.compactMap({ $0 as? PanelSpaceCanvas }).first else {
            throw Failure(description: "Find the canvas for the live shell.")
        }
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        guard window.isVisible, window.alphaValue == 0, window.ignoresMouseEvents else {
            throw Failure(description: "Isolate the ordered pinch fixture.")
        }
        shell.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[48;2;210;30;170m    Latest result    \u{1b}[0m")
        func showsLatestOutput(in rect: NSRect) -> Bool {
            window.displayIfNeeded()
            guard let layer = canvas.swipeLayerForCheck,
                  let bitmap = CGContext(data: nil, width: Int(ceil(rect.width * 2)), height: Int(ceil(rect.height * 2)),
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            bitmap.scaleBy(x: 2, y: 2)
            bitmap.translateBy(x: -rect.minX, y: -rect.minY)
            layer.render(in: bitmap)
            guard let pixels = bitmap.makeImage() else { return false }
            return countSamples(in: NSBitmapImageRep(cgImage: pixels)) {
                $0.redComponent > 0.6 && $0.blueComponent > 0.4 && $0.greenComponent < 0.3
            } > 5
        }
        try await wait("Paint the latest shell output at full size before pinching.") { showsLatestOutput(in: canvas.bounds) }
        let center = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        canvas.magnify(state: .began, amount: 0, at: center)
        canvas.magnify(state: .changed, amount: -0.45, at: center)
        guard let overview = panel.overviewForCheck, let card = overview.thumbnailRect(for: shellID, in: canvas) else {
            throw Failure(description: "Find the shell's card during the inward pinch.")
        }
        let heldPixels = canvas.zoomBitmapForCheck
        let heldFilter = canvas.zoomContentLayerForCheck?.minificationFilter
        if let rect = canvas.zoomFrameForCheck {
            try await wait("See the latest shell output during the held pinch.") { showsLatestOutput(in: rect) }
            guard let heldPixels, heldPixels.width > Int(card.width * window.backingScaleFactor) else {
                throw Failure(description: "Keep a native-resolution image when pinched to the card's size.")
            }
        }
        canvas.magnify(state: .ended, amount: -0.45, at: center)
        try await wait("Settle the inward pinch.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        guard showsLatestOutput(in: card) else {
            throw Failure(description: "Keep the latest shell output in the first frame of the settled card.")
        }
        if let heldPixels {
            let cardView = PanelSessionCheck.find("Edit.Panel.SpaceCard.\(shellID.uuidString)", in: overview.view)
            guard let displayed = cardView?.layer?.contents, (displayed as! CGImage) === heldPixels,
                  cardView?.layer?.minificationFilter == heldFilter else {
                throw Failure(description: "Keep the same terminal image and filter from the held pinch to the first settled frame.")
            }
            try await Task.sleep(for: .seconds(1))
            guard overview.thumbnailPixels(for: shellID) === heldPixels else {
                throw Failure(description: "Keep unchanged terminal pixels through the background refresh interval.")
            }
        }
    }

    private static func checkPreparedOverview(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 930, height: 710), display: false)
        let empty = UUID(), playdate = UUID()
        let state = TerminalPanelState(dock: .right, spaces: [
            TerminalSpaceState(id: empty, name: "Space 1", layout: .frame(id: empty, content: .empty, directory: nil), lastPane: empty),
            TerminalSpaceState(id: playdate, name: "Space 2", layout: .frame(id: playdate, content: .preview, directory: nil), lastPane: playdate),
        ], selectedSpace: empty, nextSpaceNumber: 3)
        document.restoreTerminal(.init(panel: state, sizes: .init(), isVisible: true, wasFocused: true))
        window.layoutIfNeeded()
        let host = try PanelSessionCheck.panelView(.right, in: window)
        guard let canvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: host) as? PanelSpaceCanvas,
              let device = document.playdateSession?.device else { throw Failure(description: "Restore the inspector and its two spaces.") }
        // Supply the frame directly without connection discovery changing the fixture's LCD.
        device.onConnection = nil
        let focus = window.firstResponder
        window.orderBack(nil)
        guard window.isVisible, window.alphaValue == 0, window.ignoresMouseEvents else {
            throw Failure(description: "Isolate the ordered launch fixture.")
        }
        device.onFrame?(Data(repeating: 0xff, count: 12_000))
        func image(_ id: UUID) -> NSImage? {
            canvas.preparedOverviewForCheck?.spaces.first(where: { $0.id == id })?.snapshot
        }
        try await wait("Capture the restored spaces while the overview is still closed.") {
            canvas.overview == nil && image(empty) != nil && image(playdate) != nil
        }
        guard window.firstResponder === focus, let light = image(playdate),
              let bitmap = light.representations.first as? NSBitmapImageRep,
              bitmap.pixelsWide >= Int(canvas.bounds.width * window.backingScaleFactor),
              bitmap.pixelsHigh >= Int(canvas.bounds.height * window.backingScaleFactor) else {
            throw Failure(description: "Prepare background snapshots without changing the live focus.")
        }

        let capture = canvas.captureLiveThumbnail
        var duration: TimeInterval = 0
        canvas.captureLiveThumbnail = { gallery in
            let start = CACurrentMediaTime()
            let pixels = capture?(gallery)
            duration = CACurrentMediaTime() - start
            return pixels
        }
        canvas.open(from: .keyboard)
        guard let gallery = canvas.overview else { throw Failure(description: "Open the warmed overview.") }
        try PanelSessionCheck.press("Edit.Panel.SpaceCard.\(playdate.uuidString)", in: gallery.view)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard let pixels = canvas.zoomBitmapForCheck, pixels.width >= Int(canvas.bounds.width * window.backingScaleFactor),
                  pixels.height >= Int(canvas.bounds.height * window.backingScaleFactor) else {
                throw Failure(description: "Expand the cached background space at the final panel's pixel resolution.")
            }
        }
        try await wait("Open the background Playdate space.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        device.onFrame?(Data(repeating: 0, count: 12_000))
        let center = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        canvas.magnify(state: .began, amount: 0, at: center)
        canvas.magnify(state: .changed, amount: -0.38, at: center)
        let heldPixels = canvas.zoomBitmapForCheck
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard heldPixels != nil, let current = image(playdate), current !== light,
                  countDarkLCDSamples(in: current) > countDarkLCDSamples(in: light) + 50 else {
                throw Failure(description: "Show the current device screen while the inward pinch is held.")
            }
        }
        canvas.magnify(state: .ended, amount: -0.38, at: center)
        try await wait("Settle the Playdate pinch.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        guard let overview = canvas.overview, let current = image(playdate),
              let pixels = overview.thumbnailPixels(for: playdate) else {
            throw Failure(description: "Install the Playdate image in the card layer when the pinch settles.")
        }
        let before = countDarkLCDSamples(in: light)
        let cardImage = NSImage(size: current.size)
        cardImage.addRepresentation(NSBitmapImageRep(cgImage: pixels))
        let after = countDarkLCDSamples(in: cardImage)
        guard current !== light, after > before + 50 else {
            throw Failure(description: "Install the live Playdate screen immediately when the pinch settles (dark samples \(before) → \(after), capture \(duration) s).")
        }
        if let heldPixels, pixels !== heldPixels {
            throw Failure(description: "Keep the same device image after releasing the pinch.")
        }
        print(String(format: "Playdate overview capture: %.2f ms.", duration * 1000))

        window.setContentSize(NSSize(width: window.contentView?.bounds.width ?? 930, height: 660))
        window.layoutIfNeeded()
        try PanelSessionCheck.press("Edit.Panel.SpaceCard.\(empty.uuidString)", in: overview.view)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard canvas.isTransitioning, canvas.zoomBitmapForCheck == nil else {
                throw Failure(description: "Expand the real layout when the cached image has stale dimensions.")
            }
        }
        try await wait("Open the resized space.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        canvas.open(from: .keyboard)
        guard let resizedOverview = canvas.overview else { throw Failure(description: "Open the resized overview.") }
        try PanelSessionCheck.press("Edit.Panel.NewSpace", in: resizedOverview.view)
        try await wait("Create the new empty space.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        guard let newSpace = canvas.selectedID?(), canvas.overview == nil else {
            throw Failure(description: "Open the new chooser before an idle capture.")
        }
        guard image(newSpace) == nil else {
            throw Failure(description: "Exercise the inward pinch before the new empty space has a snapshot.")
        }
        canvas.magnify(state: .began, amount: 0, at: center)
        canvas.magnify(state: .changed, amount: -0.38, at: center)
        let heldChooser = canvas.zoomBitmapForCheck
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, heldChooser == nil {
            throw Failure(description: "Render the new chooser during the pinch without waiting for idle capture.")
        }
        canvas.magnify(state: .ended, amount: -0.38, at: center)
        try await wait("Settle the new space's pinch.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        guard image(newSpace) != nil, canvas.overview?.thumbnailPixels(for: newSpace) != nil else {
            throw Failure(description: "Install the new chooser's native thumbnail in the first settled frame.")
        }
        if let heldChooser, canvas.overview?.thumbnailPixels(for: newSpace) !== heldChooser {
            throw Failure(description: "Keep the same chooser image after releasing the pinch.")
        }
    }

    private static func checkScrolledTerminals(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 930, height: 710))
        window.appearance = NSAppearance(named: .darkAqua)
        window.showPanelControlFocusForCheck = true
        document.togglePanel(.right)
        let host = try PanelSessionCheck.panelView(.right, in: window)
        try PanelSessionCheck.fill(.terminal, in: document)
        guard let shell = window.firstResponder as? LocalProcessTerminalView,
              let panel = PanelFrameView.containing(shell)?.panel, let selected = panel.snapshot().selectedSpace,
              let canvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: host) as? PanelSpaceCanvas else {
            throw Failure(description: "Create the inspector's terminal.")
        }
        try PanelSessionCheck.frameAction("Split Down", in: host)
        try PanelSessionCheck.fill(.tests, in: document)
        guard let tests = window.firstResponder as? LocalProcessTerminalView else {
            throw Failure(description: "Create the Tests terminal below the shell.")
        }
        guard let shellHeader = PanelFrameView.containing(shell)?.header, let testsFrame = PanelFrameView.containing(tests) else {
            throw Failure(description: "Find the two terminal frame headers.")
        }
        let testsHeader = testsFrame.header
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        guard window.isVisible, window.alphaValue == 0, window.ignoresMouseEvents else {
            throw Failure(description: "Isolate the ordered inspector fixture.")
        }
        window.layoutIfNeeded()
        for (terminal, rgb) in [(shell, "255;0;220"), (tests, "0;245;40")] {
            terminal.suspendsRenderingWhenNotVisible = false
            guard let pane = PanelFrameView.containing(terminal)?.body as? TerminalPane,
                  let scroll = terminal.enclosingScrollView as? TerminalScrollView else {
                throw Failure(description: "Find each terminal's horizontal viewport.")
            }
            pane.toggleContentWidth(forNewOutput: true)
            let columnWidth = terminal.getOptimalFrameSize().width / CGFloat(terminal.terminalDimensions.cols)
            let text = String(repeating: " ", count: 60) + String(repeating: "MMMMM ", count: 12)
            terminal.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[38;2;\(rgb)m" + Array(repeating: text, count: 7).joined(separator: "\r\n") + "\u{1b}[0m")
            scroll.scrollHorizontally(to: 60 * columnWidth)
        }
        let magenta: (NSColor) -> Bool = { $0.redComponent > 0.65 && $0.blueComponent > 0.5 && $0.greenComponent < 0.4 }
        let green: (NSColor) -> Bool = {
            $0.greenComponent > 0.64 && $0.greenComponent - max($0.redComponent, $0.blueComponent) > 0.25
        }
        var sourceSamples: [Int] = []
        try await wait("Paint both horizontally scrolled terminals before entering the overview (samples \(sourceSamples)).") {
            window.displayIfNeeded()
            sourceSamples = [(shell, magenta), (tests, green)].map { terminal, matches in
                let rect = terminal.visibleRect
                guard rect.minX > 0, let image = terminal.bitmapImageRepForCachingDisplay(in: rect) else { return 0 }
                terminal.cacheDisplay(in: rect, to: image)
                return countSamples(in: image, matching: matches)
            }
            return sourceSamples.allSatisfy { $0 > 15 }
        }
        let center = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        func sample(_ view: NSView, in bitmap: NSBitmapImageRep) -> NSColor? {
            let rect = canvas.convert(view.bounds, from: view)
            let x = Int(rect.midX / canvas.bounds.width * CGFloat(bitmap.pixelsWide))
            let y = Int((canvas.bounds.maxY - rect.midY) / canvas.bounds.height * CGFloat(bitmap.pixelsHigh))
            return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
        }
        // Use the same bitmap format for the live reference and the overview.
        guard let live = PanelThumbnail.capture(canvas, maxSize: canvas.bounds.size)?.representations.first as? NSBitmapImageRep,
              let close = PanelSessionCheck.find("Edit.Panel.FrameClose", in: testsHeader),
              let expand = PanelSessionCheck.find("Edit.Panel.FrameExpand", in: testsHeader),
              let red = sample(close, in: live), let greenLight = sample(expand, in: live),
              red.redComponent > red.greenComponent + 0.3, greenLight.greenComponent > greenLight.redComponent + 0.3 else {
            throw Failure(description: "Find the red and green lights on the focused Tests frame.")
        }
        func checkPreview(_ bitmap: NSBitmapImageRep) throws {
            guard let current = sample(testsHeader, in: bitmap), let other = sample(shellHeader, in: bitmap),
                  abs(current.alphaComponent - other.alphaComponent) < 0.03,
                  let closeColor = sample(close, in: bitmap), let expandColor = sample(expand, in: bitmap),
                  closeColor.alphaComponent < 0.3, expandColor.alphaComponent < 0.3 else {
                throw Failure(description: "Render every header and both lights as inactive in the resting thumbnail.")
            }
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion {
            for editBefore in [true, false] {
                if editBefore { document.focusContent() }
                canvas.magnify(state: .began, amount: -0.225, at: center)
                if !editBefore { document.focusContent() }
                try PanelFramePresentationCheck.checkLights(canvas.zoomHeaderForCheck, header: testsHeader, amount: 0)
                canvas.magnify(state: .cancelled, amount: -0.225, at: center)
                try await wait("Cancel a pinch with the editor as the target.", interval: .milliseconds(4)) { !canvas.isTransitioning }
                guard window.firstResponder === document.editor, !testsHeader.showsFocus, window.makeFirstResponder(tests) else {
                    throw Failure(description: "Keep input in the editor after cancellation.")
                }
            }
        }
        for pinching in [false, true] {
            if pinching {
                canvas.magnify(state: .began, amount: 0, at: center)
                if !reduceMotion {
                    for amount in [0.045, 0.225, 0.36, 0.225] {
                        canvas.magnify(state: .changed, amount: -amount, at: center)
                        try PanelFramePresentationCheck.checkLights(canvas.zoomHeaderForCheck, header: testsHeader, amount: 1 - amount / 0.45)
                    }
                }
                canvas.magnify(state: .changed, amount: -0.38, at: center)
                if !reduceMotion {
                    guard !testsHeader.isFocused, let held = canvas.zoomBitmapForCheck else {
                        throw Failure(description: "Give the overview input while the inward pinch is held.")
                    }
                    try checkPreview(NSBitmapImageRep(cgImage: held))
                }
                canvas.magnify(state: .ended, amount: -0.38, at: center)
            } else {
                document.toggleInspectorOverview(nil)
            }
            try await wait("Finish animating the inspector preview.", interval: .milliseconds(4)) { !canvas.isTransitioning }
            guard let gallery = panel.overviewForCheck,
                  let card = PanelSessionCheck.find("Edit.Panel.SpaceCard.\(selected.uuidString)", in: gallery.view),
                  let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds) else {
                throw Failure(description: "Capture the first frame of the inspector's card.")
            }
            card.cacheDisplay(in: card.bounds, to: bitmap)
            let samples = [magenta, green].map { countSamples(in: bitmap, matching: $0) }
            guard samples.allSatisfy({ $0 > 5 }) else {
                throw Failure(description: "Keep both horizontally scrolled terminals' glyphs in the first overview frame (samples \(samples)).")
            }
            guard let snapshot = gallery.spaces.first(where: { $0.id == selected })?.snapshot?.representations.first as? NSBitmapImageRep,
                  !testsHeader.isFocused else {
                throw Failure(description: "Keep keyboard focus in the gallery while reading the snapshot.")
            }
            try checkPreview(snapshot)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               let tile = gallery.thumbnailRect(for: selected, in: canvas) {
                let point = NSPoint(x: tile.midX, y: tile.midY)
                canvas.magnify(state: .began, amount: 0, at: point)
                canvas.magnify(state: .changed, amount: 0.15, at: point)
                guard !testsHeader.isFocused else { throw Failure(description: "Delay keyboard focus until landing.") }
                try PanelFramePresentationCheck.checkLights(canvas.zoomHeaderForCheck, header: testsHeader, amount: 1.0 / 3)
                canvas.magnify(state: .cancelled, amount: 0.15, at: point)
                try await wait("Return to the thumbnail after cancelling expansion.", interval: .milliseconds(4)) { !canvas.isTransitioning }
            }
            gallery.selectSpace(selected, pinching ? .keyboard : .pointer)
            try await wait("Finish returning to the split frame.", interval: .milliseconds(4)) { !canvas.isTransitioning }
            guard testsHeader.isFocused, testsHeader.previewFocus == nil, !testsHeader.presentingFocusImages,
                  try PanelFramePresentationCheck.headerColor(of: testsFrame, button: "Edit.Panel.FrameExpand").alphaComponent > 0.9 else {
                throw Failure(description: "Preserve the last focused frame when the live space takes keyboard focus.")
            }
        }
    }

    private static func wait(_ expectation: @autoclosure () -> String, interval: Duration = .milliseconds(80),
                             until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Failure(description: expectation()) }
            try await Task.sleep(for: interval)
        }
    }

    private static func countDarkLCDSamples(in image: NSImage) -> Int {
        countSamples(in: image) { color in
            abs(color.redComponent - 49 / 255) < 0.025 &&
                abs(color.greenComponent - 47 / 255) < 0.025 &&
                abs(color.blueComponent - 42 / 255) < 0.025
        }
    }

    private static func countSamples(in image: NSImage, matching: (NSColor) -> Bool) -> Int {
        guard let bitmap = image.representations.first as? NSBitmapImageRep else { return 0 }
        return countSamples(in: bitmap, matching: matching)
    }

    private static func countSamples(in bitmap: NSBitmapImageRep, matching: (NSColor) -> Bool) -> Int {
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 5) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), matching(color) { count += 1 }
            }
        }
        return count
    }
}
