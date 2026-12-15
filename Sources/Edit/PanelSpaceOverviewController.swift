import AppKit
import Carbon

@MainActor
final class PanelSpaceOverviewController: NSViewController {
    weak var panel: TerminalPanel?
    private(set) var spaces: [PanelSpacePreview]
    private var selected: UUID?
    private var transitionSpace: UUID?
    private var showsKeyboardFocus = false
    let selectSpace: (UUID, PanelSpaceInput) -> Void
    private let onCreate: (PanelSpaceInput) -> Void
    private let onDelete: (UUID) -> Void
    private let onDismiss: (PanelSpaceInput) -> Void
    private let add = AddButton()
    private let captureHost = NSView()
    private let scroll = NSScrollView()
    private let grid = Grid()
    private var cards: [Card] = []
    private var columns = 1
    private var resizedAt = ContinuousClock.now

    init(spaces: [PanelSpacePreview], selected: UUID?, onSelect: @escaping (UUID, PanelSpaceInput) -> Void,
         onCreate: @escaping (PanelSpaceInput) -> Void, onDelete: @escaping (UUID) -> Void,
         onDismiss: @escaping (PanelSpaceInput) -> Void) {
        self.spaces = spaces
        self.selected = selected
        selectSpace = onSelect
        self.onCreate = onCreate
        self.onDelete = onDelete
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = Grid()
        view.identifier = .init("Edit.Panel.SpaceOverview")
        view.setAccessibilityLabel("Spaces")
        add.identifier = .init("Edit.Panel.NewSpace")
        add.setAccessibilityLabel("New Space")
        add.toolTip = "New Space"
        add.target = self
        add.action = #selector(create)
        add.overview = self
        grid.addSubview(add)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = grid
        // Keep the staged hierarchy attached for native drawing without compositing
        // its full-size contents over the panel's glass between preview updates.
        captureHost.wantsLayer = true
        captureHost.alphaValue = 0
        captureHost.setAccessibilityHidden(true)
        view.addSubview(captureHost)
        view.addSubview(scroll)
        configureCards()
    }

    func update(spaces: [PanelSpacePreview], selected: UUID?) {
        let previous = self.spaces, previousSelected = self.selected
        self.spaces = spaces
        self.selected = selected
        guard isViewLoaded else { return }
        if previous.map(\.id) == spaces.map(\.id) {
            for (index, space) in spaces.enumerated() {
                let old = previous[index]
                if old.snapshot !== space.snapshot || old.layout != space.layout ||
                    (previousSelected == space.id) != (selected == space.id) {
                    update(cards[index], at: index, with: space)
                }
            }
            return
        }
        configureCards()
        view.needsLayout = true
    }

    var visibleSpaceIDs: [UUID] {
        let viewport = scroll.documentVisibleRect
        return cards.compactMap { viewport.intersects($0.open.frame) ? $0.open.space.id : nil }
    }

    var reorderTiles: [PanelSpaceReorder.Tile] {
        cards.map { .init(id: $0.open.space.id, button: $0.open, parts: [$0.close.layer].compactMap { $0 }) }
    }

    var readyToRefresh: Bool {
        !view.inLiveResize && view.window?.inLiveResize != true && NSEvent.pressedMouseButtons & 1 == 0 &&
            RunLoop.current.currentMode != .eventTracking && ContinuousClock.now - resizedAt > .milliseconds(550)
    }

    func stage(_ layout: NSView, outsideGallery host: NSView? = nil) {
        if let host { host.addSubview(captureHost, positioned: .below, relativeTo: nil) }
        captureHost.frame = view.bounds
        layout.isHidden = true
        layout.frame = captureHost.bounds
        layout.autoresizingMask = []
        captureHost.addSubview(layout)
        layout.layoutSubtreeIfNeeded()
        // SwiftTerm synchronously publishes pending output when its view becomes visible.
        layout.isHidden = false
    }

    func isStaging(_ layout: NSView) -> Bool { layout.superview === captureHost }

    func unstage(_ layout: NSView) {
        if isStaging(layout) { layout.removeFromSuperview() }
        if captureHost.superview !== view { view.addSubview(captureHost, positioned: .below, relativeTo: scroll) }
    }

    func updatePreview(_ preview: PanelSpacePreview, displayingImmediately: Bool = false) {
        guard let index = spaces.firstIndex(where: { $0.id == preview.id }) else { return }
        spaces[index] = preview
        let card = cards[index].open
        card.update(preview, number: index + 1, current: selected == preview.id)
        if displayingImmediately { card.updateLayer() }
    }

    func setTransitionSpace(_ id: UUID?) {
        guard id != transitionSpace else { return }
        if let previous = transitionSpace, let card = cards.first(where: { $0.open.space.id == previous })?.open {
            card.transitioning = false
            card.updateLayer()
        }
        transitionSpace = id
        if let id, let card = cards.first(where: { $0.open.space.id == id })?.open {
            card.transitioning = true
            card.updateLayer()
        }
    }

    func thumbnailRect(for id: UUID, in host: NSView) -> NSRect? {
        view.layoutSubtreeIfNeeded()
        guard let button = cards.first(where: { $0.open.space.id == id })?.open, !button.bounds.isEmpty else { return nil }
        return host.convert(button.bounds, from: button)
    }

    func thumbnailPixels(for id: UUID) -> CGImage? {
        cards.first { $0.open.space.id == id }?.open.preparedPixels
    }

    var newTileLayer: CALayer? { add.layer }

    func newTileRect(in host: NSView) -> NSRect? {
        view.layoutSubtreeIfNeeded()
        guard !add.bounds.isEmpty else { return nil }
        return host.convert(add.bounds, from: add)
    }

    func spaceID(at point: NSPoint, in host: NSView) -> UUID? {
        let location = grid.convert(point, from: host)
        guard scroll.documentVisibleRect.contains(location) else { return nil }
        return cards.first { $0.open.frame.contains(location) }?.open.space.id
    }

    func revealSpace(_ id: UUID) {
        guard let button = cards.first(where: { $0.open.space.id == id })?.open else { return }
        reveal(button)
    }

    func openFromHeader(_ id: UUID?, from input: PanelSpaceInput) {
        // Keep a partly visible card at its scrolled position, just like a direct click.
        if let id {
            if !visibleSpaceIDs.contains(id) { revealSpace(id) }
            selectSpace(id, input)
        } else {
            if add.visibleRect.isEmpty { reveal(add) }
            onCreate(input)
        }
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
                let button = ThumbnailButton(space)
                card = Card(open: button, close: CloseButton())
                card.open.close = card.close
                card.close.tile = card.open
                card.open.overview = self
                card.open.target = self
                card.open.action = #selector(openSpace(_:))
                card.close.overview = self
                card.close.target = self
                card.close.action = #selector(deleteSpace(_:))
                grid.addSubview(card.open)
                grid.addSubview(card.close)
            }
            card.close.tag = index
            card.close.identifier = .init("Edit.Panel.DeleteSpace.\(space.id.uuidString)")
            card.close.toolTip = "Close Space \(index + 1)"
            card.close.setAccessibilityLabel(card.close.toolTip)
            update(card, at: index, with: space)
            card.open.transitioning = space.id == transitionSpace
            return card
        }
        let active = Set(spaces.map(\.id))
        for (id, removed) in oldCards where !active.contains(id) {
            removed.open.removeFromSuperview()
            removed.close.removeFromSuperview()
        }
        let order: [NSView] = cards.flatMap { [$0.open as NSView, $0.close] } + [add]
        for (index, button) in order.enumerated() { button.nextKeyView = order[(index + 1) % order.count] }
        if let previousID, !active.contains(previousID) { focusSelection() }
    }

    private func update(_ card: Card, at index: Int, with space: PanelSpacePreview) {
        card.open.update(space, number: index + 1, current: space.id == selected)
    }

    struct GridLayout {
        let gap: CGFloat
        let columns: Int
        let rows: Int
        let tileSize: NSSize

        init(size: NSSize, spaceCount: Int) {
            let aspect = size.width / size.height
            gap = min(18, max(8, min(size.width, size.height) * 0.07))
            let innerWidth = max(1, size.width - 2 * gap)
            let innerHeight = max(1, size.height - 2 * gap)
            // Keep previews recognizable, then scroll when more rows are needed.
            let minimumWidth = min(innerWidth, max(104, min(290, 49 * aspect)))
            let count = spaceCount + 1 // The plus tile occupies a cell.
            let fittingColumns = max(1, Int((innerWidth + gap) / (minimumWidth + gap)))
            columns = min(fittingColumns, Int(ceil(sqrt(Double(count)))))
            rows = (count + columns - 1) / columns
            let width = (innerWidth - CGFloat(columns - 1) * gap) / CGFloat(columns)
            let height = (innerHeight - CGFloat(rows - 1) * gap) / CGFloat(rows)
            let maximumWidth = min(width, size.width * 0.5, innerHeight * aspect)
            let tileWidth = min(maximumWidth, max(minimumWidth, height * aspect))
            tileSize = NSSize(width: tileWidth, height: tileWidth / aspect)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let resized = scroll.frame.size != view.bounds.size
        if resized { resizedAt = .now }
        let focused = view.window?.firstResponder as? OverviewButton
        let retainVisibleFocus = resized && focused?.superview === grid && focused.map { scroll.documentVisibleRect.intersects($0.frame) } == true
        scroll.frame = view.bounds
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let layout = GridLayout(size: size, spaceCount: cards.count)
        columns = layout.columns
        let gap = layout.gap
        let tileWidth = layout.tileSize.width
        let tileHeight = layout.tileSize.height
        let gridWidth = tileWidth * CGFloat(columns) + gap * CGFloat(columns - 1)
        let gridHeight = tileHeight * CGFloat(layout.rows) + gap * CGFloat(layout.rows - 1)
        grid.frame.size = NSSize(width: size.width, height: max(size.height, gridHeight + 2 * gap))
        let origin = NSPoint(x: (size.width - gridWidth) / 2, y: (grid.frame.height - gridHeight) / 2)
        for index in 0...cards.count {
            let rect = NSRect(x: origin.x + CGFloat(index % columns) * (tileWidth + gap),
                              y: origin.y + CGFloat(index / columns) * (tileHeight + gap),
                              width: tileWidth, height: tileHeight)
            if cards.indices.contains(index) {
                let card = cards[index]
                card.open.frame = rect
                card.close.frame = NSRect(x: rect.minX - 6, y: rect.minY - 6, width: 21, height: 21)
            } else { add.frame = rect }
        }
        if retainVisibleFocus, let focused { grid.scrollToVisible(focused.frame.insetBy(dx: -6, dy: -6)) }
    }

    func focusSelection() {
        let index = spaces.firstIndex(where: { $0.id == selected }) ?? 0
        focus(at: index)
    }

    func focusSelection(from input: PanelSpaceInput) {
        showKeyboardFocus(input == .keyboard)
        focusSelection()
    }

    func showKeyboardFocus(_ visible: Bool) {
        guard showsKeyboardFocus != visible else { return }
        showsKeyboardFocus = visible
        if let button = view.window?.firstResponder as? OverviewButton, button.overview === self {
            button.refreshFocusRing()
        }
    }

    private func reveal(_ button: NSView) {
        view.layoutSubtreeIfNeeded()
        grid.scrollToVisible(button.frame.insetBy(dx: -6, dy: -6))
    }

    private func focus(at index: Int) {
        guard (0...cards.count).contains(index) else { return }
        let button = index == cards.count ? add as NSButton : cards[index].open
        view.window?.makeFirstResponder(button)
        reveal(button)
    }

    @objc private func create() { onCreate(.pointer) }
    @objc private func openSpace(_ sender: ThumbnailButton) { selectSpace(sender.space.id, .pointer) }
    @objc private func deleteSpace(_ sender: NSButton) {
        if spaces.indices.contains(sender.tag), sender.isEnabled { onDelete(spaces[sender.tag].id) }
    }

    private func handleKey(_ event: NSEvent, from button: OverviewButton) -> Bool {
        let key = Int(event.keyCode)
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if key == kVK_Tab { showKeyboardFocus(true); return false }
        guard !event.modifierFlags.contains(.shift) else { return false }
        if key == kVK_Escape { onDismiss(.keyboard); return true }
        if key == kVK_Return || key == kVK_ANSI_KeypadEnter || key == kVK_Space {
            guard !event.isARepeat else { return true }
            if let card = button as? ThumbnailButton { selectSpace(card.space.id, .keyboard) }
            else if button === add { onCreate(.keyboard) }
            else { deleteSpace(button) }
            return true
        }
        let found = cards.firstIndex { $0.open === button || $0.close === button }
        guard let index = button === add ? cards.count : found else { return false }
        let destination: Int
        switch key {
        case kVK_LeftArrow: destination = max(0, index - 1)
        case kVK_RightArrow: destination = min(cards.count, index + 1)
        case kVK_UpArrow: destination = index >= columns ? index - columns : index
        case kVK_DownArrow: destination = index / columns < cards.count / columns ? min(cards.count, index + columns) : index
        case kVK_Delete, kVK_ForwardDelete:
            if cards.indices.contains(index), cards[index].close.isEnabled { onDelete(cards[index].open.space.id) }
            return true
        default: return false
        }
        showKeyboardFocus(true)
        focus(at: destination)
        return true
    }

    private struct Card {
        let open: ThumbnailButton
        let close: CloseButton
    }

    private final class Grid: NSView { override var isFlipped: Bool { true } }

    private class OverviewButton: NSButton, PanelFocusRingHost {
        private let focusRing = PanelFocusRing()
        weak var overview: PanelSpaceOverviewController?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            focusRingType = .none
        }

        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { isEnabled }
        override var isFlipped: Bool { true }
        override func keyDown(with event: NSEvent) {
            if overview?.handleKey(event, from: self) != true { super.keyDown(with: event) }
        }

        override func mouseDown(with event: NSEvent) {
            overview?.showKeyboardFocus(false)
            super.mouseDown(with: event)
        }

        var focusOutline: (rect: NSRect, radius: CGFloat, opacity: CGFloat?) {
            (bounds.insetBy(dx: 1.5, dy: 1.5), 7, nil)
        }

        func refreshFocusRing() {
            let outline = focusOutline
            let focused = overview?.showsKeyboardFocus == true && PanelFocusRing.focusedView(in: window) === self
            focusRing.update(in: self, rect: focused ? outline.rect : nil, radius: outline.radius, opacity: outline.opacity)
        }

        override func layout() {
            super.layout()
            refreshFocusRing()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refreshFocusRing()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshFocusRing()
        }

        func symbol(_ name: String, color: NSColor, weight: NSFont.Weight, in rect: NSRect) {
            let configuration = NSImage.SymbolConfiguration(pointSize: rect.height, weight: weight)
                .applying(.init(paletteColors: [color]))
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
            image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private class TileButton: OverviewButton {
        var outline: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7) }

        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
        }
        required init?(coder: NSCoder) { nil }
    }

    private final class AddButton: TileButton {
        override var focusOutline: (rect: NSRect, radius: CGFloat, opacity: CGFloat?) {
            (bounds, 8, nil)
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = false
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            let path = outline
            NSColor.windowBackgroundColor.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.09 : 0.035).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.stroke()
            let side = min(22, bounds.height * 0.45, bounds.width * 0.45)
            symbol("plus", color: .labelColor, weight: .regular,
                   in: NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side))
        }
    }

    private final class CloseButton: OverviewButton {
        weak var tile: ThumbnailButton?

        override var focusOutline: (rect: NSRect, radius: CGFloat, opacity: CGFloat?) {
            (bounds.insetBy(dx: 1.5, dy: 1.5), 10, nil)
        }

        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            if result { DispatchQueue.main.async { [weak self] in self?.tile?.updateClose() } }
            return result
        }
        override func draw(_ dirtyRect: NSRect) {
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
            NSColor.controlBackgroundColor.withAlphaComponent(1).setFill()
            circle.fill()
            NSColor.separatorColor.setStroke()
            circle.stroke()
            symbol("xmark", color: .labelColor, weight: .semibold, in: bounds.insetBy(dx: 6.5, dy: 6.5))
        }
    }

    private final class ThumbnailButton: TileButton {
        var space: PanelSpacePreview
        weak var close: CloseButton?
        private var current = false
        private var hovered = false
        private let badge = NSImageView()
        private(set) var preparedPixels: CGImage?
        var transitioning = false {
            didSet {
                guard oldValue != transitioning else { return }
                updateClose()
                refreshFocusRing()
                needsDisplay = true
                needsLayout = true
            }
        }

        init(_ space: PanelSpacePreview) {
            self.space = space
            super.init(frame: .zero)
            identifier = .init("Edit.Panel.SpaceCard.\(space.id.uuidString)")
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            layerContentsPlacement = .scaleProportionallyToFit
            layer?.cornerRadius = 7
            layer?.masksToBounds = true
            badge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white, .controlAccentColor]))
            badge.imageScaling = .scaleProportionallyUpOrDown
            badge.setAccessibilityElement(false)
            addSubview(badge)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
        }
        required init?(coder: NSCoder) { nil }

        override var focusOutline: (rect: NSRect, radius: CGFloat, opacity: CGFloat?) {
            (transitioning ? .zero : bounds.insetBy(dx: 1.5, dy: 1.5), 5.5, 1)
        }

        func update(_ space: PanelSpacePreview, number: Int, current: Bool) {
            if space.snapshot !== self.space.snapshot || (space.snapshot == nil && space.layout != self.space.layout) {
                preparedPixels = nil
            }
            self.space = space
            self.current = current
            needsLayout = true
            let name = "Space \(number)"
            let description = space.layout.frameDescriptions.joined(separator: ", ")
            setAccessibilityLabel(current ? "\(name), current space" : name)
            setAccessibilityHelp(description)
            let closeAction = NSAccessibilityCustomAction(name: "Close Space") { [weak self] in
                guard let self, let close, close.isEnabled else { return false }
                overview?.deleteSpace(close)
                return true
            }
            setAccessibilityCustomActions(close?.isEnabled == true ? [closeAction] : [])
            toolTip = "\(name) — \(description)"
            updateClose()
            needsDisplay = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        override func mouseDown(with event: NSEvent) {
            guard let panel = overview?.panel else { super.mouseDown(with: event); return }
            overview?.showKeyboardFocus(false)
            panel.trackSpaceButton(self, down: event)
        }

        override func layout() {
            super.layout()
            badge.frame = NSRect(x: bounds.maxX - 20, y: bounds.maxY - 20, width: 16, height: 16)
            badge.isHidden = transitioning || !current || bounds.width <= 40 || bounds.height <= 22
        }

        override func mouseEntered(with event: NSEvent) { hovered = true; updateClose() }
        override func mouseExited(with event: NSEvent) { hovered = false; updateClose() }
        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            if result {
                close?.isHidden = transitioning || close?.isEnabled != true
                needsDisplay = true
            }
            return result
        }
        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            if result {
                needsDisplay = true
                DispatchQueue.main.async { [weak self] in self?.updateClose() }
            }
            return result
        }

        func updateClose() {
            close?.isHidden = transitioning || close?.isEnabled != true ||
                !(current || hovered || window?.firstResponder === self || window?.firstResponder === close)
        }

        override var wantsUpdateLayer: Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            preparedPixels = nil
            needsDisplay = true
        }

        override func updateLayer() {
            guard let layer, !bounds.isEmpty else { return }
            if transitioning {
                layer.contents = nil
                layer.borderWidth = 0
                layer.backgroundColor = nil
                return
            }
            layer.opacity = isHighlighted ? 0.78 : 1
            // Keep the pixels in Core Animation. Divider tracking only resizes the card;
            // a changed preview replaces its backing once, at the new aspect.
            if preparedPixels == nil {
                if let native = space.snapshot?.representations.first as? NSBitmapImageRep, let pixels = native.cgImage {
                    preparedPixels = pixels
                } else {
                    let illustration = space.snapshot ?? NSImage(size: bounds.size, flipped: true) { [layout = space.layout] rect in
                        layout.draw(in: rect)
                        return true
                    }
                    preparedPixels = illustration.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
            }
            PanelThumbnail.display(preparedPixels, in: layer, backingScale: window?.backingScaleFactor ?? 1)
            layer.borderWidth = PanelFrameBorder.width
            layer.borderColor = PanelFrameBorder.restingDividerColor.cgColor
        }
    }
}
