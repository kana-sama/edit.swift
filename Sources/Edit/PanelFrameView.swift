import AppKit

enum PanelDropEdge {
    case left, right, top, bottom, center

    func highlight(in bounds: NSRect) -> NSRect {
        switch self {
        case .left: bounds.divided(atDistance: bounds.width / 2, from: .minXEdge).slice
        case .right: bounds.divided(atDistance: bounds.width / 2, from: .maxXEdge).slice
        case .top: bounds.divided(atDistance: bounds.height / 2, from: .maxYEdge).slice
        case .bottom: bounds.divided(atDistance: bounds.height / 2, from: .minYEdge).slice
        case .center: bounds
        }
    }
}

@MainActor
class PanelFrameView: NSView, NSMenuDelegate {
    static let pasteboardType = NSPasteboard.PasteboardType("app.edit.panel-frame")
    let id: UUID
    weak var panel: TerminalPanel?
    let header = PanelFrameHeader()
    let outline = PanelFrameBorder()
    private let titleLabel = NSTextField(labelWithString: "")
    private let options = NSButton()
    private let chooser = NSView()
    private let contentButtons = [
        ContentButton(.terminal, symbol: "terminal"),
        ContentButton(.preview, symbol: "gamecontroller"),
        ContentButton(.log, symbol: "list.bullet.rectangle"),
        ContentButton(.tests, symbol: "testtube.2"),
    ]
    private let highlight = DropHighlight()
    private(set) var kind: PanelFrameKind = .empty
    private(set) var body: NSView?
    var onChoose: ((PanelFrameKind) -> Void)?
    var onFocus: (() -> Void)?
    var onContentFocus: (() -> Void)?
    var onMenu: ((NSMenu) -> Void)?

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        identifier = .init("Edit.Panel.Frame")
        clipsToBounds = true
        header.identifier = .init("Edit.Panel.FrameHeader")
        header.owner = self
        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.setAccessibilityElement(false)
        header.addSubview(titleLabel)
        options.identifier = .init("Edit.Panel.FrameMenu")
        options.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Frame Actions")
        options.imagePosition = .imageOnly
        options.isBordered = false
        options.toolTip = "Frame Actions"
        options.setAccessibilityLabel("Frame Actions")
        options.target = self
        options.action = #selector(showMenu)
        options.menu = NSMenu()
        options.menu?.delegate = self
        header.addSubview(options)
        addSubview(header)
        chooser.identifier = .init("Edit.Panel.ChooseContent")
        for button in contentButtons {
            button.target = self
            button.action = #selector(choose(_:))
            chooser.addSubview(button)
        }
        addSubview(chooser)
        addSubview(highlight)
        highlight.isHidden = true
        // Paint above the header and live content, including SwiftTerm's clearing viewport.
        outline.frame = bounds
        outline.autoresizingMask = [.width, .height]
        addSubview(outline)
        registerForDraggedTypes([Self.pasteboardType])
        display(nil, kind: .empty, title: PanelFrameKind.empty.title)
    }

    required init?(coder: NSCoder) { nil }

    func display(_ view: NSView?, kind: PanelFrameKind, title: String) {
        body?.removeFromSuperview()
        body = view
        self.kind = kind
        if let view { addSubview(view, positioned: .below, relativeTo: header) }
        chooser.isHidden = view != nil
        updateTitle(title)
        needsLayout = true
    }

    func updateTitle(_ title: String) {
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        setAccessibilityLabel(title)
    }

    static func containing(_ responder: NSResponder?) -> PanelFrameView? {
        var view = responder as? NSView
        if let editor = view as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            view = field
        }
        while let current = view {
            if let frame = current as? PanelFrameView { return frame }
            view = current.superview
        }
        return nil
    }

    func invalidateOutline() {
        outline.needsDisplay = true
        // The split draws the shared edge for both of its children.
        var ancestor = superview
        while let view = ancestor, view !== panel?.view {
            if let split = view as? NSSplitView { split.needsDisplay = true }
            ancestor = view.superview
        }
    }

    override func mouseDown(with event: NSEvent) { onFocus?() }

    func focusChooser() { window?.makeFirstResponder(contentButtons[0]) }

    override func layout() {
        super.layout()
        let headerHeight = min(22, bounds.height)
        header.frame = NSRect(x: 0, y: bounds.height - headerHeight, width: bounds.width, height: headerHeight)
        options.frame = NSRect(x: max(0, bounds.width - 26), y: 0, width: min(24, bounds.width), height: headerHeight)
        titleLabel.frame = NSRect(x: 7, y: (headerHeight - 16) / 2, width: max(0, options.frame.minX - 10), height: 16)
        let area = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - headerHeight))
        body?.frame = area
        let count = CGFloat(contentButtons.count)
        let spacing = min(6, max(0, (area.width - 24 * count) / (count - 1)))
        let size = min(34, area.height, max(0, (area.width - spacing * (count - 1)) / count))
        let width = size * count + spacing * (count - 1)
        chooser.frame = NSRect(x: area.midX - width / 2, y: area.midY - size / 2, width: width, height: size)
        for (index, button) in contentButtons.enumerated() {
            button.frame = NSRect(x: CGFloat(index) * (size + spacing), y: 0, width: size, height: size)
        }
    }

    @objc private func choose(_ button: ContentButton) { onChoose?(button.kind) }

    private final class ContentButton: NSButton {
        let kind: PanelFrameKind

        init(_ kind: PanelFrameKind, symbol: String) {
            self.kind = kind
            super.init(frame: .zero)
            identifier = .init("Edit.Panel.Choose.\(kind.rawValue)")
            bezelStyle = .accessoryBarAction
            showsBorderOnlyWhileMouseInside = true
            imagePosition = .imageOnly
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
            imageScaling = .scaleProportionallyDown
            toolTip = kind.title
            setAccessibilityLabel(kind.title)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
    }

    @objc private func showMenu() {
        onFocus?()
        options.menu?.popUp(positioning: nil, at: NSPoint(x: options.bounds.minX, y: options.bounds.minY), in: options)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        onMenu?(menu)
    }

    private func dragTarget(_ sender: NSDraggingInfo) -> (PanelFrameView, PanelDropEdge)? {
        guard let source = (sender.draggingSource as? PanelFrameHeader)?.owner, source !== self,
              let panel, let sourcePanel = source.panel, sourcePanel === panel || sourcePanel === panel.peer,
              let window, source.window === window, bounds.width > 0, bounds.height > 0 else { return nil }
        let location = convert(sender.draggingLocation, from: nil)
        let x = location.x / bounds.width, y = location.y / bounds.height
        if kind == .empty && (0.2...0.8).contains(x) && (0.2...0.8).contains(y) { return (source, .center) }
        let horizontal = min(x, 1 - x), vertical = min(y, 1 - y)
        if horizontal < vertical { return (source, x < 0.5 ? .left : .right) }
        return (source, y < 0.5 ? .bottom : .top)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let (_, edge) = dragTarget(sender) else {
            highlight.isHidden = true
            return []
        }
        highlight.frame = edge.highlight(in: bounds)
        highlight.isHidden = false
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlight.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight.isHidden = true
        guard let (source, edge) = dragTarget(sender), let sourcePanel = source.panel else { return false }
        return panel?.moveFrame(source.id, from: sourcePanel, beside: id, edge: edge) == true
    }

    private final class DropHighlight: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            bounds.fill()
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }
}

@MainActor
final class PanelFrameHeader: NSView, NSDraggingSource {
    weak var owner: PanelFrameView?
    private var down: NSEvent?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit is NSTextField ? self : hit
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 1)).fill()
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
        let image = NSImage(size: bounds.size, flipped: false) { [self] _ in
            guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return false }
            cacheDisplay(in: bounds, to: rep)
            return rep.draw(in: bounds)
        }
        drag.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}
