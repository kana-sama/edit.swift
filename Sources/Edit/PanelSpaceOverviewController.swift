import AppKit
import Carbon

@MainActor
final class PanelSpaceOverviewController: NSViewController {
    private(set) var spaces: [PanelSpacePreview]
    private var selected: UUID?
    private let onSelect: (UUID) -> Void
    private let onCreate: () -> Void
    private let onDelete: (UUID) -> Void
    private let onDismiss: () -> Void

    private let heading = NSTextField(labelWithString: "Spaces")
    private let add = OverviewButton()
    private let scroll = NSScrollView()
    private let grid = Grid()
    private var cards: [Card] = []
    private let inset: CGFloat = 12
    private let gap: CGFloat = 9
    private let headerHeight: CGFloat = 39
    private let cardHeight: CGFloat = 98
    private var columns: Int { spaces.count > 4 ? 3 : min(2, max(1, spaces.count)) }
    private var rows: Int { max(1, (spaces.count + columns - 1) / columns) }

    init(spaces: [PanelSpacePreview], selected: UUID?, onSelect: @escaping (UUID) -> Void,
         onCreate: @escaping () -> Void, onDelete: @escaping (UUID) -> Void, onDismiss: @escaping () -> Void) {
        self.spaces = spaces
        self.selected = selected
        self.onSelect = onSelect
        self.onCreate = onCreate
        self.onDelete = onDelete
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
        sizeOverview()
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = Grid(frame: NSRect(origin: .zero, size: preferredContentSize))
        view.identifier = .init("Edit.Panel.SpaceOverview")
        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        view.addSubview(heading)

        add.title = "New Space"
        add.identifier = .init("Edit.Panel.NewSpace")
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        add.imagePosition = .imageLeading
        add.bezelStyle = .accessoryBarAction
        add.controlSize = .small
        add.target = self
        add.action = #selector(create)
        add.overview = self
        view.addSubview(add)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = grid
        view.addSubview(scroll)
        configureCards()
    }

    func update(spaces: [PanelSpacePreview], selected: UUID?) {
        self.spaces = spaces
        self.selected = selected
        sizeOverview()
        if isViewLoaded {
            configureCards()
            view.needsLayout = true
        }
    }

    private func sizeOverview() {
        let width = columns == 1 ? 190 : CGFloat(columns) * 148 + CGFloat(columns - 1) * gap
        preferredContentSize = NSSize(width: width + inset * 2,
                                      height: headerHeight + CGFloat(min(rows, 3)) * (cardHeight + gap) + 5)
    }

    private func configureCards() {
        let oldCards = Dictionary(uniqueKeysWithValues: cards.map { ($0.open.space.id, $0) })
        let existingFocus = view.window?.firstResponder as? OverviewButton
        let previousID = cards.first { $0.open === existingFocus || $0.close === existingFocus }?.open.space.id
        cards = spaces.enumerated().map { index, space in
            let card: Card
            if let existing = oldCards[space.id] {
                card = existing
            } else {
                card = Card(open: ThumbnailButton(space), close: OverviewButton())
                card.open.overview = self
                card.open.target = self
                card.open.action = #selector(openSpace(_:))
                card.close.overview = self
                card.close.target = self
                card.close.action = #selector(deleteSpace(_:))
                card.close.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
                card.close.imagePosition = .imageOnly
                card.close.bezelStyle = .accessoryBarAction
                card.close.showsBorderOnlyWhileMouseInside = true
                card.close.contentTintColor = .secondaryLabelColor
                grid.addSubview(card.open)
                grid.addSubview(card.close)
            }
            card.open.update(space, number: index + 1, current: space.id == selected)
            card.close.tag = index
            card.close.identifier = .init("Edit.Panel.DeleteSpace.\(space.id.uuidString)")
            if spaces.count == 1, case .frame(.empty, _, _, _) = space.layout {
                card.close.isEnabled = false
            } else {
                card.close.isEnabled = true
            }
            card.close.toolTip = "Close Space \(index + 1)…"
            card.close.setAccessibilityLabel(card.close.toolTip)
            return card
        }
        let active = Set(spaces.map(\.id))
        for (id, removed) in oldCards where !active.contains(id) {
            removed.open.removeFromSuperview()
            removed.close.removeFromSuperview()
        }
        let order: [NSView] = [add] + cards.flatMap { [$0.open as NSView, $0.close] }
        for (index, button) in order.enumerated() { button.nextKeyView = order[(index + 1) % order.count] }
        if let previousID, !active.contains(previousID) { focusSelection() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = view.bounds.width
        heading.frame = NSRect(x: inset + 1, y: 11, width: 75, height: 19)
        let addSize = add.fittingSize
        add.frame = NSRect(x: width - inset - addSize.width, y: (headerHeight - addSize.height) / 2,
                           width: addSize.width, height: addSize.height)
        scroll.frame = NSRect(x: 0, y: headerHeight, width: width, height: max(0, view.bounds.height - headerHeight))
        grid.frame.size = NSSize(width: scroll.contentSize.width, height: CGFloat(rows) * (cardHeight + gap) + 5)
        let innerWidth = grid.frame.width - 2 * inset
        let cardWidth = max(1, floor((innerWidth - CGFloat(columns - 1) * gap) / CGFloat(columns)))
        for (index, card) in cards.enumerated() {
            let rect = NSRect(x: inset + CGFloat(index % columns) * (cardWidth + gap),
                              y: 3 + CGFloat(index / columns) * (cardHeight + gap),
                              width: cardWidth, height: cardHeight)
            card.open.frame = rect
            card.close.frame = NSRect(x: rect.maxX - 21, y: rect.maxY - 21, width: 21, height: 21)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusSelection()
    }

    func focusSelection() {
        if let index = spaces.firstIndex(where: { $0.id == selected }) ?? spaces.indices.first { focus(at: index) }
        else { view.window?.makeFirstResponder(add) }
    }

    private func focus(at index: Int) {
        guard cards.indices.contains(index) else { return }
        view.layoutSubtreeIfNeeded()
        let button = cards[index].open
        view.window?.makeFirstResponder(button)
        grid.scrollToVisible(button.frame.insetBy(dx: -3, dy: -3))
    }

    @objc private func create() { onCreate() }
    @objc private func openSpace(_ sender: ThumbnailButton) { onSelect(sender.space.id) }
    @objc private func deleteSpace(_ sender: NSButton) {
        if spaces.indices.contains(sender.tag) { onDelete(spaces[sender.tag].id) }
    }

    private func handleKey(_ event: NSEvent, from button: OverviewButton) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        let key = Int(event.keyCode)
        if key == kVK_Escape { onDismiss(); return true }
        let index = cards.firstIndex { $0.open === button || $0.close === button }
        if key == kVK_Return || key == kVK_ANSI_KeypadEnter {
            button.performClick(nil)
            return true
        }
        guard let index else { return false }
        switch key {
        case kVK_LeftArrow: focus(at: max(0, index - 1))
        case kVK_RightArrow: focus(at: min(cards.count - 1, index + 1))
        case kVK_UpArrow: if index >= columns { focus(at: index - columns) }
        case kVK_DownArrow: if index / columns + 1 < rows { focus(at: min(cards.count - 1, index + columns)) }
        case kVK_Delete, kVK_ForwardDelete:
            if cards[index].close.isEnabled { onDelete(cards[index].open.space.id) }
        default: return false
        }
        return true
    }

    private struct Card {
        let open: ThumbnailButton
        let close: OverviewButton
    }

    private final class Grid: NSView {
        override var isFlipped: Bool { true }
    }

    private class OverviewButton: NSButton {
        weak var overview: PanelSpaceOverviewController?
        override var acceptsFirstResponder: Bool { isEnabled }
        override func keyDown(with event: NSEvent) {
            if overview?.handleKey(event, from: self) != true { super.keyDown(with: event) }
        }
    }

    private final class ThumbnailButton: OverviewButton {
        var space: PanelSpacePreview
        private var current = false
        private var caption = ""
        private var previewBounds: NSRect { NSRect(x: 1, y: 1, width: max(0, bounds.width - 2), height: max(0, bounds.height - 24)) }
        override var isFlipped: Bool { true }

        init(_ space: PanelSpacePreview) {
            self.space = space
            super.init(frame: .zero)
            identifier = .init("Edit.Panel.SpaceCard.\(space.id.uuidString)")
            isBordered = false
            focusRingType = .exterior
        }
        required init?(coder: NSCoder) { nil }

        func update(_ space: PanelSpacePreview, number: Int, current: Bool) {
            self.space = space
            self.current = current
            caption = "Space \(number)"
            let description = space.layout.frameDescriptions.joined(separator: ", ")
            setAccessibilityLabel(current ? "\(caption), current space" : caption)
            setAccessibilityHelp(description)
            toolTip = description
            needsDisplay = true
        }

        override var focusRingMaskBounds: NSRect { previewBounds }
        override func drawFocusRingMask() {
            NSBezierPath(roundedRect: previewBounds, xRadius: 7, yRadius: 7).fill()
        }

        override func draw(_ dirtyRect: NSRect) {
            let preview = previewBounds
            let shape = NSBezierPath(roundedRect: preview, xRadius: 7, yRadius: 7)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            space.layout.draw(in: preview)
            if isHighlighted {
                NSColor.selectedControlColor.withAlphaComponent(0.20).setFill()
                preview.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            (current ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            shape.lineWidth = current ? 2 : 1
            shape.stroke()

            let y = preview.maxY + 4
            if current, let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .bold).applying(.init(paletteColors: [.controlAccentColor]))) {
                check.draw(in: NSRect(x: 1, y: y + 1, width: 12, height: 12), from: .zero, operation: .sourceOver,
                           fraction: 1, respectFlipped: true, hints: nil)
            }
            let x: CGFloat = current ? 17 : 2
            (caption as NSString).draw(in: NSRect(x: x, y: y, width: max(0, bounds.width - x - 21), height: 16),
                                       withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: current ? .semibold : .regular),
                                                        .foregroundColor: current ? NSColor.labelColor : NSColor.secondaryLabelColor])
        }
    }
}
