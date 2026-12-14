import AppKit

@MainActor
final class JJConflictPanel: NSView {
    struct Presentation: Equatable {
        enum Format { case segments, menu, icon, hidden }
        let format: Format
        let dim: String?

        static let segments = Self(format: .segments, dim: "Dim resolved")
        static let menu = Self(format: .menu, dim: "Dim")
        static let compactMenu = Self(format: .icon, dim: "")
        static let withoutDim = Self(format: .icon, dim: nil)
        static let navigationOnly = Self(format: .hidden, dim: nil)

        var includesDim: Bool { dim != nil }
        var dimTitle: String { dim ?? "" }

        // Prefer two readable labels, then expand whichever control has room.
        static let expanded: [Self] = [
            .segments, Self(format: .segments, dim: "Dim"),
            Self(format: .menu, dim: "Dim resolved"), .menu,
            Self(format: .segments, dim: ""), Self(format: .menu, dim: ""),
            Self(format: .icon, dim: "Dim resolved"), Self(format: .icon, dim: "Dim"),
        ]
    }

    private static let spacing: CGFloat = 4
    private static let height = ModeSelector.height
    private static let controlFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let dimSlideDuration: TimeInterval = 0.160
    private static let dimSlideKey = "dimSlide"

    let navigation = JJChangeNavigation()
    var onChangeStyle: ((JJConflict.Style) -> Void)?
    var onShowPendingChanges: ((Bool) -> Void)?
    var onPreferredSizeChange: (() -> Void)?
    private(set) var presentation: Presentation = .segments
    struct Gaps: Equatable {
        var afterNavigation: CGFloat = 0
        var beforeFormat: CGFloat = 0
    }
    private var gaps = Gaps()

    func present(_ mode: Presentation, gaps: Gaps = Gaps()) {
        guard mode != presentation || gaps != self.gaps else { return }
        self.gaps = gaps
        if mode != presentation {
            presentation = mode
            updatePresentation()
        } else {
            if gaps.afterNavigation > 0 { navigation.layer?.removeAnimation(forKey: Self.dimSlideKey) }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    private let format = ModeSelector(["Diff", "Snapshot"])
    private let formatMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    private let formatDisplay = NSMenuItem(title: "Format", action: nil, keyEquivalent: "")
    private let dimClip = NSView()
    private let pending = NSButton()
    private let pendingCell = ConflictDimmingCell()
    private var selectedFormat: JJConflict.Style?
    private var hasConflicts = false
    private var showsDim = false
    private var closingDim = false
    private var dimTransition: Task<Void, Never>?
    private var current = false

    init() {
        super.init(frame: .zero)
        identifier = .init("JujutsuConflictPanel")
        translatesAutoresizingMaskIntoConstraints = false
        format.identifier = .init("JujutsuConflictFormat")
        format.setAccessibilityLabel("Conflict format")
        format.onSelect = { [weak self] in self?.changeStyle(at: $0) }
        formatMenu.identifier = .init("JujutsuConflictFormatMenu")
        formatMenu.controlSize = .small
        formatMenu.borderShape = .roundedRectangle
        formatMenu.font = Self.controlFont
        formatMenu.usesItemFromMenu = false
        formatMenu.addItems(withTitles: ["Diff", "Snapshot"])
        (formatMenu.cell as? NSPopUpButtonCell)?.menuItem = formatDisplay
        formatMenu.setAccessibilityLabel("Conflict format")
        formatMenu.target = self
        formatMenu.action = #selector(changeStyleFromMenu)

        dimClip.clipsToBounds = true
        dimClip.wantsLayer = true
        dimClip.layer?.masksToBounds = true
        pending.identifier = .init("JujutsuPendingChanges")
        pending.cell = pendingCell
        pending.setButtonType(.pushOnPushOff)
        pending.isBordered = false
        pending.controlSize = .small
        pending.font = Self.controlFont
        pending.image = Self.symbol("circle.lefthalf.filled")
        pending.setAccessibilityLabel("Dim resolved diff fragments")
        pending.target = self
        pending.action = #selector(changePending)
        pending.wantsLayer = true
        dimClip.addSubview(pending)

        for control in [dimClip, navigation, format, formatMenu] { addSubview(control) }
        pending.setAccessibilityElement(false)
        updatePresentation()
        suspend()
    }

    required init?(coder: NSCoder) { fatalError("Conflict panels are created in code.") }

    deinit { dimTransition?.cancel() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width(for: presentation) + gaps.afterNavigation + gaps.beforeFormat, height: Self.height)
    }

    private func reservesDim(_ mode: Presentation) -> Bool {
        mode.includesDim && (showsDim || closingDim)
    }

    func width(for presentation: Presentation) -> CGFloat {
        navigation.intrinsicContentSize.width
            + (hasConflicts && presentation != .navigationOnly ? Self.spacing + formatWidth(for: presentation) : 0)
            + (reservesDim(presentation) ? dimTravel(for: presentation) : 0)
    }

    // Keep the existing views and hit targets, inserting the camera's
    // unused space only between the two controls on opposite sides.
    func placement(for mode: Presentation, endingAt end: CGFloat,
                   fromRight: (CGFloat, CGFloat) -> CGFloat) -> (start: CGFloat, end: CGFloat, gaps: Gaps) {
        let nav = navigation.intrinsicContentSize.width
        guard hasConflicts, mode != .navigationOnly else {
            let x = fromRight(end, nav)
            return (x, x + nav, Gaps())
        }
        var gaps = Gaps()
        let format = formatWidth(for: mode)
        let formatX = fromRight(end, format)
        var edge = formatX - Self.spacing
        if reservesDim(mode) {
            let dim = dimWidth(for: mode)
            let dimX = fromRight(edge, dim)
            gaps.beforeFormat = edge - dimX - dim
            edge = dimX - Self.spacing
        }
        let navX = fromRight(edge, nav)
        gaps.afterNavigation = edge - navX - nav
        return (navX, formatX + format, gaps)
    }

    override func layout() {
        super.layout()
        let y = (bounds.height - Self.height) / 2
        let navWidth = navigation.intrinsicContentSize.width
        let dimSpace = reservesDim(presentation) ? dimTravel(for: presentation) : 0
        let slide = closingDim && gaps.afterNavigation == 0 ? dimSpace : 0
        navigation.frame = NSRect(x: slide, y: y, width: navWidth, height: Self.height)
        let x = navWidth + Self.spacing + gaps.afterNavigation
        dimClip.frame = NSRect(x: x, y: y, width: dimSpace, height: Self.height)
        pending.frame = NSRect(x: showsDim ? 0 : dimSpace, y: 0, width: dimWidth(for: presentation), height: Self.height)
        let formatControl: NSControl = presentation.format == .segments ? format : formatMenu
        formatControl.frame = NSRect(x: x + dimSpace + gaps.beforeFormat, y: y, width: formatWidth(for: presentation), height: Self.height)
    }

    private func dimWidth(for presentation: Presentation) -> CGFloat {
        ceil(pendingCell.width(for: presentation.dimTitle))
    }

    private func dimTravel(for presentation: Presentation) -> CGFloat {
        dimWidth(for: presentation) + Self.spacing
    }

    private func formatWidth(for presentation: Presentation) -> CGFloat {
        switch presentation.format {
        case .segments: ceil(format.intrinsicContentSize.width)
        case .menu: ceil(("Snapshot" as NSString).size(withAttributes: [.font: Self.controlFont]).width) + 30
        case .icon: 42
        case .hidden: 0
        }
    }

    private static func symbol(_ name: String, size: CGFloat = 11) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
    }

    private func updatePresentation() {
        // The compact control can have a different travel distance during live resizing.
        navigation.layer?.removeAnimation(forKey: Self.dimSlideKey)
        pending.layer?.removeAnimation(forKey: Self.dimSlideKey)
        format.isHidden = !hasConflicts || presentation.format != .segments
        formatMenu.isHidden = !hasConflicts || presentation.format == .segments || presentation == .navigationOnly
        formatMenu.imagePosition = presentation.format == .icon ? .imageOnly : .noImage
        pending.isHidden = !reservesDim(presentation)
        pending.title = presentation.dimTitle
        pending.imagePosition = presentation.dimTitle.isEmpty ? .imageOnly : .imageLeading
        updateFormatSelection()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func updateFormatSelection() {
        format.setSelection(selectedFormat?.rawValue ?? -1)
        formatMenu.select(selectedFormat.flatMap { formatMenu.item(at: $0.rawValue) })
        let title = formatMenu.titleOfSelectedItem ?? "Format"
        formatDisplay.title = title
        let symbol = switch selectedFormat {
        case .diff: "plusminus"
        case .snapshot: "doc.text"
        default: "arrow.left.arrow.right"
        }
        formatDisplay.image = presentation.format == .icon ? Self.symbol(symbol) : nil
        formatMenu.setAccessibilityValue(title)
        formatMenu.needsDisplay = true
    }

    func update(_ conflicts: [JJConflict], selected index: Int?, mode: JJNavigationMode, canSwitch: Bool,
                position: HeaderNavigationPosition, available: Bool, conflictCurrent: Bool,
                hasDraft: Bool, pendingChanges: Bool, canShowPending: Bool) {
        let oldWidth = width(for: presentation)
        let hadConflicts = hasConflicts
        navigation.update(mode: mode, canSwitch: canSwitch, position: position, available: available)
        if hasConflicts != !conflicts.isEmpty {
            hasConflicts = !conflicts.isEmpty
            updatePresentation()
        }
        let style = index.map { conflicts[$0].style }
        let showDim = style == .diff
        let visibilityChanged = showsDim != showDim
        let animateDim = hasConflicts && visibilityChanged && presentation.includesDim &&
            window != nil && !isHiddenOrHasHiddenAncestor &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let start = animateDim ? dimSlideStart() : nil
        if visibilityChanged {
            dimTransition?.cancel()
            dimTransition = nil
            navigation.layer?.removeAnimation(forKey: Self.dimSlideKey)
            pending.layer?.removeAnimation(forKey: Self.dimSlideKey)
            showsDim = showDim
            closingDim = animateDim && !showDim
            pending.isHidden = !reservesDim(presentation)
            pending.setAccessibilityElement(showsDim)
            needsLayout = true
        }
        let newFormat = style != .git && conflicts.allSatisfy { $0.style == style } ? style : nil
        if selectedFormat != newFormat {
            selectedFormat = newFormat
            updateFormatSelection()
        }
        let canChangeFormat = conflictCurrent && !hasDraft && conflicts.allSatisfy(\.canChangeStyle)
        let formatHelp = hasDraft ? "Resolve or undo the snapshot edits to switch conflict format." : nil
        for control in [format as NSControl, formatMenu] {
            control.isEnabled = canChangeFormat
            control.toolTip = formatHelp
            control.setAccessibilityHelp(formatHelp)
        }
        pending.state = pendingChanges ? .on : .off
        pending.isEnabled = conflictCurrent && showsDim && canShowPending
        updatePendingHelp()
        current = true
        preferredSizeChanged(from: oldWidth, contentsChanged: hadConflicts != hasConflicts || visibilityChanged)
        if let start { slideDim(from: start) }
    }

    private func preferredSizeChanged(from oldWidth: CGFloat, contentsChanged: Bool = false) {
        guard contentsChanged || oldWidth != width(for: presentation) else { return }
        invalidateIntrinsicContentSize()
        needsLayout = true
        onPreferredSizeChange?()
    }

    private func dimSlideStart() -> (navigation: CGFloat, button: CGFloat) {
        let end: CGFloat = showsDim ? 0 : 1
        let travel = dimTravel(for: presentation)
        func fraction(_ view: NSView) -> CGFloat {
            guard let layer = view.layer, layer.animation(forKey: Self.dimSlideKey) != nil,
                  let x = layer.presentation()?.frame.minX else { return end }
            return min(1, max(0, x / travel))
        }
        return (fraction(navigation), fraction(pending))
    }

    private func slideDim(from start: (navigation: CGFloat, button: CGFloat)) {
        window?.layoutIfNeeded()
        layoutSubtreeIfNeeded()
        let travel = dimTravel(for: presentation)
        let end: CGFloat = showsDim ? 0 : 1
        let duration = Self.dimSlideDuration
        let navigationDuration = duration * 0.8
        let navigationDelay = showsDim ? 0 : duration - navigationDuration
        let now = CACurrentMediaTime()

        func slide(_ view: NSView, from fraction: CGFloat, duration: TimeInterval, delay: TimeInterval = 0) {
            guard let layer = view.layer, fraction != end else { return }
            let animation = CABasicAnimation(keyPath: "position.x")
            animation.isAdditive = true
            animation.fromValue = (fraction - end) * travel
            animation.toValue = 0
            animation.beginTime = layer.convertTime(now, from: nil) + delay
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.24, 0.74, 0.26, 1)
            animation.fillMode = .backwards
            layer.add(animation, forKey: Self.dimSlideKey)
        }
        if gaps.afterNavigation == 0 {
            slide(navigation, from: start.navigation, duration: navigationDuration, delay: navigationDelay)
        }
        slide(pending, from: start.button, duration: duration)

        guard closingDim else { return }
        // Keep the toolbar item wide while Dim slides under the stationary format control.
        dimTransition = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            let oldWidth = width(for: presentation)
            closingDim = false
            pending.isHidden = true
            dimTransition = nil
            preferredSizeChanged(from: oldWidth)
        }
    }

    func suspend() {
        current = false
        format.isEnabled = false
        formatMenu.isEnabled = false
        navigation.suspend()
        pending.isEnabled = false
    }

    @objc private func changeStyleFromMenu() {
        guard formatMenu.isEnabled else { return }
        changeStyle(at: formatMenu.indexOfSelectedItem)
    }

    private func changeStyle(at index: Int) {
        guard current, let selected = JJConflict.Style(rawValue: index), selected != selectedFormat else { return }
        // The header keeps showing the current format while preparing the replacement text.
        updateFormatSelection()
        onChangeStyle?(selected)
    }

    private func updatePendingHelp() {
        let help = pending.state == .on ? "Show resolved diff fragments at full intensity" : "Dim resolved diff fragments"
        pending.toolTip = help
        pending.setAccessibilityHelp(help)
    }

    @objc private func changePending() {
        guard current, pending.isEnabled else { return }
        updatePendingHelp()
        onShowPendingChanges?(pending.state == .on)
    }
}

@MainActor
private final class ConflictDimmingCell: NSButtonCell {
    private static let padding: CGFloat = 7
    private static let spacing: CGFloat = 5

    func width(for title: String) -> CGFloat {
        if title.isEmpty { return ceil(image?.size.width ?? 0) + 2 * Self.padding }
        return (image?.size.width ?? 0) + Self.spacing + titleWidth(title) + 2 * Self.padding
    }

    private func titleWidth(_ title: String) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).width)
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        guard let size = image?.size else { return .zero }
        let textWidth = title.isEmpty ? 0 : Self.spacing + titleWidth(title)
        let offset = (controlView?.userInterfaceLayoutDirection == .rightToLeft ? textWidth : -textWidth) / 2
        return NSRect(x: rect.midX - size.width / 2 + offset, y: rect.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        guard !title.isEmpty else { return .zero }
        let icon = imageRect(forBounds: rect)
        let width = titleWidth(title)
        let x = controlView?.userInterfaceLayoutDirection == .rightToLeft
            ? icon.minX - Self.spacing - width : icon.maxX + Self.spacing
        return NSRect(x: x, y: rect.minY, width: width, height: rect.height)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let emphasis = state == .on || isHighlighted
        let opacity = ModeSelector.trackOpacity + (emphasis ? 0.12 : 0)
        NSColor.labelColor.withAlphaComponent(isEnabled ? opacity : opacity * 0.5).setFill()
        let radius = ModeSelector.cornerRadius
        NSBezierPath(roundedRect: cellFrame, xRadius: radius, yRadius: radius).fill()
        super.draw(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        if let image { drawImage(image, withFrame: imageRect(forBounds: cellFrame), in: controlView) }
        if !title.isEmpty { _ = drawTitle(attributedTitle, withFrame: titleRect(forBounds: cellFrame), in: controlView) }
    }
}

@MainActor
final class JJConflictActions: JJEditorActionBar {
    private static let failureTitle = "Can't Apply"

    enum Action: Hashable {
        case applyDiff(side: Int), markResolved

        var title: String {
            switch self {
            case .applyDiff: "Apply Diff"
            case .markResolved: "Mark Resolved"
            }
        }

        var isResolution: Bool { self == .markResolved }
    }

    private let onAction: () -> Void
    private let action: Action
    private let button: NSButton
    private var canAct = true
    private var hasAnchor = true
    private var applied = false

    init(_ action: Action, onAction: @escaping () -> Void) {
        self.action = action
        self.onAction = onAction
        button = NSButton(title: action.title, target: nil, action: nil)
        super.init(frame: .zero)
        identifier = .init("JujutsuConflictActions")
        setAccessibilityRole(.group)
        setAccessibilityLabel("Conflict Actions")
        configure(button, identifier: "JujutsuConflict\(action.title.filter(\.isLetter))",
                  label: action.title, action: #selector(performAction))
        button.font = .systemFont(ofSize: 11, weight: action.isResolution ? .semibold : .medium)
        if !action.isResolution {
            let normalWidth = button.intrinsicContentSize.width
            button.title = Self.failureTitle
            let failureWidth = button.intrinsicContentSize.width
            button.title = action.title
            button.widthAnchor.constraint(equalToConstant: ceil(max(normalWidth, failureWidth))).isActive = true
        }
        button.heightAnchor.constraint(equalToConstant: 18).isActive = true
        installControls([button], edgeInsets: NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))
    }

    required init?(coder: NSCoder) { nil }

    func update(enabled: Bool, applied: Bool, failed: Bool, hasDraft: Bool) {
        self.applied = applied
        setEnabled(enabled)
        let showsFailure = failed && !applied
        let title = showsFailure ? Self.failureTitle : action.title
        if button.title != title {
            button.title = title
            button.setAccessibilityLabel(showsFailure ? "Apply Diff failed" : action.title)
        }
        let help: String
        if action.isResolution { help = "Replace the conflict with the current snapshot." }
        else if applied { help = "This diff has been applied. Undo the application to apply it again." }
        else if showsFailure { help = "This diff overlaps the result. Edit the snapshot to combine the changes." }
        else { help = action.title }
        if button.toolTip != help {
            button.toolTip = help
            button.setAccessibilityHelp(help)
        }
        let tint: NSColor? = if showsFailure { .systemRed }
        else if action.isResolution && hasDraft { .controlAccentColor }
        else { nil }
        if button.contentTintColor != tint { button.contentTintColor = tint }
    }

    func setEnabled(_ enabled: Bool) {
        canAct = enabled
        updateAvailability()
    }

    func setAnchorAvailable(_ available: Bool) {
        hasAnchor = available
        updateAvailability()
    }

    private func updateAvailability() {
        let enabled = canAct && hasAnchor && !applied
        if button.isEnabled != enabled { button.isEnabled = enabled }
    }

    @objc private func performAction() {
        if button.isEnabled { onAction() }
    }
}
