import AppKit

@MainActor
public final class EditApplication: NSApplication {
    public var resolveClickCursor: ((NSWindow, NSPoint) -> NSCursor?)?
    private let clickCursorTracking = ClickCursorTracking()

    public override func finishLaunching() {
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowStoppedTracking(_:)),
                                                   name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appResignedActive(_:)),
                                               name: NSApplication.didResignActiveNotification, object: self)
        super.finishLaunching()
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        (notification.object as? NSWindow)?.acceptsMouseMovedEvents = true
    }

    @objc private func windowStoppedTracking(_ notification: Notification) {
        if let window = notification.object as? NSWindow, clickCursorTracking.window === window {
            clickCursorTracking.end(restoreImage: false)
        }
    }

    @objc private func appResignedActive(_ notification: Notification) {
        clickCursorTracking.end(restoreImage: false)
    }

    public override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .cursorUpdate, .mouseEntered, .mouseExited, .flagsChanged,
             .leftMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel:
            break
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .rightMouseDown:
            clickCursorTracking.end(restoreImage: false)
            super.sendEvent(event)
            return
        default:
            super.sendEvent(event)
            return
        }
        guard isActive else {
            super.sendEvent(event)
            return
        }
        let point = NSEvent.mouseLocation
        let header = Self.fullScreenHeaderWindow(keyWindow, at: point)
        guard let window = header ?? Self.cursorWindow(for: event, at: point, windowAt: { point in
            self.window(withWindowNumber: NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0))
        }) else {
            clickCursorTracking.end(restoreImage: false)
            super.sendEvent(event)
            return
        }
        clickCursorTracking.dispatch(event.type, in: window, refreshImage: header != nil, resolve: {
            guard self.isActive, window.isVisible else { return nil }
            return self.resolveClickCursor?(window, window.convertPoint(fromScreen: NSEvent.mouseLocation))
        }) {
            super.sendEvent(event)
        }
    }

    // Full-screen rollover events can belong to the detached system frame.
    // Route only cursor resolution to the document. Clicks keep their original window.
    public static func fullScreenHeaderWindow(_ key: NSWindow?, at screenPoint: NSPoint) -> EditorDocumentWindow? {
        guard let window = key as? EditorDocumentWindow, window.isVisible,
              window.styleMask.contains(.fullScreen) || !window.styleMask.contains(.titled),
              let row = window.headerView, row.window === window,
              row.bounds.contains(row.convert(window.convertPoint(fromScreen: screenPoint), from: nil)) else { return nil }
        if let frame = window.standardWindowButton(.closeButton)?.window, frame !== window,
           frame.isVisible, !frame.ignoresMouseEvents, frame.frame.contains(screenPoint) { return nil }
        return window
    }

    @discardableResult
    public func updatePointerCursor(in window: NSWindow) -> Bool {
        guard isActive, window.isVisible else { return false }
        guard let cursor = self.resolveClickCursor?(window, window.mouseLocationOutsideOfEventStream) else {
            clickCursorTracking.end(restoreImage: false)
            return false
        }
        return clickCursorTracking.update(cursor, in: window, refreshImage: Self.fullScreenHeaderWindow(keyWindow, at: NSEvent.mouseLocation) === window)
    }

    public static func cursorWindow(for event: NSEvent, at screenPoint: NSPoint,
                             windowAt: (NSPoint) -> NSWindow?) -> NSWindow? {
        // Mouse movement can arrive with no AppKit window, including over window chrome.
        // Resolve the current pointer consistently across queued tracking events.
        if let window = event.window, window.isVisible, window.frame.contains(screenPoint) { return window }
        guard let window = windowAt(screenPoint), window.isVisible else { return nil }
        return window
    }

    @MainActor
    public final class ClickCursorTracking {
        public private(set) weak var window: NSWindow?
        private var originalCursor: NSCursor?
        private var appliedCursor: NSCursor?
        private var restoresCursorRects = false
        private let currentCursor: () -> NSCursor
        private let setCursor: (NSCursor) -> Void

        public init(currentCursor: @escaping () -> NSCursor = { NSCursor.current },
             setCursor: @escaping (NSCursor) -> Void = { $0.set() }) {
            self.currentCursor = currentCursor
            self.setCursor = setCursor
        }

        @discardableResult
        public func update(_ cursor: NSCursor?, in window: NSWindow, refreshImage: Bool = false) -> Bool {
            guard let cursor else {
                end()
                return false
            }
            prepare(cursor, in: window)
            appliedCursor = cursor
            // The frame can replace the on-screen cursor without changing NSCursor.current.
            if refreshImage || currentCursor() !== cursor { setCursor(cursor) }
            return true
        }

        public func dispatch(_ type: NSEvent.EventType, in window: NSWindow, refreshImage: Bool = false,
                      resolve: () -> NSCursor?, send: () -> Void) {
            let cursor = resolve()
            if type == .cursorUpdate {
                if let cursor {
                    update(cursor, in: window, refreshImage: refreshImage)
                } else {
                    end(restoreImage: false)
                    send()
                }
                return
            }
            // AppKit can show or move a control during dispatch. Resolve its cursor afterward.
            prepare(cursor, in: window)
            send()
            update(resolve(), in: window, refreshImage: refreshImage)
        }

        private func prepare(_ cursor: NSCursor?, in window: NSWindow) {
            if self.window !== window { end(restoreImage: false) }
            guard cursor != nil || self.window === window else { return }
            if self.window == nil {
                self.window = window
                originalCursor = currentCursor()
            }
            // Document views use native tracking callbacks too. Disabling their rectangles
            // makes AppKit show the default arrow during an internal cursor refresh.
            if !(window is EditorDocumentWindow), window.areCursorRectsEnabled {
                window.disableCursorRects()
                restoresCursorRects = true
            }
        }

        public func end(restoreImage: Bool = true) {
            let previousWindow = window
            let original = originalCursor
            let applied = appliedCursor
            let enableCursorRects = restoresCursorRects
            window = nil
            originalCursor = nil
            appliedCursor = nil
            restoresCursorRects = false
            if enableCursorRects { previousWindow?.enableCursorRects() }
            if restoreImage, let original, let applied, currentCursor() === applied, original !== applied {
                setCursor(original)
            }
        }
    }

}
