import AppKit

/// Refract the split diagrams only. Sampling the toolbar backdrop would blur
/// the dividers, and asking a terminal for pixels would stall the gesture.
@MainActor
final class PanelSpaceLens {
    private let scale: CGFloat = 4
    private let padding: CGFloat = 7
    private var source: CGContext?
    private var result: CGContext?
    private struct Ray {
        let x, y, dx, dy, fringe: Float
    }
    private var rays = [Ray]()

    static func fill(dark: Bool) -> NSColor {
        NSColor.controlAccentColor.withAlphaComponent(dark ? 0.105 : 0.078)
    }

    static func border(dark: Bool) -> NSColor {
        NSColor.controlAccentColor.withAlphaComponent(dark ? 0.38 : 0.30)
    }

    static func ink(focused: Bool, lift: CGFloat) -> NSColor {
        NSColor.controlAccentColor.withAlphaComponent(focused ? 0.99 - 0.05 * lift : 0.40 + 0.07 * lift)
    }

    static func smooth(_ progress: CGFloat) -> CGFloat {
        let t = min(1, max(0, progress))
        return t * t * (3 - 2 * t)
    }

    func draw(center: CGPoint, step: CGFloat, lift: CGFloat, backingScale: CGFloat,
              dark: Bool, diagrams: (Bool) -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: step - 4 + 10 * lift, height: 26 + 6 * lift)
        let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                          width: size.width, height: size.height)
        let radius = 8.5 + 3.5 * lift
        func shape(_ inset: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: radius - inset, yRadius: radius - inset)
        }
        let edge = shape(0)
        let outside = NSBezierPath(rect: context.boundingBoxOfClipPath)
        outside.append(edge)
        outside.windingRule = .evenOdd
        context.saveGState()
        outside.addClip()
        diagrams(false)
        context.restoreGState()

        context.saveGState()
        edge.addClip()
        context.setAlpha(1 - lift)
        Self.fill(dark: dark).setFill()
        rect.fill()
        Self.border(dark: dark).setStroke()
        let line = shape(0.4)
        line.lineWidth = 0.8
        line.stroke()
        context.setAlpha(1)

        // Keep the sampling surface on the pixel grid for the whole motion.
        // One point of overscan lets the optical center travel between pixels.
        let width = step + 8
        let x = ((center.x - width / 2) * backingScale).rounded() / backingScale
        let sample = CGRect(x: x, y: center.y - 16, width: width, height: 32)
        prepare(size: sample.size)
        if let source, let result {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: source, flipped: false)
            source.clear(CGRect(origin: .zero, size: sample.size).insetBy(dx: -2 * padding, dy: -2 * padding))
            source.saveGState()
            source.translateBy(x: padding - sample.minX, y: padding - sample.minY)
            diagrams(true)
            source.restoreGState()
            NSGraphicsContext.restoreGraphicsState()
            refract(source, into: result, lift: lift, shift: sample.midX - center.x)
            if let image = result.makeImage() {
                context.interpolationQuality = .high
                context.draw(image, in: sample)
            }
        } else {
            diagrams(true)
        }
        context.restoreGState()

        edge.append(shape(0.65))
        edge.windingRule = .evenOdd
        context.saveGState()
        context.setAlpha(lift)
        NSGradient(colors: [.white.withAlphaComponent(dark ? 0.34 : 0.65), .black.withAlphaComponent(0.19),
                            .white.withAlphaComponent(dark ? 0.23 : 0.36), .black.withAlphaComponent(0.24)])?
            .draw(in: edge, angle: -68)
        context.restoreGState()
    }

    // The displacement field depends on the slot width, never on the swipe position.
    private func prepare(size: CGSize) {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard result?.width != width || result?.height != height || source == nil else { return }
        func bitmap(_ w: Int, _ h: Int) -> CGContext? {
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        let border = Int(scale * padding)
        source = bitmap(width + 2 * border, height + 2 * border)
        result = bitmap(width, height)
        source?.scaleBy(x: scale, y: scale)
        rays.removeAll(keepingCapacity: true)
        rays.reserveCapacity(width * height)
        let rx = size.width * scale / 2 - scale, ry = size.height * scale / 2
        for j in 0..<height {
            let v = (CGFloat(j) + 0.5 - ry) / ry
            for i in 0..<width {
                let u = (CGFloat(i) + 0.5 - rx - scale) / rx
                let r = pow(pow(abs(u), 3.35) + pow(abs(v), 3.35), 1 / 3.35)
                let nx = u * pow(abs(u), 1.35) / rx, ny = v * pow(abs(v), 1.35) / ry
                let norm = max(hypot(nx, ny), 0.000001)
                let bevel = Self.smooth((r - 0.46) / 0.56)
                let bend = -4.25 * scale * bevel * bevel
                let dx = nx / norm * bend - u * rx * (0.04 + 0.085 * pow(abs(v), 5))
                let dy = ny / norm * bend * 0.82 - v * ry * (0.04 + 0.28 * pow(abs(u), 5))
                rays.append(Ray(x: Float(i + border), y: Float(j + border), dx: Float(dx), dy: Float(dy),
                                fringe: Float(0.085 * bevel)))
            }
        }
    }

    private func refract(_ source: CGContext, into result: CGContext, lift: CGFloat, shift: CGFloat) {
        guard let src = source.data?.assumingMemoryBound(to: UInt8.self),
              let dst = result.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let offset = shift * scale, lo = Int(floor(offset)), t = Float(offset - CGFloat(lo))
        let width = source.width, stride = result.width
        for (n, ray) in rays.enumerated() {
            let column = n % stride
            let j = n - column + min(stride - 2, max(0, column + lo))
            let a = rays[j], b = rays[j + 1]
            let dx = (a.dx + t * (b.dx - a.dx)) * Float(lift)
            let dy = (a.dy + t * (b.dy - a.dy)) * Float(lift)
            let fringe = a.fringe + t * (b.fringe - a.fringe)
            // The padded source covers the edge offsets and the bilinear footprint.
            @inline(__always) func value(_ channel: Int, _ factor: Float) -> UInt8 {
                let x = ray.x + dx * factor, y = ray.y + dy * factor
                let ix = Int(x), iy = Int(y), fx = x - Float(ix), fy = y - Float(iy)
                let i = (iy * width + ix) * 4 + channel, k = i + 4 * width
                let p = Float(src[i]) * (1 - fx) + Float(src[i + 4]) * fx
                let q = Float(src[k]) * (1 - fx) + Float(src[k + 4]) * fx
                return UInt8(p * (1 - fy) + q * fy + 0.5)
            }
            let i = n * 4
            dst[i] = value(0, 1 - fringe)
            dst[i + 1] = value(1, 1)
            dst[i + 2] = value(2, 1 + fringe)
            dst[i + 3] = max(value(3, 1), dst[i], dst[i + 1], dst[i + 2])
        }
    }
}
