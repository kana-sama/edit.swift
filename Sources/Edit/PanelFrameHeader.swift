import AppKit

@MainActor
final class PanelFrameHeader: NSView, NSDraggingSource, NSMenuDelegate {
    weak var owner: PanelFrameView?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let options = NSButton()
    private var kind: PanelFrameKind = .empty
    private var down: NSEvent?
    private var pointerArea: NSTrackingArea?
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Panel.FrameHeader")
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        addSubview(icon)
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = .secondaryLabelColor
        title.setAccessibilityElement(false)
        addSubview(title)
        options.identifier = .init("Edit.Panel.FrameMenu")
        options.bezelStyle = .accessoryBarAction
        options.showsBorderOnlyWhileMouseInside = true
        options.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        options.contentTintColor = .secondaryLabelColor
        options.imagePosition = .imageOnly
        options.controlSize = .small
        options.toolTip = "Frame Actions"
        options.setAccessibilityLabel("Frame Actions")
        options.target = self
        options.action = #selector(showMenu)
        options.menu = NSMenu()
        options.menu?.delegate = self
        addSubview(options)
    }

    required init?(coder: NSCoder) { nil }

    func update(kind: PanelFrameKind, title: String) {
        if self.kind != kind || icon.image == nil {
            self.kind = kind
            updateIcon()
        }
        guard self.title.stringValue != title else { return }
        self.title.stringValue = title
        toolTip = "\(title) — Drag to move frame"
    }

    func setTitleHidden(_ hidden: Bool) {
        icon.isHidden = hidden
        title.isHidden = hidden || bounds.width < 86
    }

    override func layout() {
        super.layout()
        options.frame = NSRect(x: max(0, bounds.width - 26), y: 0, width: min(24, bounds.width), height: bounds.height)
        icon.frame = NSRect(x: 7, y: floor((bounds.height - 14) / 2), width: 14, height: 14)
        title.frame = NSRect(x: 24, y: floor((bounds.height - 16) / 2), width: max(0, options.frame.minX - 26), height: 16)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === title || hit === icon ? self : hit
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateIcon() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateIcon() }

    private func updateIcon() {
        let name = hovering ? "circle.grid.2x3.fill" : kind.symbolName
        icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 1)).fill()
    }

    @objc private func showMenu() {
        owner?.onFocus?()
        options.menu?.popUp(positioning: nil, at: NSPoint(x: options.bounds.minX, y: options.bounds.minY), in: options)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.onFocus?()
        return options.menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        owner?.onMenu?(menu)
    }

    override func mouseDown(with event: NSEvent) {
        down = event
        owner?.onFocus?()
    }

    override func mouseUp(with event: NSEvent) { down = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let owner,
              hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) > 3 else { return }
        self.down = nil
        let item = NSPasteboardItem()
        item.setString(owner.id.uuidString, forType: PanelFrameView.pasteboardType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let image = dragImage()
        let pointer = convert(event.locationInWindow, from: nil)
        let rect = NSRect(x: pointer.x - 12, y: pointer.y - image.size.height / 2, width: image.size.width, height: image.size.height)
        drag.setDraggingFrame(rect, contents: image)
        let session = beginDraggingSession(with: [drag], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    private func dragImage() -> NSImage {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: title.stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ])
        let size = NSSize(width: min(200, ceil(label.size().width) + 36), height: 24)
        let symbol = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)
        return NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
            NSColor.windowBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.stroke()
            symbol?.draw(in: NSRect(x: 7, y: 5, width: 14, height: 14))
            let height = ceil(label.size().height)
            label.draw(in: NSRect(x: 25, y: floor((rect.height - height) / 2), width: rect.width - 32, height: height))
            return true
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
