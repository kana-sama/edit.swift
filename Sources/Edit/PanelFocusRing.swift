import AppKit

@MainActor
protocol PanelFocusRingHost: NSView {
    func refreshFocusRing()
}

/// Panel focus is painted in the same layer hierarchy as its controls. AppKit's
/// window-space ring cannot follow a panel's compositor transforms.
@MainActor
final class PanelFocusRing {
    private let outline = CAShapeLayer()

    init() {
        outline.fillColor = nil
        outline.lineWidth = 3
        outline.zPosition = 1
        outline.isHidden = true
    }

    static func responderView(_ responder: NSResponder?) -> NSView? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field
        }
        return responder as? NSView
    }

    static func suppressNativeRing(for responder: NSResponder?) {
        guard let view = responderView(responder),
              sequence(first: view, next: \.superview).contains(where: { $0 is PanelSpaceCanvas }) else { return }
        if view.focusRingType != .none { view.focusRingType = .none }
    }

    static func host(for responder: NSResponder?) -> (any PanelFocusRingHost)? {
        guard let view = responderView(responder) else { return nil }
        return sequence(first: view, next: \.superview).first { $0 is any PanelFocusRingHost } as? any PanelFocusRingHost
    }

    static func focusedView(in window: NSWindow?) -> NSView? {
        guard let window, (window as? EditorDocumentWindow)?.showsPanelControlFocus ?? window.isKeyWindow else { return nil }
        guard let view = responderView(window.firstResponder), !view.isHiddenOrHasHiddenAncestor, !view.bounds.isEmpty else { return nil }
        return view
    }

    func update(in host: NSView, rect: NSRect?, radius: CGFloat, opacity: CGFloat? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let rect, !rect.isEmpty, let layer = host.layer, let window = host.window else {
            outline.isHidden = true
            return
        }
        if outline.superlayer !== layer { layer.addSublayer(outline) }
        let halfStroke = outline.lineWidth / 2
        outline.frame = rect.insetBy(dx: -halfStroke, dy: -halfStroke)
        let pathRect = outline.bounds.insetBy(dx: halfStroke, dy: halfStroke)
        outline.path = CGPath(roundedRect: pathRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.keyboardFocusIndicatorColor
            outline.strokeColor = (opacity.map { color.withAlphaComponent($0) } ?? color).cgColor
        }
        outline.contentsScale = window.backingScaleFactor
        outline.isHidden = false
    }

#if EDIT_AGENT_CHECKS
    var visibleLayerForCheck: CAShapeLayer? { outline.isHidden ? nil : outline }
#endif
}
