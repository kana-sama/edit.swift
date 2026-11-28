import AppKit
import AVFoundation
import Carbon
import CoreImage

@MainActor
enum PlaydateLiveCheck {
    static func run(screenshot: String?) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw Failure("Live Playdate check needs Screen & System Audio Recording permission for Edit Agent. No simulator was launched.")
        }
        guard PlaydateSourceWindow.hasAccessibilityAccess(prompt: false), CGPreflightPostEventAccess() else {
            throw Failure("Live Playdate check needs Accessibility permission for Edit Agent. No simulator was launched.")
        }

        let size = NSRect(x: 0, y: 0, width: 400, height: 240)
        let window = NSWindow(contentRect: size.offsetBy(dx: -24000, dy: -24000), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = NSView(frame: size)
        let display = AVSampleBufferDisplayLayer()
        host.layer = display
        host.wantsLayer = true
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        CATransaction.flush()

        let runtime = PlaydateRuntime()
        let capture = PlaydateCapture(layer: display)
        let sdk = try PlaydateSession.installedSDK()
        defer { capture.stop(); runtime.stop(immediately: true) }

        var problem: String?
        let visibility = PlaydateWindowCheck(runtime: runtime)
        defer { visibility.stop() }
        var lastRaw: CVPixelBuffer?
        var checkedCorner = false
        capture.observeFrameForCheck = { buffer in
            lastRaw = buffer
            guard hasTransparentCorner(buffer) else {
                problem = "The bottom-right pixel of the captured simulator window was opaque"; return
            }
            checkedCorner = true
        }
        var passed = false
        defer {
            if !passed, let screenshot, let lastRaw { try? write(lastRaw, to: sibling(screenshot, suffix: "-source")) }
        }
        let pid = try await runtime.start(using: sdk)
        try visibility.verify()
        try await capture.start(pid: pid) { problem = $0 }
        func verifySession() throws {
            try visibility.verify()
            if let problem { throw Failure(problem) }
        }

        func readFrame() throws -> Frame? {
            try verifySession()
            guard let buffer = display.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
            return Frame(buffer)
        }
        func waitForMenu(differentFrom baseline: Frame?) async throws -> Frame {
            let deadline = ContinuousClock.now + .seconds(6)
            var firstMatch: ContinuousClock.Instant?
            repeat {
                if let frame = try readFrame(), baseline.map({ frame.differs(from: $0) }) ?? true {
                    if let firstMatch, ContinuousClock.now - firstMatch >= .milliseconds(300) { return frame }
                    if firstMatch == nil { firstMatch = .now }
                } else { firstMatch = nil }
                try await Task.sleep(for: .milliseconds(70))
            } while ContinuousClock.now < deadline
            throw Failure(baseline == nil ? "The displayed LCD did not show contrasting menu pixels" :
                            "The displayed LCD did not change after simulator input")
        }
        func press(_ code: Int) async throws {
            runtime.key(CGKeyCode(code), down: true)
            defer { runtime.key(CGKeyCode(code), down: false) }
            try await Task.sleep(for: .milliseconds(100))
        }
        let initial = try await waitForMenu(differentFrom: nil)
        if let screenshot { try write(initial.buffer, to: URL(fileURLWithPath: screenshot)) }
        try await press(kVK_DownArrow)
        let selection = try await waitForMenu(differentFrom: initial)
        try await press(kVK_ANSI_S)
        let opened = try await waitForMenu(differentFrom: selection)
        guard opened.differs(from: initial) else { throw Failure("Opening the selection returned to the initial display") }
        if let screenshot { try write(opened.buffer, to: sibling(screenshot, suffix: "-opened")) }
        try verifySession()
        try visibility.verify(requireSource: true)
        guard checkedCorner else { throw Failure("No raw simulator frame was inspected for transparency") }
        passed = true
    }

    private static func hasTransparentCorner(_ buffer: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bottomRow = base + (height - 1) * CVPixelBufferGetBytesPerRow(buffer)
        return bottomRow.assumingMemoryBound(to: UInt8.self)[(width - 1) * 4 + 3] == 0
    }

    private static func sibling(_ path: String, suffix: String) -> URL {
        URL(fileURLWithPath: URL(fileURLWithPath: path).deletingPathExtension().path + suffix + ".png")
    }

    private static func write(_ buffer: CVPixelBuffer, to destination: URL) throws {
        let image = NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: buffer))
        guard let png = image.representation(using: .png, properties: [:]) else { throw Failure("Encode the captured frame") }
        try png.write(to: destination, options: .atomic)
    }

    private struct Frame {
        let buffer: CVPixelBuffer
        let dark: [Bool]

        init?(_ buffer: CVPixelBuffer) {
            guard CVPixelBufferGetWidth(buffer) == 400, CVPixelBufferGetHeight(buffer) == 240,
                  CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            var pixels: [Bool] = []
            var ink = 0, paper = 0
            for y in stride(from: 0, to: 240, by: 2) {
                let row = (base + y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
                for x in stride(from: 0, to: 400, by: 2) {
                    let r = Int(row[x * 4 + 2]), g = Int(row[x * 4 + 1]), b = Int(row[x * 4])
                    guard max(r, g, b) - min(r, g, b) < 35 else { return nil }
                    let isDark = r < 110
                    pixels.append(isDark)
                    if isDark { ink += 1 } else if r > 150 { paper += 1 }
                }
            }
            guard ink > 150, paper > 150 else { return nil }
            self.buffer = buffer
            dark = pixels
        }

        func differs(from other: Self) -> Bool {
            var changed = 0
            for i in dark.indices where dark[i] != other.dark[i] {
                changed += 1
                if changed >= 250 { return true }
            }
            return false
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
}
