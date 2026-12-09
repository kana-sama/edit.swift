import AppKit
import Carbon

@MainActor
enum PanelSpaceZoomCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Panel space zoom: " + message }
    }

    private final class Input: NSView {
        var received = ""
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { received += event.characters ?? "" }
    }

    private final class ChooserButton: NSButton {
        override var acceptsFirstResponder: Bool { true }
    }

    static func run() async throws {
        for size in [NSSize(width: 960, height: 190), NSSize(width: 310, height: 650)] {
            try await run(size: size)
        }
    }

    private static func run(size: NSSize) async throws {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -16000, y: -16000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let canvas = PanelSpaceCanvas(frame: NSRect(origin: .zero, size: size))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor.blue.cgColor
        let live = NSView(frame: canvas.bounds)
        // The colored content remains visible with the panel material behind it.
        let marker = NSView(frame: live.bounds.insetBy(dx: size.width * 0.43, dy: size.height * 0.43))
        marker.wantsLayer = true
        marker.layer?.backgroundColor = NSColor.green.cgColor
        live.addSubview(marker)
        let destination = Input()
        live.addSubview(destination)
        let chooser = ChooserButton(title: "Terminal", target: nil, action: nil)
        chooser.focusRingType = .exterior
        chooser.frame = NSRect(x: 10, y: 20, width: 95, height: 58)
        live.addSubview(chooser)
        canvas.install(live)
        let outside = Input()
        canvas.addSubview(outside)
        window.contentView = canvas
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        guard let snapshot = PanelThumbnail.capture(live, maxSize: size) else { throw Failure("Capture the marked live content.") }
        var spaces = (0..<24).map { _ in
            PanelSpacePreview(id: UUID(), layout: .frame(kind: .empty, title: "Empty Frame"))
        }
        // Open one captured space and one restored space still using its drawn preview.
        let cachedSpace = spaces.count - 2
        spaces[cachedSpace].snapshot = snapshot
        var selected = spaces[0].id
        canvas.selectedID = { selected }
        var builds = 0
        var mounted = selected
        canvas.makeOverview = { [weak canvas, weak window] cached, _ in
            if let cached {
                cached.update(spaces: spaces, selected: selected)
                return cached
            }
            builds += 1
            return PanelSpaceOverviewController(spaces: spaces, selected: selected) { id, input in
                let responder: NSView = id == selected ? chooser : destination
                canvas?.close(to: id, from: input, select: { selected = id },
                              focus: { window?.makeFirstResponder(responder) }) { mounted = id }
            } onCreate: { input in
                canvas?.close(to: nil, from: input, focus: { window?.makeFirstResponder(chooser) }) {
                    let created = PanelSpacePreview(id: UUID(), layout: .frame(kind: .empty, title: "Empty Frame"))
                    spaces.append(created)
                    selected = created.id
                }
            } onDelete: { _ in } onDismiss: { input in canvas?.close(to: selected, from: input) {} }
        }
        func find(_ id: String, in root: NSView) -> NSView? {
            if root.identifier?.rawValue == id { return root }
            for child in root.subviews { if let found = find(id, in: child) { return found } }
            return nil
        }
        func waitForMotion() async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while canvas.isTransitioning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            if canvas.isTransitioning { throw Failure("Finish the compositor animation.") }
        }
        func same(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 0.1) -> Bool {
            abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
            abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
        }

        // Use Core Animation's coordinate conversion with the transforms submitted to the
        // render server. AppKit's view frames stay at layout coordinates throughout the zoom.
        func endpoints() throws -> (CGRect, CGRect) {
            guard let texture = canvas.zoomContentLayerForCheck, !texture.isHidden,
                  let plane = canvas.zoomPlaneForCheck, texture.superlayer === plane,
                  let animation = plane.animation(forKey: "spaceZoom") as? CABasicAnimation,
                  let start = animation.fromValue as? CATransform3D, let end = animation.toValue as? CATransform3D else {
                throw Failure("Submit one composited transform for the gallery and its tile.")
            }
            let stage = CALayer(), camera = CALayer(), image = CALayer()
            stage.bounds = canvas.bounds
            camera.bounds = plane.bounds
            camera.anchorPoint = plane.anchorPoint
            camera.position = plane.position
            image.bounds = texture.bounds
            image.anchorPoint = texture.anchorPoint
            image.position = texture.position
            image.transform = texture.transform
            stage.addSublayer(camera)
            camera.addSublayer(image)
            camera.transform = start
            let from = stage.convert(image.bounds, from: image)
            camera.transform = end
            return (from, stage.convert(image.bounds, from: image))
        }

        // Render the submitted end of the zoom before AppKit's completion swaps views.
        // The same sampler also reads a held, interactive pinch and the settled live panel.
        func checkBackdrop(in rect: CGRect, showsMarker: Bool = true) throws {
            guard let layer = canvas.layer,
                  let bitmap = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure("Sample the panel compositor.") }
            func channels(at point: CGPoint) -> (red: Int, green: Int, blue: Int) {
                bitmap.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
                bitmap.saveGState()
                bitmap.translateBy(x: -point.x, y: -point.y)
                layer.render(in: bitmap)
                bitmap.restoreGState()
                return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
            }
            let content = channels(at: CGPoint(x: rect.midX, y: rect.midY))
            let glass = channels(at: CGPoint(x: rect.minX + rect.width * 0.77, y: rect.midY))
            guard (!showsMarker || content.green - max(content.red, content.blue) > 160),
                  glass.blue - max(glass.red, glass.green) > 160 else {
                throw Failure("Show both the frame content and underlying panel material during the return (content \(content), backdrop \(glass)).")
            }
        }

        canvas.prepareOverviewWhenIdle()
        for step in 0..<8 {
            canvas.setFrameSize(NSSize(width: size.width - CGFloat(step % 2), height: size.height))
            try await Task.sleep(for: .milliseconds(26))
        }
        canvas.setFrameSize(size)
        guard builds == 0 else { throw Failure("Keep gallery preparation out of a continuous resize.") }
        let warmDeadline = ContinuousClock.now + .seconds(2)
        while builds == 0, ContinuousClock.now < warmDeadline { try await Task.sleep(for: .milliseconds(10)) }
        let firstID = "Edit.Panel.SpaceCard.\(selected.uuidString)"
        guard let retained = find(firstID, in: canvas), retained.isHiddenOrHasHiddenAncestor,
              canvas.overview == nil, !live.isHidden else { throw Failure("Prepare the first gallery without exposing it.") }
        canvas.open()
        try await waitForMotion()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            canvas.close(to: selected, focus: { window.makeFirstResponder(chooser) }) {}
            guard !canvas.isTransitioning, canvas.overview == nil, window.firstResponder === chooser else {
                throw Failure("Switch and focus directly with Reduce Motion.")
            }
            return
        }
        for step in 0..<3 {
            let isNew = step == 2
            if canvas.overview == nil { canvas.open(); try await waitForMotion() }
            guard let gallery = canvas.overview else { throw Failure("Open the overview to select a tile.") }
            let destinationID = spaces[spaces.count - 2 - step].id
            let id = isNew ? "Edit.Panel.NewSpace" : "Edit.Panel.SpaceCard.\(destinationID.uuidString)"
            guard let button = find(id, in: gallery.view) as? NSButton, let scroll = button.enclosingScrollView else { throw Failure("Find the visible native tile.") }
            button.scrollToVisible(button.bounds)
            gallery.view.layoutSubtreeIfNeeded()
            gallery.view.displayIfNeeded()
            guard scroll.documentVisibleRect.minY > 0 else { throw Failure("Scroll the selected tile into view.") }
            let clicked = button.convert(button.bounds, to: canvas)
            let visible = clicked.intersection(canvas.bounds)
            guard !visible.isEmpty else { throw Failure("Reach the scrolled tile.") }
            let point = canvas.convert(CGPoint(x: visible.midX, y: visible.midY), to: nil)
            guard canvas.hitTest(canvas.superview?.convert(point, from: nil) ?? point) === button else {
                throw Failure("Hit the selected tile at its visible center.")
            }
            guard let action = button.action, button.sendAction(action, to: button.target) else {
                throw Failure("Activate the tile under the pointer.")
            }
            let (from, to) = try endpoints()
            guard same(from, clicked), same(to, canvas.bounds) else {
                throw Failure("Expand the clicked tile from \(clicked) to the panel, observed \(from) → \(to).")
            }
            guard let outline = canvas.zoomOutlineForCheck, outline.borderWidth == PanelFrameBorder.width,
                  same(outline.frame, to),
                  let group = outline.animation(forKey: "spaceZoom") as? CAAnimationGroup,
                  let position = group.animations?.first as? CABasicAnimation,
                  let start = position.fromValue as? CGPoint, let end = position.toValue as? CGPoint,
                  abs(start.x - from.midX) < 0.1, abs(start.y - from.midY) < 0.1,
                  abs(end.x - to.midX) < 0.1, abs(end.y - to.midY) < 0.1 else {
                throw Failure("Keep the one-point outline on the moving space throughout the zoom.")
            }
            try checkBackdrop(in: to, showsMarker: step != 1)
            if step == 0 {
                guard selected == destinationID, mounted != selected, window.firstResponder === canvas,
                      let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                          timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "x",
                          charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7) else {
                    throw Failure("Commit the clicked card before mounting its live content.")
                }
                window.sendEvent(event)
                guard mounted == selected, window.firstResponder === destination, destination.received == "x" else {
                    throw Failure("Deliver the very first keystroke to the selected space.")
                }
            } else if step == 1 {
                window.makeFirstResponder(outside)
            } else if window.firstResponder !== canvas {
                throw Failure("Keep the chooser's window-space focus ring off the moving new-space tile.")
            }
            try await waitForMotion()
            if step == 1, mounted != selected || window.firstResponder !== outside {
                throw Failure("Mount the selected space without taking keyboard focus back from the editor.")
            }
            if isNew, window.firstResponder !== chooser {
                throw Failure("Focus the chooser once its buttons reach their final positions.")
            }
        }

        canvas.open()
        try await waitForMotion()
        guard let tile = canvas.overview?.thumbnailRect(for: selected, in: canvas) else {
            throw Failure("Find the selected tile for a return gesture.")
        }
        let point = NSPoint(x: tile.midX, y: tile.midY)
        canvas.magnify(state: .began, amount: 0, at: point)
        canvas.magnify(state: .changed, amount: 0.425, at: point)
        guard let nearlyFull = canvas.zoomFrameForCheck else { throw Failure("Hold the last part of an interactive return.") }
        try checkBackdrop(in: nearlyFull)
        canvas.magnify(state: .ended, amount: 0.425, at: point)
        guard canvas.isTransitioning, window.firstResponder === canvas else {
            throw Failure("Restore native focus after the gesture's final zoom has settled.")
        }
        try await waitForMotion()
        try checkBackdrop(in: canvas.bounds)
        guard window.firstResponder === chooser else { throw Failure("Focus the chooser at its final position after a pinch.") }

        canvas.open()
        let deadline = ContinuousClock.now + .seconds(1)
        var interior: CGRect?
        while ContinuousClock.now < deadline, let rect = canvas.zoomFrameForCheck {
            if rect.width < size.width * 0.90, rect.width > size.width * 0.55 { interior = rect; break }
            try await Task.sleep(for: .milliseconds(4))
        }
        guard let interior else { throw Failure("Observe the gallery partway between the full panel and its card.") }
        canvas.close(to: selected) {}
        let (reversal, full) = try endpoints()
        try checkBackdrop(in: full)
        guard same(reversal, interior, tolerance: 3), same(full, canvas.bounds) else {
            throw Failure("Reverse from the presented frame \(interior), got \(reversal).")
        }
        try await waitForMotion()
        guard canvas.overview == nil, !live.isHidden, live.superview?.subviews.filter({ !$0.isHidden }) == [live],
              builds == 1, retained === find(firstID, in: canvas) else {
            throw Failure("Keep only the live layout visible after returning.")
        }

        let keyboardDestination = spaces[cachedSpace].id
        canvas.open(from: .keyboard)
        guard let gallery = canvas.overview, !canvas.isTransitioning,
              let card = find("Edit.Panel.SpaceCard.\(keyboardDestination.uuidString)", in: gallery.view),
              window.makeFirstResponder(card),
              let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r",
                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)) else {
            throw Failure("Open the keyboard overview and focus a different cached space immediately.")
        }
        window.sendEvent(key)
        guard canvas.overview == nil, !canvas.isTransitioning, mounted == keyboardDestination,
              window.firstResponder === destination else {
            throw Failure("Mount and focus a different cached space in the Return key event.")
        }
    }
}
