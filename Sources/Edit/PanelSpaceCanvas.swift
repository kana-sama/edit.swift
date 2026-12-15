import AppKit

enum PanelSpaceDirection: Int {
    case previous = -1
    case next = 1
}

enum PanelSpaceInput {
    case pointer, keyboard

    @MainActor static var current: Self {
        switch NSApp.currentEvent?.type {
        case .keyDown, .keyUp: .keyboard
        default: .pointer
        }
    }
}

/// Keep the scroll sequence with the panel where the gesture began. Child views
/// can consume scroll events before they reach the canvas's responder chain.
@MainActor
struct PanelSpaceSwipe {
    private weak var canvas: PanelSpaceCanvas?
    private var movement = CGPoint.zero
    private var tracking = false

    mutating func reset() {
        canvas?.cancelSwipe()
        self = Self()
    }

    mutating func route(_ event: NSEvent, in window: NSWindow, at location: NSPoint) -> Bool {
        guard window.attachedSheet == nil else { reset(); return false }
        if !event.momentumPhase.isEmpty {
            let handled = tracking
            if event.momentumPhase == .ended { self = Self() }
            return handled
        }
        if event.phase == .began || event.phase == .mayBegin { reset() }
        guard event.hasPreciseScrollingDeltas else { return false }
        if event.phase == .began { canvas = Self.canvas(in: window, at: location) }

        switch event.phase {
        case .began, .changed:
            guard let canvas else { return tracking }
            let x = event.scrollingDeltaX
            let y = abs(event.scrollingDeltaY)
            if !tracking {
                if x == 0, y == 0 { return false }
                guard abs(x) > 1.5 * y, canvas.beginSwipe() else {
                    self.canvas = nil
                    return false
                }
                tracking = true
            }
            // Finger direction stays the same with either system scroll direction.
            movement.x += event.isDirectionInvertedFromDevice ? x : -x
            movement.y += y
            canvas.updateSwipe(distance: movement.x)
        case .ended, .cancelled:
            let commit = event.phase == .ended && abs(movement.x) > 1.5 * movement.y
            canvas?.endSwipe(commit: commit)
            canvas = nil
        default:
            return false
        }
        return tracking
    }

    private static func canvas(in window: NSWindow, at location: NSPoint) -> PanelSpaceCanvas? {
        guard let content = window.contentView else { return nil }
        let point = content.superview?.convert(location, from: nil) ?? location
        var hit = content.hitTest(point)
        while let view = hit {
            if let scroll = view as? NSScrollView, scroll.hasHorizontalScroller,
               let document = scroll.documentView, document.frame.width > scroll.contentView.bounds.width {
                return nil
            }
            if let canvas = view as? PanelSpaceCanvas { return canvas }
            hit = view.superview
        }
        return nil
    }
}

@MainActor
final class PanelSpaceCanvas: NSView {
    struct SwipeDestination {
        let id: UUID
        let layout: NSView
        let spaceCount: Int
        let focusHeader: PanelFrameHeader
        let insertion: PanelSpaceStrip.Space?
        let isFrameDrag: Bool
        let select: () -> Void
    }

    var makeOverview: ((_ reusable: PanelSpaceOverviewController?, _ presenting: Bool) -> PanelSpaceOverviewController?)?
    var onOverviewPrepared: ((PanelSpaceOverviewController) -> Void)?
    var captureLiveThumbnail: ((PanelSpaceOverviewController) -> CGImage?)?
    var captureZoomPixels: ((UUID, PanelSpaceOverviewController, Bool) -> CGImage?)?
    var liveHeader: (() -> PanelFrameHeader?)?
    var zoomHeader: ((UUID, PanelSpaceOverviewController) -> PanelHeaderFade.Images?)?
    var selectedID: (() -> UUID?)?
    var makeSwipeDestination: ((PanelSpaceDirection) -> SwipeDestination?)?
    var onSwipePresentationChange: (() -> Void)?
    weak var spaceStrip: PanelSpaceStrip?
    private(set) var overview: PanelSpaceOverviewController?
    private weak var liveLayout: NSView?
    private let plane = NSView()
    private let swipeHost = NSView()
    private let swipeSeparator = CALayer()
    private let swipeIncomingSeparator = CALayer()
    private let zoomEdgeHost = NSView()
    private let zoomOutline = CALayer()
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
    private weak var pinchOrigin: NSResponder?
    private weak var restoringPinch: NSResponder?
    private var swipe: Slide?
    private(set) var frameSlide: PanelFrameSlide?
    var isTransitioning: Bool { motion != nil || pinchOpening != nil || swipe != nil || frameSlide != nil }
    var stagedSwipeID: UUID? {
        guard let destination = swipe?.destination, destination.layout.superview === swipeHost else { return nil }
        return destination.id
    }

    private final class Slide {
        var direction: PanelSpaceDirection?
        var destination: SwipeDestination?
        var pull: PanelSpacePull?
        var outgoing: PanelHeaderFade?
        var incoming: PanelHeaderFade?
        weak var source: PanelFrameHeader?
        var clearDragEmphasis: (() -> Void)?
        var progress: CGFloat { min(1, abs(offset) / max(1, abs(destinationOffset))) }
        var destinationOffset: CGFloat = 0
        var distance: CGFloat = 0
        var offset: CGFloat = 0
        var landing: Bool?
        var clicked = false
        var generation = 0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// The gallery and its high-resolution tile move together. Only their parent's
    /// transform changes. The scroll view, thumbnails and terminal retain their sizes.
    @MainActor private final class Zoom {
        let gallery: PanelSpaceOverviewController
        let plane: CALayer
        let tileImage: CALayer?
        let texture: CALayer
        let textureMask: CALayer?
        let id: UUID?
        let tile: NSRect
        let full: NSRect
        var animationStart: CGAffineTransform?
        var generation = 0
        var header: PanelHeaderFade?
        var emphasize = true
        var focusLeftPanel = false

        func fullFraction(_ transform: CGAffineTransform) -> CGFloat {
            min(1, max(0, (rect(using: transform).width - tile.width) / max(1, full.width - tile.width)))
        }

        init(gallery: PanelSpaceOverviewController, plane: CALayer, image: CALayer?, texture: CALayer,
             id: UUID?, tile: NSRect, full: NSRect) {
            self.gallery = gallery
            self.plane = plane
            tileImage = image
            self.texture = texture
            textureMask = texture.mask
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
        plane.clipsToBounds = false
        addSubview(plane)
        layout.wantsLayer = true
        plane.addSubview(layout)
        swipeHost.wantsLayer = true
        swipeHost.clipsToBounds = false
        swipeHost.setAccessibilityHidden(true)
        zoomEdgeHost.wantsLayer = true
        zoomEdgeHost.setAccessibilityHidden(true)
        zoomOutline.borderWidth = PanelFrameBorder.width
        zoomEdgeHost.layer?.addSublayer(zoomOutline)
        addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(magnifyPanel(_:))))
    }

    func prepareOverviewWhenIdle() {
        needsPreparation = true
        guard overview == nil, !isTransitioning, warmup == nil else { return }
        warmup = Task { @MainActor [weak self] in
            while true {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                guard let self else { return }
                guard overview == nil, !isTransitioning else {
                    warmup = nil
                    return
                }
                if readyToPrepareThumbnails { break }
            }
            guard let self else { return }
            warmup = nil
            let oldSize = cachedGallery?.view.frame.size
            let oldIDs = cachedGallery?.spaces.map(\.id)
            guard !bounds.isEmpty, let gallery = makeOverview?(cachedGallery, false) else { return }
            needsPreparation = false
            installGallery(gallery)
            defer { onOverviewPrepared?(gallery) }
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

    var readyToPrepareThumbnails: Bool {
        window?.isVisible == true && !isTransitioning && ContinuousClock.now - resizedAt >= .milliseconds(160) &&
            !inLiveResize && window?.inLiveResize != true && NSEvent.pressedMouseButtons == 0 &&
            RunLoop.main.currentMode != .eventTracking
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
        if resized {
            resizedAt = .now
            finishFrameSlide()
            finishSwipe()
            finishMotion()
            pinchOpening = nil
        }
        super.setFrameSize(newSize)
        if resized, overview == nil, window?.isVisible == true { prepareOverviewWhenIdle() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // A quick drag from the strip must reach the new drop targets even mid-slide.
        if swipe?.destination?.isFrameDrag == true, frame.contains(point) { finishClickTransition() }
        if frameSlide != nil, NSApp.currentEvent?.type == .leftMouseDown { finishFrameSlide() }
        let hit = super.hitTest(point)
        return hit != nil && (motion != nil || swipe != nil || frameSlide != nil) ? self : hit
    }

    func open(from input: PanelSpaceInput = .pointer) {
        cancelSwipe()
        finishPendingMount(restoringFocus: false)
        guard overview == nil, let id = selectedID?() else { return }
        if input == .keyboard {
            pinchOpening = nil
            PanelLayout.withoutAnimation {
                if let gallery = mount(from: input) { finishOpening(gallery) }
            }
            return
        }
        if let zoom = motion, zoom.id == id {
            _ = makeOverview?(zoom.gallery, true)
            overview = zoom.gallery
            zoom.gallery.view.setAccessibilityHidden(false)
            showLiveLayout(zoom.tileImage == nil)
            zoom.gallery.focusSelection(from: input)
            settle(zoom, at: 1)
            return
        }
        let focused = liveHeader?()?.showsFocus == true
        let interrupted = motion.map { $0.rect(using: $0.current) }
        guard let gallery = mount() else { return }
        guard let tile = gallery.thumbnailRect(for: id, in: self),
              let zoom = prepare(in: gallery, id: id, tile: tile, shrinking: true) else {
            finishOpening(gallery)
            return
        }
        zoom.emphasize = focused
        set(zoom, transform: Zoom.map(tile, to: interrupted ?? bounds, anchor: zoom.anchor))
        settle(zoom, at: 1)
    }

    func close(to id: UUID?, from input: PanelSpaceInput = .pointer, select: () -> Void = {},
               focus: @escaping () -> Void = {}, perform: @escaping () -> Void) {
        pinchOpening = nil
        guard let gallery = overview else { select(); perform(); focus(); return }
        if input == .keyboard {
            PanelLayout.withoutAnimation {
                overview = nil
                finishMotion()
                showLiveLayout(true)
                select()
                perform()
                retireGallery()
                focus()
            }
            return
        }
        gallery.showKeyboardFocus(false)
        // Measure the clicked card where it is, including a partially visible scrolled row.
        let tile = id.map { gallery.thumbnailRect(for: $0, in: self) } ?? gallery.newTileRect(in: self)
        let transform = motion?.current ?? .identity
        let reused = motion?.id == id ? motion : nil
        if reused == nil { finishMotion(capturingThumbnail: false) }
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
            if reused?.tileImage != nil { showLiveLayout(false) }
        }
        // Cancel back to the original responder, including an editor or a
        // header button. A deliberate change of focus takes precedence.
        let restore = restoringPinch
        let keepOutside = reused?.focusLeftPanel == true || (restore != nil &&
            (window?.firstResponder as? NSView)?.isDescendant(of: gallery.view) != true)
        let returnFocus = { [weak self] in
            guard !keepOutside else { return }
            if let restore, self?.window?.makeFirstResponder(restore) == true { return }
            focus()
        }
        guard let zoom else { retireGallery(); returnFocus(); return }
        let startEmphasis = zoom.emphasize ? zoom.fullFraction(transform) : 0
        zoom.emphasize = !keepOutside && (restore == nil || PanelFrameView.containing(restore) != nil)
        pendingReturn = (mountAtRest, returnFocus)
        if !keepOutside { window?.makeFirstResponder(self) }
        if reused == nil { set(zoom, transform: transform) }
        settle(zoom, at: 0, startingEmphasis: startEmphasis)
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
        cancelSwipe()
        warmup?.cancel()
        warmup = nil
        pinchOpening = nil
        overview = nil
        finishMotion()
        retireGallery()
        showLiveLayout(true)
    }

    private func mount(from input: PanelSpaceInput = .pointer) -> PanelSpaceOverviewController? {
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
        gallery.focusSelection(from: input)
        return gallery
    }

    private func finishOpening(_ gallery: PanelSpaceOverviewController) {
        if liveLayout?.isHidden == false { _ = captureLiveThumbnail?(gallery) }
        showLiveLayout(false)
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

    private func prepare(in gallery: PanelSpaceOverviewController, id: UUID?, tile: CGRect,
                         shrinking: Bool = false, allowCapture: Bool = false) -> Zoom? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !bounds.isEmpty, !tile.isEmpty,
              let layer = plane.layer, let layout = liveLayout, let liveLayer = layout.layer else { return nil }
        let usesMountedSpace = id == nil || id == selectedID?()
        let pixels: CGImage?
        if shrinking, usesMountedSpace {
            // Capture before transforming the live layout. The gallery keeps these same pixels
            // when the gesture settles, so the last held frame and the card sample the same text.
            pixels = captureLiveThumbnail?(gallery)
        } else if !usesMountedSpace, let id {
            if let captureZoomPixels {
                pixels = captureZoomPixels(id, gallery, allowCapture)
            } else {
                pixels = gallery.thumbnailPixels(for: id) ?? gallery.spaces.first { $0.id == id }?.snapshotPixels
            }
        } else {
            pixels = nil
        }
        guard pixels != nil || usesMountedSpace else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let previewImage: CALayer?
        let images = pixels.flatMap { _ in id.flatMap { zoomHeader?($0, gallery) } }
        if let pixels {
            let image = CALayer()
            image.frame = tile
            image.zPosition = 2
            PanelThumbnail.display(pixels, in: image, backingScale: window?.backingScaleFactor ?? 1)
            layer.addSublayer(image)
            previewImage = image
            showLiveLayout(false)
        } else {
            previewImage = nil
            // Park the mounted layout at the card. The common parent scales it without reflow.
            showLiveLayout(true)
            positionLiveLayout(at: tile)
        }
        gallery.setTransitionSpace(id)
        let texture = previewImage ?? liveLayer
        let zoom = Zoom(gallery: gallery, plane: layer, image: previewImage, texture: texture, id: id, tile: tile, full: bounds)
        // Replace the baked top edge with the unscaled perimeter of the moving space.
        let topEdge = PanelFrameBorder.width * (previewImage == nil ? 1 : tile.height / bounds.height)
        let visible = texture.bounds.divided(atDistance: topEdge, from: .maxYEdge).remainder
        if let previewImage, let images {
            // Cut out just the neutral header. Drawing the focused variant on
            // top of it would double the title and obscure the panel glass.
            let fade = PanelHeaderFade(images)
            let rect = fade.install(over: previewImage, fullSize: bounds.size)
            let mask = CAShapeLayer()
            mask.frame = texture.bounds
            mask.contentsScale = (window?.backingScaleFactor ?? 1) * bounds.width / tile.width
            let path = CGMutablePath()
            path.addRect(visible)
            path.addRect(rect)
            mask.path = path
            mask.fillRule = .evenOdd
            texture.mask = mask
            zoom.header = fade
        } else {
            let mask = CALayer()
            mask.backgroundColor = NSColor.black.cgColor
            mask.frame = visible
            texture.mask = mask
            if previewImage == nil, let header = liveHeader?() {
                layout.layoutSubtreeIfNeeded()
                zoom.header = PanelHeaderFade(live: header)
            }
        }
        zoomEdgeHost.frame = bounds
        zoomOutline.frame = tile
        effectiveAppearance.performAsCurrentDrawingAppearance {
            zoomOutline.borderColor = PanelFrameBorder.restingDividerColor.cgColor
        }
        addSubview(zoomEdgeHost, positioned: .above, relativeTo: plane)
        CATransaction.commit()
        motion = zoom
        return zoom
    }

    private func positionLiveLayout(at tile: CGRect) {
        guard let layout = liveLayout, let layer = layout.layer else { return }
        let anchor = CGPoint(x: layout.bounds.width * layer.anchorPoint.x, y: layout.bounds.height * layer.anchorPoint.y)
        layer.zPosition = 1
        layer.setAffineTransform(Zoom.map(bounds, to: tile, anchor: anchor))
    }

    private func set(_ zoom: Zoom, transform: CGAffineTransform) {
        zoom.generation += 1
        zoom.animationStart = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zoom.plane.removeAnimation(forKey: "spaceZoom")
        zoomOutline.removeAnimation(forKey: "spaceZoom")
        zoom.plane.setAffineTransform(transform)
        zoom.header?.show(zoom.emphasize ? zoom.fullFraction(transform) : 0)
        zoomOutline.frame = zoom.rect(using: transform)
        CATransaction.commit()
    }

    private func settle(_ zoom: Zoom, at progress: CGFloat, startingEmphasis: CGFloat? = nil) {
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
        CATransaction.setDisableActions(true)
        if zoom.emphasize {
            zoom.header?.show(1 - progress, from: startingEmphasis ?? zoom.fullFraction(current), timing: animation)
        }
        zoom.plane.add(animation, forKey: "spaceZoom")
        let from = zoom.rect(using: current)
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = CGPoint(x: from.midX, y: from.midY)
        position.toValue = zoomOutline.position
        let size = CABasicAnimation(keyPath: "bounds")
        size.fromValue = CGRect(origin: .zero, size: from.size)
        size.toValue = zoomOutline.bounds
        for property in [position, size] {
            property.duration = animation.duration
            property.timingFunction = CAMediaTimingFunction(name: .linear)
        }
        let edgeMotion = CAAnimationGroup()
        edgeMotion.animations = [position, size]
        edgeMotion.duration = animation.duration
        edgeMotion.timingFunction = animation.timingFunction
        zoomOutline.add(edgeMotion, forKey: "spaceZoom")
        if zoom.id == nil, current == .identity {
            // Transparent regions of the new space reveal the glass as the plus fades away.
            CATransaction.setDisableActions(true)
            zoom.gallery.newTileLayer?.opacity = 0
            for (layer, appears) in [(liveLayout?.layer, true), (zoom.gallery.newTileLayer, false)] {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = appears ? 0 : 1
                fade.toValue = appears ? 1 : 0
                fade.duration = animation.duration * 0.35
                layer?.add(fade, forKey: "newSpace")
            }
        }
        CATransaction.commit()
    }

    private func finishMotion(capturingThumbnail: Bool = true) {
        guard let zoom = motion else { return }
        motion = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        set(zoom, transform: .identity)
        zoomEdgeHost.removeFromSuperview()
        zoom.texture.mask = zoom.textureMask
        zoom.header?.remove()
        zoom.tileImage?.removeFromSuperlayer()
        liveLayout?.layer?.setAffineTransform(.identity)
        liveLayout?.layer?.zPosition = 0
        liveLayout?.layer?.removeAnimation(forKey: "newSpace")
        if zoom.id == nil {
            zoom.gallery.newTileLayer?.removeAnimation(forKey: "newSpace")
            zoom.gallery.newTileLayer?.opacity = 1
        }
        // Commit the destination with the retiring thumbnail. Revealing the old
        // space first would redraw both live hierarchies in the handoff frame.
        let focus = mountDestination()
        zoom.gallery.setTransitionSpace(nil)
        if overview === zoom.gallery, capturingThumbnail, zoom.tileImage == nil {
            finishOpening(zoom.gallery)
        } else {
            showLiveLayout(overview == nil)
        }
        if overview !== zoom.gallery { retireGallery() }
        focus?()
        CATransaction.commit()
        if overview == nil, needsPreparation { prepareOverviewWhenIdle() }
    }

    func beginSwipe() -> Bool {
        finishFrameSlide()
        guard overview == nil, motion == nil, pinchOpening == nil, selectedID?() != nil,
              !isHiddenOrHasHiddenAncestor, !bounds.isEmpty else { return false }
        finishSwipe()
        swipe = Slide()
        return true
    }

    func slide(to destination: SwipeDestination, direction: PanelSpaceDirection) {
        guard beginSwipe() else { return }
        updateSwipe(distance: -CGFloat(direction.rawValue), destination: destination)
        endSwipe(commit: true, clicked: true)
    }

    // A second click on one of the two moving spaces can reverse the same
    // live slide. Start at the displayed position, including during settling.
    func redirectSlide(to id: UUID) -> Bool {
        guard let swipe, swipe.clicked, id == selectedID?() || id == swipe.destination?.id else { return false }
        let forward = id == swipe.destination?.id
        if forward != swipe.landing {
            swipe.offset = plane.layer?.presentation()?.affineTransform().tx ?? swipe.offset
            swipe.landing = nil
            endSwipe(commit: forward, clicked: true)
        }
        return true
    }

    func slideDistance(spaceCount: Int) -> CGFloat {
        let grid = PanelSpaceOverviewController.GridLayout(size: bounds.size, spaceCount: spaceCount)
        return bounds.width + grid.gap * bounds.width / grid.tileSize.width
    }

    func updateSwipe(distance: CGFloat, destination: SwipeDestination? = nil) {
        guard let swipe, swipe.landing == nil else { return }
        swipe.distance = distance
        let direction: PanelSpaceDirection = distance < 0 ? .next : .previous
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if swipe.direction != direction {
            let previous = stagedSwipeID
            if swipe.pull != nil {
                spaceStrip?.track(nil, progress: 0)
                spaceStrip?.layoutSubtreeIfNeeded()
            }
            unstageSwipeDestination(swipe)
            swipe.direction = direction
            swipe.destination = destination ?? makeSwipeDestination?(direction)
            if destination == nil, swipe.destination?.insertion != nil {
                let pull = PanelSpacePull()
                pull.wantsLayer = true
                pull.setAccessibilityHidden(true)
                addSubview(pull, positioned: swipe.reduceMotion ? .above : .below, relativeTo: plane)
                swipe.pull = pull
                spaceStrip?.track(nil, progress: 0)
            }
            if !swipe.reduceMotion {
                if let target = swipe.destination {
                    swipe.destinationOffset = CGFloat(direction.rawValue) * slideDistance(spaceCount: target.spaceCount)
                }
                stage(swipe, toward: direction, previous: previous)
            }
        }
        if let pull = swipe.pull {
            let gap = pull.update(distance: distance, in: bounds, reduceMotion: swipe.reduceMotion)
            if !swipe.reduceMotion {
                swipe.offset = -CGFloat(direction.rawValue) * gap
                spaceStrip?.previewInsertion(at: direction, slot: pull.slot)
            }
        } else if !swipe.reduceMotion {
            let amount = destination == nil ? min(abs(swipe.destinationOffset), abs(distance)) : 0
            swipe.offset = -CGFloat(direction.rawValue) * amount
            spaceStrip?.track(stagedSwipeID, progress: amount / max(1, abs(swipe.destinationOffset)))
        }
        updateHeaders(swipe)
        plane.layer?.setAffineTransform(.init(translationX: swipe.offset, y: 0))
        CATransaction.commit()
    }

    private func stage(_ swipe: Slide, toward direction: PanelSpaceDirection, previous: UUID?) {
        // A pull exposes only glass until release. Mount the real chooser at
        // the current displacement so the slide continues from the fingers.
        if let destination = swipe.destination, swipe.pull == nil || swipe.landing == true {
            // AppKit clips native text against view geometry. Keep both layouts
            // inside the canvas and offset the neighboring space in the compositor.
            swipeHost.frame = plane.bounds
            destination.layout.frame = swipeHost.bounds
            plane.addSubview(swipeHost)
            swipeHost.addSubview(destination.layout)
            swipeHost.layer?.sublayerTransform = CATransform3DMakeTranslation(swipe.destinationOffset, 0, 0)
        }
        showSwipeSeparators(toward: direction, incomingOffset: stagedSwipeID == nil ? nil : swipe.destinationOffset)
        if stagedSwipeID != nil { swipeHost.layoutSubtreeIfNeeded() }
        if previous != stagedSwipeID { onSwipePresentationChange?() }
        if stagedSwipeID != nil { swipeHost.displayIfNeeded() }
    }

    func endSwipe(commit: Bool, clicked: Bool = false) {
        guard let swipe, swipe.landing == nil else { return }
        let threshold = min(110, max(44, bounds.width * 0.18))
        let ready = swipe.pull?.armed ?? (abs(swipe.distance) >= threshold)
        let lands = commit && swipe.destination != nil && (clicked || ready)
        swipe.landing = lands
        swipe.clicked = clicked
        let target = lands ? -swipe.destinationOffset : 0
        guard let layer = plane.layer, !swipe.reduceMotion, window?.isVisible == true,
              abs(target - swipe.offset) > 0.5 || (!clicked && spaceStrip?.showingLens == true) else { finishSwipe(); return }
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = swipe.offset
        animation.toValue = target
        animation.duration = clicked ? 0.32 * sqrt(abs(target - swipe.offset) / abs(swipe.destinationOffset))
            : (lands && swipe.pull == nil ? 0.22 : 0.28)
        animation.timingFunction = clicked ? CAMediaTimingFunction(name: .easeInEaseOut)
            : CAMediaTimingFunction(controlPoints: 0.16, 0.84, 0.34, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        swipe.generation += 1
        let generation = swipe.generation
        CATransaction.setCompletionBlock { [weak self, weak swipe] in
            Task { @MainActor in
                guard let self, let swipe, self.swipe === swipe, swipe.generation == generation else { return }
                self.finishSwipe()
            }
        }
        if let pull = swipe.pull, let direction = swipe.direction {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.duration = 0.1
            fade.fromValue = pull.alphaValue
            pull.alphaValue = 0
            pull.layer?.add(fade, forKey: "release")
            if lands {
                stage(swipe, toward: direction, previous: nil)
                fade.fromValue = 0
                swipeHost.layer?.add(fade, forKey: "release")
            }
        }
        layer.setAffineTransform(.init(translationX: target, y: 0))
        layer.add(animation, forKey: "spaceSwipe")
        updateHeaders(swipe)
        spaceStrip?.track(stagedSwipeID, progress: lands ? 1 : 0, timing: animation,
                          insertion: swipe.destination?.insertion, clicked: clicked)
        CATransaction.commit()
    }

    func cancelSwipe() {
        finishFrameSlide()
        finishSwipe(allowSelection: false)
    }

    func finishClickTransition() {
        finishFrameSlide()
        if swipe?.clicked == true { finishSwipe() }
    }

    func slideFrames(_ slide: PanelFrameSlide, animate: () -> Void) {
        frameSlide = slide
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak slide] in
            Task { @MainActor in
                guard let self, let slide, self.frameSlide === slide else { return }
                self.finishFrameSlide()
            }
        }
        addSubview(slide.view)
        if !slide.closesInPlace { plane.layer?.opacity = 0 }
        effectiveAppearance.performAsCurrentDrawingAppearance(animate)
        CATransaction.commit()
    }

    func finishFrameSlide() {
        guard let frameSlide else { return }
        self.frameSlide = nil
        PanelLayout.withoutAnimation {
            frameSlide.finish()
            plane.layer?.opacity = 1
            frameSlide.view.removeFromSuperview()
            spaceStrip?.finishMotion()
        }
        if needsPreparation { prepareOverviewWhenIdle() }
    }

    private func finishSwipe(allowSelection: Bool = true) {
        guard let swipe else { return }
        let hadStagedLayout = stagedSwipeID != nil
        self.swipe = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plane.layer?.removeAnimation(forKey: "spaceSwipe")
        spaceStrip?.track(nil, progress: 0)
        if allowSelection, swipe.landing == true { swipe.destination?.select() }
        unstageSwipeDestination(swipe)
        plane.layer?.setAffineTransform(.identity)
        if hadStagedLayout { onSwipePresentationChange?() }
        CATransaction.commit()
        if needsPreparation { prepareOverviewWhenIdle() }
    }

    // Reuse the slide's original timeline if keyboard focus comes back
    // during settling. A pull has no second header until release.
    private func updateHeaders(_ swipe: Slide) {
        let start = swipe.pull == nil ? swipe.progress : 0
        let end = swipe.landing.map { $0 ? CGFloat(1) : 0 } ?? start
        let timing = swipe.landing == nil ? nil : plane.layer?.animation(forKey: "spaceSwipe") as? CABasicAnimation
        swipe.outgoing?.show(1 - end, from: 1 - start, timing: timing)
        swipe.incoming?.show(end, from: start, timing: timing)
    }

    func updateTransitionFocus(panelHasFocus: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let motion, !panelHasFocus {
            motion.focusLeftPanel = true
            motion.emphasize = false
            motion.header?.show(0)
        }
        guard let swipe, stagedSwipeID != nil, let destination = swipe.destination else { return }
        if destination.isFrameDrag {
            if panelHasFocus, swipe.clearDragEmphasis == nil {
                swipe.clearDragEmphasis = destination.focusHeader.holdFocusAppearance()
            }
            return
        }
        let source = panelHasFocus ? liveHeader?() : nil
        if source !== swipe.source {
            swipe.outgoing?.remove()
            swipe.source = source
            swipe.outgoing = source.flatMap { PanelHeaderFade(live: $0) }
        }
        let focusDestination = panelHasFocus || (destination.insertion != nil && swipe.pull == nil)
        if !focusDestination {
            swipe.incoming?.remove()
            swipe.incoming = nil
        } else if swipe.incoming == nil {
            swipe.incoming = PanelHeaderFade(live: destination.focusHeader)
        }
        updateHeaders(swipe)
    }

    private func unstageSwipeDestination(_ swipe: Slide) {
        swipe.pull?.removeFromSuperview()
        swipe.pull = nil
        swipe.destinationOffset = 0
        swipeHost.layer?.removeAnimation(forKey: "release")
        swipe.clearDragEmphasis?()
        swipe.clearDragEmphasis = nil
        swipe.incoming?.remove()
        swipe.outgoing?.remove()
        swipe.incoming = nil
        swipe.outgoing = nil
        swipe.source = nil
        if let layout = swipe.destination?.layout, layout.superview === swipeHost { layout.removeFromSuperview() }
        swipeHost.removeFromSuperview()
        swipeSeparator.removeFromSuperlayer()
        swipeIncomingSeparator.removeFromSuperlayer()
    }

    private func showSwipeSeparators(toward direction: PanelSpaceDirection, incomingOffset: CGFloat?) {
        let width = PanelFrameBorder.width
        let panelBounds = plane.bounds
        let x = direction == .next ? panelBounds.maxX : panelBounds.minX - width
        swipeSeparator.frame = CGRect(x: x, y: panelBounds.minY, width: width, height: panelBounds.height)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            swipeSeparator.backgroundColor = PanelFrameBorder.restingDividerColor.cgColor
        }
        plane.layer?.addSublayer(swipeSeparator)
        if let incomingOffset {
            let incomingX = (direction == .next ? panelBounds.minX - width : panelBounds.maxX) + incomingOffset
            swipeIncomingSeparator.frame = CGRect(x: incomingX, y: panelBounds.minY, width: width, height: panelBounds.height)
            swipeIncomingSeparator.backgroundColor = swipeSeparator.backgroundColor
            plane.layer?.addSublayer(swipeIncomingSeparator)
        }
    }

    @objc private func magnifyPanel(_ sender: NSMagnificationGestureRecognizer) {
        magnify(state: sender.state, amount: sender.magnification, at: sender.location(in: self))
    }

    func magnify(state: NSGestureRecognizer.State, amount: CGFloat, at point: NSPoint) {
        if state == .began {
            cancelSwipe()
            pinchOpening = overview == nil
            pinchOrigin = overview == nil && window?.firstResponder !== self ? window?.firstResponder : nil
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
                overview?.showKeyboardFocus(false)
                if let zoom = motion, zoom.id == id {
                    if overview == nil {
                        finishPendingMount(restoringFocus: false)
                        _ = makeOverview?(zoom.gallery, true)
                        zoom.gallery.view.setAccessibilityHidden(false)
                        zoom.gallery.focusSelection(from: .pointer)
                    }
                    overview = zoom.gallery
                    showLiveLayout(zoom.tileImage == nil)
                    pinchStart = 1 - zoom.fullFraction(zoom.current)
                } else {
                    let focused = liveHeader?()?.showsFocus == true
                    guard let gallery = overview ?? mount() else { return }
                    let zoom = gallery.thumbnailRect(for: id, in: self).flatMap {
                        prepare(in: gallery, id: id, tile: $0, shrinking: opening, allowCapture: !opening)
                    }
                    if opening { zoom?.emphasize = focused }
                    if zoom == nil, opening { finishOpening(gallery) }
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
                if opening { restoringPinch = pinchOrigin }
                overview?.selectSpace(id, .pointer)
                restoringPinch = nil
            }
        default: break
        }
    }

#if EDIT_AGENT_CHECKS
    var preparedOverviewForCheck: PanelSpaceOverviewController? { cachedGallery }
    var zoomBitmapForCheck: CGImage? {
        guard let contents = motion?.tileImage?.contents else { return nil }
        return (contents as! CGImage)
    }
    var zoomHeaderForCheck: CALayer? { motion?.header?.layer }
    var outgoingHeaderForCheck: CALayer? { swipe?.outgoing?.layer }
    var incomingHeaderForCheck: CALayer? { swipe?.incoming?.layer }
    var swipeLayerForCheck: CALayer? { plane.layer }
    var swipeSeparatorForCheck: CALayer? { swipeSeparator.superlayer == nil ? nil : swipeSeparator }
    var swipeIncomingSeparatorForCheck: CALayer? { swipeIncomingSeparator.superlayer == nil ? nil : swipeIncomingSeparator }
    var swipeDestinationOffsetForCheck: CGFloat? {
        stagedSwipeID == nil ? nil : swipeHost.layer?.sublayerTransform.m41
    }
    var zoomContentLayerForCheck: CALayer? { motion?.tileImage ?? liveLayout?.layer }
    var zoomPlaneForCheck: CALayer? { motion?.plane }
    var zoomFrameForCheck: CGRect? { motion.map { $0.rect(using: $0.current) } }
    var zoomOutlineForCheck: CALayer? { zoomEdgeHost.superview == nil ? nil : zoomOutline }
#endif
}
