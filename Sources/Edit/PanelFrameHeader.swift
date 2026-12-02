import AppKit

@MainActor
final class PanelFrameHeader: NSView, NSDraggingSource, NSMenuDelegate {
    weak var owner: PanelFrameView?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let options = NSButton()
    private var kind: PanelFrameKind = .empty
    private var down: NSEvent?
    private weak var dragOrigin: TerminalPanel?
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
    }

    override func mouseUp(with event: NSEvent) {
        if down != nil { owner?.onFocus?() }
        down = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let owner, let panel = owner.panel, window != nil,
              hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) > 3,
              let image = PanelThumbnail.capture(owner, maxSize: NSSize(width: 224, height: 144)) else { return }
        self.down = nil
        let item = NSPasteboardItem()
        item.setString(owner.id.uuidString, forType: PanelFrameView.pasteboardType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        // Start from the panel surface, which stays attached when the source header lifts away.
        let surface = panel.view
        let pointer = surface.convert(event.locationInWindow, from: nil)
        let anchor = convert(down.locationInWindow, from: nil).x / max(1, bounds.width)
        let rect = NSRect(x: pointer.x - image.size.width * min(1, max(0, anchor)),
                          y: pointer.y - image.size.height + 5, width: image.size.width, height: image.size.height)
        drag.setDraggingFrame(rect, contents: image)
        dragOrigin = panel
        let session = surface.beginDraggingSession(with: [drag], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        if let owner { _ = dragOrigin?.beginFrameDrag(owner) }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragOrigin?.cancelFrameDrag()
        dragOrigin = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
