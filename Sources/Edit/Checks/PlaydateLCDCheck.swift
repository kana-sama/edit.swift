import CoreMedia
import CoreVideo
import Foundation

enum PlaydateLCDCheck {
    static func run() throws {
        guard let sample = try captureFixture(lcdWidth: 400),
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
        guard try captureFixture(lcdWidth: 399) == nil else {
            throw Failure("Keep the full window when its contents don't match the SDK's display geometry")
        }
    }

    private static func pixel(x: Int, y: Int) -> UInt32 {
        ((x / 9 + y / 17) % 3 == 0) ? 0xFF322F29 : 0xFFD7D4CC
    }

    private static func captureFixture(lcdWidth: Int) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let size = CVImageSize(width: 485, height: 459)
        var window = try CVMutablePixelBuffer(.init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                    size: size))
        window.accessUnsafeMutableRawPlaneBytes { planes in
            let plane = planes[0]
            let base = plane.bytes.baseAddress!
            for y in 0..<size.height {
                let row = (base + y * plane.properties.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                row.update(repeating: y < 20 ? 0xFFCCCCCC : 0xFFFFB738, count: size.width)
                if (57..<297).contains(y) {
                    for x in 0..<lcdWidth { row[13 + x] = pixel(x: x, y: y - 57) }
                }
            }
        }
        let sample = CMReadySampleBuffer(pixelBuffer: CVReadOnlyPixelBuffer(window), presentationTimeStamp: .zero)
        var lcd = PlaydateLCD()
        return sample.withUnsafeSampleBuffer { lcd.frame($0) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Playdate LCD: " + message }
    }
}
