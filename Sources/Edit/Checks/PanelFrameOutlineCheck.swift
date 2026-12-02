import AppKit

@MainActor
enum PanelFrameOutlineCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Panel frame outline: " + message }
    }

    static func checkDropPreview(from header: NSView, onto destination: PanelFrameView, pasteboard: NSPasteboard) throws {
        guard let preview = destination.subviews.first(where: { $0.identifier?.rawValue == "Edit.Panel.DropPreview" }) else {
            throw Failure("Find the frame drop preview.")
        }
        let bounds = destination.bounds
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let targets: [(NSPoint, NSRect)] = [
            (.init(x: 2, y: center.y), bounds.divided(atDistance: bounds.width / 2, from: .minXEdge).slice),
            (.init(x: bounds.maxX - 2, y: center.y), bounds.divided(atDistance: bounds.width / 2, from: .maxXEdge).slice),
            (.init(x: center.x, y: 2), bounds.divided(atDistance: bounds.height / 2, from: .minYEdge).slice),
            (.init(x: center.x, y: bounds.maxY - 2), bounds.divided(atDistance: bounds.height / 2, from: .maxYEdge).slice),
            (center, bounds),
        ]
        for (point, rect) in targets {
            let drag = CheckDraggingInfo(source: header, location: destination.convert(point, to: nil), pasteboard: pasteboard)
            guard destination.draggingUpdated(drag) == .move, !preview.isHidden, preview.frame == rect else {
                throw Failure("Show the future frame under the pointer while dragging across the split targets.")
            }
        }
        destination.draggingExited(nil)
        guard preview.isHidden else { throw Failure("Clear the drop preview when the drag leaves the frame.") }
    }

    static func run(in document: DocumentWindow, responder: NSView) throws {
        let window = document.window
        guard let frame = PanelFrameView.containing(responder), let surface = frame.panel?.view else {
            throw Failure("Find the panel containing the requested control.")
        }
        document.focusContent()
        window.layoutIfNeeded()

        // A shared border occupies the divider between the frames. An outer border
        // occupies the first point inside the content area of the panel.
        guard let content = surface.subviews.first(where: { $0.identifier?.rawValue == "Edit.Terminal.Content" }) else {
            throw Failure("Find the space containing the frame.")
        }
        let space = frame.convert(content.bounds, from: content)
        let bounds = frame.bounds
        let left = bounds.minX + (abs(space.minX - bounds.minX) < 0.5 ? 0 : -1)
        let right = bounds.maxX - (abs(space.maxX - bounds.maxX) < 0.5 ? 1 : 0)
        let top = bounds.maxY - (abs(space.maxY - bounds.maxY) < 0.5 ? 1 : 0)
        let bottom = bounds.minY + (abs(space.minY - bounds.minY) < 0.5 ? 0 : -1)
        let headerY = floor(frame.header.frame.midY)
        let centerX = floor(bounds.midX)
        let samples = [
            ("above the header", NSPoint(x: centerX, y: top)),
            ("at its upper left corner", NSPoint(x: left, y: top)),
            ("at its upper right corner", NSPoint(x: right, y: top)),
            ("left of the header", NSPoint(x: left, y: headerY)),
            ("right of the header", NSPoint(x: right, y: headerY)),
            ("along the body", NSPoint(x: left, y: floor(bounds.midY))),
            ("below the body", NSPoint(x: centerX, y: bottom)),
        ]

        func pixel(_ point: NSPoint) throws -> NSColor {
            let rect = surface.convert(NSRect(origin: point, size: NSSize(width: 1, height: 1)), from: frame)
            guard let bitmap = surface.bitmapImageRepForCachingDisplay(in: rect) else {
                throw Failure("Capture the visible panel.")
            }
            surface.cacheDisplay(in: rect, to: bitmap)
            guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else {
                throw Failure("Read a pixel from the visible panel.")
            }
            return color
        }

        func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) +
                abs(a.blueComponent - b.blueComponent) + abs(a.alphaComponent - b.alphaComponent)
        }

        let resting = try samples.map { try pixel($0.1) }
        let insideHeader = try pixel(NSPoint(x: centerX, y: bounds.maxY - 3))
        guard distance(resting[0], insideHeader) > 0.03 else {
            throw Failure("Show the resting top edge above the \(frame.kind.title) header.")
        }
        guard window.makeFirstResponder(responder), PanelFrameView.containing(window.firstResponder) === frame else {
            throw Failure("Focus \(frame.kind.title) through its content.")
        }
        for ((edge, point), before) in zip(samples, resting) {
            guard try distance(pixel(point), before) > 0.12 else {
                throw Failure("Draw the focused \(frame.kind.title) border \(edge).")
            }
        }
    }
}
