import AppKit

/// The header mirrors the split tree without fetching terminal output or thumbnails.
@MainActor
final class PanelSpaceStrip: NSView {
    struct Space: Equatable {
        let id: UUID
        let focus: UUID
        let frames: [UUID: CGRect]
    }

    private class Button: NSButton {
        let id: UUID

        init(_ id: UUID) {
            self.id = id
            super.init(frame: .zero)
            identifier = .init("Edit.Inspector.Space")
            title = ""
            isBordered = false
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }
        override var allowsVibrancy: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let strip = superview as? PanelSpaceStrip, id != strip.newSpaceID, let panel = strip.panel else {
                super.mouseDown(with: event)
                return
            }
            panel.trackSpaceButton(self, down: event)
        }

        override func draw(_ dirtyRect: NSRect) {
            if let strip = superview as? PanelSpaceStrip, id != strip.newSpaceID {
                guard !strip.showingLens else { return }
                if state == .on {
                    PanelSpaceLens.fill(dark: strip.dark).setFill()
                    NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 8.5, yRadius: 8.5).fill()
                    return
                }
                if !isHighlighted {
                    strip.base.withAlphaComponent(0.25).setStroke()
                    NSBezierPath(roundedRect: bounds.insetBy(dx: 5.5, dy: 3.5), xRadius: 5, yRadius: 5).stroke()
                    return
                }
            }
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 5.5, dy: 3.5), xRadius: 5, yRadius: 5)
            (isHighlighted ? NSColor.controlAccentColor : .tertiaryLabelColor).setStroke()
            path.stroke()
        }
    }

    private final class NewSpaceButton: Button {
        override init(_ id: UUID) {
            super.init(id)
            identifier = .init("Edit.Inspector.NewSpace")
            registerForDraggedTypes([PanelFrameView.pasteboardType])
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            let plus = NSBezierPath()
            plus.lineWidth = 1.5
            plus.lineCapStyle = .round
            plus.move(to: NSPoint(x: bounds.midX - 4, y: bounds.midY))
            plus.line(to: NSPoint(x: bounds.midX + 4, y: bounds.midY))
            plus.move(to: NSPoint(x: bounds.midX, y: bounds.midY - 4))
            plus.line(to: NSPoint(x: bounds.midX, y: bounds.midY + 4))
            (isHighlighted ? NSColor.controlAccentColor : .secondaryLabelColor).setStroke()
            plus.stroke()
        }

        private func destination(_ sender: NSDraggingInfo) -> TerminalPanel? {
            guard let source = (sender.draggingSource as? PanelFrameHeader)?.owner,
                  let panel = source.panel, panel.spaceStrip === superview, let window,
                  panel.isDragging(source, in: window), bounds.contains(convert(sender.draggingLocation, from: nil))
            else { return nil }
            return panel
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            destination(sender) == nil ? [] : .move
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            destination(sender)?.dropFrameInNewSpace() == true
        }
    }

    let newSpaceID = UUID()
    weak var panel: TerminalPanel?
    var onSelect: ((UUID, PanelSpaceInput) -> Void)?
    private var spaces: [Space] = []
    private var selected: UUID?
    private var insertion: Space?
    private var pull: (edge: PanelSpaceDirection, slot: CGFloat)?
    private let proposal = CAShapeLayer()
    private let fadingOutline = CALayer()
    private var buttons: [UUID: Button] = [:]
    private var cells: [UUID: CALayer] = [:]
    private let outline = CALayer()
    private let lens = PanelSpaceLens()
    private var displayLink: CADisplayLink?
    private var liftStart: CFTimeInterval?
    private var landing: (start: CFTimeInterval, duration: TimeInterval, from: CGFloat, click: Bool)?
    private var lift: CGFloat = 0
    var showingLens: Bool { liftStart != nil }
    private var dark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    private var base: NSColor { dark ? .white : .black }
    private var duration: TimeInterval = 0
    private var dragTimer: Timer?
    private var dragPoint: NSPoint?
    private var hover: (button: Button, start: ContinuousClock.Instant)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Inspector.SpaceStrip")
        wantsLayer = true
        clipsToBounds = true
        outline.cornerRadius = 8.5
        outline.borderWidth = 0.8
        outline.zPosition = 2
        layer?.addSublayer(outline)
        proposal.isHidden = true
        proposal.lineDashPattern = [3, 3]
        layer?.addSublayer(proposal)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func choose(_ sender: Button) {
        onSelect?(sender.id, PanelSpaceInput.current)
    }

    var reorderTiles: [PanelSpaceReorder.Tile] {
        spaces.compactMap { space in
            guard let button = buttons[space.id] else { return nil }
            var parts = space.frames.keys.compactMap { cells[$0] }
            if space.id == selected { parts.append(outline) }
            return .init(id: space.id, button: button, parts: parts)
        }
    }

    // Track the pointer from the lifted frame's drag, including while it is
    // stationary. Only the plus button also accepts a drop directly.
    func trackFrameDrag(pointer: @escaping @MainActor () -> NSPoint) {
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.updateDragTarget(at: pointer()) }
        }
        dragTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateDragTarget(at screenPoint: NSPoint) {
        guard let window else { return }
        // A narrow strip can recenter after selection. Don't activate the next
        // diagram just because it moved under the same stationary pointer.
        if screenPoint != dragPoint {
            dragPoint = screenPoint
            let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            let button = visibleRect.contains(point) ? buttons.values.first { $0.id != selected && $0.frame.contains(point) } : nil
            if button !== hover?.button {
                hover?.button.highlight(false)
                button?.highlight(true)
                hover = button.map { ($0, .now) }
            }
        }
        guard let hover, ContinuousClock.now - hover.start >= .milliseconds(350) else { return }
        self.hover = nil
        hover.button.highlight(false)
        if hover.button.id != selected { onSelect?(hover.button.id, .pointer) }
    }

    func endFrameDrag() {
        dragTimer?.invalidate()
        dragTimer = nil
        dragPoint = nil
        hover?.button.highlight(false)
        hover = nil
    }

    func update(_ spaces: [Space], selected: UUID?, duration: TimeInterval = 0) {
        guard spaces != self.spaces || selected != self.selected else { return }
        self.spaces = spaces
        self.selected = selected
        self.duration = duration
        needsLayout = true
        if window != nil { layoutSubtreeIfNeeded() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size
        super.setFrameSize(newSize)
        if resized { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let first = pull?.edge == .previous
        let spaces = insertion.map { first ? [$0] + self.spaces : self.spaces + [$0] } ?? self.spaces
        let selected = insertion?.id ?? self.selected
        let count = spaces.isEmpty ? 0 : min(spaces.count + 1, Int(bounds.width / 34))
        let diagrams = max(0, count - 1)
        let index = spaces.firstIndex { $0.id == selected } ?? spaces.count
        let start = min(spaces.count - diagrams, max(0, index - diagrams / 2))
        var visible = spaces[start..<(start + diagrams)]
        if count > 0 { visible.append(Space(id: newSpaceID, focus: newSpaceID, frames: [:])) }
        // Reserve a fractional slot without adding a button or renumbering live spaces.
        let slot = insertion == nil && count > 1 ? pull?.slot ?? 0 : 0
        let slots = CGFloat(count) + slot
        let width = min(42, floor((bounds.width - 6) / max(1, slots)))
        let left = max(bounds.minX + 3, min(bounds.maxX - 3 - slots * width,
            (superview?.superview?.bounds.midX ?? bounds.midX) - frame.minX - slots * width / 2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit(); duration = 0 }
        outline.isHidden = !visible.contains { $0.id == selected }
        outline.borderColor = PanelSpaceLens.border(dark: dark).cgColor
        proposal.isHidden = slot * width <= 11
        if !proposal.isHidden {
            let x = first ? left : left + CGFloat(diagrams) * width
            let rect = CGRect(x: round(x), y: bounds.midY - 14, width: slot * width, height: 28).insetBy(dx: 5.5, dy: 3.5)
            proposal.path = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
            proposal.strokeColor = NSColor.controlAccentColor.cgColor
            proposal.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            proposal.opacity = Float(slot)
        }
        var shown = Set<UUID>()
        for (i, space) in visible.enumerated() {
            let create = space.id == newSpaceID
            let button = buttons[space.id] ?? (create ? NewSpaceButton(space.id) : Button(space.id))
            if button.superview == nil {
                button.target = self
                button.action = #selector(choose)
                buttons[space.id] = button
                addSubview(button)
            }
            let name = create ? "New Space" : "Space \(start + i + 1)"
            button.setAccessibilityLabel(name)
            button.toolTip = name
            let current = space.id == selected
            button.state = current ? .on : .off
            let edge = pull == nil && space.id == insertion?.id ? buttons[newSpaceID]?.frame.minX : nil
            let position = CGFloat(i) + (first || create ? slot : 0)
            let rect = NSRect(x: round(left + position * width), y: bounds.midY - 14, width: width, height: 28)
            place(button, in: rect, openingAt: edge)
            if insertion != nil, duration > 0, button.id == self.selected {
                fadingOutline.frame = button.bounds.insetBy(dx: 2, dy: 1)
                fadingOutline.cornerRadius = outline.cornerRadius
                fadingOutline.borderWidth = outline.borderWidth
                fadingOutline.borderColor = outline.borderColor
                fadingOutline.opacity = 0
                button.layer?.addSublayer(fadingOutline)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                animate(fade, on: fadingOutline)
            }
            let area = button.frame.insetBy(dx: 7, dy: 5)
            for (id, rect) in space.frames {
                shown.insert(id)
                let tile = cells[id] ?? CALayer()
                if tile.superlayer == nil {
                    cells[id] = tile
                    tile.zPosition = 1
                    tile.cornerRadius = 1.4
                    layer?.addSublayer(tile)
                }
                tile.isHidden = showingLens
                tile.backgroundColor = color(focused: id == space.focus, selection: current ? 1 : 0)
                let region = rect.applying(CGAffineTransform(translationX: area.minX, y: area.minY)
                    .scaledBy(x: area.width, y: area.height))
                place(tile, in: region.insetBy(dx: min(0.75, region.width / 4), dy: min(0.75, region.height / 4)))
                if let edge, duration > 0 { unfold(tile, from: edge) }
            }
        }
        for (id, button) in buttons where !visible.contains(where: { $0.id == id }) {
            button.removeFromSuperview()
            buttons[id] = nil
        }
        for (id, tile) in cells where !shown.contains(id) {
            tile.removeFromSuperlayer()
            cells[id] = nil
        }
    }

    private func color(focused: Bool, selection: CGFloat) -> CGColor {
        let inactive = base.withAlphaComponent(focused ? 0.40 : 0.20)
        let active = PanelSpaceLens.ink(focused: focused, lift: 0)
        if selection == 1 { return active.cgColor }
        if selection == 0 { return inactive.cgColor }
        return (inactive.blended(withFraction: selection, of: active) ?? inactive).cgColor
    }

    private func place(_ button: Button, in rect: CGRect, openingAt edge: CGFloat?) {
        let previous = button.frame.insetBy(dx: 5, dy: 3)
        button.frame = rect
        let border = rect.insetBy(dx: 5, dy: 3)
        // Start on the surviving space, even when the old selection was removed.
        if button.state == .on {
            place(outline, in: rect.insetBy(dx: 2, dy: 1), from: previous.insetBy(dx: -3, dy: -2))
        }
        guard duration > 0, previous != border, let layer = button.layer else { return }
        if let edge {
            unfold(layer, from: edge)
            unfold(outline, from: edge)
            return
        }
        if previous.isEmpty {
            // During a pull the dashed slot has already made room for this border.
            let reveal = CAKeyframeAnimation(keyPath: "opacity")
            reveal.values = pull == nil ? [0, 0, 1] : [0, 1]
            animate(reveal, on: layer)
            if button.state == .on { animate(reveal, on: outline) }
            return
        }
        // AppKit draws at the final width. Transform the drawing around the
        // border's center so it also follows the cells in a compressed strip.
        let scale = previous.width / border.width
        let x = previous.midX - border.midX + (1 - scale) * (border.midX - layer.position.x)
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = CATransform3DScale(CATransform3DMakeTranslation(x, 0, 0), scale, 1, 1)
        animate(move, on: layer)
    }

    private func unfold(_ layer: CALayer, from edge: CGFloat) {
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = CATransform3DScale(CATransform3DMakeTranslation(edge - layer.position.x, 0, 0), 0.001, 1, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        let change = CAAnimationGroup()
        change.animations = [move, fade]
        animate(change, on: layer)
    }

    private func place(_ layer: CALayer, in rect: CGRect, from initial: CGRect? = nil) {
        let from = initial ?? layer.frame
        layer.frame = rect
        guard duration > 0, from != rect, !from.isEmpty else { return }
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = CGPoint(x: from.midX, y: from.midY)
        let size = CABasicAnimation(keyPath: "bounds.size")
        size.fromValue = from.size
        let change = CAAnimationGroup()
        change.animations = [position, size]
        animate(change, on: layer)
    }

    private func animate(_ change: CAAnimation, on layer: CALayer) {
        change.duration = duration
        change.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(change, forKey: "layout")
    }

    func finishMotion() {
        fadingOutline.removeFromSuperlayer()
        outline.removeAnimation(forKey: "layout")
        for button in buttons.values { button.layer?.removeAnimation(forKey: "layout") }
        for cell in cells.values { cell.removeAnimation(forKey: "layout") }
    }

    func previewInsertion(at edge: PanelSpaceDirection, slot: CGFloat) {
        guard pull?.edge != edge || pull?.slot != slot else { return }
        pull = (edge, slot)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // Keep the native buttons as hit targets. During travel draw all of the
    // diagrams in one pass so the aperture clips the accent on both sides.
    private func setLensVisible(_ visible: Bool) {
        guard showingLens != visible else { return }
        liftStart = visible ? CACurrentMediaTime() : nil
        landing = nil
        lift = 0
        outline.opacity = visible ? 0 : 1
        for cell in cells.values { cell.isHidden = visible }
        for button in buttons.values { button.needsDisplay = true }
        needsDisplay = true
        if !visible { stopDisplayLink() }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func followSlide(_ timing: CABasicAnimation?, clicked: Bool) {
        setLensVisible(true)
        if let timing {
            landing = (CACurrentMediaTime(), timing.duration, lift, clicked && landing == nil)
        }
        needsDisplay = true
        guard displayLink == nil, timing != nil || lift < 1 else { return }
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let liftStart, window != nil else { stopDisplayLink(); return }
        let now = CACurrentMediaTime()
        if let landing {
            let progress = (now - landing.start) / max(landing.duration, 0.001)
            if landing.click && progress < 0.44 {
                lift = PanelSpaceLens.smooth((now - liftStart) / 0.11)
            } else {
                let remaining = (1 - progress) / (landing.click ? 0.56 : 1)
                lift = (landing.click ? 1 : landing.from) * PanelSpaceLens.smooth(remaining)
            }
            if progress >= 1 { stopDisplayLink() }
        } else {
            lift = PanelSpaceLens.smooth((now - liftStart) / 0.11)
            if lift == 1 { stopDisplayLink() }
        }
        needsDisplay = true
    }

    override var allowsVibrancy: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard showingLens, let selected, let source = buttons[selected] else { return }
        let slide = landing == nil ? outline : outline.presentation() ?? outline
        let center = CGPoint(x: source.frame.midX + slide.affineTransform().tx, y: bounds.midY)
        let neutral = base
        lens.draw(center: center, step: source.frame.width, lift: lift,
                  backingScale: window?.backingScaleFactor ?? 2, dark: dark) { inside in
            for space in spaces {
                guard let button = buttons[space.id] else { continue }
                if inside && abs(button.frame.midX - center.x) > button.frame.width + 6 { continue }
                neutral.withAlphaComponent(inside ? 0.19 * lift : 0.25).setStroke()
                NSBezierPath(roundedRect: button.frame.insetBy(dx: 5.5, dy: 3.5), xRadius: 5, yRadius: 5).stroke()
                for id in space.frames.keys {
                    guard let cell = cells[id] else { continue }
                    let focused = id == space.focus
                    let color = inside ? PanelSpaceLens.ink(focused: focused, lift: lift)
                        : neutral.withAlphaComponent(focused ? 0.40 : 0.20)
                    color.setFill()
                    NSBezierPath(roundedRect: cell.frame, xRadius: 1.4, yRadius: 1.4).fill()
                }
            }
        }
    }

    func track(_ id: UUID?, progress: CGFloat, timing: CABasicAnimation? = nil, insertion: Space? = nil,
               clicked: Bool = false) {
        let travel = insertion == nil && id != nil && id != newSpaceID && selected != newSpaceID &&
            id.flatMap { buttons[$0] } != nil && !outline.isHidden &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if !travel { setLensVisible(false) }
        if let insertion, let timing {
            // Lay out the incoming space alongside the live slide. The plus
            // keeps its own identity and never becomes the selection target.
            fadingOutline.removeFromSuperlayer()
            self.insertion = progress > 0 ? insertion : nil
            if progress == 0 { pull = nil }
            duration = timing.duration
            needsLayout = true
            layoutSubtreeIfNeeded()
            tint(id, progress: progress, timing: timing)
            return
        }
        if id == nil, self.insertion != nil || pull != nil {
            self.insertion = nil
            pull = nil
            finishMotion()
            needsLayout = true
        }
        let offset = id.flatMap { buttons[$0] }.map { $0.frame.midX - outline.position.x } ?? 0
        let start = outline.animation(forKey: "slide") == nil ? outline.affineTransform().tx
            : outline.presentation()?.affineTransform().tx ?? outline.affineTransform().tx
        outline.removeAnimation(forKey: "slide")
        outline.setAffineTransform(.init(translationX: offset * progress, y: 0))
        if let timing, let slide = timing.copy() as? CABasicAnimation {
            slide.fromValue = start
            slide.toValue = offset * progress
            outline.add(slide, forKey: "slide")
        }
        if travel { followSlide(timing, clicked: clicked) }
        else { tint(id, progress: progress, timing: timing) }
    }

    private func tint(_ id: UUID?, progress: CGFloat, timing: CABasicAnimation?) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for space in spaces where buttons[space.id] != nil {
                let amount = space.id == selected ? 1 - progress : (space.id == id ? progress : 0)
                for frame in space.frames.keys {
                    guard let cell = cells[frame] else { continue }
                    let before = cell.presentation()?.backgroundColor ?? cell.backgroundColor
                    cell.removeAnimation(forKey: "tint")
                    cell.backgroundColor = color(focused: frame == space.focus, selection: amount)
                    if let timing {
                        let tint = CABasicAnimation(keyPath: "backgroundColor")
                        tint.fromValue = before
                        tint.duration = timing.duration
                        tint.timingFunction = timing.timingFunction
                        cell.add(tint, forKey: "tint")
                    }
                }
            }
        }
    }
}
