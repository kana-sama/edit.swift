import AppKit
import Carbon

/// Preview an insertion using the existing artwork. The buttons keep their hit
/// rectangles until release, so an animating neighbor can't move the drop target.
@MainActor
struct PanelSpaceReorder {
    @MainActor
    struct Tile {
        let id: UUID
        let button: NSButton
        let parts: [CALayer]

        var layers: [CALayer] { [button.layer].compactMap { $0 } + parts }
        var center: CGPoint { CGPoint(x: button.frame.midX, y: button.frame.midY) }
    }

    let strip: [Tile]
    let grid: [Tile]
    private let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    func track(_ button: NSButton, down: NSEvent, move: (UUID, UUID) -> Void) {
        let horizontal = button.superview is PanelSpaceStrip
        let tiles = horizontal ? strip : grid
        guard let window = button.window, let host = button.superview, button.isEnabled,
              let source = tiles.firstIndex(where: { $0.button === button }) else { return }
        let start = host.convert(down.locationInWindow, from: nil)
        let lifted = tiles[source]
        let backing = CALayer()
        var destination = source
        var dragging = false
        var released = false
        var pointer = down.locationInWindow
        var nextScroll = CACurrentMediaTime()
        button.highlight(true)
        while button.window === window && !button.isHiddenOrHasHiddenAncestor {
            let scrollable = !horizontal && host.visibleRect.height < host.bounds.height
            let deadline = Date(timeIntervalSinceNow: scrollable && dragging ? 1.0 / 30 : 0.25)
            if let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                            until: deadline, inMode: .eventTracking, dequeue: true) {
                if event.type == .keyDown {
                    if event.keyCode == kVK_Escape { break }
                    continue
                }
                pointer = event.locationInWindow
                released = event.type == .leftMouseUp
            } else if NSEvent.pressedMouseButtons & 1 == 0 { break }

            var point = host.convert(pointer, from: nil)
            if !dragging {
                if released { break }
                guard hypot(point.x - start.x, point.y - start.y) > 3 else { continue }
                dragging = true
                button.highlight(false)
                NSCursor.closedHand.push()
                backing.frame = horizontal ? button.frame.insetBy(dx: 4, dy: 2) : button.frame.insetBy(dx: -1, dy: -1)
                backing.backgroundColor = NSColor.controlBackgroundColor.cgColor
                backing.cornerRadius = horizontal ? 6 : 8
                backing.shadowOpacity = 0.32
                backing.shadowRadius = 5
                backing.shadowOffset = CGSize(width: 0, height: -2)
                backing.zPosition = 5
                host.layer?.addSublayer(backing)
                // A second grab can interrupt the previous drop or Escape animation.
                for layer in lifted.layers {
                    layer.removeAnimation(forKey: "reorder")
                    layer.zPosition += 10
                }
            }
            if scrollable && !released && CACurrentMediaTime() >= nextScroll {
                // Limit edge scrolling independently of the mouse event rate.
                let visible = host.visibleRect
                let dy: CGFloat = point.y < visible.minY + 18 ? -8 : point.y > visible.maxY - 18 ? 8 : 0
                if dy != 0 {
                    nextScroll = CACurrentMediaTime() + 1.0 / 30
                    host.scroll(CGPoint(x: visible.minX, y: visible.minY + dy))
                    point = host.convert(pointer, from: nil)
                }
            }
            var dx = point.x - start.x
            if horizontal, let first = tiles.first, let last = tiles.last {
                dx = min(last.center.x - lifted.center.x, max(first.center.x - lifted.center.x, dx))
            }
            let dy = horizontal ? 0 : point.y - start.y
            let center = CGPoint(x: lifted.center.x + dx, y: lifted.center.y + dy)
            func distance(_ tile: Tile) -> CGFloat { hypot(tile.center.x - center.x, tile.center.y - center.y) }
            let index = tiles.indices.min { distance(tiles[$0]) < distance(tiles[$1]) } ?? source
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in lifted.layers + [backing] { layer.setAffineTransform(.init(translationX: dx, y: dy)) }
            if index != destination {
                destination = index
                preview(tiles, from: source, to: index, lifting: true)
                let mirror = horizontal ? grid : strip
                if let origin = mirror.firstIndex(where: { $0.id == lifted.id }) {
                    // A narrow header shows only a contiguous slice of the grid.
                    let slot = min(mirror.count - 1, max(0, origin + index - source))
                    preview(mirror, from: origin, to: slot, lifting: false)
                }
            }
            CATransaction.commit()
            if released { break }
        }
        button.highlight(false)
        guard dragging else {
            if released && button.bounds.contains(button.convert(pointer, from: nil)) {
                button.sendAction(button.action, to: button.target)
            }
            return
        }

        NSCursor.pop()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        backing.removeFromSuperlayer()
        for layer in lifted.layers { layer.zPosition -= 10 }
        let positions = (strip + grid).flatMap(\.layers).map { ($0, displayedPosition($0)) }
        for (layer, _) in positions { layer.setAffineTransform(.identity) }
        if released, source != destination, host.visibleRect.insetBy(dx: -8, dy: -8).contains(host.convert(pointer, from: nil)) {
            move(lifted.id, tiles[destination].id)
        }
        for (layer, start) in positions { settle(layer, from: start) }
    }

    private func preview(_ tiles: [Tile], from source: Int, to target: Int, lifting: Bool) {
        var order = Array(tiles.indices)
        order.insert(order.remove(at: source), at: target)
        for (slot, index) in order.enumerated() where index != source || !lifting {
            let delta = CGAffineTransform(translationX: tiles[slot].center.x - tiles[index].center.x,
                                          y: tiles[slot].center.y - tiles[index].center.y)
            for layer in tiles[index].layers where layer.affineTransform() != delta {
                let start = displayedPosition(layer)
                layer.setAffineTransform(delta)
                settle(layer, from: start)
            }
        }
    }

    private func displayedPosition(_ layer: CALayer) -> CGPoint {
        let visible = layer.presentation() ?? layer
        return visible.position.applying(visible.affineTransform())
    }

    private func settle(_ layer: CALayer, from start: CGPoint) {
        layer.removeAnimation(forKey: "reorder")
        let origin = start.applying(layer.affineTransform().inverted())
        guard animated, origin != layer.position else { return }
        let slide = CABasicAnimation(keyPath: "position")
        slide.fromValue = origin
        slide.duration = 0.17
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(slide, forKey: "reorder")
    }
}
