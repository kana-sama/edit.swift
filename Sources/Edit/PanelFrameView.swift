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
class PanelFrameView: NSView {
    static let pasteboardType = NSPasteboard.PasteboardType("app.edit.panel-frame")
    let id: UUID
    weak var panel: TerminalPanel?
    let header = PanelFrameHeader()
    let outline = PanelFrameBorder()
    private let chooser = PanelFrameChooser()
    private let highlight = DropHighlight()
    private var isVacantDropTarget = false
    private(set) var kind: PanelFrameKind = .empty
    private(set) var body: NSView?
    var onChoose: ((PanelFrameKind) -> Void)?
    var onFocus: (() -> Void)?
    var onContentFocus: (() -> Void)?
    var onAction: ((PanelFrameAction) -> Void)?
    var onMenu: ((NSMenu, Set<PanelFrameAction>) -> Void)?

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        identifier = .init("Edit.Panel.Frame")
        clipsToBounds = true
        header.owner = self
        addSubview(header)
        chooser.onChoose = { [weak self] kind in self?.onChoose?(kind) }
        addSubview(chooser)
        highlight.identifier = .init("Edit.Panel.DropPreview")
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
        needsDisplay = true
        if let view { addSubview(view, positioned: .below, relativeTo: header) }
        chooser.isHidden = view != nil
        updateTitle(title)
        needsLayout = true
    }

    func updateTitle(_ title: String, fullPath: String? = nil) {
        header.update(kind: kind, title: title, fullPath: fullPath)
        setAccessibilityLabel(title)
    }

    override func draw(_ dirtyRect: NSRect) {
        if kind == .preview {
            PlaydatePreviewView.caseColor.setFill()
            dirtyRect.fill()
        }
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

    func focusChooser() {
        layoutSubtreeIfNeeded()
        chooser.focus()
    }

    func refreshChooserFocusRing() { chooser.refreshFocusRing() }

    override func layout() {
        super.layout()
        let height = min(22, bounds.height)
        header.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        let area = NSRect(x: 0, y: 0, width: bounds.width, height: header.frame.minY)
        body?.frame = area
        let headerArea = NSRect(x: 4, y: header.frame.minY, width: max(0, header.leadingWidth - 10), height: height)
        let usesHeader = !chooser.isHidden && chooser.arrange(in: area, headerArea: headerArea)
        header.setTitleHidden(usesHeader)
    }

    func prepareAsVacantDropTarget() {
        isVacantDropTarget = true
        header.isHidden = true
        chooser.isHidden = true
        outline.isHidden = true
        setAccessibilityElement(false)
    }

    private func dragTarget(_ sender: NSDraggingInfo) -> (PanelFrameView, PanelDropEdge)? {
        guard let source = (sender.draggingSource as? PanelFrameHeader)?.owner, source !== self,
              let panel, let sourcePanel = source.panel, sourcePanel === panel || sourcePanel === panel.peer,
              let window, sourcePanel.isDragging(source, in: window), bounds.width > 0, bounds.height > 0 else { return nil }
        let location = convert(sender.draggingLocation, from: nil)
        guard bounds.contains(location) else { return nil }
        if isVacantDropTarget { return (source, .center) }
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
        highlight.edge = edge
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
        var edge: PanelDropEdge = .center {
            didSet { if edge != oldValue { needsDisplay = true } }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard bounds.width > 8, bounds.height > 8 else { return }
            let target = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 6, yRadius: 6)
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            target.fill()
            NSColor.controlAccentColor.setStroke()
            target.lineWidth = 1.5
            target.stroke()

            let title = switch edge {
            case .left: "Move Left"
            case .right: "Move Right"
            case .top: "Move Above"
            case .bottom: "Move Below"
            case .center: "Place Here"
            }
            let text = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ])
            let size = text.size()
            let label = NSRect(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2),
                               width: ceil(size.width), height: ceil(size.height))
            let pill = label.insetBy(dx: -7, dy: -3)
            guard bounds.insetBy(dx: 5, dy: 5).contains(pill) else { return }
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
            text.draw(in: label)
        }
    }
}
