import AppKit

/// Commit the split once. Animate clips of the two native layouts so a running
/// terminal receives one resize and text stays at its normal point size.
@MainActor
final class PanelFrameSlide {
    struct Frame {
        let rect: CGRect
        let pixels: CGImage
    }
    typealias Layout = [UUID: Frame]

    let view = NSView()
    let duration: TimeInterval
    private let scale: CGFloat
    private let distance: CGFloat
    private let returning: Bool
    private let actor: UUID?
    private let times = (0...32).map { CGFloat($0) / 32 }

    init(bounds: CGRect, scale: CGFloat, distance: CGFloat, actor: UUID?, returning: Bool) {
        self.scale = scale
        self.distance = distance
        self.actor = actor
        self.returning = returning
        duration = actor != nil ? 0.48 : (distance == 0 ? 0.185 : 0.32)
        view.frame = bounds
        view.wantsLayer = true
        view.setAccessibilityHidden(true)
    }

    private func ease(_ start: CGFloat, _ end: CGFloat, _ t: CGFloat) -> CGFloat {
        let x = min(1, max(0, (t - start) / (end - start)))
        return x * x * (3 - 2 * x)
    }

    private func pan(_ t: CGFloat) -> CGFloat {
        actor == nil ? ease(0, 1, t) : ease(0.16, 0.92, t)
    }

    private func animate(_ layer: CALayer, _ key: String, values: [Any]) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = duration
        animation.fillMode = .backwards
        layer.setValue(values.last, forKeyPath: key)
        layer.add(animation, forKey: key)
    }

    /// start and end contain the same space before and after the edit. A
    /// transferred frame has a single layer spanning both spaces.
    func play(outgoing: Layout, remaining: Layout, incoming: Layout, destination: Layout) {
        let all = outgoing.merging(incoming) { first, _ in first }
        let final = destination.merging(remaining) { first, _ in first }
        let spaces = CALayer()
        spaces.frame = view.bounds
        view.layer?.addSublayer(spaces)
        for id in Set(all.keys).union(final.keys) {
            guard let start = all[id] ?? final[id], let end = final[id] ?? all[id] else { continue }
            let moving = actor == id
            let leaving = final[id] == nil
            let arriving = all[id] == nil
            let source = outgoing[id] != nil || remaining[id] != nil
            let frames = times.map { t in
                let u = returning ? 1 - t : t
                let fraction: CGFloat
                let offset: CGFloat
                if moving {
                    // Lead the sliding divider, then let the new space catch up.
                    let origin = returning ? end.rect : start.rect
                    let rightward = returning ? distance < 0 : distance > 0
                    let inset = rightward ? origin.minX : view.bounds.width - origin.maxX
                    let lead = (abs(distance) - inset) * (ease(0.025, 0.785, u) - pan(u))
                    offset = rightward ? lead : -lead
                    let fill = ease(0.335, 0.985, u)
                    fraction = returning ? 1 - fill : fill
                } else {
                    let progress = returning ? 1 - pan(u) : pan(u)
                    offset = distance * ((source ? 0 : 1) - progress)
                    if distance == 0 { fraction = progress }
                    else if source { fraction = ease(0.045, 0.53, t) }
                    else { fraction = 1 - ease(0.045, 0.53, 1 - t) }
                }
                let a = start.rect, b = end.rect
                func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * fraction }
                return CGRect(x: mix(a.minX, b.minX) + offset, y: mix(a.minY, b.minY),
                              width: mix(a.width, b.width), height: mix(a.height, b.height))
            }
            let clip = CALayer()
            clip.name = id.uuidString
            clip.masksToBounds = true
            if moving || (leaving && distance == 0) { view.layer?.addSublayer(clip) }
            else { spaces.addSublayer(clip) }
            animate(clip, "position", values: frames.map { CGPoint(x: $0.midX, y: $0.midY) })
            animate(clip, "bounds", values: frames.map { CGRect(origin: .zero, size: $0.size) })
            if moving || (leaving && distance == 0) {
                let lift = times.map { ease(0, 0.22, $0) * (1 - ease(0.68, 1, $0)) }
                animate(clip, "cornerRadius", values: lift.map { 11 * $0 })
                animate(clip, "backgroundColor", values: lift.map { NSColor.windowBackgroundColor.withAlphaComponent($0).cgColor })
                clip.borderColor = NSColor.separatorColor.cgColor
                animate(clip, "borderWidth", values: lift)
            }
            if leaving && distance == 0 { animate(clip, "opacity", values: times.map { 1 - ease(0, 0.92, $0) }) }
            if arriving && actor != nil { animate(clip, "opacity", values: times.map { ease(0.38, 0.8, $0) }) }

            // Split dividers belong to NSSplitView and sit outside both leaves.
            if !moving && !leaving {
                for vertical in [true, false] {
                    func hasEdge(_ rect: CGRect) -> Bool {
                        vertical ? rect.minX > 0 : rect.maxY < view.bounds.height
                    }
                    guard hasEdge(start.rect) || hasEdge(end.rect) else { continue }
                    let edge = CALayer()
                    edge.backgroundColor = PanelFrameBorder.restingDividerColor.cgColor
                    spaces.addSublayer(edge)
                    animate(edge, "position", values: frames.map {
                        vertical ? CGPoint(x: $0.minX - 0.5, y: $0.midY) : CGPoint(x: $0.midX, y: $0.maxY + 0.5)
                    })
                    animate(edge, "bounds", values: frames.map {
                        CGRect(x: 0, y: 0, width: vertical ? 1 : $0.width, height: vertical ? $0.height : 1)
                    })
                }
            }

            func picture(_ frame: Frame) -> CALayer {
                let layer = CALayer()
                layer.contentsScale = scale
                layer.contents = frame.pixels
                layer.anchorPoint = CGPoint(x: 0, y: 1)
                layer.bounds.size = frame.rect.size
                clip.addSublayer(layer)
                animate(layer, "position", values: frames.map { CGPoint(x: 0, y: $0.height) })
                return layer
            }
            let first = picture(start)
            if !leaving && !arriving {
                let last = picture(end)
                let middle: CGFloat = moving ? (returning ? 0.44 : 0.56) : (source ? 0.22 : 0.78)
                let fade = times.map { ease(middle - 0.10, middle + 0.10, $0) }
                animate(first, "opacity", values: fade.map { sqrt(1 - $0) })
                animate(last, "opacity", values: fade.map { sqrt($0) })
            }
        }
        guard distance != 0 else { return }
        for incoming in [false, true] {
            let edge = CALayer()
            edge.backgroundColor = PanelFrameBorder.restingDividerColor.cgColor
            edge.bounds.size = CGSize(width: 1, height: view.bounds.height)
            spaces.addSublayer(edge)
            let x = incoming == (distance > 0) ? -0.5 : view.bounds.width + 0.5
            animate(edge, "position", values: times.map { t in
                let progress = returning ? 1 - pan(1 - t) : pan(t)
                return CGPoint(x: x + distance * ((incoming ? 1 : 0) - progress), y: view.bounds.midY)
            })
        }
    }
}
