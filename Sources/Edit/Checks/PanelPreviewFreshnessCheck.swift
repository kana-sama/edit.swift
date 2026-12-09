import AppKit
import SwiftTerm

@MainActor
enum PanelPreviewFreshnessCheck {
    private struct Failure: LocalizedError {
        let description: String
        var errorDescription: String? { "Space preview: " + description }
    }

    static func run(in app: Edit) async throws {
        try await checkScrolledTerminals(in: app)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 800, height: 550))
        document.togglePanel(.below)
        let host = try PanelSessionCheck.panelView(.below, in: window)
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
        let center = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        canvas.magnify(state: .began, amount: 0, at: center)
        canvas.magnify(state: .changed, amount: -0.38, at: center)
        guard let overview = panel.overviewForCheck, let card = overview.thumbnailRect(for: shellID, in: canvas) else {
            throw Failure(description: "Find the shell's card during the inward pinch.")
        }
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
        if let rect = canvas.zoomFrameForCheck {
            try await wait("See the latest shell output during the held pinch.") { showsLatestOutput(in: rect) }
        }
        canvas.magnify(state: .ended, amount: -0.38, at: center)
        try await wait("Settle the inward pinch.", interval: .milliseconds(4)) { !canvas.isTransitioning }
        guard showsLatestOutput(in: card) else {
            throw Failure(description: "Keep the latest shell output in the first frame of the settled card.")
        }
    }

    private static func checkScrolledTerminals(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 930, height: 710))
        window.appearance = NSAppearance(named: .darkAqua)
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
        for open in [{ document.toggleInspectorOverview(nil) }, {
            canvas.magnify(state: .began, amount: 0, at: center)
            canvas.magnify(state: .changed, amount: -0.38, at: center)
            canvas.magnify(state: .ended, amount: -0.38, at: center)
        }] {
            open()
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
            gallery.selectSpace(selected, .keyboard)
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
