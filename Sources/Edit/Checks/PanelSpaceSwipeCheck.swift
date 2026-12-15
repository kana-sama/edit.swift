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
        let other = app.makeDocument()
        var window = document.window
        defer { document.window.close(); other.window.close() }
        window.setContentSize(NSSize(width: 1100, height: 650))
        document.togglePanel(.right)
        let primary = try PanelSessionCheck.panelView(.right, in: window)
        try PanelSessionCheck.fill(.terminal, in: document)
        guard let firstFrame = window.focusedPanelFrame, let panel = firstFrame.panel,
              let canvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: primary) as? PanelSpaceCanvas,
              let layer = canvas.swipeLayerForCheck else { throw Failure("Find the first panel and its terminal.") }
        try PanelSessionCheck.createSpace(in: primary)
        try PanelSessionCheck.fill(.tests, in: document)
        guard let tests = window.focusedPanelFrame else { throw Failure("Focus the Tests frame.") }
        try PanelSessionCheck.createSpace(in: primary)
        try PanelSessionCheck.select(0, in: primary)
        other.window.setContentSize(window.contentRect(forFrameRect: window.frame).size)
        other.togglePanel(.right)
        let right = try PanelSessionCheck.panelView(.right, in: other.window)
        guard let peer = other.window.focusedPanelFrame?.panel,
              let rightCanvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: right) as? PanelSpaceCanvas else {
            throw Failure("Find the independent right panel.")
        }
        try PanelSessionCheck.fill(.leanInfoview, in: other)
        guard let report = other.window.focusedPanelFrame?.body as? LeanInfoviewView else {
            throw Failure("Create a Lean report in the neighboring space.")
        }
        try PanelSessionCheck.select(0, in: primary)
        for host in [document.window, other.window] {
            host.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            host.orderBack(nil)
            host.layoutIfNeeded()
        }
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive else {
            throw Failure("Keep the native fixture offscreen and inactive.")
        }
        let ids = panel.snapshot().spaces.map(\.id)
        let point = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil)
        let rightPoint = right.convert(NSPoint(x: right.bounds.midX, y: right.bounds.midY), to: nil)
        let editorPoint = document.editor.convert(NSPoint(x: 8, y: 8), to: nil)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var firstSwipeGap: CGFloat?
        var rightSwipeGap: CGFloat?
        var dividerColor: CGColor?
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
            dividerColor = PanelFrameBorder.restingDividerColor.cgColor
        }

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
            guard layer.affineTransform().isIdentity,
                  [canvas, rightCanvas].allSatisfy({ $0.swipeSeparatorForCheck == nil && $0.swipeIncomingSeparatorForCheck == nil }) else {
                throw Failure("Return the panel plane to rest and remove both swipe edges.")
            }
        }

        func edge(_ index: Int, delta: Int32) async throws {
            let before = panel.snapshot(.layout)
            let focus = window.firstResponder
            let strip = panel.spaceStrip
            func unchanged() -> Bool {
                panel.snapshot(.layout) == before && window.firstResponder === focus
            }
            try wheel(delta / 2, phase: .began)
            let first = abs(layer.affineTransform().tx)
            guard let pull = canvas.subviews.compactMap({ $0 as? PanelSpacePull }).first, !pull.armed else {
                throw Failure("Show progress before reaching the creation distance.")
            }
            try await Task.sleep(for: .milliseconds(350))
            guard unchanged(), !pull.armed, pull.superview === canvas, abs(layer.affineTransform().tx) == first else {
                throw Failure("Hold a partial pull without resetting or advancing it.")
            }
            try wheel(delta / 2, phase: .changed)
            let second = layer.affineTransform().tx
            try await Task.sleep(for: .milliseconds(90))
            guard let indicator = pull.layer, CATransform3DIsIdentity((indicator.presentation() ?? indicator).transform) else {
                throw Failure("Keep the indicator steady as the progress ring fills.")
            }
            try await Task.sleep(for: .milliseconds(410))
            guard unchanged(), pull.armed, pull.superview === canvas, canvas.stagedSwipeID == nil,
                  layer.affineTransform().tx == second,
                  reduceMotion || (second * CGFloat(delta) > 0 && abs(second) > first && abs(second) < first * 2)
            else { throw Failure("Rubber-band at the edge with increasing resistance.") }
            if !reduceMotion {
                guard let slot = strip.layer?.sublayers?.compactMap({ $0 as? CAShapeLayer }).first(where: { !$0.isHidden }),
                      let rect = slot.path?.boundingBox, let selected = strip.reorderTiles.first(where: { $0.id == ids[index] }),
                      selected.button.state == .on, delta > 0 ? rect.maxX < selected.button.frame.minX : rect.minX > selected.button.frame.maxX
                else { throw Failure("Preview an unselected slot on the pulled side.") }
                guard let edge = canvas.swipeSeparatorForCheck, edge.superlayer === layer,
                      canvas.swipeIncomingSeparatorForCheck == nil else {
                    throw Failure("Stage only the current space's edge during overscroll.")
                }
                let meetsLayout = delta > 0 ? edge.frame.maxX == canvas.bounds.minX : edge.frame.minX == canvas.bounds.maxX
                let position = edge.position.x + second
                guard meetsLayout, position > canvas.bounds.minX, position < canvas.bounds.maxX,
                      canvas.stagedSwipeID == nil, edge.frame.width == PanelFrameBorder.width,
                      edge.backgroundColor == dividerColor else {
                    throw Failure("Follow the current space with a visible edge during overscroll. Edge \(edge.frame), panel \(canvas.bounds), rendered position \(position), offset \(second).")
                }
                let step: Int32 = delta > 0 ? 1 : -1
                let spacing = try captionOffset(in: indicator)
                for _ in 0..<12 {
                    try wheel(step, phase: .changed)
                    pull.displayIfNeeded()
                    guard abs(try captionOffset(in: indicator) - spacing) < 0.5 else {
                        throw Failure("Keep both lines of the release hint together during slow pulls.")
                    }
                }
                try wheel(-12 * step, phase: .changed)
            }
            try wheel(-delta / 2, phase: .changed)
            guard !pull.armed, unchanged() else { throw Failure("Disarm by backing off after a pause.") }
            try wheel(phase: .ended)
            if !reduceMotion, layer.animation(forKey: "spaceSwipe") == nil { throw Failure("Animate the edge back to rest.") }
            try await settle()
            guard unchanged(), pull.superview == nil else { throw Failure("Stay on the edge space.") }

            try wheel(delta, phase: .began)
            try wheel(phase: .cancelled)
            try await settle()
            guard unchanged() else { throw Failure("Discard even an armed pull on cancellation.") }

            if delta < 0 { document.focusContent() }
            let responder = window.firstResponder
            try wheel(delta, phase: .began)
            let held = layer.affineTransform().tx
            try await Task.sleep(for: .milliseconds(400))
            try wheel(phase: .ended)
            let staged = canvas.stagedSwipeID
            let incoming = strip.subviews.first { ($0 as? NSButton)?.state == .on }
            if !reduceMotion {
                guard staged != nil, panel.snapshot().spaces.map(\.id) == ids, canvas.swipeIncomingSeparatorForCheck != nil,
                      (layer.animation(forKey: "spaceSwipe") as? CABasicAnimation)?.fromValue as? CGFloat == held
                else { throw Failure("Start the new space slide at the held position on release.") }
            }
            try wheel(delta * 3, momentum: .begin)
            try wheel(momentum: .end)
            try await settle()
            let after = panel.snapshot()
            guard let added = after.selectedSpace, !ids.contains(added), reduceMotion || staged == added,
                  after.spaces.map(\.id) == (delta > 0 ? [added] + ids : ids + [added]),
                  delta > 0 ? window.focusedPanelFrame?.kind == .empty : window.firstResponder === responder,
                  let button = strip.reorderTiles.first(where: { $0.id == added })?.button, button === incoming, button.state == .on
            else { throw Failure("Create one space at the pulled edge and respect keyboard focus.") }
            try PanelSessionCheck.frameAction("Close Frame", in: primary)
            try await settle()
            guard panel.snapshot().spaces.map(\.id) == ids, panel.snapshot().selectedSpace == ids[index] else {
                throw Failure("Return to the previous selection after closing the new space.")
            }
        }

        // With only one space the same gesture can cross both edges.
        window = other.window
        let original = peer.snapshot(.layout)
        try wheel(180, phase: .began, at: rightPoint)
        try wheel(-360, phase: .changed, at: rightPoint)
        guard peer.snapshot(.layout) == original else { throw Failure("Keep the sole space during a reversal.") }
        try wheel(phase: .ended, at: rightPoint)
        try await settle()
        let peerIDs = peer.snapshot().spaces.map(\.id)
        guard ids.count == 3, peerIDs.count == 2, peerIDs.first == original.selectedSpace, peer.snapshot().selectedSpace == peerIDs.last
        else { throw Failure("Insert at the final edge only, even after reversing an armed pull.") }
        window = document.window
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
        window.showPanelControlFocusForCheck = true
        func redLight(_ frame: PanelFrameView) throws -> Bool {
            let color = try PanelFramePresentationCheck.headerColor(of: frame, button: "Edit.Panel.FrameClose")
            return color.redComponent > color.greenComponent + 0.3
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
        if !reduceMotion {
            guard let travel = canvas.swipeDestinationOffsetForCheck, !tests.header.isFocused, header.isFocused else {
                throw Failure("Leave keyboard input in the source during a swipe.")
            }
            func checkTransfer() throws {
                let progress = abs(layer.affineTransform().tx / travel)
                try PanelFramePresentationCheck.checkLights(canvas.outgoingHeaderForCheck, header: header, amount: 1 - progress)
                try PanelFramePresentationCheck.checkLights(canvas.incomingHeaderForCheck, header: tests.header, amount: progress)
            }
            try checkTransfer()
            firstSwipeGap = try checkSwipeEdges(in: canvas, toward: .next, color: dividerColor)
            for fraction in [0.5, 0.75, 0.5] {
                try wheel(Int32((-travel * fraction - layer.affineTransform().tx).rounded()), phase: .changed)
                guard abs(abs(layer.affineTransform().tx / travel) - fraction) < 0.01 else {
                    throw Failure("Reach the intended swipe fraction.")
                }
                try checkTransfer()
            }
            try await Task.sleep(for: .milliseconds(120))
            try checkTransfer()
            document.focusContent()
            guard canvas.incomingHeaderForCheck == nil, canvas.outgoingHeaderForCheck == nil,
                  !tests.header.showsFocus, !header.showsFocus, try !redLight(tests) else {
                throw Failure("Follow focus leaving during a held swipe.")
            }
            guard window.makeFirstResponder(terminal) else { throw Failure("Restore terminal focus.") }
            try checkTransfer()
        }
        try wheel(phase: .cancelled)
        try await settle()
        guard tests.window == nil, !tests.header.showsFocus, window.focusedPanelFrame === firstFrame, try redLight(firstFrame) else {
            throw Failure("Return to the original layout and focus after cancellation.")
        }

        try wheel(-150, phase: .began, at: headerPoint)
        try wheel(phase: .ended)
        if !reduceMotion, panel.snapshot().selectedSpace != ids[0] { throw Failure("Keep selection until the handoff.") }
        if !reduceMotion {
            guard let incoming = canvas.swipeDestinationOffsetForCheck,
                  let fade = canvas.incomingHeaderForCheck?.animation(forKey: "focus") as? CABasicAnimation,
                  fade.duration == layer.animation(forKey: "spaceSwipe")?.duration,
                  (layer.animation(forKey: "spaceSwipe") as? CABasicAnimation)?.toValue as? CGFloat == -incoming else {
                throw Failure("Settle with the staged layout exactly filling the panel.")
            }
        }
        try wheel(-400, momentum: .begin)
        try wheel(momentum: .end)
        try await settle()
        guard panel.snapshot().selectedSpace == ids[1], peer.snapshot().selectedSpace == peerIDs[1],
              window.focusedPanelFrame === tests, tests.header.showsFocus, !header.showsFocus, try redLight(tests),
              tests.window === window, firstFrame.window == nil else {
            throw Failure("Land on the same Tests layout and focus it, exactly one space away.")
        }
        window.showPanelControlFocusForCheck = false

        try wheel(-150, phase: .began)
        try wheel(phase: .ended)
        try await settle()
        try await edge(2, delta: -170)
        window = other.window

        if !reduceMotion {
            window.showPanelControlFocusForCheck = true
            peer.focusPanel(from: .keyboard)
            guard let choice = window.firstResponder as? NSButton,
                  let nextChoice = PanelSessionCheck.find("Edit.Panel.Choose.preview", in: right) as? NSButton,
                  let chooser = choice.superview as? PanelFrameChooser, let chooserLayer = chooser.layer,
                  let ring = chooser.focusRingForCheck, ring.superlayer === chooserLayer,
                  let ringColor = ring.strokeColor,
                  let rightPlane = rightCanvas.swipeLayerForCheck, let canvasLayer = rightCanvas.layer,
                  choice.focusRingType == .none, nextChoice.focusRingType == .none else {
                throw Failure("Find the focused chooser in the right panel.")
            }
            let restingPosition = canvasLayer.convert(ring.frame, from: chooserLayer)
            window.displayIfNeeded()
            guard paintsFocusOutline(at: restingPosition, in: canvasLayer, color: ringColor) else {
                throw Failure("Paint the chooser’s ring before the swipe.")
            }
            try wheel(82, phase: .began, at: rightPoint)
            guard chooser.focusRingForCheck === ring, choice.focusRingType == .none,
                  window.firstResponder === choice else {
                throw Failure("Keep the chooser's own ring and keyboard focus through the swipe.")
            }
            let ringPosition = canvasLayer.convert(ring.frame, from: chooserLayer)
            let buttonPosition = rightCanvas.convert(choice.bounds, from: choice)
            guard ringPosition.midX > buttonPosition.midX + 20,
                  abs(ringPosition.midX - buttonPosition.midX - rightPlane.affineTransform().tx) < 1 else {
                throw Failure("Translate the focus ring the same distance as its button.")
            }
            window.displayIfNeeded()
            guard paintsFocusOutline(at: ringPosition, in: canvasLayer, color: ringColor),
                  !paintsFocusOutline(at: restingPosition, in: canvasLayer, color: ringColor) else {
                throw Failure("Paint the ring on the moving button and clear its original position during the swipe.")
            }
            guard window.makeFirstResponder(nextChoice), chooser.focusRingForCheck === ring,
                  abs(ring.frame.midX - nextChoice.frame.midX) < 1,
                  abs(ring.frame.midY - nextChoice.frame.midY) < 1 else {
                throw Failure("Follow keyboard focus to a different button during the swipe.")
            }
            try wheel(phase: .cancelled, at: rightPoint)
            try await settle()
            guard chooser.focusRingForCheck === ring,
                  nextChoice.focusRingType == .none, window.firstResponder === nextChoice else {
                throw Failure("Restore the resting focus ring after the return animation.")
            }
            guard window.makeFirstResponder(choice) else { throw Failure("Refocus the outgoing chooser button.") }
            try wheel(150, phase: .began, at: rightPoint)
            try wheel(phase: .ended, at: rightPoint)
            try await settle()
            window.displayIfNeeded()
            guard peer.snapshot().selectedSpace == peerIDs[0], window.firstResponder === report,
                  chooser.window == nil, chooser.focusRingForCheck == nil,
                  !paintsFocusOutline(at: restingPosition, in: canvasLayer, color: ringColor) else {
                throw Failure("Focus the previous space and remove the chooser’s ring on the first settled frame.")
            }
            window.showPanelControlFocusForCheck = false
            try PanelSessionCheck.select(1, in: right)
            try await settle()
        }

        window = document.window
        document.focusContent()
        try wheel(150, phase: .began)
        if !reduceMotion {
            guard canvas.incomingHeaderForCheck == nil, canvas.outgoingHeaderForCheck == nil,
                  !tests.header.showsFocus, !tests.header.isFocused else { throw Failure("Keep the incoming frame inactive while the editor has focus.") }
            try checkSwipeEdges(in: canvas, toward: .previous, color: dividerColor)
        }
        try wheel(phase: .ended)
        try await settle()
        let position = LSPPosition(line: 22, character: 16)
        window = other.window
        other.focusContent()
        let model = other.leanInfoview.model
        // Supply report updates directly without starting a language server in this fixture.
        model.onVisibilityChange = nil
        model.display(.result(fileName: "SwipeProof.lean", position: position, goals: nil, expectedType: nil, messages: []))
        // A rightward swipe reveals the right edge of the report first. Reveal its left-aligned title too.
        try wheel(Int32(rightCanvas.bounds.width) - 8, phase: .began, at: rightPoint)
        if !reduceMotion {
            guard let title = PanelSessionCheck.find("Edit.Lean.Current.Title", in: report) as? NSTextField,
                  title.stringValue == "SwipeProof.lean:23:16", !title.visibleRect.isEmpty,
                  let body = PanelSessionCheck.find("Edit.Lean.Current.Empty", in: report) as? NSTextField,
                  let slide = rightCanvas.swipeLayerForCheck?.affineTransform().tx,
                  let incoming = rightCanvas.swipeDestinationOffsetForCheck,
                  let layer = rightCanvas.layer, peer.snapshot().selectedSpace == peerIDs[1] else {
                throw Failure("Make the incoming Lean report drawable on the first frame of the held swipe.")
            }
            rightSwipeGap = try checkSwipeEdges(in: rightCanvas, toward: .previous, color: dividerColor)
            window.displayIfNeeded()
            for field in [title, body] {
                let rect = rightCanvas.convert(field.bounds, from: field)
                    .offsetBy(dx: incoming + slide, dy: 0).intersection(rightCanvas.bounds)
                guard paintsText(in: rect, from: layer) else {
                    throw Failure("Composite \(field.stringValue) in the incoming layout while the swipe is held.")
                }
            }
            model.display(.result(fileName: "HeldProof.lean", position: position, goals: nil, expectedType: nil, messages: []))
            guard title.stringValue == "HeldProof.lean:23:16" else {
                throw Failure("Refresh the incoming report while it is visible alongside the current space.")
            }
        }
        try wheel(phase: .ended)
        try await settle()
        guard panel.snapshot().selectedSpace == ids[1], peer.snapshot().selectedSpace == peerIDs[0],
              window.firstResponder === other.editor else {
            throw Failure("Swipe right to the preceding space and switch the right panel independently of editor focus.")
        }
        let expectedTitle = reduceMotion ? "SwipeProof.lean:23:16" : "HeldProof.lean:23:16"
        window.displayIfNeeded()
        guard let landed = PanelSessionCheck.find("Edit.Lean.Current.Title", in: report) as? NSTextField,
              let canvasLayer = rightCanvas.layer, landed.stringValue == expectedTitle, report.window === window,
              paintsText(in: rightCanvas.convert(landed.bounds, from: landed), from: canvasLayer) else {
            throw Failure("Keep the same report and title on the first frame after landing.")
        }
        if !reduceMotion {
            window.showPanelControlFocusForCheck = true
            report.focus()
            guard let frame = window.focusedPanelFrame, frame.body === report else {
                throw Failure("Focus the Lean report and its frame before swiping.")
            }
            try wheel(-80, phase: .began, at: rightPoint)
            guard rightCanvas.stagedSwipeID == peerIDs[1], report.focusRingType == .none,
                  window.firstResponder === report, window.focusedPanelFrame === frame else {
                throw Failure("Keep only the Lean frame outline while its focused report is sliding.")
            }
            try wheel(phase: .cancelled, at: rightPoint)
            try await settle()
            window.showPanelControlFocusForCheck = false

            let center = NSPoint(x: rightCanvas.bounds.midX, y: rightCanvas.bounds.midY)
            rightCanvas.magnify(state: .began, amount: 0, at: center)
            for amount in [-0.05, -0.18, -0.37] {
                rightCanvas.magnify(state: .changed, amount: amount, at: center)
                window.displayIfNeeded()
                try PanelSessionCheck.checkPaintedZoomOutline(in: rightCanvas)
            }
            rightCanvas.magnify(state: .cancelled, amount: -0.37, at: center)
            try await settle()
        }

        try PanelSessionCheck.select(1, in: right)
        try await settle()
        model.display(.result(fileName: "OverviewProof.lean", position: position, goals: nil, expectedType: nil, messages: []))
        let overview = try PanelSessionCheck.openOverview(in: right)
        guard case let .frame(.leanInfoview, _, lines, _) = overview.spaces.first(where: { $0.id == peerIDs[0] })?.layout,
              lines.contains("OverviewProof.lean:23:16"), lines.contains("No information at this position.") else {
            throw Failure("Show the latest available report in the first overview frame, before the native capture.")
        }
        if !reduceMotion {
            try checkGap(rightSwipeGap, between: peerIDs, in: overview, canvas: rightCanvas)
            let firstOverview = try PanelSessionCheck.openOverview(in: primary)
            try checkGap(firstSwipeGap, between: ids, in: firstOverview, canvas: canvas)
        }

        try PanelSessionCheck.select(1, in: right)
        try await settle()
        try PanelSessionCheck.fill(.preview, in: other)
        window.layoutIfNeeded()
        window.showPanelControlFocusForCheck = true
        guard let frame = window.focusedPanelFrame, let preview = frame.body as? PlaydatePreviewView,
              let button = PanelSessionCheck.find("Edit.Playdate.ChooseGame", in: frame.header) as? NSButton,
              let lcd = PanelSessionCheck.find("Edit.Playdate.LCD", in: preview)?.layer,
              let headerLayer = frame.header.layer, let canvasLayer = rightCanvas.layer else {
            throw Failure("Find the mounted Playdate display and its header action.")
        }

        // The window must enforce this before a native control gets focus, even if a new control requests a ring.
        button.focusRingType = .exterior
        guard window.makeFirstResponder(button), window.firstResponder === button, button.focusRingType == .none,
              let ring = frame.header.focusRingForCheck, ring.superlayer === headerLayer else {
            throw Failure("Focus a native header control using its own composited ring.")
        }
        let restingRing = canvasLayer.convert(ring.frame, from: headerLayer)
        try wheel(82, phase: .began, at: rightPoint)
        if !reduceMotion {
            let movingRing = canvasLayer.convert(ring.frame, from: headerLayer)
            guard frame.header.focusRingForCheck === ring, window.firstResponder === button,
                  movingRing.midX > restingRing.midX + 20,
                  movingRing == restingRing.offsetBy(dx: rightCanvas.swipeLayerForCheck?.affineTransform().tx ?? 0, dy: 0) else {
                throw Failure("Move the header control's focus ring with its space.")
            }
        }
        try wheel(phase: .cancelled, at: rightPoint)
        try await settle()
        window.displayIfNeeded()
        let bezel = try paintedBezel(above: lcd, in: canvasLayer)
        preview.focusControls()
        guard window.firstResponder === preview, frame.header.isFocused, frame.header.focusRingForCheck == nil,
              preview.focusRingType == .none, preview.focusRingMaskBounds.isEmpty,
              try paintedBezel(above: lcd, in: canvasLayer) == bezel else {
            throw Failure("Indicate Playdate keyboard focus in its header and leave the bezel clear.")
        }
        try wheel(125, phase: .began, at: rightPoint)
        guard window.firstResponder === preview, peer.snapshot().selectedSpace == peerIDs[1],
              preview.focusRingType == .none, frame.header.focusRingForCheck == nil,
              try paintedBezel(above: lcd, in: canvasLayer) == bezel else {
            throw Failure("Keep Playdate focused without adding an outline while the swipe is held.")
        }
        try wheel(phase: .ended, at: rightPoint)
        try await settle()
        guard preview.window == nil, window.firstResponder === report, peer.snapshot().selectedSpace == peerIDs[0] else {
            throw Failure("Hand keyboard focus from Playdate to the previous space after landing.")
        }
    }

    // Compare the horizontal centers of the ink in the two lines. Either line
    // can move with the ring, but their relative position must stay constant.
    private static func captionOffset(in layer: CALayer) throws -> CGFloat {
        guard let bitmap = CGContext(data: nil, width: 176, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure("Sample the release hint.") }
        bitmap.scaleBy(x: 2, y: 2)
        bitmap.translateBy(x: 44 - layer.bounds.midX, y: 44 - layer.bounds.midY)
        layer.render(in: bitmap)
        func center(_ rows: Range<Int>) throws -> CGFloat {
            var weight = 0, moment = 0
            for row in rows {
                for x in 0..<bitmap.width {
                    let ink = max(0, Int(pixels[row * bitmap.bytesPerRow + x * 4 + 3]) - 32)
                    weight += ink
                    moment += x * ink
                }
            }
            guard weight > 0 else { throw Failure("Show both lines of the release hint.") }
            return CGFloat(moment) / CGFloat(weight)
        }
        return try center(0..<30) - center(30..<60)
    }

    private static func paintedBezel(above lcd: CALayer, in panel: CALayer) throws -> Data {
        let screen = panel.convert(lcd.bounds, from: lcd)
        guard !screen.isEmpty, screen.midX + 6 < panel.bounds.maxX,
              let bitmap = CGContext(data: nil, width: 12, height: 14, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data else { throw Failure("Sample the LCD and surrounding bezel inside the panel.") }
        bitmap.translateBy(x: -(floor(screen.midX) - 6), y: -(floor(screen.maxY) - 3))
        panel.render(in: bitmap)
        guard pixels.load(fromByteOffset: bitmap.bytesPerRow * 7 + 3, as: UInt8.self) == 255 else {
            throw Failure("Render the Playdate bezel in the sampled frame.")
        }
        return Data(bytes: pixels, count: bitmap.bytesPerRow * bitmap.height)
    }

    @discardableResult
    private static func checkSwipeEdges(in canvas: PanelSpaceCanvas, toward direction: PanelSpaceDirection,
                                        color: CGColor?) throws -> CGFloat {
        guard let layer = canvas.swipeLayerForCheck, let viewport = canvas.layer,
              let outgoing = canvas.swipeSeparatorForCheck, let arriving = canvas.swipeIncomingSeparatorForCheck,
              let incomingOffset = canvas.swipeDestinationOffsetForCheck,
              [outgoing, arriving].allSatisfy({ edge in
                  edge.superlayer === layer && edge.frame.width == PanelFrameBorder.width &&
                      edge.frame.height == canvas.bounds.height && edge.backgroundColor == color &&
                      viewport.bounds.contains(viewport.convert(edge.position, from: layer))
              }) else {
            throw Failure("Show matching one-point edges on both spaces during the swipe.")
        }
        let current = canvas.bounds
        let incoming = current.offsetBy(dx: incomingOffset, dy: 0)
        let gap = direction == .next ? arriving.frame.minX - outgoing.frame.maxX : outgoing.frame.minX - arriving.frame.maxX
        let outgoingEdge = direction == .next ? outgoing.frame.minX - current.maxX : outgoing.frame.maxX - current.minX
        let arrivingEdge = direction == .next ? arriving.frame.maxX - incoming.minX : arriving.frame.minX - incoming.maxX
        guard gap > 0, abs(outgoingEdge) < 0.01, abs(arrivingEdge) < 0.01 else {
            throw Failure("Keep the exposed glass between the edges, with each edge attached to its space.")
        }
        return abs(incomingOffset) - current.width
    }

    private static func checkGap(_ swipeGap: CGFloat?, between ids: [UUID], in overview: PanelSpaceOverviewController,
                                 canvas: PanelSpaceCanvas) throws {
        guard let swipeGap,
              let first = overview.thumbnailRect(for: ids[0], in: canvas),
              let second = overview.thumbnailRect(for: ids[1], in: canvas) else {
            throw Failure("Measure the spacing between the laid-out overview cards and live spaces.")
        }
        let horizontal = abs(first.midX - second.midX) - first.width
        let vertical = abs(first.midY - second.midY) - first.height
        let overviewGap = max(horizontal, vertical)
        let fullSizeGap = overviewGap * canvas.bounds.width / first.width
        guard abs(swipeGap - fullSizeGap) < 0.01 else {
            throw Failure("Match the swipe gap \(swipeGap) to the overview's \(overviewGap)-point gap scaled to \(fullSizeGap) points.")
        }
    }

    private static func paintsFocusOutline(at frame: CGRect, in layer: CALayer, color: CGColor) -> Bool {
        // Sample the straight top edge of the ring in the composited panel.
        let sample = CGRect(x: floor(frame.midX) - 6, y: floor(frame.maxY) - 5, width: 12, height: 6)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let components = color.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              let bitmap = CGContext(data: nil, width: Int(sample.width), height: Int(sample.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        bitmap.translateBy(x: -sample.minX, y: -sample.minY)
        layer.render(in: bitmap)
        return (0..<bitmap.height).contains { row in
            (0..<bitmap.width).allSatisfy { column in
                let pixel = row * bitmap.bytesPerRow + 4 * column
                let alpha = CGFloat(pixels[pixel + 3]) / 255
                guard alpha > 0, abs(alpha - components[3]) < 0.08 else { return false }
                return (0..<3).allSatisfy {
                    abs(CGFloat(pixels[pixel + $0]) / (255 * alpha) - components[$0]) < 0.08
                }
            }
        }
    }

    private static func paintsText(in rect: CGRect, from layer: CALayer) -> Bool {
        guard !rect.isEmpty,
              let bitmap = CGContext(data: nil, width: Int(ceil(rect.width)), height: Int(ceil(rect.height)),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        bitmap.translateBy(x: -rect.minX, y: -rect.minY)
        layer.render(in: bitmap)
        return (0..<bitmap.height).contains { row in
            (0..<bitmap.width).contains { column in pixels[row * bitmap.bytesPerRow + 4 * column + 3] > 100 }
        }
    }
}
