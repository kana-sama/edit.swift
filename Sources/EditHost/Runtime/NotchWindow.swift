//
// Copyright © 2026 Turing Software, LLC. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

// Adapted for Edit from UTM PR 7885. Modified for Swift 6,
// document tabs, and the native titlebar.
import AppKit

/// Reclaim the camera band for full-screen documents. AppKit controls
/// tile geometry and the window server controls the menu backdrop. Keep
/// the standard frame unless both integrations are available.
public class NotchWindow: NSWindow {
    // Incoming native tabs can be ordered before didBecomeKey or willEnter.
    // Only an explicit exit should release an already integrated frame.
    private var leavingFullScreen = false

    /// Set between entering and exiting full screen, the style mask is not enough as it changes before the space does.
    private var isInFullScreenSpace: Bool = false

    // The delegate receives AppKit's actual policy even when it differs
    // from the global preference. A visible menu owns the whole band.
    public var permitsCameraBand = true
    @_spi(Checks) public var simulatedFullScreenDisplay: NSRect?
    @_spi(Checks) public private(set) var lastReshapeContent: NSRect?

    /// Full screen space where the menu bar is currently hidden by us.
    private var menuBarHiddenSpaceID: UInt64?

    /// Presentation options of our full screen space, which let the menu bar be revealed.
    private var menuBarRevealablePresentationOptions: NSApplication.PresentationOptions?

    private var topEdgeEventMonitor: Any?

    /// Set while the presentation options of the application are ours rather than the ones of the full screen space.
    private var isPresentationOptionsForced: Bool = false

    /// AppKit applies the presentation options of the full screen space again when it changes spaces or menus.
    private var presentationOptionsObservation: NSKeyValueObservation?

    private var cameraDisplay: (bounds: NSRect, inset: CGFloat)? {
        guard permitsCameraBand else { return nil }
        if let simulatedFullScreenDisplay { return (simulatedFullScreenDisplay, 33) }
        guard let screen, isCameraHousingAreaUsable else { return nil }
        return (screen.frame, screen.safeAreaInsets.top)
    }

    private var inCameraSession: Bool {
        !leavingFullScreen && (simulatedFullScreenDisplay != nil || isInFullScreenSpace || styleMask.contains(.fullScreen))
    }

    public var cameraBandHeight: CGFloat? {
        guard inCameraSession, let display = cameraDisplay, frame == display.bounds else { return nil }
        return display.inset
    }

    public var usesCameraBand: Bool { cameraBandHeight != nil }

    @_spi(Checks) public static var cameraFrameHooksAvailable: Bool { FullScreenFrameHook.isInstalled }

    private var isCameraHousingAreaUsable: Bool {
        guard permitsCameraBand, let screen, screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              left.maxX < right.minX,
              !UserDefaults.standard.bool(forKey: "AppleMenuBarVisibleInFullscreen") else { return false }
        return SkyLight.shared != nil && FullScreenFrameHook.isInstalled && MenuBarReveal.isObserving
    }

    private var menuFadeLink: CADisplayLink?

    private var fullScreenToolbarWindow: NSWindow? {
        guard let spaceID = menuBarHiddenSpaceID, let skyLight = SkyLight.shared else {
            return nil
        }
        if let host = (self as? EditorDocumentWindow)?.tabAccessory?.view.window,
           host !== self, host.className == "NSToolbarFullScreenWindow" { return host }
        return NSApp.windows.first { window in
            window !== self && window.className == "NSToolbarFullScreenWindow" && skyLight.spaceID(for: window) == spaceID
        }
    }

    public override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willEnterFullScreen), name: NSWindow.willEnterFullScreenNotification, object: self)
        center.addObserver(self, selector: #selector(didEnterFullScreen), name: NSWindow.didEnterFullScreenNotification, object: self)
        center.addObserver(self, selector: #selector(updateMenuBarHidden), name: NSWindow.didResizeNotification, object: self)
        center.addObserver(self, selector: #selector(willLeaveFullScreen), name: NSWindow.willExitFullScreenNotification, object: self)
        center.addObserver(self, selector: #selector(willLeaveFullScreen), name: NSWindow.willCloseNotification, object: self)
        center.addObserver(self, selector: #selector(didExitFullScreen), name: NSWindow.didExitFullScreenNotification, object: self)
        center.addObserver(self, selector: #selector(menuBarRevealDidChange), name: MenuBarReveal.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(otherWindowDidChangeOcclusionState), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(activateTab), name: NSWindow.didBecomeKeyNotification, object: self)
        center.addObserver(self, selector: #selector(activateTab), name: NSWindow.didChangeScreenNotification, object: self)
        center.addObserver(self, selector: #selector(updatePresentationOptions), name: NSWindow.didResignKeyNotification, object: self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError() }

    public override func toggleFullScreen(_ sender: Any?) {
        if !styleMask.contains(.fullScreen) {
            // installs our hooks before AppKit asks for the full screen frame
            _ = isCameraHousingAreaUsable
        }
        super.toggleFullScreen(sender)
    }

    // The controller owns frame changes until it finishes comparing the
    // result with its target. Never veto those changes during validation.
    fileprivate var validatingTile = false

    public override func constrainFrameRect(_ proposed: NSRect, to screen: NSScreen?) -> NSRect {
        if inCameraSession, proposed == cameraDisplay?.bounds,
           screen == nil || screen === self.screen || simulatedFullScreenDisplay != nil {
            return proposed
        }
        return super.constrainFrameRect(proposed, to: screen)
    }

    private func isInsetFrame(_ rect: NSRect, on display: (bounds: NSRect, inset: CGFloat)) -> Bool {
        rect.origin == display.bounds.origin && rect.width == display.bounds.width &&
            abs(display.bounds.height - rect.height - display.inset) <= 1
    }

    public override func setFrame(_ proposed: NSRect, display flag: Bool) {
        // After fitting the tile, ordering the selected tab front can apply
        // the menu inset a second time, outside the controller's resize.
        if !validatingTile, inCameraSession, let display = cameraDisplay, frame == display.bounds,
           proposed == frame || isInsetFrame(proposed, on: display) {
            if flag { self.display() }
            return
        }
        super.setFrame(proposed, display: flag)
    }

    // Selection may start with a window already fitted to the safe area,
    // before it had a screen or received the full-screen style mask.
    private var restoringBand = false
    public func synchronizeCameraFrame() {
        guard !restoringBand, !validatingTile, inCameraSession,
              isKeyWindow || simulatedFullScreenDisplay != nil,
              let display = cameraDisplay, isInsetFrame(frame, on: display) else { return }
        if simulatedFullScreenDisplay == nil {
            guard SkyLight.shared?.fullScreenSpaceID(for: self) != nil else { return }
            if let tile = FullScreenFrameHook.tileFrame(for: self), !tile.isEmpty,
               Self.cameraFit(frame.size, tile: tile, display: NSRect(origin: tile.origin, size: display.bounds.size),
                              inset: display.inset) != display.bounds.size { return }
        }
        restoringBand = true
        defer { restoringBand = false }
        super.setFrame(display.bounds, display: false)
    }

    fileprivate func tileContentFrame(_ content: NSRect, in tile: NSRect) -> NSRect {
        guard !leavingFullScreen, let (display, inset) = cameraDisplay else { return content }
        // The controller can give us Space-local coordinates. Use the tile's
        // origin and only reclaim the band directly above a full-width document.
        let bounds = NSRect(origin: tile.origin, size: display.size)
        let size = Self.cameraFit(content.size, tile: tile, display: bounds, inset: inset)
        let target = size != content.size && content.minX == tile.minX &&
            (content.minY == tile.minY || content.maxY == bounds.maxY) ? bounds : content
        if simulatedFullScreenDisplay != nil { lastReshapeContent = target }
        return target
    }

    @_spi(Checks) public static func cameraFit(_ requested: NSSize, tile: NSRect, display: NSRect, inset: CGFloat) -> NSSize {
        // The menu separator can add one point to the camera inset.
        guard inset > 0, tile.origin == display.origin, tile.width == display.width,
              tile.height == display.height || abs(display.height - tile.height - inset) <= 1,
              requested.width == display.width,
              abs(display.height - requested.height - inset) <= 1 else { return requested }
        return display.size
    }

    fileprivate func fullScreenFrame(forAppKitFrame frame: NSRect) -> NSRect {
        guard isCameraHousingAreaUsable, let screen,
              let tile = FullScreenFrameHook.tileFrame(for: self) else { return frame }
        if tile == screen.frame { return screen.frame }
        let size = Self.cameraFit(frame.size, tile: tile, display: screen.frame, inset: screen.safeAreaInsets.top)
        return size == screen.frame.size && frame.origin == screen.frame.origin ? screen.frame : frame
    }

    @objc private func willEnterFullScreen() {
        leavingFullScreen = false
        _ = isCameraHousingAreaUsable
    }

    private var pendingTabRefresh: Task<Void, Never>?

    // The last tab loses its titlebar accessory while AppKit is still replacing
    // the toolbar window. Recover the selected document after that replacement.
    public func cameraTabsChanged() {
        guard inCameraSession, cameraDisplay != nil else { return }
        pendingTabRefresh?.cancel()
        pendingTabRefresh = Task { [weak self] in
            for delay in [0, 80, 320] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.isKeyWindow, self.inCameraSession else { return }
                self.activateTab()
                // Closing the last sibling can discard the reveal host without
                // delivering its final hide notification.
                if delay == 320, (self.tabGroup?.windows.count ?? 1) == 1,
                   let screen = self.screen, let id = self.menuBarHiddenSpaceID,
                   NSEvent.mouseLocation.y < screen.frame.maxY - screen.safeAreaInsets.top - 48,
                   NSApp.mainMenu?.highlightedItem == nil, MenuBarReveal.state(inSpace: id).isMenuBarRevealed {
                    MenuBarReveal.update(inSpace: id, menu: false, toolbar: false, duration: 0.16)
                }
            }
        }
    }

    @objc private func activateTab() {
        synchronizeCameraFrame()
        if usesCameraBand { isInFullScreenSpace = true }
        if isInFullScreenSpace { updateMenuBarHidden() }
        updatePresentationOptions()
        applyMenuBarReveal()
    }

    @objc private func didEnterFullScreen() {
        leavingFullScreen = false
        isInFullScreenSpace = true
        updateMenuBarHidden()
    }

    @objc private func willLeaveFullScreen() {
        pendingTabRefresh?.cancel()
        leavingFullScreen = true
        isInFullScreenSpace = false
        showMenuBar()
    }

    // Failed transitions do not deliver the matching didEnter/didExit notification.
    public func cameraTransitionFailed(stillFullScreen: Bool) {
        leavingFullScreen = false
        isInFullScreenSpace = stillFullScreen
        if stillFullScreen {
            activateTab()
        } else {
            permitsCameraBand = true
            showMenuBar()
        }
    }

    @objc private func didExitFullScreen() {
        // A later tab selection can enter another Space before willEnter.
        leavingFullScreen = false
        permitsCameraBand = true
    }

    /// Hides the menu bar of our full screen space if and only if we are covered by it.
    @objc private func updateMenuBarHidden() {
        guard isInFullScreenSpace, isCameraHousingAreaUsable, frame == screen?.frame,
              let skyLight = SkyLight.shared, let spaceID = skyLight.fullScreenSpaceID(for: self) else {
            showMenuBar()
            return
        }
        guard menuBarHiddenSpaceID != spaceID else {
            return
        }
        showMenuBar()
        menuBarHiddenSpaceID = spaceID
        MenuBarReveal.track(spaceID)
        let options = NSApp.presentationOptions
        menuBarRevealablePresentationOptions = options.contains(.hideMenuBar)
            ? [.fullScreen, .autoHideDock, .autoHideMenuBar, .autoHideToolbar] : options
        presentationOptionsObservation = NSApp.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.updatePresentationOptions()
            }
        }
        topEdgeEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerDidMove() }
            return event
        }
        // Inherit the Space's reveal request even during a tab switch.
        updatePresentationOptions()
        applyMenuBarReveal()
    }

    @objc private func showMenuBar() {
        guard let spaceID = menuBarHiddenSpaceID else {
            return
        }
        stopMenuFade()
        if let topEdgeEventMonitor = topEdgeEventMonitor {
            NSEvent.removeMonitor(topEdgeEventMonitor)
            self.topEdgeEventMonitor = nil
        }
        presentationOptionsObservation = nil
        let successor = NSApp.windows.compactMap { $0 as? NotchWindow }.first {
            guard $0 !== self, $0.usesCameraBand else { return false }
            if let group = self.tabGroup, $0.tabGroup === group { return true }
            return ($0.isKeyWindow || $0.isVisible) &&
                ($0.menuBarHiddenSpaceID == spaceID || SkyLight.shared?.fullScreenSpaceID(for: $0) == spaceID)
        }
        if let successor {
            // Do not undo another tab's presentation options during teardown.
            isPresentationOptionsForced = false
            successor.cameraTabsChanged()
        } else {
            CameraMenuReveal.setToolbar(fullScreenToolbarWindow, hidden: false)
            menuBarHiddenSpaceID = nil
            updatePresentationOptions()
            MenuBarReveal.clear(inSpace: spaceID)
            SkyLight.shared?.setMenuBarAlpha(1, inSpace: spaceID)
        }
        menuBarRevealablePresentationOptions = nil
        menuBarHiddenSpaceID = nil
    }

    @objc private func updatePresentationOptions() {
        guard let revealableOptions = menuBarRevealablePresentationOptions else {
            return
        }
        // the menu bar is only kept hidden for the space we are in, but what we did must be undone in any case
        let options: NSApplication.PresentationOptions?
        if isKeyWindow, let id = menuBarHiddenSpaceID, !MenuBarReveal.state(inSpace: id).allowsReveal {
            options = [.fullScreen, .hideMenuBar, .hideDock]
            isPresentationOptionsForced = true
        } else if isPresentationOptionsForced {
            isPresentationOptionsForced = false
            if let current = NSApp.keyWindow as? NotchWindow, current !== self, current.usesCameraBand { return }
            options = revealableOptions
        } else {
            options = nil
        }
        if let options = options, NSApp.presentationOptions != options {
            NSApp.presentationOptions = options
        }
    }

    private func pointerDidMove() {
        guard isKeyWindow, let spaceID = menuBarHiddenSpaceID, let screen = screen else {
            return
        }
        let pointer = NSEvent.mouseLocation
        let y = pointer.y
        let onScreen = pointer.x >= screen.frame.minX && pointer.x < screen.frame.maxX && y <= screen.frame.maxY
        let state = MenuBarReveal.state(inSpace: spaceID)
        guard !state.isMenuBarRevealed else { return }
        if !state.allowsReveal && onScreen && y >= screen.frame.maxY - 1 {
            MenuBarReveal.setRequest(true, inSpace: spaceID)
            updatePresentationOptions()
        } else if state.allowsReveal && (!onScreen || y < screen.frame.maxY - screen.safeAreaInsets.top) {
            MenuBarReveal.setRequest(false, inSpace: spaceID)
            updatePresentationOptions()
        }
    }

    private func stopMenuFade() {
        menuFadeLink?.invalidate()
        menuFadeLink = nil
    }

    @objc private func menuFadeTick(_ sender: CADisplayLink) {
        guard sender === menuFadeLink else { return }
        applyMenuBarReveal()
    }

    private func applyMenuBarReveal() {
        guard let id = menuBarHiddenSpaceID, isKeyWindow else { stopMenuFade(); return }
        let reveal = MenuBarReveal.state(inSpace: id)
        // AppKit can park or replace the strip behind the fading menu. Hide
        // the current host before lowering opacity, including the first frame.
        reveal.applyToolbar(fullScreenToolbarWindow)
        let alpha = reveal.alpha(at: CACurrentMediaTime())
        SkyLight.shared?.setMenuBarAlpha(alpha, inSpace: id)
        if reveal.isMenuBarRevealed || alpha <= 0 {
            stopMenuFade()
        } else if menuFadeLink == nil {
            let link = displayLink(target: self, selector: #selector(menuFadeTick(_:)))
            link.add(to: .main, forMode: .common)
            menuFadeLink = link
        }
    }

    /// AppKit shows the full screen toolbar window some time after we have entered full screen.
    @objc private func otherWindowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === self, isKeyWindow, usesCameraBand { cameraTabsChanged() }
        if menuBarHiddenSpaceID != nil, window === fullScreenToolbarWindow { applyMenuBarReveal() }
    }

    @objc private func menuBarRevealDidChange(_ notification: Notification) {
        guard isKeyWindow, let id = menuBarHiddenSpaceID,
              notification.userInfo?[MenuBarReveal.spaceIDKey] as? UInt64 == id else { return }
        // Change the system policy while the menu still covers the header.
        // The last fade tick must only write zero, never start another hide.
        updatePresentationOptions()
        applyMenuBarReveal()
    }
}

/// Replaces the frame AppKit uses for a window in full screen, installed the first time it is needed.
@MainActor private enum FullScreenFrameHook {
    private typealias FrameFunction = @convention(c) (NSWindow, Selector) -> NSRect
    private typealias FrameBlock = @convention(block) (NotchWindow) -> NSRect

    private static let frameTypeEncoding = "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8"
    private static let frameForFullScreenModeSelector = NSSelectorFromString("_frameForFullScreenMode")
    private static let tileFrameForFullScreenSelector = NSSelectorFromString("_tileFrameForFullScreen")

    private static var tileFrameForFullScreen: FrameFunction?

    static let isInstalled: Bool = {
        @MainActor func frameFunction(for selector: Selector) -> FrameFunction? {
            guard let method = class_getInstanceMethod(NSWindow.self, selector),
                  let types = method_getTypeEncoding(method), String(cString: types) == frameTypeEncoding else {
                return nil
            }
            return unsafeBitCast(method_getImplementation(method), to: FrameFunction.self)
        }
        guard let appKitFrameForFullScreenMode = frameFunction(for: frameForFullScreenModeSelector),
              let appKitTileFrameForFullScreen = frameFunction(for: tileFrameForFullScreenSelector) else {
            return false
        }
        let selector = frameForFullScreenModeSelector
        let block: FrameBlock = { window in
            window.fullScreenFrame(forAppKitFrame: appKitFrameForFullScreenMode(window, selector))
        }
        guard installContentReshape(),
              class_addMethod(NotchWindow.self, selector, imp_implementationWithBlock(block), frameTypeEncoding) else {
            return false
        }
        tileFrameForFullScreen = appKitTileFrameForFullScreen
        return true
    }()

    // AppKit compares the window against contentFrame during reshape. The
    // tile-resize fallback runs too late and is not called on every rejection.
    private static func installContentReshape() -> Bool {
        typealias Reshape = @convention(c) (NSObject, Selector, NSRect, NSRect, NSRect) -> Void
        typealias Block = @convention(block) (NSObject, NSRect, NSRect, NSRect) -> Void
        let selector = NSSelectorFromString("reshapeContentForTileFrame:contentFrame:fromFrame:")
        let window = NSSelectorFromString("window")
        let rect = "{CGRect={CGPoint=dd}{CGSize=dd}}"
        guard let controller = NSClassFromString("_NSFullScreenContentController"),
              let accessor = class_getInstanceMethod(controller, window),
              let result = method_getTypeEncoding(accessor), String(cString: result) == "@16@0:8",
              let method = class_getInstanceMethod(controller, selector),
              let types = method_getTypeEncoding(method),
              String(cString: types) == "v112@0:8\(rect)16\(rect)48\(rect)80" else { return false }
        let original = unsafeBitCast(method_getImplementation(method), to: Reshape.self)
        let block: Block = { owner, tile, content, previous in
            guard Thread.isMainThread, let document = owner.perform(window)?.takeUnretainedValue() as? NotchWindow else {
                original(owner, selector, tile, content, previous)
                return
            }
            let target = document.tileContentFrame(content, in: tile)
            let nested = document.validatingTile
            document.validatingTile = true
            defer { document.validatingTile = nested }
            original(owner, selector, tile, target, previous)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        return true
    }

    static func tileFrame(for window: NSWindow) -> NSRect? {
        tileFrameForFullScreen?(window, tileFrameForFullScreenSelector)
    }
}

/// Private window server functions, resolved at runtime.
@MainActor private struct SkyLight {
    private typealias MainConnectionIDFunction = @convention(c) () -> Int32
    private typealias CopySpacesForWindowsFunction = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias SpaceGetTypeFunction = @convention(c) (Int32, UInt64) -> Int32
    private typealias TransactionCreateFunction = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
    private typealias TransactionSetMenuBarSystemOverrideAlphaFunction = @convention(c) (CFTypeRef, UInt64, Float) -> Void
    private typealias TransactionCommitFunction = @convention(c) (CFTypeRef, Int32) -> Int32

    private let mainConnectionID: MainConnectionIDFunction
    private let copySpacesForWindows: CopySpacesForWindowsFunction
    private let spaceGetType: SpaceGetTypeFunction
    private let transactionCreate: TransactionCreateFunction
    private let transactionSetMenuBarSystemOverrideAlpha: TransactionSetMenuBarSystemOverrideAlphaFunction
    private let transactionCommit: TransactionCommitFunction

    static let shared: SkyLight? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            return nil
        }
        return SkyLight(handle: handle)
    }()

    private init?(handle: UnsafeMutableRawPointer) {
        func symbol<T>(_ name: String) -> T? {
            guard let symbol = dlsym(handle, name) else {
                return nil
            }
            return unsafeBitCast(symbol, to: T.self)
        }
        guard let mainConnectionID: MainConnectionIDFunction = symbol("SLSMainConnectionID"),
              let copySpacesForWindows: CopySpacesForWindowsFunction = symbol("SLSCopySpacesForWindows"),
              let spaceGetType: SpaceGetTypeFunction = symbol("SLSSpaceGetType"),
              let transactionCreate: TransactionCreateFunction = symbol("SLSTransactionCreate"),
              let transactionSetMenuBarSystemOverrideAlpha: TransactionSetMenuBarSystemOverrideAlphaFunction = symbol("SLSTransactionSetMenuBarSystemOverrideAlpha"),
              let transactionCommit: TransactionCommitFunction = symbol("SLSTransactionCommit") else {
            return nil
        }
        self.mainConnectionID = mainConnectionID
        self.copySpacesForWindows = copySpacesForWindows
        self.spaceGetType = spaceGetType
        self.transactionCreate = transactionCreate
        self.transactionSetMenuBarSystemOverrideAlpha = transactionSetMenuBarSystemOverrideAlpha
        self.transactionCommit = transactionCommit
    }

    /// - Returns: Space that the window is in, if it is in exactly one
    func spaceID(for window: NSWindow) -> UInt64? {
        let allSpacesMask: Int32 = 7
        let windows = [NSNumber(value: window.windowNumber)] as CFArray
        guard let spaces = copySpacesForWindows(mainConnectionID(), allSpacesMask, windows)?.takeRetainedValue() as? [NSNumber],
              spaces.count == 1 else {
            return nil
        }
        return spaces[0].uint64Value
    }

    /// - Returns: Space that the window is in, if that is a full screen space
    func fullScreenSpaceID(for window: NSWindow) -> UInt64? {
        let fullScreenSpaceType: Int32 = 4
        guard let spaceID = spaceID(for: window), spaceGetType(mainConnectionID(), spaceID) == fullScreenSpaceType else {
            return nil
        }
        return spaceID
    }

    /// The override only exists for the lifetime of the space, which for full screen is until the window leaves it.
    func setMenuBarAlpha(_ alpha: Float, inSpace spaceID: UInt64) {
        guard let transaction = transactionCreate(mainConnectionID())?.takeRetainedValue() else {
            return
        }
        transactionSetMenuBarSystemOverrideAlpha(transaction, spaceID, alpha)
        _ = transactionCommit(transaction, 1)
    }
}

/// Native menu and toolbar targets can arrive separately. A toolbar without a
/// menu is parked over the document header and must never be presented.
@_spi(Checks) public struct CameraMenuReveal {
    public init() {}
    // A display link and the detached toolbar may change owners mid-fade.
    // Require fresh input before accepting another reveal.
    public private(set) var allowsReveal = false
    fileprivate var isMenuBarRevealed = false
    private var showToolbar = false
    private var fadeStart: TimeInterval = 0
    private var fadeDuration: TimeInterval = 0

    public mutating func setRequest(_ requested: Bool) {
        if !isMenuBarRevealed { allowsReveal = requested }
    }

    public mutating func update(menu: Bool, toolbar: Bool, duration: TimeInterval, now: TimeInterval) {
        guard !menu || allowsReveal else { return }
        if menu != isMenuBarRevealed {
            if !menu { allowsReveal = false }
            fadeStart = now
            fadeDuration = menu ? 0 : min(0.16, max(0, duration))
        }
        isMenuBarRevealed = menu
        showToolbar = menu && toolbar
    }

    public func alpha(at now: TimeInterval) -> Float {
        if isMenuBarRevealed { return 1 }
        guard fadeDuration > 0 else { return 0 }
        let remaining = Float(min(1, max(0, 1 - (now - fadeStart) / fadeDuration)))
        return remaining * remaining
    }

    @MainActor public func applyToolbar(_ host: NSWindow?) {
        Self.setToolbar(host, hidden: !showToolbar)
    }

    // AppKit animates the host window's own alpha. Hide its frame view instead.
    @MainActor fileprivate static func setToolbar(_ host: NSWindow?, hidden: Bool) {
        guard let host, let content = host.contentView else { return }
        let frame = content.superview ?? content
        if frame.isHidden != hidden { frame.isHidden = hidden }
        if host.ignoresMouseEvents != hidden { host.ignoresMouseEvents = hidden }
    }
}

/// Observes AppKit being told to reveal or hide the menu bar in a full screen space.
@MainActor private enum MenuBarReveal {
    static let didChangeNotification = Notification.Name("NotchWindowMenuBarRevealDidChange")
    static let spaceIDKey = "SpaceID"

    private typealias DispatchRevealChangedFunction = @convention(c) (AnyClass, Selector, UInt64, Double, Double, Double) -> Void
    private typealias DispatchRevealChangedBlock = @convention(block) (AnyClass, UInt64, Double, Double, Double) -> Void

    private static var states = [UInt64: CameraMenuReveal]()

    static let isObserving: Bool = {
        let selector = NSSelectorFromString("_dispatchAgentRevealChangedForSpaceID:menuBarRevealTarget:toolbarRevealTarget:duration:")
        guard let method = class_getClassMethod(NSMenu.self, selector),
              let types = method_getTypeEncoding(method), String(cString: types) == "v48@0:8q16d24d32d40" else {
            return false
        }
        let original = unsafeBitCast(method_getImplementation(method), to: DispatchRevealChangedFunction.self)
        let block: DispatchRevealChangedBlock = { cls, spaceID, menuBarRevealTarget, toolbarRevealTarget, duration in
            original(cls, selector, spaceID, menuBarRevealTarget, toolbarRevealTarget, duration)
            let update: @MainActor @Sendable () -> Void = {
                Self.update(inSpace: spaceID, menu: menuBarRevealTarget > 0,
                            toolbar: toolbarRevealTarget > 0, duration: duration)
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { update() }
            } else {
                DispatchQueue.main.async(execute: update)
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        return true
    }()

    static func track(_ spaceID: UInt64) {
        if states[spaceID] == nil { states[spaceID] = CameraMenuReveal() }
    }

    static func setRequest(_ requested: Bool, inSpace spaceID: UInt64) {
        states[spaceID]?.setRequest(requested)
    }

    static func update(inSpace spaceID: UInt64, menu: Bool, toolbar: Bool, duration: TimeInterval) {
        guard states[spaceID] != nil else { return }
        // Keyboard menu navigation can start without a pointer visit.
        if menu, NSApp.mainMenu?.highlightedItem != nil { setRequest(true, inSpace: spaceID) }
        states[spaceID]?.update(
            menu: menu, toolbar: toolbar,
            duration: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration,
            now: CACurrentMediaTime())
        NotificationCenter.default.post(name: didChangeNotification, object: nil, userInfo: [spaceIDKey: spaceID])
    }

    static func clear(inSpace spaceID: UInt64) {
        states[spaceID] = nil
    }

    static func state(inSpace spaceID: UInt64) -> CameraMenuReveal {
        states[spaceID] ?? CameraMenuReveal()
    }
}
