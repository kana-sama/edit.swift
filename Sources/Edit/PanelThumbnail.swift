import AppKit

@MainActor
enum PanelThumbnail {
    static let spaceSize = NSSize(width: 800, height: 600)

    /// Capture the live hierarchy at thumbnail resolution without changing its size or parent.
    static func capture(_ view: NSView, maxSize: NSSize) -> NSImage? {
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
        // The live panel shows through translucent views, including the shell. Composite that
        // backing color beneath the complete native capture, preserving its glyphs and chrome.
        if let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                context.setBlendMode(.destinationOver)
                context.setFillColor(NSColor.windowBackgroundColor.cgColor)
                context.fill(context.boundingBoxOfClipPath)
            }
        }
        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}
