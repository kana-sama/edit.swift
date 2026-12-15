import AppKit

enum PanelFrameAction: Int {
    case splitRight, splitDown, close, expand

    var presentation: (title: String, symbol: String, identifier: String) {
        switch self {
        case .splitRight: ("Split Right", "rectangle.split.2x1", "Edit.Panel.FrameSplitRight")
        case .splitDown: ("Split Down", "rectangle.split.1x2", "Edit.Panel.FrameSplitDown")
        case .expand: ("Expand Frame", "arrow.up.left.and.arrow.down.right", "Edit.Panel.FrameExpand")
        case .close: ("Close Frame", "xmark", "Edit.Panel.FrameClose")
        }
    }

    @MainActor static func splitRow(right: NSMenuItem, down: NSMenuItem) -> NSMenuItem {
        let row = NSMenuItem(title: "Split Frame", action: nil, keyEquivalent: "")
        let palette = NSMenu(title: row.title)
        palette.presentationStyle = .palette
        for (item, action) in [(right, Self.splitRight), (down, Self.splitDown)] {
            item.image = NSImage(systemSymbolName: action.presentation.symbol, accessibilityDescription: item.title)
            item.toolTip = item.title
            palette.addItem(item)
        }
        row.submenu = palette
        return row
    }
}

@MainActor
final class PanelFrameHeader: NSView, PanelFocusRingHost, NSDraggingSource, NSMenuDelegate {
    weak var owner: PanelFrameView?
    var isFocused = false { didSet { updateFocusAppearance() } }
    var previewFocus: Bool? { didSet { updateFocusAppearance() } }
    private var focusHolds = 0 { didSet { updateFocusAppearance() } }
    private(set) var showsFocus = false

    func holdFocusAppearance() -> () -> Void {
        focusHolds += 1
        return { [weak self] in self?.focusHolds -= 1 }
    }

    // Keep the real controls and their keyboard ring in place during a slide.
    var presentingFocusImages = false {
        didSet {
            for control in subviews { control.alphaValue = presentingFocusImages ? 0 : 1 }
            needsDisplay = true
        }
    }

    // A second gesture can immediately follow a slide or an expansion.
    // Reuse the two endpoint drawings while the visible controls match.
    private struct Drawing: Equatable {
        let size: CGSize
        let scale: CGFloat
        let active: Bool
        let kind: PanelFrameKind
        let title: String
        let canExpand, expanded, pinned, pinEnabled, rerunEnabled: Bool
    }
    private var cachedDrawing: (key: Drawing, neutral: CGImage, focused: CGImage)?

    private var activeWindow: Bool {
        (window as? EditorDocumentWindow)?.showsPanelControlFocus ?? (window?.isKeyWindow == true)
    }

    func focusImages(in root: NSView) -> PanelHeaderFade.Images? {
        layoutSubtreeIfNeeded()
        // Leave the one-point top divider to the moving space's outline.
        let area = bounds.insetBy(dx: 0, dy: 2)
        let rect = root.convert(area, from: self)
        let key = Drawing(size: bounds.size, scale: window?.backingScaleFactor ?? 1, active: activeWindow,
                          kind: kind, title: title.stringValue, canExpand: canExpand, expanded: expanded,
                          pinned: commandPin.state == .on, pinEnabled: commandPin.isEnabled, rerunEnabled: rerun.isEnabled)
        let reusable = !hovered && !showsSplits && !title.isHidden
        if reusable, let cachedDrawing, cachedDrawing.key == key {
            return .init(rect: rect, neutral: cachedDrawing.neutral, focused: cachedDrawing.focused)
        }
        // Only a shallow chooser places a separate control over the header.
        let host = title.isHidden && kind == .empty ? root : self
        let region = host === self ? area : rect
        let previous = previewFocus
        defer { previewFocus = previous }
        func image(_ focused: Bool) -> CGImage? {
            previewFocus = focused
            guard !region.isEmpty, let bitmap = host.bitmapImageRepForCachingDisplay(in: region) else { return nil }
            host.cacheDisplay(in: region, to: bitmap)
            return bitmap.cgImage
        }
        guard let neutral = image(false), let focused = image(true) else { return nil }
        if reusable { cachedDrawing = (key, neutral, focused) }
        return .init(rect: rect, neutral: neutral, focused: focused)
    }

    private func updateFocusAppearance() {
        let focused = previewFocus ?? (isFocused || focusHolds > 0)
        guard focused != showsFocus else { return }
        showsFocus = focused
        updateAppearance()
    }

    private func updateAppearance() {
        let filled = showsFocus && (kind == .preview || kind == .terminal)
        options.image = NSImage(systemSymbolName: kind.symbolName + (filled ? ".fill" : ""), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        options.contentTintColor = showsFocus ? .controlAccentColor : .secondaryLabelColor
        title.textColor = showsFocus ? .labelColor : .labelColor.withAlphaComponent(0.7)
        close.needsDisplay = true
        expand.needsDisplay = true
        needsDisplay = true
    }

    private let title = NSTextField(labelWithString: "")
    private let options = TypeButton()
    private let close = Light()
    private let expand = Light()
    private let splitRight = NSButton()
    private let splitDown = NSButton()
    private let chooseGame = NSButton()
    private let rerun = NSButton()
    let commandPin = NSButton()
    private static let commandPinTitle = "Restart Running Command on Reopen"
    private let focusRing = PanelFocusRing()
    private var hovered = false
    private var overLights = false
    private(set) var expanded = false
    var canExpand: Bool { expand.isEnabled }

    func setExpansion(available: Bool, expanded: Bool) {
        guard self.expanded != expanded || expand.isEnabled != (available || expanded) else { return }
        self.expanded = expanded
        expand.isEnabled = available || expanded
        let name = expanded ? "Return Frame to Previous Space" : PanelFrameAction.expand.presentation.title
        expand.toolTip = name
        expand.setAccessibilityLabel(name)
        expand.needsDisplay = true
    }

    private var kind: PanelFrameKind = .empty
    private var down: NSEvent?
    private weak var dragOrigin: TerminalPanel?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Panel.FrameHeader")
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = .secondaryLabelColor
        title.setAccessibilityElement(false)
        addSubview(title)
        for (action, button) in [(PanelFrameAction.close, close), (.expand, expand), (.splitRight, splitRight), (.splitDown, splitDown)] {
            let item = action.presentation
            configure(button, title: item.title, symbol: item.symbol, identifier: item.identifier, action: #selector(performAction(_:)))
            button.tag = action.rawValue
        }
        configure(options, title: "Frame Actions", symbol: kind.symbolName, identifier: "Edit.Panel.FrameMenu", action: #selector(showMenu))
        options.menu = NSMenu()
        options.menu?.delegate = self
        configure(chooseGame, title: "Choose Playdate Game…", symbol: "folder", identifier: "Edit.Playdate.ChooseGame", action: #selector(browseGame))
        chooseGame.isHidden = true
        configure(rerun, title: "Rerun Last Test", symbol: "arrow.clockwise", identifier: "Edit.Tests.Rerun", action: #selector(rerunLast))
        rerun.isHidden = true
        rerun.isEnabled = false
        configure(commandPin, title: Self.commandPinTitle, symbol: "pin",
                  identifier: "Edit.Terminal.CommandPin", action: #selector(toggleCommandRestoration))
        commandPin.setButtonType(.toggle)
        commandPin.alternateImage = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: [.controlAccentColor])))
        commandPin.isHidden = true
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, title: String, symbol: String, identifier: String, action: Selector) {
        button.identifier = .init(identifier)
        button.title = ""
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        button.contentTintColor = .secondaryLabelColor
        button.imagePosition = .imageOnly
        button.controlSize = .small
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
        addSubview(button)
    }

    func update(kind: PanelFrameKind, title: String, fullPath: String?) {
        if self.kind != kind {
            self.kind = kind
            for button in [chooseGame, rerun, commandPin] { button.isHidden = button !== special }
            self.title.lineBreakMode = kind == .preview ? .byTruncatingMiddle : .byTruncatingTail
            updateAppearance()
            needsLayout = true
        }
        if self.title.stringValue != title { self.title.stringValue = title }
        toolTip = "\(fullPath ?? title) — Drag to move frame"
    }

    private var special: NSButton? {
        switch kind {
        case .terminal: commandPin
        case .tests: rerun
        case .preview: chooseGame
        default: nil
        }
    }

    var specialMenuItem: NSMenuItem? {
        guard let button = special, let label = button.accessibilityLabel() else { return nil }
        let item = NSMenuItem(title: button === chooseGame ? "Choose Game…" : label,
                              action: button.isEnabled ? button.action : nil, keyEquivalent: "")
        item.target = button.target
        item.image = button.image
        item.isEnabled = button.isEnabled
        if button === commandPin { item.state = button.state }
        return item
    }

    private var compact: Bool { bounds.width < 110 }
    private var showsSplits: Bool {
        (hovered || window?.firstResponder === splitRight || window?.firstResponder === splitDown) && bounds.width >= 218
    }
    private var actionsStart: CGFloat {
        bounds.width - (compact ? 0 : 6) - (special == nil ? 0 : compact ? 24 : 26)
    }

    var chooserArea: NSRect {
        let start: CGFloat = compact ? 48 : 79
        return NSRect(x: start, y: 0, width: max(0, actionsStart - start - (bounds.width >= 218 ? 52 : 0)), height: bounds.height)
    }

    func setTitleHidden(_ hidden: Bool) {
        title.isHidden = hidden || compact
    }

    func setCommandPin(pinned: Bool, available: Bool) {
        commandPin.state = pinned ? .on : .off
        guard commandPin.isEnabled != (pinned || available) else { return }
        commandPin.isEnabled = pinned || available
        commandPin.toolTip = commandPin.isEnabled ? Self.commandPinTitle
            : "Requires prompt and command reports from the login shell"
    }

    func setRerunEnabled(_ enabled: Bool, main: Bool = false) {
        let title = main ? "Rerun Main" : "Rerun Last Test"
        rerun.toolTip = title
        rerun.setAccessibilityLabel(title)
        rerun.isEnabled = enabled
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let step: CGFloat = compact ? 24 : 26
        let start = actionsStart
        let splits = showsSplits
        let iconX: CGFloat = compact ? 24 : 52
        options.frame = NSRect(x: iconX, y: 0, width: step, height: height)
        let titleEnd = start - (splits ? 52 : 0)
        title.frame = NSRect(x: options.frame.maxX + 1, y: floor((height - 17) / 2),
                             width: max(0, titleEnd - options.frame.maxX - 4), height: 17)
        close.frame = NSRect(x: compact ? 0 : 9.5, y: 0, width: compact ? 24 : 20, height: height)
        expand.frame = NSRect(x: close.frame.maxX, y: 0, width: 20, height: height)
        for (button, hide) in [(expand, compact), (splitRight, !splits), (splitDown, !splits)] {
            if hide, window?.firstResponder === button { window?.makeFirstResponder(options) }
            button.isHidden = hide
        }
        splitRight.frame = NSRect(x: start - 52, y: 0, width: 26, height: height)
        splitDown.frame = NSRect(x: start - 26, y: 0, width: 26, height: height)
        special?.frame = NSRect(x: start, y: 0, width: step, height: height)
        refreshFocusRing()
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) { updateHover(nil) }

    private func updateHover(_ event: NSEvent?) {
        if hovered != (event != nil) {
            hovered = event != nil
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        let point = event.map { convert($0.locationInWindow, from: nil) }
        let inside = point.map { close.frame.contains($0) || (!expand.isHidden && expand.frame.contains($0)) } ?? false
        if overLights != inside {
            overLights = inside
            close.needsDisplay = true
            expand.needsDisplay = true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { updateHover(nil) }
        refreshFocusRing()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedDrawing = nil
        refreshFocusRing()
    }

    func refreshFocusRing() {
        close.needsDisplay = true
        expand.needsDisplay = true
        if splitRight.isHidden == showsSplits { needsLayout = true }
        let button = PanelFocusRing.focusedView(in: window) as? NSButton
        let rect = button?.superview === self ? button?.frame.insetBy(dx: 2, dy: 2) : nil
        focusRing.update(in: self, rect: rect, radius: 5)
    }

#if EDIT_AGENT_CHECKS
    var focusRingForCheck: CAShapeLayer? { focusRing.visibleLayerForCheck }
#endif

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === title ? self : hit
    }

    @objc private func performAction(_ sender: NSButton) {
        guard let action = PanelFrameAction(rawValue: sender.tag) else { return }
        owner?.onAction?(action)
    }

    @objc private func browseGame() { (owner?.body as? PlaydatePreviewView)?.chooseGame() }

    @objc private func rerunLast() { (owner?.body as? TerminalPane)?.rerunLast() }

    @objc private func toggleCommandRestoration() { (owner?.body as? TerminalPane)?.toggleCommandRestoration() }

    override func draw(_ dirtyRect: NSRect) {
        guard !presentingFocusImages else { return }
        if showsFocus {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            NSColor.controlAccentColor.withAlphaComponent(dark ? 0.19 : 0.14).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 3), xRadius: 8, yRadius: 8).fill()
        }
        if !splitDown.isHidden, special != nil {
            NSColor.separatorColor.setFill()
            NSRect(x: actionsStart, y: bounds.midY - 6, width: 1 / (window?.backingScaleFactor ?? 1), height: 12).fill()
        }
    }

    @objc private func showMenu() {
        options.menu?.popUp(positioning: nil, at: .zero, in: options)
    }

    override func menu(for event: NSEvent) -> NSMenu? { options.menu }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        owner?.onMenu?(menu)
    }

    // Keep the type symbol keyboard-accessible and let a drag start anywhere on it.
    private final class TypeButton: NSButton {
        override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
        override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
        override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }
    }

    private final class Light: NSButton {
        override func draw(_ dirtyRect: NSRect) {
            guard let header = superview as? PanelFrameHeader else { return }
            let isClose = self === header.close
            let colored = isEnabled && header.showsFocus && header.activeWindow
            let tint: NSColor = colored ? (isClose ? .systemRed : .systemGreen) : .labelColor
            let hover = header.overLights && isEnabled
            let circle = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 6.25, y: bounds.midY - 6.25, width: 12.5, height: 12.5))
            tint.withAlphaComponent(colored ? 1 : hover ? 0.32 : 0.19).setFill()
            circle.fill()
            NSColor.black.withAlphaComponent(isHighlighted ? 0.26 : 0.12).setStroke()
            circle.lineWidth = 0.5
            circle.stroke()
            if isHighlighted {
                NSColor.black.withAlphaComponent(0.18).setFill()
                circle.fill()
            }
            guard hover else { return }
            let path = NSBezierPath()
            for sign: CGFloat in [-1, 1] {
                let x = bounds.midX, y = bounds.midY
                if isClose {
                    path.move(to: NSPoint(x: x - 2.6, y: y - 2.6 * sign))
                    path.line(to: NSPoint(x: x + 2.6, y: y + 2.6 * sign))
                } else {
                    let a = (header.expanded ? 0.5 : 3) * sign
                    let b = (header.expanded ? 4 : -1) * sign
                    path.move(to: NSPoint(x: x + a, y: y - a))
                    path.line(to: NSPoint(x: x + b, y: y - a))
                    path.line(to: NSPoint(x: x + a, y: y - b))
                    path.close()
                }
            }
            (colored ? NSColor.black.withAlphaComponent(0.62) : .labelColor).set()
            path.lineWidth = 1.2
            path.lineCapStyle = .round
            if isClose { path.stroke() } else { path.fill() }
        }
    }

    override func mouseDown(with event: NSEvent) {
        down = event
    }

    override func mouseUp(with event: NSEvent) {
        guard let down else { return }
        self.down = nil
        if options.frame.contains(convert(down.locationInWindow, from: nil)) {
            if options.frame.contains(convert(event.locationInWindow, from: nil)) { showMenu() }
        } else {
            owner?.onFocus?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let owner, let panel = owner.panel, window != nil,
              hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y) > 3,
              let image = PanelThumbnail.capture(owner, maxSize: NSSize(width: 224, height: 144),
                                                 background: .windowBackgroundColor) else { return }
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
