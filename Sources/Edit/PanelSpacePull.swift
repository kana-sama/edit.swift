import AppKit

/// Feedback for a pull beyond the first or last space. Distance alone determines
/// readiness. Holding still, even indefinitely, never finishes the gesture.
@MainActor
final class PanelSpacePull: NSView {
    private var progress: CGFloat = 0
    private var reduced = false
    private let captions = CALayer()
    private let idle = CATextLayer()
    private let ready = CATextLayer()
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
        updateCaptions(changed: wasArmed != armed)
        needsDisplay = true
        return gap
    }

    private func updateCaptions(changed: Bool) {
        // Move both lines as one texture. Rounding each line against a changing
        // gap makes them step sideways at different points in the swipe.
        let first = captions.superlayer == nil
        if first {
            layer?.addSublayer(captions)
            idle.string = "New Space"
            ready.string = "Release\nto create"
            for label in [idle, ready] {
                label.bounds = CGRect(x: 0, y: 0, width: 88, height: 34)
                label.anchorPoint = CGPoint(x: 0.5, y: 1)
                label.alignmentMode = .center
                label.font = NSFont.systemFont(ofSize: 12, weight: label === ready ? .semibold : .medium)
                label.fontSize = 12
                label.contentsScale = window?.backingScaleFactor ?? 2
                captions.addSublayer(label)
            }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                idle.foregroundColor = NSColor.secondaryLabelColor.cgColor
                ready.foregroundColor = NSColor.controlAccentColor.cgColor
            }
        }
        captions.position = CGPoint(x: bounds.midX, y: bounds.midY - 14)
        captions.opacity = Float(smooth((bounds.width - 65) / 16))
        guard first || changed else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(first || reduced)
        CATransaction.setAnimationDuration(0.1)
        idle.opacity = armed ? 0 : 1
        ready.opacity = armed ? 1 : 0
        CATransaction.setAnimationDuration(0.15)
        idle.position.y = armed ? 4 : 0
        ready.position.y = armed ? 0 : -4
        CATransaction.commit()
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
        // The stroke and the filled disk share the same outer edge.
        let lineWidth: CGFloat = 2.3
        let radius = 21 * scale - (armed ? 0 : lineWidth / 2)
        let disk = NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
                                               width: 2 * radius, height: 2 * radius))
        if armed {
            accent.setFill()
            disk.fill()
        } else {
            NSColor.labelColor.withAlphaComponent(0.15).setStroke()
            disk.lineWidth = lineWidth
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
    }
}
