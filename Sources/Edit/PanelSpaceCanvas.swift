import AppKit

/// Hosts the live layout and the gallery in the same panel coordinate system.
@MainActor
final class PanelSpaceCanvas: NSView {
    var makeOverview: (() -> PanelSpaceOverviewController?)?
    var selectedID: (() -> UUID?)?
    var returnToSpace: ((UUID) -> Void)?
    var modeChanged: (() -> Void)?
    private(set) var overview: PanelSpaceOverviewController?
    private weak var liveLayout: NSView?
    private var motion: Zoom?
    private var pinchOpening: Bool?
    private var pinchID: UUID?
    private var pinchProgress: CGFloat = 0
    private var pinchStarted = false

    @MainActor private final class Zoom {
        let gallery: PanelSpaceOverviewController
        let image: NSImageView
        let full: NSRect
        let tile: NSRect

        init(gallery: PanelSpaceOverviewController, image: NSImageView, full: NSRect, tile: NSRect) {
            self.gallery = gallery
            self.image = image
            self.full = full
            self.tile = tile
        }

        func frame(at progress: CGFloat) -> NSRect {
            NSRect(x: full.minX + (tile.minX - full.minX) * progress,
                   y: full.minY + (tile.minY - full.minY) * progress,
                   width: full.width + (tile.width - full.width) * progress,
                   height: full.height + (tile.height - full.height) * progress)
        }
    }

    func install(_ layout: NSView) {
        clipsToBounds = true
        liveLayout = layout
        layout.frame = bounds
        layout.autoresizingMask = [.width, .height]
        addSubview(layout)
        let pinch = NSMagnificationGestureRecognizer(target: self, action: #selector(magnifyPanel(_:)))
        addGestureRecognizer(pinch)
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { finishMotion(); pinchOpening = nil }
        super.setFrameSize(newSize)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit != nil && overview == nil && motion != nil ? self : hit
    }

    func open() {
        guard overview == nil, let gallery = mount(), let id = selectedID?() else { return }
        if let zoom = prepareZoom(in: gallery, id: id, at: 0) { settle(zoom, at: 1) }
    }

    func close(to id: UUID?, perform: () -> Void) {
        finishMotion()
        pinchOpening = nil
        guard let gallery = overview else { perform(); return }
        let zoom = id.flatMap { prepareZoom(in: gallery, id: $0, at: 1) }
        let newTile = id == nil ? gallery.newTileRect(in: self) : nil
        overview = nil
        liveLayout?.isHidden = false
        modeChanged?()
        perform()
        if let zoom { settle(zoom, at: 0) }
        else if let newTile, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                let layout = liveLayout, let snapshot = PanelThumbnail.capture(layout, maxSize: PanelThumbnail.spaceSize) {
            let zoom = prepareZoom(in: gallery, tile: newTile, snapshot: snapshot, at: 1)
            settle(zoom, at: 0)
        }
        else { gallery.view.removeFromSuperview() }
    }

    func dismissImmediately() {
        finishMotion()
        pinchOpening = nil
        overview?.view.removeFromSuperview()
        overview = nil
        liveLayout?.isHidden = false
        modeChanged?()
    }

    private func mount() -> PanelSpaceOverviewController? {
        finishMotion()
        guard let gallery = makeOverview?() else { return nil }
        overview = gallery
        gallery.view.frame = bounds
        gallery.view.autoresizingMask = [.width, .height]
        addSubview(gallery.view)
        liveLayout?.isHidden = true
        gallery.focusSelection()
        modeChanged?()
        return gallery
    }

    private func prepareZoom(in gallery: PanelSpaceOverviewController, id: UUID, at progress: CGFloat) -> Zoom? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        gallery.revealSpace(id)
        guard let tile = gallery.thumbnailRect(for: id, in: self), !tile.isEmpty,
              let preview = gallery.spaces.first(where: { $0.id == id }) else { return nil }
        let snapshot = preview.snapshot ?? NSImage(size: tile.size, flipped: true) { rect in
            preview.layout.draw(in: rect)
            return true
        }
        gallery.setTransitionSpace(id)
        return prepareZoom(in: gallery, tile: tile, snapshot: snapshot, at: progress)
    }

    private func prepareZoom(in gallery: PanelSpaceOverviewController, tile: NSRect,
                             snapshot: NSImage, at progress: CGFloat) -> Zoom {
        let image = NSImageView()
        image.image = snapshot
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.setAccessibilityElement(false)
        image.identifier = .init("Edit.Panel.SpaceZoom")
        let zoom = Zoom(gallery: gallery, image: image, full: bounds, tile: tile)
        image.frame = zoom.frame(at: progress)
        addSubview(image)
        motion = zoom
        return zoom
    }

    private func settle(_ zoom: Zoom, at progress: CGFloat) {
        guard window?.isVisible == true else { finishMotion(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.20
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            zoom.image.animator().frame = zoom.frame(at: progress)
        } completionHandler: { [weak self, weak zoom] in
            Task { @MainActor in
                guard let self, let zoom, self.motion === zoom else { return }
                self.finishMotion()
            }
        }
    }

    private func finishMotion() {
        guard let zoom = motion else { return }
        motion = nil
        zoom.image.removeFromSuperview()
        zoom.gallery.setTransitionSpace(nil)
        if overview !== zoom.gallery { zoom.gallery.view.removeFromSuperview() }
    }

    @objc private func magnifyPanel(_ sender: NSMagnificationGestureRecognizer) {
        magnify(state: sender.state, amount: sender.magnification, at: sender.location(in: self))
    }

    func magnify(state: NSGestureRecognizer.State, amount: CGFloat, at point: NSPoint) {
        if state == .began {
            finishMotion()
            pinchOpening = overview == nil
            pinchID = overview?.spaceID(at: point, in: self) ?? selectedID?()
            pinchProgress = 0
            pinchStarted = false
        }
        guard let opening = pinchOpening, let id = pinchID else { return }
        switch state {
        case .began, .changed:
            let progress = min(1, max(0, (opening ? -amount : amount) / 0.45))
            guard progress > 0.01 || pinchProgress > 0 else { return }
            if !pinchStarted {
                guard let gallery = overview ?? mount() else { return }
                pinchStarted = true
                _ = prepareZoom(in: gallery, id: id, at: opening ? 0 : 1)
            }
            pinchProgress = progress
            if let motion { motion.image.frame = motion.frame(at: opening ? progress : 1 - progress) }
        case .ended, .cancelled, .failed:
            pinchOpening = nil
            let commit = state == .ended && pinchProgress >= 0.45
            guard pinchStarted else { return }
            let endsInGallery = opening ? commit : !commit
            if endsInGallery {
                if let motion { settle(motion, at: 1) }
            } else if let gallery = overview {
                overview = nil
                liveLayout?.isHidden = false
                modeChanged?()
                returnToSpace?(id)
                if let motion { settle(motion, at: 0) }
                else { gallery.view.removeFromSuperview() }
            }
        default: break
        }
    }
}
