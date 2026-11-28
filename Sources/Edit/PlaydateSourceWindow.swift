import AppKit
@preconcurrency import ApplicationServices

@MainActor
struct PlaydateSourceWindow {
    private let device: Window
    private let console: Window

    var deviceTitle: String? { device.title }

    static func hasAccessibilityAccess(prompt: Bool) -> Bool {
        if !prompt { return AXIsProcessTrusted() }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func prepare(_ app: NSRunningApplication, isCurrent: () -> Bool) async throws -> Self {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard isCurrent(), !app.isTerminated else { throw CancellationError() }
            // LaunchServices can return before its hidden launch has taken effect.
            if !app.isHidden {
                app.hide()
            } else if let source = sourceWindows(in: ax) {
                try source.place()
                app.unhide()
                let orderDeadline = ContinuousClock.now + .seconds(2)
                repeat {
                    try await Task.sleep(for: .milliseconds(50))
                    try Task.checkCancellation()
                    guard isCurrent(), !app.isTerminated else { throw CancellationError() }
                } while app.isHidden && ContinuousClock.now < orderDeadline
                guard !app.isActive, !app.isHidden, source.isParked else {
                    app.hide()
                    throw PlacementError("The simulator could not keep its windows outside the desktop.")
                }
                return source
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw PlacementError("The simulator did not finish preparing its hidden device and console windows.")
    }

    func place() throws {
        let displays = Self.displays
        guard let left = displays.map(\.minX).min(),
              let top = displays.filter({ $0.minX < left + 1 }).map(\.minY).min(),
              let frame = device.frame, let consoleFrame = console.frame else {
            throw PlacementError("The simulator windows or desktop bounds were unavailable.")
        }
        // The SDK brings its console forward on Lua errors. Keep the existing console
        // and its shadow fully offscreen even when the SDK orders it to the front.
        try console.move(to: CGPoint(x: left - consoleFrame.width - 300, y: top - consoleFrame.height - 300))
        // WindowServer needs the device drawable associated with a display. Only its
        // transparent bottom-right point touches the top-left corner of the desktop.
        try device.move(to: CGPoint(x: left + 1 - frame.width, y: top + 1 - frame.height))
        guard isParked else { throw PlacementError("The simulator windows could not be placed outside the desktop.") }
    }

    var isParked: Bool {
        guard let frame = device.frame, let consoleFrame = console.frame else { return false }
        let corner = CGRect(x: frame.maxX - 1, y: frame.maxY - 1, width: 1, height: 1)
        let displays = Self.displays
        let intersections = displays.map { frame.intersection($0) }.filter { !$0.isEmpty }
        return !intersections.isEmpty && intersections.allSatisfy { corner.contains($0) }
            && displays.allSatisfy { consoleFrame.intersection($0).isEmpty }
    }

    private static var displays: [CGRect] {
        NSScreen.screens.compactMap {
            guard let number = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return CGDisplayBounds(number.uint32Value)
        }
    }

    private static func sourceWindows(in app: AXUIElement) -> Self? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &result) == .success,
              let elements = result as? [AXUIElement], elements.count == 2 else { return nil }
        let windows = elements.map { Window(element: $0) }
        guard let device = windows.first(where: { $0.title == "Playdate Simulator" }),
              let console = windows.first(where: { $0.title == "Console" }),
              let frame = device.frame, frame.width >= 400, frame.height >= 240,
              console.frame != nil else { return nil }
        return Self(device: device, console: console)
    }

    private struct Window {
        let element: AXUIElement

        var title: String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value) == .success else { return nil }
            return value as? String
        }

        var frame: CGRect? {
            var point = CGPoint.zero, size = CGSize.zero
            guard read(kAXPositionAttribute, type: .cgPoint, into: &point),
                  read(kAXSizeAttribute, type: .cgSize, into: &size), size.width > 0, size.height > 0 else { return nil }
            return CGRect(origin: point, size: size)
        }

        func move(to point: CGPoint) throws {
            var target = point
            guard let value = AXValueCreate(.cgPoint, &target),
                  AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success else {
                throw PlacementError("Couldn't position the simulator outside the desktop. Check Edit’s Accessibility permission and try again.")
            }
        }

        private func read(_ attribute: String, type: AXValueType, into address: UnsafeMutableRawPointer) -> Bool {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
            return AXValueGetValue(raw as! AXValue, type, address)
        }
    }

    private struct PlacementError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
