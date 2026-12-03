import AppKit
import SwiftTerm

@MainActor
enum PanelPreviewFreshnessCheck {
    private struct Failure: LocalizedError {
        let description: String
        var errorDescription: String? { "Space preview: " + description }
    }

    static func run(in app: Edit) async throws {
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
    }

    private static func wait(_ expectation: @autoclosure () -> String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw Failure(description: expectation()) }
            try await Task.sleep(for: .milliseconds(80))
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
        var count = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 5) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), matching(color) { count += 1 }
            }
        }
        return count
    }
}
