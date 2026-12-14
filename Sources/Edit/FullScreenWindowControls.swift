import AppKit

/// The frame owns the windowed controls. In full screen the document row
/// hosts a second set of standard buttons, with actions on the same window.
@MainActor
final class FullScreenWindowControls: NSObject {
    private enum Phase { case windowed, entering, fullScreen, exiting }
    private var phase = Phase.windowed
    private unowned let window: EditorDocumentWindow
    private unowned let title: DocumentTitleBar
    private var row: DocumentHeaderRow { title.row }
    private let observeInput: Bool
    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    private var originals: [NSButton] = []
    private var strip: DetachedStrip?
    private(set) weak var tabBackground: NSView?
    private var group: WindowButtonGroup?
    private var synchronizing = false
    private var extent: CGFloat = 80
    private var windowedStyle: NSWindow.StyleMask
    private var windowedFrames: [NSRect] = []

    private var link: CADisplayLink?
    private var monitor: Any?
    private var boundary: NSTrackingArea?
    private var voiceOver: NSKeyValueObservation?
    private var trackingMenus = Set<ObjectIdentifier>()
    private var progress: CGFloat = 0
    private var previousTime: TimeInterval?
    private var requested = false
    private var hideAfter: TimeInterval?
    private var keyboardNavigation = false

    init(window: EditorDocumentWindow, title: DocumentTitleBar, observeInput: Bool) {
        self.window = window
        self.title = title
        self.observeInput = observeInput
        windowedStyle = window.styleMask.subtracting(.fullScreen).union(.titled)
        super.init()
    }

    func measure() {
        guard phase == .windowed, !window.styleMask.contains(.fullScreen), window.styleMask.contains(.titled) else { return }
        let native = Self.kinds.compactMap { window.standardWindowButton($0) }
        guard native.count == 3, native.allSatisfy({ $0.window === window }) else { return }
        windowedStyle = window.styleMask
        originals = native
        windowedFrames = native.map { $0.convert($0.bounds, to: nil) }
        extent = windowedFrames[2].maxX + 8
        row.reserveControls(extent)
    }

    func beginEntry() {
        measure()
        phase = .entering
        synchronizeFrame()
    }

    func beginExit() {
        phase = .exiting
        stopObserving()
    }

    func finish(fullScreen: Bool) {
        if fullScreen {
            phase = .fullScreen
            requested = progress == 1
            synchronizeFrame()
        } else {
            phase = .windowed
            detach()
            originals.removeAll()
            row.reserveControls(extent)
        }
    }

    private func detach() {
        tabBackground?.removeFromSuperview()
        stopObserving()
        window.headerButtons = []
        group?.removeFromSuperview()
        group = nil
        progress = 0
        strip?.restore()
        strip = nil
    }

    private var frameHasControls: Bool {
        originals.count == 3 && originals.allSatisfy { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
    }

    // A permanently visible system toolbar must keep its own row.
    var autoHidesToolbar = true
    var tabsOverlayHeader: Bool {
        window.usesCameraBand || (window.tabAccessory != nil && autoHidesToolbar &&
            (phase == .fullScreen || window.styleMask.contains(.fullScreen)))
    }

    // AppKit moves the titlebar into a transparent window for the reveal.
    // Back the entire moving row, including the area outside the tab accessory.
    private func updateTabBackground() {
        let zoom = window.standardWindowButton(.zoomButton)
        let tabs = window.tabAccessory?.view
        // The detached strip can outlive the accessory during a tab close.
        // Keep the backing attached to the controls across that gap.
        guard tabsOverlayHeader, let foreground = tabs?.window != nil ? tabs : zoom,
              let host = foreground.window,
              let container = zoom.flatMap({ tabs?.ancestorShared(with: $0) })
                ?? (host !== window ? host.contentView : nil) else {
            tabBackground?.removeFromSuperview()
            return
        }
        let band = foreground === tabs ? foreground.convert(foreground.bounds, to: container) : container.bounds
        let frame = NSRect(x: container.bounds.minX, y: band.minY, width: container.bounds.width, height: band.height)
        if tabBackground?.superview !== container {
            tabBackground?.removeFromSuperview()
            let background = TabBackground(frame: frame)
            background.autoresizingMask = [.width]
            background.clipsToBounds = true
            // Cover the system sidebar materials but leave all controls above the fill.
            let buttons = Self.kinds.compactMap { window.standardWindowButton($0) }
            let firstControl = container.subviews.first { child in
                foreground.isDescendant(of: child) || buttons.contains { $0.isDescendant(of: child) }
            }
            container.addSubview(background, positioned: .below, relativeTo: firstControl)
            tabBackground = background
        } else if tabBackground?.frame != frame {
            tabBackground?.frame = frame
        }
        tabBackground?.isHidden = foreground.isHidden
    }

    // AppKit can move the controls before didEnter, replace the strip while
    // showing the menu bar, or return our inline buttons from a later lookup.
    func synchronizeFrame(sources: [NSButton]? = nil) {
        guard !synchronizing else { return }
        if window.usesCameraBand {
            if group != nil || strip != nil { detach() }
            row.reserveControls(0)
            updateTabBackground()
            return
        }
        if window.tabAccessory != nil {
            if group != nil || strip != nil { detach() }
            updateTabBackground()
            return
        }
        tabBackground?.removeFromSuperview()
        guard phase != .windowed else { return }
        synchronizing = true
        defer { synchronizing = false }
        if phase == .exiting {
            if group != nil, frameHasControls {
                detach()
                row.reserveControls(extent)
            }
            return
        }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        let current = sources ?? Self.kinds.compactMap { window.standardWindowButton($0) }
        if current.count == 3 && current.allSatisfy({ $0.window != nil && $0.window !== window }) {
            originals = current
        }
        guard let host = DetachedStrip.validHost(for: originals, document: window, row: row) else {
            if strip != nil { detach() }
            if phase == .fullScreen {
                let width = frameHasControls ? extent : 0
                if row.controlsWidth != width {
                    row.reserveControls(width)
                    title.fitLabels()
                }
            }
            return
        }
        if strip?.window !== host {
            strip?.restore()
            strip = DetachedStrip(host)
        }
        if group == nil {
            let buttons = Self.kinds.compactMap { NSWindow.standardWindowButton($0, for: windowedStyle) }
            guard buttons.count == 3 else { return }
            // On a live reload in full screen there is no windowed layout yet.
            let frames = windowedFrames.isEmpty ? originals.map { $0.convert($0.bounds, to: nil) } : windowedFrames
            extent = frames[2].maxX + 8
            for (button, rect) in zip(buttons, frames) {
                button.frame = NSRect(x: rect.minX, y: (row.bounds.height - rect.height) / 2,
                                      width: rect.width, height: rect.height)
                button.target = window
            }
            let group = WindowButtonGroup(buttons: buttons)
            self.group = group
            window.headerButtons = buttons
            row.addSubview(group)
            place()
        }
        strip?.suppress()
        group?.update(closable: windowedStyle.contains(.closable), edited: window.isDocumentEdited)
        if phase == .fullScreen && observeInput && monitor == nil { startObserving() }
    }

    private func startObserving() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuBegan), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuEnded), name: NSMenu.didEndTrackingNotification, object: nil)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: NSApp)
        }
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
        }
        voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        // A fast move straight into the menu bar can skip the row entirely.
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        window.contentView?.addTrackingArea(area)
        boundary = area
        let events: NSEvent.EventTypeMask = [.mouseEntered, .mouseExited, .mouseMoved, .leftMouseDown,
                                             .leftMouseUp, .leftMouseDragged, .cursorUpdate, .keyDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .keyDown {
                    guard self.window.isKeyWindow, event.keyCode == 48, NSApp.isFullKeyboardAccessEnabled else { return }
                    self.keyboardNavigation = true
                } else if event.type == .mouseMoved || event.type == .leftMouseDown {
                    self.keyboardNavigation = false
                }
                self.refresh()
            }
            return event
        }
        refresh()
    }

    @objc private func mouseEntered(with event: NSEvent) { refresh() }
    @objc private func mouseExited(with event: NSEvent) { refresh() }
    @objc private func visibilityChanged(_ notification: Notification) { refresh() }

    private func stopObserving() {
        if let boundary {
            window.contentView?.removeTrackingArea(boundary)
            self.boundary = nil
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        voiceOver = nil
        trackingMenus.removeAll()
        stopAnimation()
        requested = false
        hideAfter = nil
        keyboardNavigation = false
    }

    @objc private func menuBegan(_ note: Notification) {
        guard let menu = note.object as? NSMenu, requested, window.isKeyWindow else { return }
        trackingMenus.insert(ObjectIdentifier(menu))
        hideAfter = nil
        if progress == 1 { stopAnimation() }
    }

    @objc private func menuEnded(_ note: Notification) {
        guard let menu = note.object as? NSMenu else { return }
        trackingMenus.remove(ObjectIdentifier(menu))
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private func stopAnimation() {
        link?.invalidate()
        link = nil
        previousTime = nil
    }

    @objc private func tick(_ sender: CADisplayLink) {
        synchronizeFrame()
        refresh()
    }

    private func refresh() {
        guard phase == .fullScreen, let group, monitor != nil, let screen = window.screen else { stopAnimation(); return }
        let point = NSEvent.mouseLocation
        let band = window.convertToScreen(row.convert(row.bounds, to: nil))
        let active = NSApp.isActive && window.isOnActiveSpace && window.isVisible
        let focused = group.buttons.contains { $0 === window.firstResponder }
        let hold = requested && (group.buttons[2].isHighlighted ||
            NSEvent.pressedMouseButtons & 1 != 0 || RunLoop.current.currentMode == .eventTracking ||
            overPopup(point, below: band))
        let now = CACurrentMediaTime()
        update(pointer: point, screen: screen.frame, band: band, active: active,
               now: now, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
               holding: hold, accessible: focused || keyboardNavigation || NSWorkspace.shared.isVoiceOverEnabled)
        let waiting = hideAfter != nil
        if progress == (requested ? 1 : 0) && !waiting {
            stopAnimation()
        } else if link == nil {
            let display = window.displayLink(target: self, selector: #selector(tick(_:)))
            display.add(to: .main, forMode: .common)
            link = display
        }
    }

    // Some zoom palettes are separate windows, without NSMenu notifications.
    private func overPopup(_ point: NSPoint, below band: NSRect) -> Bool {
        guard point.y < band.minY, window.frame.contains(point) else { return false }
        let hit = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        return hit > 0 && hit != window.windowNumber && hit != strip?.window?.windowNumber
    }

    func update(pointer: NSPoint, screen: NSRect, band: NSRect, active: Bool,
                now: TimeInterval, animated: Bool, holding: Bool = false, accessible: Bool = false) {
        guard phase == .fullScreen, group != nil else { return }
        let inside = active && pointer.x >= max(band.minX, screen.minX) && pointer.x < min(band.maxX, screen.maxX)
            && pointer.y <= screen.maxY && pointer.y >= screen.minY
        let edge = inside && pointer.y >= min(screen.maxY, band.maxY) - 3
        let over = edge || (inside && requested && pointer.y >= band.minY - 5)
        if !trackingMenus.isEmpty || (active && (over || holding || accessible)) {
            requested = true
            hideAfter = nil
        } else if active && requested && animated && hideAfter == nil {
            hideAfter = now + 0.12
        } else if !active || !animated || now >= (hideAfter ?? 0) {
            requested = false
            hideAfter = nil
        }
        let dt = min(1.0 / 30, max(0, now - (previousTime ?? now)))
        previousTime = now
        let step = animated ? dt / 0.18 : 1
        let next = min(1, max(0, progress + (requested ? step : -step)))
        guard next != progress else { return }
        progress = next
        place()
    }

    private func place() {
        guard let group else { return }
        let eased = progress * progress * (3 - 2 * progress)
        let scale = window.backingScaleFactor
        let width = (extent * scale * eased).rounded() / scale
        group.frame = NSRect(x: width - extent, y: 0, width: extent, height: row.bounds.height)
        if (group.isHidden && width > 0) || progress == 1 {
            group.appeared(at: window.mouseLocationOutsideOfEventStream)
        }
        group.isHidden = width == 0
        row.reserveControls(width)
        title.fitLabels()
        window.layoutIfNeeded()
        // Layout may place a different control under a stationary pointer.
        if phase == .fullScreen && window.isKeyWindow,
           row.bounds.contains(row.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            (NSApp as? EditApplication)?.updatePointerCursor(in: window)
        }
    }
}

private final class TabBackground: NSView {
    override var isOpaque: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(1).setFill()
        bounds.fill()
    }
}

// Suppress only a compact, detached strip containing this document's
// original buttons. Leave unfamiliar window hierarchies under AppKit control.
@MainActor
private final class DetachedStrip {
    weak var window: NSWindow?
    private let opacity: CGFloat
    private let ignoresMouse: Bool
    private weak var strip: NSView?
    private var originallyHidden = false

    static func validHost(for originals: [NSButton], document: NSWindow, row: NSView) -> NSWindow? {
        guard originals.count == 3, Set(originals.map(ObjectIdentifier.init)).count == 3,
              let host = originals.first?.window, host !== document,
              !host.styleMask.contains(.titled), let content = host.contentView,
              row.window === document, abs(host.frame.height - row.bounds.height) <= 1,
              host.frame.width >= 100, originals.allSatisfy({ $0.window === host && $0.isDescendant(of: content) })
        else { return nil }
        return host
    }

    init(_ host: NSWindow) {
        window = host
        opacity = host.alphaValue
        ignoresMouse = host.ignoresMouseEvents
    }

    func suppress() {
        guard let host = window else { return }
        // AppKit animates the window opacity independently during menu reveal.
        if strip !== host.contentView {
            strip?.isHidden = originallyHidden
            strip = host.contentView
            originallyHidden = strip?.isHidden ?? false
        }
        if let strip, !strip.isHidden { strip.isHidden = true }
        if host.alphaValue != 0 { host.alphaValue = 0 }
        if !host.ignoresMouseEvents { host.ignoresMouseEvents = true }
    }

    func restore() {
        strip?.isHidden = originallyHidden
        window?.ignoresMouseEvents = ignoresMouse
        window?.alphaValue = opacity
    }
}

@MainActor
private final class WindowButtonGroup: NSView {
    private final class Mark: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }
    private let mark = Mark(frame: NSRect(x: 0, y: 0, width: 5, height: 5))
    let buttons: [NSButton]
    private var close: NSButton { buttons[0] }
    private var edited = false
    private var hovering = false

    init(buttons: [NSButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        isHidden = true
        let roles: [NSAccessibility.Subrole] = [.closeButton, .minimizeButton, .fullScreenButton]
        for (button, role) in zip(buttons, roles) {
            addSubview(button)
            button.setAccessibilityElement(true)
            button.setAccessibilitySubrole(role)
        }
        close.action = #selector(NSWindow.performClose(_:))
        close.setAccessibilityLabel("Close window")
        buttons[1].isEnabled = false
        buttons[1].setAccessibilityLabel("Minimize window")
        buttons[2].action = #selector(NSWindow.toggleFullScreen(_:))
        buttons[2].setAccessibilityLabel("Exit Full Screen")
        mark.setAccessibilityElement(false)
        mark.isHidden = true
        close.addSubview(mark)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateMark() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateMark() }

    func update(closable: Bool, edited value: Bool) {
        // A detached inactive frame disables its own buttons. These actions
        // belong to the document, so only its sheet and style matter.
        let available = window?.attachedSheet == nil
        let canClose = available && closable
        if close.isEnabled != canClose { close.isEnabled = canClose }
        if buttons[2].isEnabled != available { buttons[2].isEnabled = available }
        if edited != value {
            edited = value
            close.setAccessibilityEdited(value)
            updateMark()
        }
    }

    func appeared(at point: NSPoint) {
        hovering = bounds.contains(convert(point, from: nil))
        updateMark()
    }

    private func updateMark() {
        mark.setFrameOrigin(.init(x: close.bounds.midX - mark.bounds.midX, y: close.bounds.midY - mark.bounds.midY))
        mark.isHidden = !edited || hovering
    }
}
