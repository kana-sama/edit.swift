import AppKit
import SwiftTerm

@MainActor
enum PanelSpaceSwipeCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Panel space swipe: " + message }
    }

    static func run(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 1100, height: 650))
        document.togglePanel(.below)
        let bottom = try PanelSessionCheck.panelView(.below, in: window)
        try PanelSessionCheck.fill(.terminal, in: document)
        guard let firstFrame = window.focusedPanelFrame, let panel = firstFrame.panel,
              let canvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: bottom) as? PanelSpaceCanvas,
              let layer = canvas.swipeLayerForCheck else { throw Failure("Find the bottom panel and its terminal.") }
        try PanelSessionCheck.createSpace(in: bottom)
        try PanelSessionCheck.fill(.tests, in: document)
        guard let tests = window.focusedPanelFrame else { throw Failure("Focus the Tests frame.") }
        try PanelSessionCheck.createSpace(in: bottom)
        try PanelSessionCheck.select(0, in: bottom)
        document.togglePanel(.right)
        let right = try PanelSessionCheck.panelView(.right, in: window)
        guard let peer = panel.peer,
              let rightCanvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: right) as? PanelSpaceCanvas else {
            throw Failure("Find the independent right panel.")
        }
        try PanelSessionCheck.createSpace(in: right)
        try PanelSessionCheck.select(0, in: right)
        try PanelSessionCheck.select(0, in: bottom)
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        window.layoutIfNeeded()
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive else {
            throw Failure("Keep the native fixture offscreen and inactive.")
        }
        let ids = panel.snapshot().spaces.map(\.id)
        let peerIDs = peer.snapshot().spaces.map(\.id)
        guard ids.count == 3, peerIDs.count == 2 else { throw Failure("Create three bottom spaces and two right spaces.") }
        let point = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        let rightPoint = right.convert(NSPoint(x: right.bounds.midX, y: right.bounds.midY), to: nil)
        let editorPoint = NSPoint(x: point.x, y: point.y + canvas.bounds.height)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        @discardableResult
        func wheel(_ delta: Int32 = 0, vertical: Int32 = 0, phase: CGScrollPhase? = nil,
                   momentum: CGMomentumScrollPhase? = nil, at location: NSPoint? = nil) throws -> Bool {
            guard let input = CGEvent(scrollWheelEvent2Source: nil, units: phase == nil && momentum == nil ? .line : .pixel,
                                      wheelCount: 2, wheel1: vertical, wheel2: -delta, wheel3: 0) else {
                throw Failure("Create a native wheel event.")
            }
            if let phase { input.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
            if let momentum { input.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue)) }
            guard let event = NSEvent(cgEvent: input) else { throw Failure("Bridge the wheel event to AppKit.") }
            return window.routeScrollWheel(event, at: location ?? point)
        }

        func settle() async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while canvas.isTransitioning || rightCanvas.isTransitioning {
                guard ContinuousClock.now < deadline else { throw Failure("Finish the space slide.") }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard layer.affineTransform().isIdentity else { throw Failure("Return the panel plane to rest.") }
        }

        func edge(_ index: Int, delta: Int32) async throws {
            try wheel(delta / 2, phase: .began)
            let first = abs(layer.affineTransform().tx)
            try wheel(delta / 2, phase: .changed)
            let second = layer.affineTransform().tx
            guard panel.snapshot().selectedSpace == ids[index],
                  reduceMotion || (second * CGFloat(delta) > 0 && abs(second) > first && abs(second) < CGFloat(abs(delta)) / 2)
            else { throw Failure("Rubber-band at the edge with increasing resistance.") }
            try wheel(phase: .ended)
            if !reduceMotion, layer.animation(forKey: "spaceSwipe") == nil { throw Failure("Animate the edge back to rest.") }
            try await settle()
            guard panel.snapshot().selectedSpace == ids[index] else { throw Failure("Stay on the edge space.") }
        }

        guard try !wheel(-180), try !wheel(-5, vertical: 30, phase: .began),
              try !wheel(-180, phase: .changed), try !wheel(phase: .ended),
              try !wheel(-180, phase: .began, at: editorPoint), try !wheel(phase: .ended) else {
            throw Failure("Leave mouse wheel, vertical gestures and editor scrolling to their usual handlers.")
        }
        try await edge(0, delta: 170)
        guard let terminal = window.firstResponder as? LocalProcessTerminalView,
              let pane = firstFrame.body as? TerminalPane,
              let scroll = terminal.enclosingScrollView as? TerminalScrollView else {
            throw Failure("Find the terminal viewport for the horizontal scroll check.")
        }
        pane.toggleContentWidth(forNewOutput: true)
        guard scroll.hasHorizontalScroller else { throw Failure("Give the terminal a wide viewport.") }
        let began = try wheel(phase: .began)
        let changed = try wheel(180, phase: .changed)
        let scrollDeadline = ContinuousClock.now + .seconds(1)
        while scroll.contentView.bounds.minX <= 0, ContinuousClock.now < scrollDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try wheel(phase: .ended)
        guard began, changed, scroll.contentView.bounds.minX > 0,
              panel.snapshot().selectedSpace == ids[0], !canvas.isTransitioning else {
            throw Failure("Scroll the wide terminal without sliding its panel. Began routed: \(began), changed routed: \(changed), terminal offset: \(scroll.contentView.bounds.minX), panel offset: \(layer.affineTransform().tx).")
        }
        let header = firstFrame.header
        let headerPoint = header.convert(NSPoint(x: header.bounds.midX, y: header.bounds.midY), to: nil)
        try wheel(phase: .began, at: headerPoint)
        try wheel(-80, phase: .changed, at: rightPoint)
        guard panel.snapshot().selectedSpace == ids[0], window.focusedPanelFrame === firstFrame,
              reduceMotion || (layer.affineTransform().tx < 0 && tests.window === window &&
                              tests.kind == .tests && firstFrame.window === window) else {
            throw Failure("Slide the native Tests layout in with its header while the first space stays selected.")
        }
        try wheel(phase: .cancelled)
        try await settle()
        guard tests.window == nil, window.focusedPanelFrame === firstFrame else {
            throw Failure("Return to the original layout and focus after cancellation.")
        }

        try wheel(-150, phase: .began, at: headerPoint)
        try wheel(phase: .ended)
        if !reduceMotion, panel.snapshot().selectedSpace != ids[0] { throw Failure("Keep selection until the handoff.") }
        if !reduceMotion, (layer.animation(forKey: "spaceSwipe") as? CABasicAnimation)?.toValue as? CGFloat != -canvas.bounds.width {
            throw Failure("Settle with the staged layout exactly filling the panel.")
        }
        try wheel(-400, momentum: .begin)
        try wheel(momentum: .end)
        try await settle()
        guard panel.snapshot().selectedSpace == ids[1], peer.snapshot().selectedSpace == peerIDs[0],
              window.focusedPanelFrame === tests, tests.window === window, firstFrame.window == nil else {
            throw Failure("Land on the same Tests layout and focus it, exactly one space away.")
        }

        try wheel(-150, phase: .began)
        try wheel(phase: .ended)
        try await settle()
        try await edge(2, delta: -170)

        document.focusContent()
        try wheel(150, phase: .began)
        try wheel(phase: .ended)
        try await settle()
        try wheel(-150, phase: .began, at: rightPoint)
        try wheel(phase: .ended)
        try await settle()
        guard panel.snapshot().selectedSpace == ids[1], peer.snapshot().selectedSpace == peerIDs[1],
              window.firstResponder === document.editor else {
            throw Failure("Swipe right to the preceding space and switch the right panel independently of editor focus.")
        }
    }
}
