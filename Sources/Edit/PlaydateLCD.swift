import CoreMedia
import CoreVideo
import Foundation

/// Locates the 1× LCD and its neutral bezel inside the yellow simulator case.
struct PlaydateLCD {
    private static let size = CVImageSize(width: 400, height: 240)
    private let pool: CVMutablePixelBuffer.Pool?
    private var sourceSize: CVImageSize = .zero
    private var origin: (x: Int, y: Int)?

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
        }
        guard size.width >= Self.size.width, size.height >= Self.size.height,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(source) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(source)
        if origin == nil {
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

    private static func locate(_ base: UnsafeRawPointer, stride bytesPerRow: Int, size: CVImageSize) -> (Int, Int)? {
        func pixel(_ x: Int, _ y: Int) -> UnsafePointer<UInt8> {
            (base + y * bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        }
        func isGray(_ x: Int, _ y: Int) -> Bool {
            let p = pixel(x, y)
            let r = Int(p[2]), g = Int(p[1]), b = Int(p[0])
            return max(r, g, b) - min(r, g, b) <= 40
        }

        // The system downsamples the Retina window. Both the LCD and its dark bezel
        // stay near gray, including antialiased text and the blended pixels at their edges.
        for y in stride(from: Self.size.height / 2, to: size.height, by: Self.size.height) {
            for x in stride(from: Self.size.width / 2, to: size.width, by: Self.size.width) where isGray(x, y) {
                var top = y, bottom = y + 1
                while top > 0, isGray(x, top - 1) { top -= 1 }
                while bottom < size.height, isGray(x, bottom) { bottom += 1 }
                let extraHeight = bottom - top - Self.size.height
                guard (0...32).contains(extraHeight) else { continue }

                let middleY = (top + bottom) / 2
                var left = x, right = x + 1
                while left > 0, isGray(left - 1, middleY) { left -= 1 }
                while right < size.width, isGray(right, middleY) { right += 1 }
                let extraWidth = right - left - Self.size.width
                guard (0...32).contains(extraWidth), abs(extraWidth - extraHeight) <= 2 else { continue }

                let origin = (left + extraWidth / 2, top + extraHeight / 2)
                // Ignore the blended outer edge when deciding if the launcher is drawn.
                var dark = 0, light = 0, colored = 0
                for py in stride(from: origin.1 + 4, to: origin.1 + Self.size.height - 4, by: 4) {
                    for px in stride(from: origin.0 + 4, to: origin.0 + Self.size.width - 4, by: 4) {
                        if !isGray(px, py) { colored += 1 }
                        let red = pixel(px, py)[2]
                        if red < 100 { dark += 1 }
                        if red > 145 { light += 1 }
                    }
                }
                if colored == 0, dark >= 8, light >= 8 { return origin }
            }
        }
        return nil
    }
}
