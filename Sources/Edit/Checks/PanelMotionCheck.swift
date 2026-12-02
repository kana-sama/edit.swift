import AppKit
import SwiftTerm

/// An opt-in display-link measurement, isolated from the ordinary functional suite.
@MainActor
final class PanelMotionCheck: NSObject {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = "Panel motion: " + reason }
    }

    private var onTick: ((CADisplayLink) -> Void)?
    private var overruns: [String] = []

    static func run(in app: Edit) async throws {
        // The agent's offscreen window would otherwise be eligible for App Nap.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                              reason: "Measure interactive panel rendering")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let meter = PanelMotionCheck()
        for dock in [TerminalDock.below, .right] {
            try await meter.check(dock, in: app)
        }
        if !meter.overruns.isEmpty {
            throw Failure("Missed the 60 Hz target in " + meter.overruns.joined(separator: ", ") + ".")
        }
    }

    private func check(_ dock: TerminalDock, in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -12_000, y: -12_000, width: 1024, height: 680), display: false)
        let spaces = (0..<6).map { _ in
            let shell = UUID()
            let layout = TerminalLayoutState.split(direction: dock == .below ? .right : .down, firstFraction: 0.55,
                first: .frame(id: shell, content: .terminal, directory: nil),
                second: .frame(id: UUID(), content: .log, directory: nil))
            return TerminalSpaceState(id: UUID(), name: "", layout: layout, lastPane: shell)
        }
        let state = TerminalPanelState(dock: dock, spaces: spaces, selectedSpace: spaces[0].id, nextSpaceNumber: 7)
        document.restoreTerminal(.init(panel: state, sizes: .init(), isVisible: true, wasFocused: true))
        window.orderBack(nil)
        window.layoutIfNeeded()
        if let shell = window.firstResponder as? LocalProcessTerminalView {
            shell.suspendsRenderingWhenNotVisible = false
            shell.feed(text: (1...40).map { "[\($0)/40] Compiling source\r\n" }.joined())
        }
        document.playdateSession?.device.onLog?("Starting build\nBuild complete.\nReady for device.")

        func find(_ id: String, in root: NSView?) -> NSView? {
            guard let root else { return nil }
            if root.identifier?.rawValue == id { return root }
            return root.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive,
              let canvas = find("Edit.Panel.Canvas", in: window.contentView) as? PanelSpaceCanvas,
              let dockSplit = (dock == .below ? find("Edit.Terminal.Dock", in: window.contentView) as? NSSplitView
                               : (window.contentViewController as? NSSplitViewController)?.splitView),
              let screen = NSScreen.main else { throw Failure("Prepare the isolated panel and display.") }
        let index = dock == .below ? 0 : dockSplit.arrangedSubviews.count - 2
        let label = dock == .below ? "bottom" : "right"
        var lastRect: CGRect?
        var presentedChanges = 0
        func sampleZoom() {
            let rect = canvas.zoomFrameForCheck
            if let rect, let lastRect, rect != lastRect { presentedChanges += 1 }
            lastRect = rect
        }

        try await measureResize("\(label) live resize", split: dockSplit, index: index, canvas: canvas, on: screen, ticks: 60)
        canvas.open()
        // Measure steady gallery resize separately from its opening transition.
        try await Task.sleep(for: .milliseconds(500))
        try await measureResize("\(label) overview resize", split: dockSplit, index: index, canvas: canvas, on: screen, ticks: 90)
        guard let gallery = canvas.overview,
              let card = find("Edit.Panel.SpaceCard.\(spaces[1].id.uuidString)", in: gallery.view) as? NSButton
        else { throw Failure("Find a second space to open.") }

        try await measure("\(label) card, overview and plus", in: window, on: screen, ticks: 90,
                          moving: { canvas.isTransitioning }) { step in
            sampleZoom()
            if step == 0 { _ = card.sendAction(card.action, to: card.target) }
            if step == 30 { canvas.open() }
            if step == 60, let add = find("Edit.Panel.NewSpace", in: canvas.overview?.view) as? NSButton {
                _ = add.sendAction(add.action, to: add.target)
            }
        }
        guard canvas.overview == nil else { throw Failure("Open the new empty space.") }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, presentedChanges < 24 {
            throw Failure("Observe three moving card transitions at display ticks (\(presentedChanges) changed samples).")
        }
        let center = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        try await measure("\(label) pinch", in: window, on: screen, ticks: 45, moving: { canvas.isTransitioning }) { step in
            if step == 0 { canvas.magnify(state: .began, amount: 0, at: center) }
            else if step < 30 { canvas.magnify(state: .changed, amount: -CGFloat(step) / 80, at: center) }
            else if step == 30 { canvas.magnify(state: .ended, amount: -0.375, at: center) }
        }
        guard canvas.overview != nil else { throw Failure("Complete the pinch into the overview.") }
    }

    private func measureResize(_ label: String, split: NSSplitView, index: Int, canvas: NSView,
                               on screen: NSScreen, ticks: Int) async throws {
        guard let window = split.window else { throw Failure("Attach the divider before tracking.") }
        let pane = split.arrangedSubviews[index].frame
        let half = split.dividerThickness / 2
        // The native inspector can overlap the editor, whose frame extends under it.
        let trailingPane = split.arrangedSubviews[index + 1].frame
        func mouse(_ type: NSEvent.EventType, offset: CGFloat = 0) throws -> NSEvent {
            let point = split.isVertical ? NSPoint(x: trailingPane.minX - half + offset, y: pane.midY)
                                         : NSPoint(x: pane.midX, y: pane.maxY + half + offset)
            guard let event = NSEvent.mouseEvent(with: type, location: split.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1) else { throw Failure("Create a native divider event.") }
            return event
        }
        let down = try mouse(.leftMouseDown), up = try mouse(.leftMouseUp)
        let moves = try (0..<ticks).map { try mouse(.leftMouseDragged, offset: 40 * sin(CGFloat($0) * 2 * .pi / 60)) }
        var extents = Set<CGFloat>()
        var posted: CFTimeInterval?
        var inputToGeometry = [Double]()
        let postsChanges = canvas.postsFrameChangedNotifications
        canvas.postsFrameChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: canvas, queue: nil) { _ in
            MainActor.assumeIsolated {
                if let start = posted { inputToGeometry.append(CACurrentMediaTime() - start); posted = nil }
            }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            canvas.postsFrameChangedNotifications = postsChanges
        }
        try await measure(label, in: window, on: screen, ticks: ticks, tracking: {
            // A stalled display link must also release NSSplitView's nested tracking loop.
            let watchdog = Timer(timeInterval: 8, target: self, selector: #selector(PanelMotionCheck.endTracking(_:)), userInfo: up, repeats: false)
            RunLoop.main.add(watchdog, forMode: .eventTracking)
            defer { watchdog.invalidate() }
            NSApp.postEvent(moves[0], atStart: false)
            split.mouseDown(with: down)
        }, resizeTimings: { inputToGeometry }) { step in
            let rect = window.convertToScreen(canvas.convert(canvas.visibleRect, to: nil))
            extents.insert(split.isVertical ? rect.width : rect.height)
            posted = CACurrentMediaTime()
            NSApp.postEvent(step == ticks - 1 ? up : moves[step], atStart: false)
        }
        guard let min = extents.min(), let max = extents.max(), max - min > 65, extents.count >= 16 else {
            throw Failure("Observe the panel changing size throughout \(label) (\(extents.count) sizes).")
        }
    }

    private func measure(_ label: String, in window: NSWindow, on screen: NSScreen, ticks: Int,
                         tracking: (() -> Void)? = nil, resizeTimings: (() -> [Double])? = nil,
                         moving: (() -> Bool)? = nil,
                         update: @escaping (Int) -> Void) async throws {
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        var work: [Double] = []
        var intervals: [Double] = []
        var previous: CFTimeInterval?
        var wasMoving = false
        var movingIntervals = [Double]()
        var warmup = 5
        onTick = { clock in
            guard warmup == 0 else { warmup -= 1; return }
            guard work.count < ticks else { return }
            if let previous {
                let interval = clock.targetTimestamp - previous
                intervals.append(interval)
                if wasMoving { movingIntervals.append(interval) }
            }
            previous = clock.targetTimestamp
            let start = CACurrentMediaTime()
            update(work.count)
            // Let AppKit deliver drawing and the CA commit through its normal run-loop
            // observer. Forcing a synchronous transaction here changes native resize pacing.
            if tracking == nil { window.layoutIfNeeded() }
            work.append(CACurrentMediaTime() - start)
            wasMoving = moving?() == true
        }
        link.add(to: .main, forMode: .common)
        defer { link.invalidate(); onTick = nil }
        if let tracking {
            tracking()
        } else {
            let deadline = ContinuousClock.now + .seconds(8)
            while work.count < ticks {
                guard ContinuousClock.now < deadline else { throw Failure("Wait for display ticks during \(label).") }
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        let times = resizeTimings?() ?? work
        guard work.count == ticks, let worst = times.max() else {
            throw Failure("Finish display sampling during \(label) (\(work.count) ticks, \(times.count) input timings).")
        }
        let p95 = times.sorted()[times.count * 95 / 100]
        let rate = Double(intervals.count) / intervals.reduce(0, +)
        let missed = intervals.reduce(0) { $0 + max(0, Int(($1 * 60).rounded()) - 1) }
        let metric = tracking == nil ? "input + layout" : "posted drag to panel resize"
        print(String(format: "Panel %@: %.1f Hz, %d missed, %@ P95 %.2f ms, max %.2f ms.",
                     label, rate, missed, metric, p95 * 1000, worst * 1000))
        if !movingIntervals.isEmpty {
            let activeRate = Double(movingIntervals.count) / movingIntervals.reduce(0, +)
            let skipped = movingIntervals.reduce(0) { $0 + max(0, Int(($1 * 60).rounded()) - 1) }
            print(String(format: "  During motion: %.1f Hz, %d missed.", activeRate, skipped))
        }
        if (tracking == nil && worst >= 1.0 / 60) || missed > 0 {
            if tracking == nil, let index = work.firstIndex(of: worst) {
                print("  Longest input and layout at sample \(index).")
            }
            let gaps = intervals.enumerated().compactMap { index, duration -> String? in
                guard duration > 1.5 / 60 else { return nil }
                return String(format: "%d (%.1f ms)", index, duration * 1000)
            }
            if !gaps.isEmpty { print("  Gaps after sample " + gaps.joined(separator: ", ")) }
            overruns.append(label)
        }
    }

    @objc private func tick(_ link: CADisplayLink) { onTick?(link) }

    @objc private func endTracking(_ watchdog: Timer) {
        if let up = watchdog.userInfo as? NSEvent { NSApp.postEvent(up, atStart: true) }
    }
}
