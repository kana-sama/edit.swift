import AppKit

struct PanelFrameEdges: OptionSet {
    let rawValue: UInt8

    static let left = Self(rawValue: 1 << 0)
    static let right = Self(rawValue: 1 << 1)
    static let bottom = Self(rawValue: 1 << 2)
    static let top = Self(rawValue: 1 << 3)
    static let all: Self = [.left, .right, .bottom, .top]
    static let borderWidth: CGFloat = 1
}

@MainActor
final class PanelFrameBorder: NSView {
    static var restingDividerColor: NSColor {
        let separator = NSColor.separatorColor
        guard !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
              let color = separator.usingColorSpace(.sRGB) else { return separator }
        return color.withAlphaComponent(color.alphaComponent * 0.5)
    }

#if EDIT_AGENT_CHECKS
    var didPaintForCheck: ((NSRect) -> Void)?
#endif
    var edges: PanelFrameEdges = .all {
        didSet { if edges != oldValue { needsDisplay = true } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var cornerConfiguration: NSViewCornerConfiguration? {
        .corners(topLeftRadius: .fixed(0), topRightRadius: .fixed(0),
                 bottomLeftRadius: .containerConcentric, bottomRightRadius: .containerConcentric)
    }

    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = PanelFrameEdges.borderWidth
        let top = NSRect(x: bounds.minX, y: bounds.maxY - width, width: bounds.width, height: width)
        guard let frame = superview, (window as? EditorDocumentWindow)?.focusedPanelFrame === frame else {
            if edges.contains(.top) {
                Self.restingDividerColor.setFill()
                top.fill()
            }
            return
        }
        let corners = bottomCornerRadii()
        let outline = NSBezierPath()
        if edges.contains(.left) {
            outline.appendRect(NSRect(x: bounds.minX, y: bounds.minY + corners.left,
                                      width: width, height: bounds.height - corners.left))
        }
        if edges.contains(.right) {
            outline.appendRect(NSRect(x: bounds.maxX - width, y: bounds.minY + corners.right,
                                      width: width, height: bounds.height - corners.right))
        }
        if edges.contains(.bottom) {
            outline.appendRect(NSRect(x: bounds.minX + corners.left, y: bounds.minY,
                                      width: bounds.width - corners.left - corners.right, height: width))
        }
        if edges.contains(.top) { outline.appendRect(top) }
        let color = NSColor.keyboardFocusIndicatorColor
        color.setFill()
        outline.fill()

        let arcs = NSBezierPath()
        if corners.left > 0 {
            let center = NSPoint(x: bounds.minX + corners.left, y: bounds.minY + corners.left)
            arcs.move(to: NSPoint(x: bounds.minX + width / 2, y: center.y))
            arcs.appendArc(withCenter: center, radius: corners.left - width / 2,
                           startAngle: 180, endAngle: 270)
        }
        if corners.right > 0 {
            let center = NSPoint(x: bounds.maxX - corners.right, y: bounds.minY + corners.right)
            arcs.move(to: NSPoint(x: center.x, y: bounds.minY + width / 2))
            arcs.appendArc(withCenter: center, radius: corners.right - width / 2,
                           startAngle: 270, endAngle: 360)
        }
        arcs.lineWidth = width
        color.setStroke()
        arcs.stroke()
#if EDIT_AGENT_CHECKS
        didPaintForCheck?(bounds)
#endif
    }

    private func bottomCornerRadii() -> (left: CGFloat, right: CGFloat) {
        guard edges.contains(.bottom), let window, !window.styleMask.contains(.fullScreen),
              let content = window.contentView, let radii = effectiveCornerRadii else { return (0, 0) }

        let paneFrame = convert(bounds, to: nil)
        let contentFrame = content.convert(content.bounds, to: nil)
        guard abs(paneFrame.minY - contentFrame.minY) < 0.5 else { return (0, 0) }

        let limit = min(bounds.width / 2, bounds.height)
        let minimum = PanelFrameEdges.borderWidth
        let left = edges.contains(.left) && abs(paneFrame.minX - contentFrame.minX) < 0.5
            ? min(radii.bottomLeft, limit) : 0
        let right = edges.contains(.right) && abs(paneFrame.maxX - contentFrame.maxX) < 0.5
            ? min(radii.bottomRight, limit) : 0
        return (left >= minimum ? left : 0, right >= minimum ? right : 0)
    }
}
