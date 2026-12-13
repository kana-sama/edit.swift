import AppKit

enum PanelFrameAction: Int, CaseIterable {
    // The raw value is the number of free button slots needed to show this action.
    case splitRight = 2, splitDown = 3, close = 1

    var presentation: (title: String, symbol: String, identifier: String) {
        switch self {
        case .splitRight: ("Split Right", "rectangle.split.2x1", "Edit.Panel.FrameSplitRight")
        case .splitDown: ("Split Down", "rectangle.split.1x2", "Edit.Panel.FrameSplitDown")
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

    private func updateFocusAppearance() {
        let focused = previewFocus ?? (isFocused || focusHolds > 0)
        guard focused != showsFocus else { return }
        showsFocus = focused
        let color: NSColor = showsFocus ? .labelColor : .secondaryLabelColor
        icon.contentTintColor = color
        title.textColor = color
        needsDisplay = true
    }

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let options = NSButton()
    private let chooseGame = NSButton()
    private let rerun = NSButton()
    let commandPin = NSButton()
    private static let commandPinTitle = "Restart Running Command on Reopen"
    private let buttons = PanelFrameAction.allCases.map { (action: $0, button: NSButton()) }
    private let focusRing = PanelFocusRing()
    private static let buttonWidth: CGFloat = 24
    private static let trailingInset: CGFloat = 2
    private var kind: PanelFrameKind = .empty
    private var down: NSEvent?
    private weak var dragOrigin: TerminalPanel?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Panel.FrameHeader")
        wantsLayer = true
        icon.imageScaling = .scaleNone
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        addSubview(icon)
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = .secondaryLabelColor
        title.setAccessibilityElement(false)
        addSubview(title)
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
        for (action, button) in buttons {
            let item = action.presentation
            configure(button, title: item.title, symbol: item.symbol, identifier: item.identifier, action: #selector(performAction(_:)))
            button.tag = action.rawValue
        }
        configure(options, title: "Frame Actions", symbol: "ellipsis.circle", identifier: "Edit.Panel.FrameMenu", action: #selector(showMenu))
        options.menu = NSMenu()
        options.menu?.delegate = self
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
        if self.kind != kind || icon.image == nil {
            self.kind = kind
            appearance = kind == .preview ? NSAppearance(named: .aqua) : nil
            self.title.lineBreakMode = kind == .preview ? .byTruncatingMiddle : .byTruncatingTail
            icon.image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            needsDisplay = true
            needsLayout = true
        }
        if self.title.stringValue != title { self.title.stringValue = title }
        toolTip = "\(fullPath ?? title) — Drag to move frame"
    }

    func setTitleHidden(_ hidden: Bool) {
        icon.isHidden = hidden
        title.isHidden = hidden || bounds.width < 86
    }

    var showsGameButton: Bool { kind == .preview && bounds.width >= Self.trailingInset + 2 * Self.buttonWidth }

    private var fixedButtonsWidth: CGFloat {
        Self.buttonWidth * (showsGameButton || kind == .tests || kind == .terminal ? 2 : 1)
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

    private var availableSlots: Int {
        // Reserve the leading part for the type, title and drag target. In a shallow
        // empty frame the same space holds the content chooser.
        let space = max(0, bounds.width - Self.trailingInset - fixedButtonsWidth - 88)
        return Int(min(CGFloat(buttons.count), space / Self.buttonWidth))
    }

    var leadingWidth: CGFloat {
        max(0, bounds.width - Self.trailingInset - fixedButtonsWidth - Self.buttonWidth * CGFloat(availableSlots))
    }

    override func layout() {
        super.layout()
        defer { refreshFocusRing() }
        let slots = availableSlots
        var x = leadingWidth
        chooseGame.isHidden = !showsGameButton
        rerun.isHidden = kind != .tests
        commandPin.isHidden = kind != .terminal
        for button in [chooseGame, rerun, commandPin] where !button.isHidden {
            button.frame = NSRect(x: x, y: 0, width: Self.buttonWidth, height: bounds.height)
            x += Self.buttonWidth
        }
        for (action, button) in buttons {
            let hidden = action.rawValue > slots
            if button.isHidden != hidden {
                if hidden, window?.firstResponder === button { window?.makeFirstResponder(options) }
                button.isHidden = hidden
            }
            if !hidden {
                button.frame = NSRect(x: x, y: 0, width: Self.buttonWidth, height: bounds.height)
                x += Self.buttonWidth
            }
        }
        options.frame = NSRect(x: x, y: 0, width: min(Self.buttonWidth, bounds.width), height: bounds.height)
        // Draw the unscaled symbol on the same optical center as the native button glyphs.
        icon.frame = NSRect(x: 3, y: 0.5, width: min(22, max(0, leadingWidth - 3)), height: bounds.height)
        title.frame = NSRect(x: 24, y: floor((bounds.height - 16) / 2), width: max(0, leadingWidth - 26), height: 16)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshFocusRing()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFocusRing()
    }

    func refreshFocusRing() {
        let button = PanelFocusRing.focusedView(in: window) as? NSButton
        let rect = button?.superview === self ? button?.frame.insetBy(dx: 2, dy: 2) : nil
        focusRing.update(in: self, rect: rect, radius: 5)
    }

#if EDIT_AGENT_CHECKS
    var focusRingForCheck: CAShapeLayer? { focusRing.visibleLayerForCheck }
#endif

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === title || hit === icon ? self : hit
    }

    @objc private func performAction(_ sender: NSButton) {
        guard let action = PanelFrameAction(rawValue: sender.tag) else { return }
        owner?.onAction?(action)
    }

    @objc private func browseGame() { (owner?.body as? PlaydatePreviewView)?.chooseGame() }

    @objc private func rerunLast() { (owner?.body as? TerminalPane)?.rerunLast() }

    @objc private func toggleCommandRestoration() { (owner?.body as? TerminalPane)?.toggleCommandRestoration() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(showsFocus ? 0.17 : 0.035).setFill()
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
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let visible = menu === options.menu ? Set(buttons.compactMap { $0.button.isHidden ? nil : $0.action }) : []
        owner?.onMenu?(menu, visible)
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
