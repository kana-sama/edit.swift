import AppKit

@MainActor
enum PanelThumbnail {
    static func display(_ pixels: CGImage?, in layer: CALayer, backingScale: CGFloat) {
        layer.contentsScale = backingScale
        layer.contentsGravity = .resizeAspect
        layer.minificationFilter = .trilinear
        layer.contents = pixels
    }

    /// Capture the live hierarchy at thumbnail resolution without changing its size or parent.
    static func capture(_ view: NSView, maxSize: NSSize, background: NSColor? = nil,
                        terminalViewports: [NSView] = []) -> NSImage? {
        let bounds = view.bounds
        guard let window = view.window, !bounds.isEmpty, !view.isHiddenOrHasHiddenAncestor else { return nil }
        view.layoutSubtreeIfNeeded()
        let scale = min(1, maxSize.width / bounds.width, maxSize.height / bounds.height)
        let size = NSSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        let backing = window.backingScaleFactor
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * backing)),
                pixelsHigh: Int(ceil(size.height * backing)), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        if !terminalViewports.isEmpty, let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
            // AppKit can omit a terminal's text when caching the whole space. Capture
            // each clipped viewport separately at backing resolution, then scale it.
            let extent = context.boundingBoxOfClipPath
            let scaleX = extent.width / bounds.width, scaleY = extent.height / bounds.height
            context.interpolationQuality = .high
            context.setBlendMode(.copy)
            for terminal in terminalViewports {
                let viewport = terminal.visibleRect
                guard !viewport.isEmpty, let rendered = terminal.bitmapImageRepForCachingDisplay(in: viewport) else { continue }
                terminal.cacheDisplay(in: viewport, to: rendered)
                guard let pixels = rendered.cgImage else { continue }
                let rect = view.convert(viewport, from: terminal)
                let bottom = view.isFlipped ? bounds.maxY - rect.maxY : rect.minY - bounds.minY
                context.draw(pixels, in: NSRect(x: extent.minX + (rect.minX - bounds.minX) * scaleX,
                                                y: extent.minY + bottom * scaleY,
                                                width: rect.width * scaleX, height: rect.height * scaleY))
            }
        }
        // Space previews composite over the panel's material. A dragged thumbnail
        // supplies its own backing while it travels outside the panel.
        if let background, let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                context.setBlendMode(.destinationOver)
                context.setFillColor(background.cgColor)
                context.fill(context.boundingBoxOfClipPath)
            }
        }
        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}
