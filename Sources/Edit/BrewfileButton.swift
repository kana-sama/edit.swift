import AppKit

/// Brewfile annotations are controls above the text view. They never enter the text storage.
class BrewfileButton: NSButton {
    enum Style: Equatable {
        case status(symbol: String, color: NSColor, value: String, upgrade: String?)
        case suggestion(method: String, name: String, version: String?, restore: Bool, column: CGFloat, wrap: Int)
        case heading(reserved: CGFloat)
        case action(NSColor)
    }

    var style: Style = .action(.secondaryLabelColor) {
        didSet { if style != oldValue { needsDisplay = true } }
    }
    var baseline: CGFloat = 0 {
        didSet { if baseline != oldValue { needsDisplay = true } }
    }
    var more: (() -> NSMenu?)?
    private var hoverArea: NSTrackingArea?
    private var hovered = false {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func menu(for event: NSEvent) -> NSMenu? { more?() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isEnabled, point.x >= bounds.maxX - 28, let menu = more?() {
            menu.popUp(positioning: nil, at: point, in: self)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let font else { return }
        let active = isEnabled && (hovered || isHighlighted)
        let size = max(10, font.pointSize - 1)
        let label = NSFont.systemFont(ofSize: size, weight: .medium)
        let mono = MonospaceFont.medium.at(size)
        let gap = ceil(size * 1.65)

        @discardableResult
        func drawText(_ text: String, _ face: NSFont, _ color: NSColor, x: CGFloat, y: CGFloat = 0) -> CGFloat {
            let value = NSAttributedString(string: text, attributes: [.font: face, .foregroundColor: color])
            value.draw(at: NSPoint(x: x, y: y + baseline - ceil(face.ascender)))
            return x + value.size().width
        }
        func symbol(_ name: String, _ color: NSColor, at x: CGFloat) {
            let config = NSImage.SymbolConfiguration(pointSize: size - 1, weight: .bold)
                .applying(.init(paletteColors: [color]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return }
            let center = NSPoint(x: x + size / 2, y: baseline - label.capHeight / 2)
            image.draw(in: NSRect(x: (center.x - image.size.width / 2).rounded(),
                                  y: (center.y - image.size.height / 2).rounded(),
                                  width: image.size.width, height: image.size.height))
        }
        if active {
            let color: NSColor = more == nil ? .labelColor : .systemBlue
            color.withAlphaComponent(more == nil ? 0.07 : 0.15).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        switch style {
        case .status(let icon, let color, let value, let upgrade):
            symbol(icon, color, at: 5)
            let valueColor: NSColor = icon == "arrow.down" || value == "Outdated" ? color : .secondaryLabelColor
            let end = drawText(value, icon == "arrow.down" ? label : mono, valueColor, x: 5 + gap)
            if let upgrade { drawText(" → " + upgrade, mono, color, x: end) }
            if active { drawText("▾", label, .secondaryLabelColor, x: bounds.maxX - 13) }
        case .suggestion(let method, let name, let version, let restore, let column, let wrap):
            let alpha = active ? 1.0 : 0.7
            let x = drawText(method, font, SyntaxColor.function.nativeColor.withAlphaComponent(alpha), x: 0)
            let string = SyntaxColor.string.nativeColor.withAlphaComponent(alpha)
            let content = " \"\(name)\""
            let lines = (method.count + content.count + wrap - 1) / wrap
            var remaining = content[...]
            for line in 0..<lines {
                let part = remaining.prefix(line == 0 ? wrap - method.count : wrap)
                drawText(String(part), font, string, x: line == 0 ? x : 0, y: CGFloat(line) * bounds.height / CGFloat(lines))
                remaining = remaining.dropFirst(part.count)
            }
            symbol("plus", .systemBlue, at: column + 5)
            let start = column + 5 + gap
            if active {
                let action = restore ? "Uncomment" : "Add to Brewfile"
                let short = restore ? "Restore" : "Add"
                let fits = (action as NSString).size(withAttributes: [.font: label]).width <= bounds.width - start - 28
                drawText(fits ? action : short, label, .systemBlue, x: start)
                drawText("•••", label, .secondaryLabelColor, x: bounds.maxX - 24)
            } else if let version {
                drawText(version, mono, .secondaryLabelColor, x: start)
            }
        case .heading(let reserved):
            NSColor.separatorColor.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
            NSRect(x: 0, y: 0, width: max(0, bounds.width - reserved), height: bounds.height).clip()
            drawText(title, .systemFont(ofSize: size, weight: .semibold), .secondaryLabelColor, x: 0)
        case .action(let color):
            drawText(title, label, color, x: 5)
        }
    }
}
