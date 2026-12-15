import AppKit

/// Feedback for a pull beyond the first or last space. Distance alone determines
/// readiness. Holding still, even indefinitely, never finishes the gesture.
@MainActor
final class PanelSpacePull: NSView {
    private var progress: CGFloat = 0
    private var reduced = false
    var armed: Bool { progress == 1 }
    var slot: CGFloat { smooth((progress - 0.33) / 0.67) }

    private func smooth(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var allowsVibrancy: Bool { false }

    func update(distance: CGFloat, in area: CGRect, reduceMotion: Bool) -> CGFloat {
        let threshold = min(155, area.width * 0.445)
        let t = abs(distance) / threshold
        let reach = min(113, area.width * 0.29, threshold * 0.79)
        let gap = reach * (t <= 1 ? t * (1.3 - 0.3 * t) : 1 + 0.35 * (1 - exp(-2 * (t - 1))))
        let wasArmed = armed
        progress = min(1, t)
        reduced = reduceMotion
        let width = reduced ? min(96, area.width) : gap
        let height = reduced ? min(106, area.height) : area.height
        frame = CGRect(x: distance > 0 ? area.minX : area.maxX - width, y: area.midY - height / 2,
                       width: width, height: height)
        alphaValue = smooth((gap - 15) / 34)
        needsDisplay = true
        if !reduced, armed != wasArmed {
            layer?.removeAnimation(forKey: "ready")
            if armed {
                let pop = CAKeyframeAnimation(keyPath: "transform.scale")
                pop.values = [1, 1.09, 1]
                pop.duration = 0.18
                layer?.add(pop, forKey: "ready")
            }
        }
        return gap
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        let background = NSBezierPath(roundedRect: bounds, xRadius: reduced ? 12 : 0, yRadius: reduced ? 12 : 0)
        if reduced {
            NSColor.windowBackgroundColor.setFill()
            background.fill()
        }
        if armed {
            accent.withAlphaComponent(0.06).setFill()
            background.fill()
        }

        let center = CGPoint(x: bounds.midX, y: bounds.midY + 16)
        let scale = reduced ? 1 : 0.66 + 0.34 * smooth(progress)
        let radius = 21 * scale
        let disk = NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
                                               width: 2 * radius, height: 2 * radius))
        if armed {
            accent.setFill()
            disk.fill()
        } else {
            NSColor.labelColor.withAlphaComponent(0.15).setStroke()
            disk.lineWidth = 2.3
            disk.stroke()
            let arc = NSBezierPath()
            arc.lineWidth = disk.lineWidth
            arc.lineCapStyle = .round
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * progress, clockwise: true)
            accent.setStroke()
            arc.stroke()
        }
        let plus = NSBezierPath()
        plus.lineWidth = 2
        plus.lineCapStyle = .round
        let arm = 6 * scale
        plus.move(to: CGPoint(x: center.x - arm, y: center.y))
        plus.line(to: CGPoint(x: center.x + arm, y: center.y))
        plus.move(to: CGPoint(x: center.x, y: center.y - arm))
        plus.line(to: CGPoint(x: center.x, y: center.y + arm))
        (armed ? NSColor.white : .secondaryLabelColor).setStroke()
        plus.stroke()

        let opacity = smooth((bounds.width - 65) / 16)
        guard opacity > 0 else { return }
        let color = armed ? accent : NSColor.secondaryLabelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: armed ? .semibold : .medium),
            .foregroundColor: color.withAlphaComponent(color.alphaComponent * opacity)
        ]
        for (i, line) in (armed ? ["Release", "to create"] : ["New Space"]).enumerated() {
            let width = line.size(withAttributes: attributes).width
            line.draw(at: CGPoint(x: round(center.x - width / 2), y: center.y - 45 - CGFloat(i) * 15), withAttributes: attributes)
        }
    }
}
