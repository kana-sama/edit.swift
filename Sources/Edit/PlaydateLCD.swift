import CoreMedia
import CoreVideo
import Foundation

/// Locates the 1× LCD inside the simulator's window by its two device-appearance colors.
struct PlaydateLCD {
    private static let size = CVImageSize(width: 400, height: 240)
    private let pool: CVMutablePixelBuffer.Pool?
    private var sourceSize: CVImageSize = .zero
    private var origin: (x: Int, y: Int)?
    private var searches = 0
    private var nextSearch = ContinuousClock.now

    init() {
        var attributes = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                        size: Self.size)
        attributes.backing = .ioSurface
        pool = try? CVMutablePixelBuffer.Pool(pixelBufferAttributes: attributes)
    }

    mutating func frame(_ sample: CMSampleBuffer) -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        guard let source = sample.imageBuffer, let pool,
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else { return nil }
        let size = CVImageSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        if sourceSize != size {
            sourceSize = size
            origin = nil
            searches = 0
            nextSearch = .now
        }
        guard size.width >= Self.size.width, size.height >= Self.size.height,
              origin != nil || (searches < 5 && ContinuousClock.now >= nextSearch),
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(source) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(source)
        if origin == nil {
            searches += 1
            nextSearch = .now + .milliseconds(400)
            origin = Self.locate(base, stride: stride, size: size)
        }
        guard let origin, var image = try? pool.makeMutablePixelBuffer() else { return nil }
        let start = base + stride * origin.y + origin.x * 4
        let copied = image.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first, let destination = plane.bytes.baseAddress else { return false }
            for row in 0..<Self.size.height {
                memcpy(destination + row * plane.properties.bytesPerRow, start + row * stride, Self.size.width * 4)
            }
            return true
        }
        guard copied else { return nil }
        let frame = CMReadySampleBuffer(pixelBuffer: CVReadOnlyPixelBuffer(image),
                                        presentationTimeStamp: sample.presentationTimeStamp)
        return CMReadySampleBuffer(frame)
    }

    private static func locate(_ base: UnsafeRawPointer, stride: Int, size: CVImageSize) -> (Int, Int)? {
        var previousX: Int?
        var firstRow = 0
        // Require an entire 400×240 rectangle bounded on all sides, including for a blank LCD.
        for y in 0...size.height {
            var xOrigin: Int?
            if y < size.height {
                let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
                var run = 0
                for x in 0...size.width {
                    if x < size.width, lcdColor(row + x * 4) {
                        run += 1
                    } else {
                        if run == Self.size.width { xOrigin = x - run; break }
                        run = 0
                    }
                }
            }
            if xOrigin != previousX {
                if let previousX, y - firstRow == Self.size.height { return (previousX, firstRow) }
                previousX = xOrigin
                firstRow = y
            }
        }
        return nil
    }

    private static func lcdColor(_ bgra: UnsafePointer<UInt8>) -> Bool {
        let red = Int(bgra[2]), green = Int(bgra[1]), blue = Int(bgra[0])
        // Both SDK display palettes are slightly warm. This excludes the yellow case and neutral window chrome.
        return ((35...68).contains(red) || (160...230).contains(red)) && (2...23).contains(red - blue)
            && abs(green - (red + blue) / 2) <= 8
    }
}
