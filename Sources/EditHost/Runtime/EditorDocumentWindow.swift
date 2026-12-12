import AppKit

@MainActor
public final class EditorDocumentWindow: NSWindow {
    private weak var titlebarTrackingView: NSView?
    private var titlebarTrackingArea: NSTrackingArea?
    private var titlebarLayoutObservation: NSKeyValueObservation?
    private var slidingPanelCount = 0
    public weak var focusedPanelView: NSView?
    public var showPanelControlFocusForCheck = false
    public var onResponderChanged: ((NSResponder?) -> Void)?
    public var responderWillChange: ((NSResponder?) -> (() -> Void))?
    public var onKeyStatusChange: ((Bool) -> Void)?
    public var onScrollWheel: ((NSEvent, NSPoint) -> Bool)?

    public func slidePanel(_ item: NSSplitViewItem, collapsed: Bool, completion: (@MainActor @Sendable () -> Void)? = nil) {
        slidingPanelCount += 1
        // Finder's sidebar action uses a 300 ms implicit split-item transition.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.allowsImplicitAnimation = true
            item.isCollapsed = collapsed
            item.viewController.view.window?.layoutIfNeeded()
        } completionHandler: { [weak self] in
            Task { @MainActor in
                self?.slidingPanelCount -= 1
                completion?()
            }
        }
    }

    public override func disableCursorRects() {
        // The split and its nested splits request a window-wide live-resize cursor
        // even for a programmatic slide. The toolbar still accepts normal pointer input.
        if slidingPanelCount > 0 && !inLiveResize && NSEvent.pressedMouseButtons == 0 { return }
        super.disableCursorRects()
    }

    public func trackTitlebarPointer() {
        titlebarLayoutObservation = observe(\.contentLayoutRect, options: [.initial]) { window, _ in
            MainActor.assumeIsolated { window.updateTitlebarTrackingArea() }
        }
    }

    public override func becomeKey() {
        updateTitlebarTrackingArea()
        super.becomeKey()
        onKeyStatusChange?(true)
    }

    public override func resignKey() {
        super.resignKey()
        onKeyStatusChange?(false)
    }

    public var showsPanelControlFocus: Bool { showPanelControlFocusForCheck || isKeyWindow }

    @discardableResult
    public override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let finish = responderWillChange?(responder)
        guard super.makeFirstResponder(responder) else { return false }
        finish?()
        return true
    }

    public override func cursorUpdate(with event: NSEvent) {
        if (NSApp as? EditApplication)?.updatePointerCursor(in: self) == true { return }
        super.cursorUpdate(with: event)
    }

    private func updateTitlebarTrackingArea() {
        guard let view = contentView?.superview else { return }
        let top = contentLayoutRect.maxY
        let titlebar = NSRect(x: 0, y: top, width: frame.width, height: max(0, frame.height - top))
        let rect = view.convert(titlebar, from: nil).intersection(view.bounds)
        if titlebarTrackingView === view, titlebarTrackingArea?.rect == rect { return }
        if let area = titlebarTrackingArea { titlebarTrackingView?.removeTrackingArea(area) }
        titlebarTrackingView = view
        titlebarTrackingArea = nil
        guard !rect.isEmpty else { return }
        let area = NSTrackingArea(rect: rect, options: [.cursorUpdate, .activeInActiveApp], owner: self, userInfo: nil)
        view.addTrackingArea(area)
        titlebarTrackingArea = area
    }

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, routeScrollWheel(event, at: event.locationInWindow) { return }
        super.sendEvent(event)
    }

    public func routeScrollWheel(_ event: NSEvent, at location: NSPoint) -> Bool {
        onScrollWheel?(event, location) ?? false
    }

    // Focused controls get Escape before it reaches these window-level fallbacks.
    public override func cancelOperation(_ sender: Any?) {
        guard !isFullScreenEscape(NSApp.currentEvent) else { return }
        super.cancelOperation(sender)
    }

    public override func keyDown(with event: NSEvent) {
        guard !isFullScreenEscape(event) else { return }
        super.keyDown(with: event)
    }

    private func isFullScreenEscape(_ event: NSEvent?) -> Bool {
        styleMask.contains(.fullScreen) && event?.type == .keyDown && event?.keyCode == 53
    }
}
