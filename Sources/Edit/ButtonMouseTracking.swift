import AppKit

extension NSButton {
    /// For custom-drawn buttons whose visible target extends beyond their cell's label.
    func trackClickInBounds(with event: NSEvent) {
        guard isEnabled, let window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        highlight(true)
        var activate = false
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude,
                           mode: .eventTracking) { event, stop in
            guard let event else { stop.pointee = true; return }
            let inside = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseUp {
                activate = inside
                stop.pointee = true
            } else {
                highlight(inside)
            }
        }
        highlight(false)
        if activate && isEnabled { sendAction(action, to: target) }
    }
}
