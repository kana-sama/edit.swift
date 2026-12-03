import AppKit

@MainActor
final class PanelFrameBorder: NSView {
    static let width: CGFloat = 1

    static var restingDividerColor: NSColor {
        let separator = NSColor.separatorColor
        guard !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
              let color = separator.usingColorSpace(.sRGB) else { return separator }
        return color.withAlphaComponent(color.alphaComponent * 0.5)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.restingDividerColor.setFill()
        bounds.fill()
    }
}
