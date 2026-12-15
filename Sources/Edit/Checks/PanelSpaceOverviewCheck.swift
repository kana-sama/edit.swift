import AppKit
import Carbon

@MainActor
enum PanelSpaceOverviewCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ detail: String) { errorDescription = "Panel space overview: " + detail }
    }

    static func run(capture: (NSWindow) throws -> Void = { _ in }) throws {
        let ids = (0..<13).map { _ in UUID() }
        func device(_ inverted: Bool = false) throws -> PanelSpacePreview {
            guard let bitmap = CGContext(data: nil, width: 80, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw Failure("Create the sample LCD.")
            }
            bitmap.setFillColor(gray: inverted ? 0.05 : 0.86, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 80, height: 48))
            bitmap.setFillColor(gray: inverted ? 0.86 : 0.05, alpha: 1)
            bitmap.fill([CGRect(x: 5, y: 9, width: 3, height: 13), CGRect(x: 72, y: 26, width: 3, height: 13),
                         CGRect(x: 45, y: 27, width: 3, height: 3)])
            guard let image = bitmap.makeImage() else { throw Failure("Read the sample LCD pixels.") }
            return PanelSpacePreview(id: ids[0], layout: .split(direction: .right, firstFraction: 0.36,
                first: .frame(kind: .preview, title: "Pong", lines: ["Game started"], image: image),
                second: .split(direction: .down, firstFraction: 0.62,
                               first: .frame(kind: .terminal, title: "make", lines: ["Compiling game.c", "Linking Pong.pdx"]),
                               second: .frame(kind: .tests, title: "Tests", lines: ["Tests passed"]))))
        }
        var spaces = try [device(),
                          PanelSpacePreview(id: ids[1], layout: .frame(kind: .terminal, title: "edit.swift", lines: ["$ jj status", "Working copy is clean"])),
                          PanelSpacePreview(id: ids[2], layout: .frame(kind: .tests, title: "Tests", lines: ["Running Zig tests", "12 tests passed"])),
                          PanelSpacePreview(id: ids[3], layout: .frame(kind: .empty, title: "Empty Frame"))]
        var opened: [UUID] = [], closed: [UUID] = []
        var created = 0, dismissed = 0
        let controller = PanelSpaceOverviewController(spaces: spaces, selected: ids[0],
            onSelect: { id, _ in opened.append(id) }, onCreate: { _ in created += 1 },
            onDelete: { closed.append($0) }, onDismiss: { _ in dismissed += 1 })
        let bottomSize = NSSize(width: 920, height: 200)
        let rightSize = NSSize(width: 340, height: 640)
        let window = EditorDocumentWindow(contentRect: NSRect(origin: .zero, size: bottomSize),
                                             styleMask: .borderless, backing: .buffered, defer: false)
        window.connectEditorBehavior()
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.showPanelControlFocusForCheck = true
        guard let host = window.contentView else { throw Failure("Host the gallery inside a panel.") }
        controller.view.frame = host.bounds
        controller.view.autoresizingMask = [.width, .height]
        host.addSubview(controller.view)
        defer { window.close() }

        func find(_ id: String, in view: NSView) -> NSButton? {
            if view.identifier?.rawValue == id { return view as? NSButton }
            return view.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        func button(_ action: String, _ index: Int? = nil) throws -> NSButton {
            let id = "Edit.Panel." + action + (index.map { "." + ids[$0].uuidString } ?? "")
            guard let button = find(id, in: controller.view) else { throw Failure("Find \(action).") }
            return button
        }
        func press(_ key: Int) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: "",
                                               charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key))
            else { throw Failure("Create a key event.") }
            window.firstResponder?.keyDown(with: event)
        }
        func image(of view: NSView) throws -> NSBitmapImageRep {
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Capture a thumbnail.") }
            view.cacheDisplay(in: view.bounds, to: image)
            return image
        }
        func showsFocusRing(_ button: NSButton) -> Bool {
            button.layer?.sublayers?.contains { $0 is CAShapeLayer && !$0.isHidden } == true
        }
        window.layoutIfNeeded()
        controller.focusSelection(from: .pointer)
        let first = try button("SpaceCard", 0)
        guard window.firstResponder === first, first.accessibilityHelp()?.contains("Pong") == true,
              !showsFocusRing(first), first.subviews.contains(where: { $0 is NSImageView && !$0.isHidden }),
              !first.bounds.isEmpty, !window.isVisible else {
            throw Failure("Keep the current space's checkmark when opening without a keyboard outline.")
        }
        try press(kVK_LeftArrow)
        guard showsFocusRing(first) else { throw Failure("Reveal the ring with an arrow even at the edge of the grid.") }
        try capture(window)
        let normal = try image(of: first)
        spaces[0] = try device(true)
        controller.update(spaces: spaces, selected: ids[0])
        let inverted = try image(of: first)
        var changed = 0
        for y in stride(from: 0, to: normal.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: normal.pixelsWide, by: 3) {
                guard let a = normal.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let b = inverted.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      abs(a.greenComponent - b.greenComponent) > 0.4 else { continue }
                guard CGFloat(x) / CGFloat(normal.pixelsWide) < 0.36 else {
                    throw Failure("Keep the LCD inside its saved 36% leading frame.")
                }
                changed += 1
            }
        }
        guard changed > 12 else { throw Failure("Show the sampled LCD pixels in the split thumbnail.") }
        func checkShape(_ size: NSSize) throws -> NSRect {
            window.setContentSize(size)
            window.layoutIfNeeded()
            controller.revealSpace(ids[0])
            guard let tile = controller.thumbnailRect(for: ids[0], in: host), tile.height > 10,
                  abs(tile.width / tile.height - size.width / size.height) < 0.01,
                  controller.spaceID(at: NSPoint(x: tile.midX, y: tile.midY), in: host) == ids[0] else {
                throw Failure("Preserve the panel proportions and pinch target when resizing the embedded gallery.")
            }
            return tile
        }
        let landscape = try checkShape(bottomSize)
        let portrait = try checkShape(rightSize)
        guard landscape.width > landscape.height, portrait.height > portrait.width else { throw Failure("Rotate the miniature proportions with the panel.") }

        // A cached landscape snapshot in the resized inspector must retain the original proportions.
        spaces[0].snapshot = NSImage(size: NSSize(width: 400, height: 100), flipped: true) { rect in
            NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1).setFill()
            rect.fill()
            return true
        }
        controller.update(spaces: spaces, selected: ids[0])
        func greenBounds() throws -> NSRect? {
            let bitmap = try image(of: first)
            var rect = NSRect.null
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          color.greenComponent > 0.75, color.greenComponent - max(color.redComponent, color.blueComponent) > 0.4 else { continue }
                    rect = rect.union(NSRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return rect.isNull ? nil : rect
        }
        guard let pixels = try greenBounds(), abs(pixels.width / pixels.height - 4) < 0.3 else {
            throw Failure("Fit the original snapshot without stretching it after a resize.")
        }
        try checkBackdrop(in: host, gallery: controller, card: portrait)
        controller.setTransitionSpace(ids[0])
        guard try greenBounds() == nil, !showsFocusRing(first), controller.thumbnailRect(for: ids[0], in: host) == portrait else {
            throw Failure("Leave room for the animated picture at exactly the same destination.")
        }
        controller.setTransitionSpace(nil)
        guard try greenBounds() != nil else { throw Failure("Restore the card after the transition.") }
        spaces += ids.dropFirst(4).map { PanelSpacePreview(id: $0, layout: spaces[1].layout) }
        controller.update(spaces: spaces, selected: ids[12])
        controller.focusSelection()
        let last = try button("SpaceCard", 12)
        guard window.firstResponder === last,
              let viewport = last.enclosingScrollView?.documentVisibleRect, viewport.contains(last.frame),
              !viewport.intersects(first.frame),
              controller.view.frame.size == rightSize else {
            throw Failure("Reveal the current space on a deep row while the overview stays compact.")
        }
        try press(kVK_RightArrow)
        let plus = try button("NewSpace")
        guard window.firstResponder === plus, showsFocusRing(plus), !showsFocusRing(last) else {
            throw Failure("Move the local focus outline from the selected card to the plus tile.")
        }
        try press(kVK_Return)
        try press(kVK_LeftArrow)
        try press(kVK_UpArrow)
        try press(kVK_RightArrow)
        guard window.firstResponder === (try button("SpaceCard", 11)), opened.isEmpty else {
            throw Failure("Move keyboard focus without activating another space.")
        }
        try press(kVK_Space)
        try press(kVK_Delete)
        try press(kVK_Escape)
        guard opened == [ids[11]], closed == [ids[11]], dismissed == 1 else {
            throw Failure("Open and close the keyboard target, and dismiss with Escape.")
        }
        let closeOther = try button("DeleteSpace", 9)
        window.makeFirstResponder(closeOther)
        closeOther.performClick(nil)
        try button("NewSpace").performClick(nil)
        guard created == 2, closed.last == ids[9] else { throw Failure("Create and close a space from its own controls.") }

        guard let grid = last.superview else { throw Failure("Find the scrolled overview.") }
        let visible = grid.visibleRect
        func pointer(_ type: NSEvent.EventType, y: CGFloat) throws -> NSEvent {
            let point = grid.convert(NSPoint(x: last.frame.midX, y: y), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { throw Failure("Create an edge drag.") }
            return event
        }
        let down = try pointer(.leftMouseDown, y: last.frame.midY)
        let edge = try pointer(.leftMouseDragged, y: visible.minY + 4)
        let outside = try pointer(.leftMouseUp, y: visible.minY - 30)
        NSApp.postEvent(outside, atStart: true)
        NSApp.postEvent(edge, atStart: true)
        var moved = false
        PanelSpaceReorder(strip: [], grid: controller.reorderTiles).track(last, down: down) { _, _ in moved = true }
        guard grid.visibleRect.minY < visible.minY, !moved, last.layer?.affineTransform().isIdentity == true else {
            throw Failure("Scroll at the upper edge and cancel a drop outside the grid.")
        }

        controller.update(spaces: [spaces[3]], selected: ids[3])
        guard window.firstResponder === (try button("SpaceCard", 3)) else { throw Failure("Restore focus after closing the focused card.") }
        try press(kVK_Delete)
        guard try button("DeleteSpace", 3).isEnabled, closed == [ids[11], ids[9], ids[3]] else {
            throw Failure("Allow closing the last space from the keyboard and the card's close button.")
        }
    }

    private static func checkBackdrop(in host: NSView, gallery: PanelSpaceOverviewController, card: NSRect) throws {
        func swatch(_ color: NSColor) -> NSImageView {
            let view = NSImageView(image: NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
                color.setFill()
                rect.fill()
                return true
            })
            view.imageScaling = .scaleAxesIndependently
            return view
        }
        // Mark the glass surface to detect an opaque overlay independent of system appearance.
        let glass = NSGlassEffectView(frame: host.bounds)
        glass.cornerRadius = 0
        let marker = swatch(.blue)
        marker.frame = glass.bounds
        glass.contentView = marker
        host.addSubview(glass, positioned: .below, relativeTo: gallery.view)
        defer { glass.removeFromSuperview() }
        host.layoutSubtreeIfNeeded()

        func pixel(_ point: NSPoint) throws -> NSColor {
            let rect = NSRect(origin: point, size: NSSize(width: 1, height: 1))
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure("Capture the panel surface.") }
            host.cacheDisplay(in: rect, to: bitmap)
            guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            else { throw Failure("Read the panel surface pixel.") }
            return color
        }
        func checkPixels() throws {
            let gap = try pixel(NSPoint(x: 3, y: card.midY))
            let preview = try pixel(NSPoint(x: card.midX, y: card.midY))
            guard gap.blueComponent - max(gap.redComponent, gap.greenComponent) > 0.5,
                  preview.greenComponent > 0.75, preview.greenComponent - max(preview.redComponent, preview.blueComponent) > 0.4 else {
                throw Failure("Show the glass marker between cards and the snapshot inside its card (gap \(gap), card \(preview)).")
            }
        }
        try checkPixels()
        let staged = swatch(.red)
        gallery.stage(staged)
        defer { gallery.unstage(staged) }
        try checkPixels()
    }
}
