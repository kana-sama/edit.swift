import AppKit
import CoreImage.CIFilterBuiltins

/// A single, stationary title row. The editor safe area changes on each native
/// split frame, including while a full-width panel is moving offscreen.
@MainActor
final class DocumentHeaderRow: NSView {
    // Match the compact toolbar tint independently of the containing split's vibrancy.
    static let secondaryTint = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return .white.withAlphaComponent(127.0 / 255)
        }
        return .black.withAlphaComponent(127.0 / 255)
    }
    static let inactiveMetadata = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .white.withAlphaComponent(0.25) : .black.withAlphaComponent(0.28)
    }
    private static let height: CGFloat = 40
    private var rowHeight: NSLayoutConstraint?
    private var titleStart: NSLayoutConstraint?
    private var statusEnd: NSLayoutConstraint?
    private var accessoryEnd: NSLayoutConstraint?

    #if EDIT_AGENT_CHECKS
    var cameraGapForCheck: ClosedRange<CGFloat>?
    #endif

    var cameraGap: ClosedRange<CGFloat>? {
        #if EDIT_AGENT_CHECKS
        if let cameraGapForCheck { return cameraGapForCheck }
        #endif
        guard let window = window as? EditorDocumentWindow, window.usesCameraBand,
              let screen = window.screen, let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        return floor(left.maxX - window.frame.minX - 8)...ceil(right.minX - window.frame.minX + 8)
    }

    func avoidCamera(titleShift: CGFloat, statusShift: CGFloat, actionGap: CGFloat = 8, statusGap: CGFloat = 5) {
        if accessories.spacing != actionGap { accessories.spacing = actionGap }
        if let accessoryEnd, accessoryEnd.constant != -statusGap { accessoryEnd.constant = -statusGap }
        guard let titleStart, let statusEnd else { return }
        if titleStart.constant != 4 + titleShift { titleStart.constant = 4 + titleShift }
        if statusEnd.constant != -8 - statusShift { statusEnd.constant = -8 - statusShift }
    }

    let glass = DocumentHeaderMaterial()
    private weak var scrollView: NSScrollView?
    private weak var observedClip: NSClipView?
    private let center = NSView()
    private weak var leftTitle: NSView?
    private let rule = DocumentHeaderRule()
    private let accessories = NSStackView()
    private var hasScrolled = false
    private var hovered = false
    private var rowTop: NSLayoutConstraint?
    private var hasTabs = false
    private var reserved: CGFloat = 80

    func setTabs(_ present: Bool, overlay: Bool) {
        let offset = present && !overlay ? Self.height : 0
        guard let rowTop, present != hasTabs || rowTop.constant != offset else { return }
        hasTabs = present
        rowTop.constant = offset
        reserveControls(reserved)
    }

    private var firstSlot: NSLayoutConstraint?
    private weak var split: NSSplitViewController?
    private(set) var controlsWidth: CGFloat = 80

    func install(in split: NSSplitViewController, left: PanelToolbarControls, right: PanelToolbarControls,
                 file: NSStackView, status: NSButton) {
        self.split = split
        leftTitle = left.content
        let container = split.view
        let editor = split.splitViewItems[1].viewController.view.safeAreaLayoutGuide
        container.addSubview(self, positioned: .above, relativeTo: nil)
        // The window's contentLayoutRect includes the row when the system frame is hidden.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect],
                                       owner: container.window, userInfo: nil))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        translatesAutoresizingMaskIntoConstraints = false
        let document = split.splitViewItems[1].viewController.view
        document.addSubview(glass)
        glass.translatesAutoresizingMaskIntoConstraints = false
        // The background filter must share the scroll view's parent. A
        // separate clipping container isolates the filter from the document.
        glass.identifier = .init("Edit.Document.Glass")
        glass.install()
        rule.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rule)
        rule.wantsLayer = true
        glass.alphaValue = 0
        rule.alphaValue = 0
        center.clipsToBounds = true
        center.translatesAutoresizingMaskIntoConstraints = false
        addSubview(center)
        accessories.alignment = .centerY
        accessories.spacing = 8
        for view in [left, right, file, accessories, status] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            if view === left || view === right { addSubview(view) }
            else { center.addSubview(view) }
        }

        // At the last few points of a collapse, the moving slots stop at
        // the fixed toggle buttons. Only the text inside the slot is clipped.
        func tracking(_ constraint: NSLayoutConstraint) -> NSLayoutConstraint {
            constraint.priority = .init(950)
            return constraint
        }
        let first = left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 85)
        firstSlot = first
        let rowTop = topAnchor.constraint(equalTo: container.topAnchor)
        self.rowTop = rowTop
        let rowHeight = heightAnchor.constraint(equalToConstant: Self.height)
        let titleStart = tracking(file.leadingAnchor.constraint(equalTo: editor.leadingAnchor, constant: 4))
        let statusEnd = tracking(status.trailingAnchor.constraint(equalTo: editor.trailingAnchor, constant: -8))
        let accessoryEnd = accessories.trailingAnchor.constraint(equalTo: status.leadingAnchor, constant: -5)
        self.rowHeight = rowHeight
        self.titleStart = titleStart
        self.statusEnd = statusEnd
        self.accessoryEnd = accessoryEnd
        NSLayoutConstraint.activate([
            rowTop,
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rowHeight,
            glass.topAnchor.constraint(equalTo: container.topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            center.topAnchor.constraint(equalTo: topAnchor),
            center.bottomAnchor.constraint(equalTo: bottomAnchor),
            center.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
            center.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            rule.topAnchor.constraint(equalTo: glass.bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            first, left.centerYAnchor.constraint(equalTo: centerYAnchor),
            tracking(left.trailingAnchor.constraint(equalTo: editor.leadingAnchor, constant: -4)),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            tracking(right.leadingAnchor.constraint(equalTo: editor.trailingAnchor, constant: 5)),
            file.centerYAnchor.constraint(equalTo: centerYAnchor),
            file.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor),
            titleStart,
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.widthAnchor.constraint(equalToConstant: HeaderIconButton.buttonSize.width),
            status.heightAnchor.constraint(equalToConstant: HeaderIconButton.buttonSize.height),
            status.trailingAnchor.constraint(lessThanOrEqualTo: right.trailingAnchor, constant: -41),
            statusEnd,
            accessoryEnd,
            accessories.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateWindowGeometry()
    }

    func follow(_ scroll: NSScrollView?, isScrolled: Bool = false) {
        scrollView = scroll
        // Expanding or closing an inline diff replaces the clip within the same scroll view.
        if observedClip !== scroll?.contentView {
            if let old = observedClip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old)
            }
            observedClip = scroll?.contentView
            if let clip = observedClip {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                                       name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        if scroll == nil { setScrolled(isScrolled) }
        else { scrolled() }
    }

    @objc private func scrolled() {
        setScrolled((scrollView?.visibleContentOrigin.y ?? 0) > 0)
    }

    func setScrolled(_ scrolled: Bool) {
        guard hasScrolled != scrolled else { return }
        hasScrolled = scrolled
        updateBackground()
    }

    func updateHover(at location: NSPoint?) {
        let inside = location.map { center.bounds.contains(center.convert($0, from: nil)) } ?? false
        guard hovered != inside else { return }
        hovered = inside
        updateBackground()
    }

    private func updateBackground() {
        let alpha: CGFloat = hasScrolled || hovered ? 1 : 0
        guard glass.alphaValue != alpha else { return }
        let animate = window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? 0.16 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glass.animator().alphaValue = alpha
            rule.animator().alphaValue = alpha
        }
    }

    func updateWindowGeometry() {
        guard let window, let split, let rowTop, let rowHeight else { return }
        let name: NSAppearance.Name = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .vibrantDark : .vibrantLight
        if leftTitle?.appearance?.name != name { leftTitle?.appearance = NSAppearance(named: name) }
        let band = (window as? EditorDocumentWindow)?.cameraBandHeight
        let full = band != nil || window.styleMask.contains(.fullScreen) || !window.styleMask.contains(.titled)
        let height = max(30, band ?? Self.height)
        // Reserve enough usable width for the file and pinned controls even
        // when the camera is entirely inside the editor pane.
        let minWidth = cameraGap.map { $0.upperBound - $0.lowerBound + 208 } ?? DocumentWindow.minimumEditorWidth
        let editor = split.splitViewItems[1]
        if editor.minimumThickness != minWidth { editor.minimumThickness = minWidth }
        if rowHeight.constant != height { rowHeight.constant = height }
        // The compact window frame already contributes 40pt. Reserve the
        // remainder when AppKit moves the system controls above the content.
        for item in split.splitViewItems {
            let pane = item.viewController.view
            // AppKit can reserve extra space at the top of the sidebar alone.
            let base = max(0, pane.safeAreaInsets.top - pane.additionalSafeAreaInsets.top)
            let top = full || hasTabs ? max(0, height + rowTop.constant - base) : 0
            if pane.additionalSafeAreaInsets.top != top { pane.additionalSafeAreaInsets.top = top }
        }
    }

    func reserveControls(_ width: CGFloat) {
        reserved = width
        controlsWidth = hasTabs ? 0 : width
        let start = max(6, controlsWidth + 5)
        if firstSlot?.constant != start { firstSlot?.constant = start }
    }

    func setAccessories(_ views: [NSView]) {
        guard accessories.arrangedSubviews != views else { return }
        for old in accessories.arrangedSubviews { old.removeFromSuperview() }
        for view in views { accessories.addArrangedSubview(view) }
    }

    override func mouseEntered(with event: NSEvent) { trackPointer() }
    override func mouseMoved(with event: NSEvent) { trackPointer() }
    override func mouseExited(with event: NSEvent) { updateHover(at: nil) }

    private func trackPointer() {
        guard let window else { return }
        _ = (NSApp as? EditApplication)?.updatePointerCursor(in: window)
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        if event.clickCount == 2 { window.performZoom(nil) }
        else { window.performDrag(with: event) }
    }
}

/// Core Animation filters the live document behind this view. Only the tint
/// is drawn here, so the header controls above it remain sharp.
@MainActor
final class DocumentHeaderMaterial: NSView {
    func install() {
        wantsLayer = true
        clipsToBounds = true
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateTransparency),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateTransparency()
    }

    @objc private func updateTransparency() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            backgroundFilters = []
        } else {
            let blur = CIFilter.gaussianBlur()
            blur.radius = 4
            backgroundFilters = [blur]
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let tint = dark ? NSColor(srgbRed: 40 / 255, green: 40 / 255, blue: 40 / 255, alpha: 1) : .white
        tint.withAlphaComponent(backgroundFilters.isEmpty ? 1 : 0.8).setFill()
        bounds.fill()
    }
}

@MainActor
private final class DocumentHeaderRule: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1 / (window?.backingScaleFactor ?? 1)) }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateIntrinsicContentSize()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor.white : .black).withAlphaComponent(0.07).setFill()
        bounds.fill()
    }
}
