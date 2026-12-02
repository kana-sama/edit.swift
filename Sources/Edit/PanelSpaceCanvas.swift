import AppKit

@MainActor
final class PanelSpaceCanvas: NSView {
    var makeOverview: ((_ reusable: PanelSpaceOverviewController?, _ presenting: Bool) -> PanelSpaceOverviewController?)?
    var selectedID: (() -> UUID?)?
    private(set) var overview: PanelSpaceOverviewController?
    private weak var liveLayout: NSView?
    private let plane = NSView()
    private var cachedGallery: PanelSpaceOverviewController?
    private var warmup: Task<Void, Never>?
    private var needsPreparation = false
    private var resizedAt = ContinuousClock.now
    private var pendingReturn: (mount: (() -> Void)?, focus: () -> Void)?
    private var motion: Zoom?
    private var pinchOpening: Bool?
    private var pinchID: UUID?
    private var pinchStart: CGFloat = 0
    private var pinchAmount: CGFloat = 0
    private var pinchStarted = false
    var isTransitioning: Bool { motion != nil || pinchOpening != nil }

    /// The gallery and its high-resolution tile move together. Only their parent's
    /// transform changes. The scroll view, thumbnails and terminal retain their sizes.
    @MainActor private final class Zoom {
        let gallery: PanelSpaceOverviewController
        let plane: CALayer
        let tileImage: CALayer?
        let id: UUID?
        let tile: NSRect
        let full: NSRect
        var animationStart: CGAffineTransform?
        var generation = 0
        var filledLiveBackground = false

        init(gallery: PanelSpaceOverviewController, plane: CALayer, image: CALayer?, id: UUID?, tile: NSRect, full: NSRect) {
            self.gallery = gallery
            self.plane = plane
            tileImage = image
            self.id = id
            self.tile = tile
            self.full = full
        }

        // CALayer applies its transform about its anchor, in the non-flipped panel coordinates.
        var anchor: CGPoint {
            CGPoint(x: plane.bounds.minX + plane.anchorPoint.x * plane.bounds.width,
                    y: plane.bounds.minY + plane.anchorPoint.y * plane.bounds.height)
        }

        func transform(at progress: CGFloat) -> CGAffineTransform {
            let rect = CGRect(x: full.minX + (tile.minX - full.minX) * progress,
                              y: full.minY + (tile.minY - full.minY) * progress,
                              width: full.width + (tile.width - full.width) * progress,
                              height: full.height + (tile.height - full.height) * progress)
            return Self.map(tile, to: rect, anchor: anchor)
        }

        static func map(_ source: CGRect, to rect: CGRect, anchor: CGPoint) -> CGAffineTransform {
            let x = rect.width / source.width, y = rect.height / source.height
            return .init(a: x, b: 0, c: 0, d: y,
                         tx: rect.midX - anchor.x - (source.midX - anchor.x) * x,
                         ty: rect.midY - anchor.y - (source.midY - anchor.y) * y)
        }

        var current: CGAffineTransform {
            if let animationStart {
                return plane.presentation()?.affineTransform() ?? animationStart
            }
            return plane.affineTransform()
        }

        func rect(using transform: CGAffineTransform) -> CGRect {
            let a = anchor
            return tile.offsetBy(dx: -a.x, dy: -a.y).applying(transform).offsetBy(dx: a.x, dy: a.y)
        }
    }

    func install(_ layout: NSView) {
        clipsToBounds = true
        liveLayout = layout
        layout.frame = bounds
        layout.autoresizingMask = [.width, .height]
        plane.frame = bounds
        plane.autoresizingMask = [.width, .height]
        plane.wantsLayer = true
        addSubview(plane)
        layout.wantsLayer = true
        plane.addSubview(layout)
        addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(magnifyPanel(_:))))
    }

    func prepareOverviewWhenIdle() {
        needsPreparation = true
        guard overview == nil, !isTransitioning, warmup == nil else { return }
        warmup = Task { @MainActor [weak self] in
            while true {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                guard let self else { return }
                guard overview == nil, !isTransitioning, window?.isVisible == true else {
                    warmup = nil
                    return
                }
                if ContinuousClock.now - resizedAt >= .milliseconds(160),
                   !inLiveResize, window?.inLiveResize != true, NSEvent.pressedMouseButtons == 0,
                   RunLoop.main.currentMode != .eventTracking { break }
            }
            guard let self else { return }
            warmup = nil
            let oldSize = cachedGallery?.view.frame.size
            let oldIDs = cachedGallery?.spaces.map(\.id)
            guard !bounds.isEmpty, let gallery = makeOverview?(cachedGallery, false) else { return }
            needsPreparation = false
            installGallery(gallery)
            if oldSize == bounds.size, oldIDs == gallery.spaces.map(\.id) { return }
            let view = gallery.view
            // Prepare the first backing layers without exposing the gallery or taking focus.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.alphaValue = 0
            view.isHidden = false
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            retireGallery()
            view.alphaValue = 1
            CATransaction.commit()
        }
    }

    private func showLiveLayout(_ visible: Bool) {
        guard let layout = liveLayout else { return }
        // The overview owns divider tracking. Reflow the hidden terminal
        // once at the new size when it is sampled or brought back on screen.
        layout.autoresizingMask = visible ? [.width, .height] : []
        if visible, layout.frame != plane.bounds { layout.frame = plane.bounds }
        layout.isHidden = !visible
    }

    func withLiveLayoutForCapture<T>(_ capture: () -> T) -> T {
        guard let layout = liveLayout, layout.isHidden else { return capture() }
        layout.alphaValue = 0
        showLiveLayout(true)
        defer {
            showLiveLayout(false)
            layout.alphaValue = 1
        }
        return capture()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let resized = newSize != frame.size
        if resized { resizedAt = .now; finishMotion(); pinchOpening = nil }
        super.setFrameSize(newSize)
        if resized, overview == nil, window?.isVisible == true { prepareOverviewWhenIdle() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && motion != nil ? self : hit
    }

    func open() {
        finishPendingMount(restoringFocus: false)
        guard overview == nil, let id = selectedID?() else { return }
        if let zoom = motion, zoom.id == id {
            _ = makeOverview?(zoom.gallery, true)
            overview = zoom.gallery
            zoom.gallery.view.setAccessibilityHidden(false)
            showLiveLayout(zoom.tileImage == nil)
            zoom.gallery.focusSelection()
            settle(zoom, at: 1)
            return
        }
        let interrupted = motion.map { $0.rect(using: $0.current) }
        guard let gallery = mount(), let tile = gallery.thumbnailRect(for: id, in: self),
              let zoom = prepare(in: gallery, id: id, tile: tile) else { return }
        set(zoom, transform: Zoom.map(tile, to: interrupted ?? bounds, anchor: zoom.anchor))
        settle(zoom, at: 1)
    }

    func close(to id: UUID?, select: () -> Void = {}, focus: @escaping () -> Void = {}, perform: @escaping () -> Void) {
        pinchOpening = nil
        guard let gallery = overview else { select(); perform(); focus(); return }
        // Measure the clicked card where it is, including a partially visible scrolled row.
        let tile = id.map { gallery.thumbnailRect(for: $0, in: self) } ?? gallery.newTileRect(in: self)
        let transform = motion?.current ?? .identity
        let reused = motion?.id == id ? motion : nil
        if reused == nil { finishMotion() }
        overview = nil
        gallery.view.setAccessibilityHidden(true)
        let mountAtRest: (() -> Void)?
        let zoom: Zoom?
        if let id, id != selectedID?(), let tile, window?.isVisible == true,
           gallery.thumbnailPixels(for: id) != nil,
           let prepared = reused ?? prepare(in: gallery, id: id, tile: tile) {
            // The cached tile covers the panel until its live space is mounted.
            select()
            mountAtRest = perform
            zoom = prepared
        } else {
            showLiveLayout(true)
            select()
            perform()
            mountAtRest = nil
            zoom = reused ?? tile.flatMap { prepare(in: gallery, id: id, tile: $0) }
        }
        guard let zoom else { retireGallery(); focus(); return }
        // AppKit draws the first responder's ring in window coordinates, outside
        // our composited zoom. Hand it to the control only at its final position.
        pendingReturn = (mountAtRest, focus)
        window?.makeFirstResponder(self)
        if reused == nil { set(zoom, transform: transform) }
        settle(zoom, at: 0)
    }

    override var acceptsFirstResponder: Bool { pendingReturn != nil }

    override func keyDown(with event: NSEvent) {
        guard pendingReturn != nil else { super.keyDown(with: event); return }
        let window = self.window
        finishMotion()
        if let responder = window?.firstResponder, responder !== self { responder.keyDown(with: event) }
    }

    func finishPendingMount(restoringFocus: Bool = true) {
        let focus = mountDestination()
        if restoringFocus { focus?() }
    }

    private func mountDestination() -> (() -> Void)? {
        guard let pendingReturn else { return nil }
        self.pendingReturn = nil
        let focus = window?.firstResponder === self ? pendingReturn.focus : nil
        pendingReturn.mount?()
        return focus
    }

    func dismissImmediately() {
        warmup?.cancel()
        warmup = nil
        pinchOpening = nil
        overview = nil
        finishMotion()
        retireGallery()
        showLiveLayout(true)
    }

    private func mount() -> PanelSpaceOverviewController? {
        warmup?.cancel()
        warmup = nil
        finishMotion()
        guard let gallery = makeOverview?(cachedGallery, true) else { return nil }
        needsPreparation = false
        installGallery(gallery)
        overview = gallery
        gallery.view.autoresizingMask = [.width, .height]
        gallery.view.isHidden = false
        gallery.view.setAccessibilityHidden(false)
        showLiveLayout(false)
        gallery.focusSelection()
        return gallery
    }

    private func installGallery(_ gallery: PanelSpaceOverviewController) {
        if cachedGallery !== gallery {
            cachedGallery?.view.removeFromSuperview()
            cachedGallery = gallery
            plane.addSubview(gallery.view)
        }
        if gallery.view.frame != plane.bounds { gallery.view.frame = plane.bounds }
    }

    private func retireGallery() {
        cachedGallery?.view.isHidden = true
        cachedGallery?.view.setAccessibilityHidden(true)
        cachedGallery?.view.autoresizingMask = []
    }

    private func prepare(in gallery: PanelSpaceOverviewController, id: UUID?, tile: CGRect) -> Zoom? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !bounds.isEmpty, !tile.isEmpty,
              let layer = plane.layer, let layout = liveLayout, let liveLayer = layout.layer else { return nil }
        var previewImage: CALayer?
        var filledBackground = false
        if id == nil || id == selectedID?() {
            // Park the mounted layout at the card once. Scaling its common parent then brings
            // it to full size without moving views, reflowing the shell or capturing a bitmap.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            showLiveLayout(true)
            let anchor = CGPoint(x: layout.bounds.width * liveLayer.anchorPoint.x, y: layout.bounds.height * liveLayer.anchorPoint.y)
            liveLayer.zPosition = 1
            if liveLayer.backgroundColor == nil {
                layout.effectiveAppearance.performAsCurrentDrawingAppearance {
                    liveLayer.backgroundColor = NSColor.windowBackgroundColor.cgColor
                }
                filledBackground = true
            }
            liveLayer.setAffineTransform(Zoom.map(bounds, to: tile, anchor: anchor))
            CATransaction.commit()
        } else if let id, let preview = gallery.spaces.first(where: { $0.id == id }) {
            let pixels = gallery.thumbnailPixels(for: id) ?? {
                let snapshot = preview.snapshot ?? NSImage(size: tile.size, flipped: true) { rect in
                    preview.layout.draw(in: rect)
                    return true
                }
                return snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }()
            guard let pixels else { return nil }
            let image = CALayer()
            image.frame = tile
            image.zPosition = 2
            image.contentsGravity = .resizeAspect
            image.contents = pixels
            image.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer.addSublayer(image)
            previewImage = image
            // Only the tile should cover the glass during zoom.
            layout.alphaValue = 0
        } else { return nil }
        gallery.setTransitionSpace(id)
        let zoom = Zoom(gallery: gallery, plane: layer, image: previewImage, id: id, tile: tile, full: bounds)
        zoom.filledLiveBackground = filledBackground
        motion = zoom
        return zoom
    }

    private func set(_ zoom: Zoom, transform: CGAffineTransform) {
        zoom.generation += 1
        zoom.animationStart = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zoom.plane.removeAnimation(forKey: "spaceZoom")
        zoom.plane.setAffineTransform(transform)
        CATransaction.commit()
    }

    private func settle(_ zoom: Zoom, at progress: CGFloat) {
        guard window?.isVisible == true else { finishMotion(); return }
        let current = zoom.current
        let target = zoom.transform(at: progress)
        let distance = min(1, abs(current.a - target.a) / max(0.001, zoom.full.width / zoom.tile.width - 1))
        guard distance > 0.001 else { finishMotion(); return }
        set(zoom, transform: target)
        let generation = zoom.generation
        zoom.animationStart = current
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = CATransform3DMakeAffineTransform(current)
        animation.toValue = CATransform3DMakeAffineTransform(target)
        animation.duration = 0.29 * sqrt(distance)
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.02, 0.18, 1)
        if let screen = window?.screen {
            let maximum = Float(max(1, screen.maximumFramesPerSecond))
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maximum),
                                                                 maximum: maximum, preferred: maximum)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak zoom] in
            Task { @MainActor in
                guard let self, let zoom, self.motion === zoom, zoom.generation == generation else { return }
                self.finishMotion()
            }
        }
        zoom.plane.add(animation, forKey: "spaceZoom")
        if zoom.id == nil, current == .identity, let layer = liveLayout?.layer {
            // The plus remains visible on the first frame and gives way to the new space.
            let reveal = CABasicAnimation(keyPath: "opacity")
            reveal.fromValue = 0
            reveal.toValue = 1
            reveal.duration = animation.duration * 0.35
            layer.add(reveal, forKey: "newSpace")
        }
        CATransaction.commit()
    }

    private func finishMotion() {
        guard let zoom = motion else { return }
        motion = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        set(zoom, transform: .identity)
        zoom.tileImage?.removeFromSuperlayer()
        if zoom.tileImage != nil { liveLayout?.alphaValue = 1 }
        liveLayout?.layer?.setAffineTransform(.identity)
        liveLayout?.layer?.zPosition = 0
        liveLayout?.layer?.removeAnimation(forKey: "newSpace")
        if zoom.filledLiveBackground { liveLayout?.layer?.backgroundColor = nil }
        // Commit the destination with the retiring thumbnail. Revealing the old
        // space first would redraw both live hierarchies in the handoff frame.
        let focus = mountDestination()
        showLiveLayout(overview == nil)
        zoom.gallery.setTransitionSpace(nil)
        if overview !== zoom.gallery { retireGallery() }
        CATransaction.commit()
        focus?()
        if overview == nil, needsPreparation { prepareOverviewWhenIdle() }
    }

    @objc private func magnifyPanel(_ sender: NSMagnificationGestureRecognizer) {
        magnify(state: sender.state, amount: sender.magnification, at: sender.location(in: self))
    }

    func magnify(state: NSGestureRecognizer.State, amount: CGFloat, at point: NSPoint) {
        if state == .began {
            pinchOpening = overview == nil
            pinchID = motion?.id ?? overview?.spaceID(at: point, in: self) ?? selectedID?()
            pinchAmount = 0
            pinchStarted = false
        }
        guard let opening = pinchOpening, let id = pinchID else { return }
        switch state {
        case .began, .changed:
            let amount = min(1, max(0, (opening ? -amount : amount) / 0.45))
            guard amount > 0.01 || pinchStarted else { return }
            if !pinchStarted {
                if let zoom = motion, zoom.id == id {
                    if overview == nil {
                        finishPendingMount(restoringFocus: false)
                        _ = makeOverview?(zoom.gallery, true)
                        zoom.gallery.view.setAccessibilityHidden(false)
                        zoom.gallery.focusSelection()
                    }
                    overview = zoom.gallery
                    showLiveLayout(zoom.tileImage == nil)
                    pinchStart = min(1, max(0, (zoom.full.width - zoom.rect(using: zoom.current).width) / (zoom.full.width - zoom.tile.width)))
                } else {
                    guard let gallery = overview ?? mount() else { return }
                    if let tile = gallery.thumbnailRect(for: id, in: self) { _ = prepare(in: gallery, id: id, tile: tile) }
                    pinchStart = opening ? 0 : 1
                }
                pinchStarted = true
            }
            pinchAmount = amount
            if let motion {
                let progress = opening ? min(1, pinchStart + amount) : max(0, pinchStart - amount)
                set(motion, transform: motion.transform(at: progress))
            }
        case .ended, .cancelled, .failed:
            pinchOpening = nil
            guard pinchStarted else { return }
            let commit = state == .ended && pinchAmount >= 0.45
            if opening ? commit : !commit {
                if let motion { settle(motion, at: 1) }
            } else {
                overview?.selectSpace(id)
            }
        default: break
        }
    }

#if EDIT_AGENT_CHECKS
    var zoomContentLayerForCheck: CALayer? { motion?.tileImage ?? liveLayout?.layer }
    var zoomPlaneForCheck: CALayer? { motion?.plane }
    var zoomFrameForCheck: CGRect? { motion.map { $0.rect(using: $0.current) } }
#endif
}
