import AppKit

@MainActor
public final class EditorDocumentWindow: NSWindow {
    private var slidingPanelCount = 0
    public weak var headerView: NSView?
    public var headerButtons: [NSButton] = []

    private func visibleButton(_ index: Int) -> NSButton? {
        guard headerButtons.indices.contains(index), !headerButtons[index].isHiddenOrHasHiddenAncestor else { return nil }
        return headerButtons[index]
    }

    public override func accessibilityCloseButton() -> Any? { visibleButton(0) ?? super.accessibilityCloseButton() }
    public override func accessibilityMinimizeButton() -> Any? { visibleButton(1) ?? super.accessibilityMinimizeButton() }
    public override func accessibilityFullScreenButton() -> Any? { visibleButton(2) ?? super.accessibilityFullScreenButton() }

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

    public override func becomeKey() {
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
