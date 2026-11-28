import AppKit
import AVFoundation
import ImageIO
import VideoToolbox
import CoreMedia
import CoreVideo
import Foundation

@MainActor
enum PlaydateLCDCheck {
    static func run() async throws {
        let title = "Playdate Simulator"
        let device = CGRect(x: 0, y: 0, width: 485, height: 459)
        let auxiliary = CGRect(x: 0, y: 0, width: 500, height: 500)
        guard !PlaydateCapture.isDeviceWindow(title: title, frame: .zero),
              !PlaydateCapture.isDeviceWindow(title: title, frame: auxiliary),
              !PlaydateCapture.isDeviceWindow(title: "Console", frame: device),
              PlaydateCapture.isDeviceWindow(title: title, frame: device) else {
            throw Failure("Wait for the sized device window before capturing its content")
        }
        var lcd = PlaydateLCD()
        for _ in 0..<6 {
            guard try captureFixture(lcdWidth: 400, flat: true, lcd: &lcd) == nil else {
                throw Failure("Keep waiting for the launcher while its LCD is blank")
            }
        }
        guard let sample = try captureFixture(lcdWidth: 400, lcd: &lcd),
              let image = CMReadySampleBuffer<CVReadOnlyPixelBuffer>(sample)?.content,
              image.size == CVImageSize(width: 400, height: 240) else {
            throw Failure("Find the 400×240 LCD inside the simulator chrome")
        }
        let matches = image.accessUnsafeRawPlaneBytes { planes in
            guard let plane = planes.first, let base = plane.bytes.baseAddress else { return false }
            for y in 0..<240 {
                let row = (base + y * plane.properties.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                for x in 0..<400 where row[x] != pixel(x: x, y: y) { return false }
            }
            return true
        }
        guard matches else { throw Failure("Preserve every LCD pixel and exclude its frame") }
        guard try captureFixture(lcdWidth: 400, flat: true, lcd: &lcd) != nil else {
            throw Failure("Continue presenting a blank game frame after locating the LCD")
        }
        var incompatible = PlaydateLCD()
        guard try captureFixture(lcdWidth: 399, lcd: &incompatible) == nil else {
            throw Failure("Reject a simulator window without a complete LCD")
        }
        let synthetic = try fixture(lcdWidth: 400)
        let syntheticImage: CGImage? = synthetic.withUnsafeSampleBuffer { sample in
            guard let buffer = sample.imageBuffer else { return nil }
            var image: CGImage?
            guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr else { return nil }
            return image
        }
        guard let syntheticImage else { throw Failure("Create a simulated SDK window image") }
        try await checkDisplayed(syntheticImage, x: 13, y: 57)
        if let path = ProcessInfo.processInfo.environment["EDIT_PLAYDATE_SOURCE_FRAME"] {
            // In the SDK 3.1.2 1× capture the neutral bezel starts at (9, 9), nine pixels outside the LCD.
            try await checkDisplayed(try readSource(path), x: 18, y: 18, expectTransparentCorner: true)
        }
    }

    private static let colors: [UInt32] = [0xFF322F29, 0xFF615D57, 0xFFA7A59F, 0xFFD7D4CC]
    private static func pixel(x: Int, y: Int) -> UInt32 { colors[(x / 9 + y / 17) % colors.count] }

    private static func captureFixture(lcdWidth: Int, flat: Bool = false,
                                       lcd: inout PlaydateLCD) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let sample = try fixture(lcdWidth: lcdWidth, flat: flat)
        return sample.withUnsafeSampleBuffer { lcd.frame($0) }
    }

    private static func fixture(lcdWidth: Int, flat: Bool = false) throws -> CMReadySampleBuffer<CVReadOnlyPixelBuffer> {
        let size = CVImageSize(width: 485, height: 459)
        var window = try CVMutablePixelBuffer(.init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                    size: size))
        window.accessUnsafeMutableRawPlaneBytes { planes in
            let plane = planes[0]
            let base = plane.bytes.baseAddress!
            for y in 0..<size.height {
                let row = (base + y * plane.properties.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                row.update(repeating: y < 20 ? 0xFFCCCCCC : 0xFFFFB738, count: size.width)
                if lcdWidth == 400, (48..<306).contains(y) {
                    // The simulator's dark bezel shares the gray tones in its downsampled LCD.
                    (row + 4).update(repeating: 0xFF262420, count: 418)
                }
                if (57..<297).contains(y) {
                    for x in 0..<lcdWidth { row[13 + x] = flat ? 0xFFD7D4CC : pixel(x: x, y: y - 57) }
                }
            }
        }
        return CMReadySampleBuffer(pixelBuffer: CVReadOnlyPixelBuffer(window), presentationTimeStamp: .zero)
    }

    private static func readSource(_ path: String) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 485 && image.height == 459 else {
            throw Failure("Expected a 485×459 SDK 3.1.2 window PNG at \(path)")
        }
        return image
    }

    private static func checkDisplayed(_ source: CGImage, x: Int, y: Int, expectTransparentCorner: Bool = false) async throws {
        let size = CGRect(x: 0, y: 0, width: 400, height: 240)
        let window = NSWindow(contentRect: size.offsetBy(dx: -24000, dy: -24000),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let host = NSView(frame: size)
        let layer = AVSampleBufferDisplayLayer()
        host.layer = layer
        host.wantsLayer = true
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        CATransaction.flush()
        let capture = PlaydateCapture(layer: layer)
        defer { capture.stop() }
        var raw: CVPixelBuffer?
        capture.observeFrameForCheck = { raw = $0 }
        try capture.presentLCD(from: source)
        guard let raw, CVPixelBufferLockBaseAddress(raw, .readOnly) == kCVReturnSuccess else {
            throw Failure("Read the converted SDK window pixels")
        }
        defer { CVPixelBufferUnlockBaseAddress(raw, .readOnly) }
        guard let input = CVPixelBufferGetBaseAddress(raw) else { throw Failure("Read the captured window image") }
        let inputStride = CVPixelBufferGetBytesPerRow(raw)
        if expectTransparentCorner {
            let corner = input + (source.height - 1) * inputStride + (source.width - 1) * 4
            guard corner.load(fromByteOffset: 3, as: UInt8.self) == 0 else {
                throw Failure("The only SDK window corner touching the display must be fully transparent")
            }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        var frame = layer.sampleBufferRenderer.displayedPixelBuffer()
        while frame == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            frame = layer.sampleBufferRenderer.displayedPixelBuffer()
        }
        guard let frame, CVPixelBufferGetWidth(frame) == 400, CVPixelBufferGetHeight(frame) == 240,
              CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else {
            throw Failure("Display the 400×240 cropped LCD through the video renderer")
        }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { throw Failure("Read the displayed pixels") }
        var light = 0, dark = 0
        for row in 0..<240 {
            let displayed = base + row * CVPixelBufferGetBytesPerRow(frame)
            let expected = input + (y + row) * inputStride + x * 4
            guard memcmp(displayed, expected, 400 * 4) == 0 else {
                throw Failure("Display every LCD pixel at the measured crop")
            }
            let bytes = displayed.assumingMemoryBound(to: UInt8.self)
            for col in stride(from: 0, to: 400, by: 4) {
                let red = bytes[col * 4 + 2]
                if red < 100 { dark += 1 }
                if red > 145 { light += 1 }
            }
        }
        guard dark > 150, light > 150 else { throw Failure("Render contrasting launcher pixels") }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Playdate LCD: " + message }
    }
}
