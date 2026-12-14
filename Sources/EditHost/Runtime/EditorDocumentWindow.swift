import AppKit

@MainActor
public final class EditorDocumentWindow: NotchWindow {
    // AppKit installs the tab bar as the document window’s only bottom accessory.
    public private(set) weak var tabAccessory: NSTitlebarAccessoryViewController?
    // AppKit can reinstall the same controller with our .right alignment
    // after the group shrinks to one window and grows again.
    private weak var previousTabAccessory: NSTitlebarAccessoryViewController?
    private var groupObservation: NSKeyValueObservation?
    public var tabsChanged: (() -> Void)?
    public var createTab: (() -> Void)?

    public override func newWindowForTab(_ sender: Any?) {
        createTab?()
    }

    public override func addTitlebarAccessoryViewController(_ child: NSTitlebarAccessoryViewController) {
        guard child === previousTabAccessory || child.layoutAttribute == .bottom,
              usesCameraBand || (tabGroup?.windows.count ?? 0) > 1 else {
            super.addTitlebarAccessoryViewController(child)
            return
        }
        previousTabAccessory = child
        tabAccessory = child
        child.layoutAttribute = .right
        sizeTabAccessory()
        // Only the selected window has the actual bar, initially sized
        // for a bottom accessory. Preserve its intrinsic height on insertion.
        let autoresizes = child.view.autoresizesSubviews
        child.view.autoresizesSubviews = false
        super.addTitlebarAccessoryViewController(child)
        child.view.autoresizesSubviews = autoresizes
        sizeTabAccessory()
        // Tearing off a tab can bypass removeTitlebarAccessoryViewController.
        groupObservation = tabGroup?.observe(\.windows) { [weak self] _, _ in
            DispatchQueue.main.async { self?.checkTabs() }
        }
        tabsChanged?()
    }

    public override func removeTitlebarAccessoryViewController(at index: Int) {
        let removingTabs = styleMask.contains(.titled) && titlebarAccessoryViewControllers[index] === tabAccessory
        super.removeTitlebarAccessoryViewController(at: index)
        if removingTabs { clearTabs() }
    }

    private func checkTabs() {
        if tabGroup?.isTabBarVisible != true { clearTabs() }
        updateSingleTabBar()
    }

    // toggleTabBar persists a preference for every future Edit window.
    // Only change this group's presentation while it occupies the camera band.
    public func updateSingleTabBar() {
        let show = usesCameraBand
        guard show || tabAccessory != nil,
              let group = tabGroup, group.windows.count == 1, group.windows.first === self,
              group.isTabBarVisible != show,
              let setter = class_getInstanceMethod(type(of: group), NSSelectorFromString("setTabBarVisible:")),
              let types = method_getTypeEncoding(setter), String(cString: types) == "v20@0:8B16" else { return }
        group.setValue(show, forKey: "tabBarVisible")
    }

    private func clearTabs() {
        groupObservation = nil
        tabAccessory = nil
        tabsChanged?()
    }

    public func sizeTabAccessory() {
        guard let view = tabAccessory?.view else { return }
        // The three buttons travel with the tab bar, even when their host is offscreen.
        let zoom = standardWindowButton(.zoomButton)
        let leading = zoom.map { $0.convert($0.bounds, to: nil).maxX } ?? 72
        let width = max(1, frame.width - leading)
        if view.frame.width != width { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        if view.subviews.count == 1, let bar = view.subviews.first, bar.frame.height < view.bounds.height {
            let y = floor(view.bounds.midY - bar.frame.height / 2)
            if bar.frame.minY != y { bar.setFrameOrigin(NSPoint(x: bar.frame.minX, y: y)) }
        }
    }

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
        layoutIfNeeded()
        slidingPanelCount += 1
        // Finder's sidebar action uses a 300 ms implicit split-item transition.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.allowsImplicitAnimation = true
            item.isCollapsed = collapsed
            self.layoutIfNeeded()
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
