import AppKit

@MainActor
enum PanelFramePresentationCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Panel frame presentation: " + message }
    }

    private final class DragTimer: NSObject {
        let tick: () -> Void
        init(_ tick: @escaping () -> Void) { self.tick = tick }
        @objc func fire() { tick() }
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

    static func checkResize(in document: DocumentWindow, outer: NSSplitView, inner: NSSplitView, responder: NSView) throws {
        let window = document.window
        guard let frame = PanelFrameView.containing(responder), window.makeFirstResponder(responder),
              outer.isVertical, !inner.isVertical, let inspector = window.contentViewController as? NSSplitViewController else {
            throw Failure("Focus the lower right frame in a nested split.")
        }
        let originalWindow = window.frame
        let position = inner.arrangedSubviews[0].frame.maxY
        guard let inspectorItem = inspector.splitViewItems.first(where: { $0.behavior == .inspector }) else {
            throw Failure("Find the visible inspector before resizing it.")
        }
        let inspectorView = inspectorItem.viewController.view
        let inspectorWidth = inspectorView.frame.width
        window.setFrameOrigin(NSPoint(x: -16_000, y: -16_000))
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.setFrame(originalWindow, display: false)
            try? PanelSessionCheck.resizeInspector(in: window, to: inspectorWidth)
            inner.setPosition(position, ofDividerAt: 0)
            window.layoutIfNeeded()
        }
        guard window.alphaValue == 0, !NSApp.isActive else { throw Failure("Keep the resize check invisible.") }
        func displayCycle() {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        }
        displayCycle()

        let focusedColor = try headerColor(of: frame)
        func checkPaint(_ operation: String) throws {
            let color = try headerColor(of: frame)
            guard window.focusedPanelFrame === frame, frame.header.isFocused,
                  distance(color, focusedColor) < 0.06 else {
                throw Failure("Keep the active header emphasized during \(operation) (focused \(frame.header.isFocused), fill \(color), initial \(focusedColor)).")
            }
        }
        func mouse(_ type: NSEvent.EventType, by offset: CGFloat) throws -> NSEvent {
            let point = NSPoint(x: inner.bounds.midX, y: position + inner.dividerThickness / 2 + offset)
            guard let event = NSEvent.mouseEvent(with: type, location: inner.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure("Create the divider event.") }
            return event
        }
        let down = try mouse(.leftMouseDown, by: 0)
        let first = try mouse(.leftMouseDragged, by: 32)
        let second = try mouse(.leftMouseDragged, by: -18)
        let up = try mouse(.leftMouseUp, by: -18)
        var step = 0
        var failure: Error?
        // Give AppKit a display cycle after each drag event before sampling the header.
        let driver = DragTimer {
            let offset: CGFloat = step == 0 ? 32 : -18
            do {
                guard abs(inner.arrangedSubviews[0].frame.maxY - position - offset) <= 1 else {
                    throw Failure("Move the nested divider before sampling its shared edge.")
                }
                try checkPaint("native divider tracking")
            } catch { failure = error }
            step += 1
            NSApp.postEvent(step == 1 && failure == nil ? second : up, atStart: false)
        }
        let timer = Timer(timeInterval: 0.075, target: driver, selector: #selector(DragTimer.fire), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .eventTracking)
        NSApp.postEvent(first, atStart: false)
        inner.mouseDown(with: down)
        timer.invalidate()
        if let failure { throw failure }
        guard step == 2 else { throw Failure("Sample both intermediate drag positions.") }

        try PanelSessionCheck.resizeInspector(in: window, to: inspectorWidth + 40)
        displayCycle()
        guard abs(inspectorView.frame.width - inspectorWidth - 40) <= 1 else {
            throw Failure("Move the visible inspector edge by 40 points before checking its focused header (\(inspectorWidth) to \(inspectorView.frame.width)).")
        }
        try checkPaint("panel resize")
        var larger = window.frame
        larger.size.width += 80
        larger.size.height += 60
        window.setFrame(larger, display: true)
        displayCycle()
        try checkPaint("window resize")
    }

    static func run(in document: DocumentWindow, responder: NSView, focus: (() throws -> Void)? = nil) throws {
        let window = document.window
        guard let frame = PanelFrameView.containing(responder), let surface = frame.panel?.view else {
            throw Failure("Find the panel containing the requested control.")
        }
        document.focusContent()
        window.layoutIfNeeded()

        // A shared border occupies the divider between the frames. An outer border
        // occupies the first point inside the content area of the panel.
        let ancestors = sequence(first: frame as NSView, next: \.superview)
        guard let content = ancestors.first(where: { $0.identifier?.rawValue == "Edit.Terminal.Content" }) else {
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

        let restingHeader = try headerColor(of: frame)
        let resting = try samples.map { try pixel($0.1) }
        let wasHidden = frame.topBorder.isHidden
        frame.topBorder.isHidden = true
        let background = try samples.map { try pixel($0.1) }
        frame.topBorder.isHidden = wasHidden
        let touchesTop = abs(space.maxY - bounds.maxY) < 0.5
        for index in samples.indices {
            let (edge, point) = samples[index]
            let drawsTop = touchesTop && point.y == top && bounds.contains(point)
            let difference = distance(resting[index], background[index])
            guard drawsTop ? difference >= 0.03 : difference < 0.03 else {
                throw Failure("Paint the resting \(frame.kind.title) border only across the top of the space, sampling \(edge).")
            }
        }
        let headerRect = frame.header.frame
        let bodyRect = frame.body?.frame
        if let focus { try focus() } else { window.makeFirstResponder(responder) }
        window.layoutIfNeeded()
        guard window.focusedPanelFrame === frame, PanelFrameView.containing(window.firstResponder) === frame else {
            throw Failure("Focus \(frame.kind.title) through its content.")
        }
        guard frame.bounds == bounds, frame.header.frame == headerRect, frame.body?.frame == bodyRect else {
            throw Failure("Keep the \(frame.kind.title) frame, header and contents in place when focus moves.")
        }
        guard frame.header.isFocused, try distance(headerColor(of: frame), restingHeader) > 0.1 else {
            throw Failure("Emphasize the focused \(frame.kind.title) header.")
        }
        for ((edge, point), before) in zip(samples, resting) where point.y < frame.header.frame.minY {
            guard try distance(pixel(point), before) < 0.05 else {
                throw Failure("Keep the \(frame.kind.title) body border \(edge) neutral.")
            }
        }
    }

    static func headerColor(of frame: PanelFrameView, button: String? = nil) throws -> NSColor {
        let header = frame.header
        var rect = NSRect(x: header.bounds.minX + 8, y: header.bounds.midY, width: 1, height: 1)
        if let button {
            guard let light = header.subviews.first(where: { $0.identifier?.rawValue == button && !$0.isHidden }) else {
                throw Failure("Find the visible traffic light.")
            }
            rect.origin.x = light.frame.midX
        } else if !header.bounds.contains(rect) || header.subviews.contains(where: { !$0.isHidden && $0.frame.intersects(rect) }) {
            throw Failure("Sample the unobstructed background of the frame header.")
        }
        guard let bitmap = header.bitmapImageRepForCachingDisplay(in: rect) else {
            throw Failure("Capture the frame header.")
        }
        header.cacheDisplay(in: rect, to: bitmap)
        guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else {
            throw Failure("Read a pixel from the frame header.")
        }
        return color
    }

    static func checkLights(_ layer: CALayer?, header: PanelFrameHeader, amount: CGFloat) throws {
        header.window?.displayIfNeeded()
        guard let layer, let host = layer.superlayer, let image = layer.contents else {
            throw Failure("Find the moving header at \(amount).")
        }
        // Render the moving header together with its backdrop. Reading
        // layer.contents alone misses a duplicate header under the blend.
        let rect = layer.frame
        let pixels = image as! CGImage
        guard let surface = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure("Create a surface for the moving header.")
        }
        surface.scaleBy(x: CGFloat(pixels.width) / rect.width, y: CGFloat(pixels.height) / rect.height)
        surface.translateBy(x: -rect.minX, y: -rect.minY)
        host.render(in: surface)
        guard let result = surface.makeImage() else { throw Failure("Composite the moving header.") }
        let bitmap = NSBitmapImageRep(cgImage: result)
        for id in ["Edit.Panel.FrameClose", "Edit.Panel.FrameExpand"] {
            guard let light = PanelSessionCheck.find(id, in: header) as? NSButton, !light.isHidden else { continue }
            let x = Int(light.frame.midX / header.bounds.width * CGFloat(bitmap.pixelsWide))
            let color = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            let focus = light.isEnabled ? amount : 0
            let expected = 0.19 + focus * 0.81 + (light.isEnabled ? 0 : amount * 0.14)
            guard let color, abs(color.alphaComponent - expected) < 0.06,
                  focus < 0.4 || (id.hasSuffix("Close") ? color.redComponent > color.greenComponent + 0.15
                                                         : color.greenComponent > color.redComponent + 0.15) else {
                throw Failure("Blend \(id) at \(amount), got \(String(describing: color)), expected alpha \(expected).")
            }
        }
    }

    static func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) +
            abs(a.blueComponent - b.blueComponent) + abs(a.alphaComponent - b.alphaComponent)
    }
}
