import AppKit

/// Blend the two native drawings of just the header, including the two
/// different SF Symbols. Neither the terminal nor a glass background is baked in.
@MainActor
final class PanelHeaderFade {
    struct Images {
        let rect: CGRect
        let neutral: CGImage
        let focused: CGImage
    }

    let layer = CALayer()
    private let images: Images
    private weak var liveHeader: PanelFrameHeader?

    init(_ images: Images) {
        self.images = images
        layer.minificationFilter = .trilinear
        layer.contents = images.neutral
    }

    convenience init?(live header: PanelFrameHeader) {
        guard let images = header.focusImages(in: header), let host = header.layer else { return nil }
        self.init(images)
        liveHeader = header
        layer.frame = images.rect
        layer.zPosition = 0.5
        host.addSublayer(layer)
        header.presentingFocusImages = true
    }

    func install(over tile: CALayer, fullSize: CGSize) -> CGRect {
        let rect = images.rect.applying(CGAffineTransform(scaleX: tile.bounds.width / fullSize.width,
                                                        y: tile.bounds.height / fullSize.height))
        layer.frame = rect.offsetBy(dx: tile.frame.minX, dy: tile.frame.minY)
        layer.zPosition = tile.zPosition + 1
        tile.superlayer?.addSublayer(layer)
        return rect
    }

    func remove() {
        layer.removeFromSuperlayer()
        liveHeader?.presentingFocusImages = false
    }

    // Add weighted premultiplied pixels. Fading two translucent layers over
    // one another would make the title and glyphs dim at the midpoint.
    private func pixels(at amount: CGFloat) -> CGImage {
        if amount <= 0 { return images.neutral }
        if amount >= 1 { return images.focused }
        let w = images.neutral.width, h = images.neutral.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: images.neutral.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return images.neutral }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        context.setAlpha(1 - amount)
        context.draw(images.neutral, in: bounds)
        context.setBlendMode(.plusLighter)
        context.setAlpha(amount)
        context.draw(images.focused, in: bounds)
        return context.makeImage() ?? images.neutral
    }

    func show(_ amount: CGFloat, from start: CGFloat? = nil, timing: CABasicAnimation? = nil) {
        layer.removeAnimation(forKey: "focus")
        let end = pixels(at: amount)
        layer.contents = end
        guard let start, let timing, start != amount else { return }
        let fade = CABasicAnimation(keyPath: "contents")
        fade.fromValue = pixels(at: start)
        fade.toValue = end
        fade.beginTime = timing.beginTime
        fade.duration = timing.duration
        fade.timingFunction = timing.timingFunction
        layer.add(fade, forKey: "focus")
    }
}
