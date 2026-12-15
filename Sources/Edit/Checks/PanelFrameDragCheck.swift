import AppKit
import SwiftTerm

@MainActor
enum PanelFrameDragCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Frame drag: " + message }
    }

    static func run(in app: Edit) throws {
        let ids = [UUID(), UUID(), UUID()]
        func leaf(_ index: Int) -> TerminalLayoutState { .frame(id: ids[index], content: .empty, directory: nil) }
        let nested = TerminalLayoutState.split(direction: .down, firstFraction: 0.37, first: leaf(0), second: leaf(1))
        let original = TerminalLayoutState.split(direction: .right, firstFraction: 0.63, first: nested, second: leaf(2))
        let space = TerminalSpaceState(id: UUID(), name: "", layout: original, lastPane: ids[2])
        let panelState = TerminalPanelState(dock: .right, spaces: [space], selectedSpace: space.id, nextSpaceNumber: 2)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setContentSize(NSSize(width: 960, height: 680))
        document.restoreTerminal(.init(panel: panelState, sizes: .init(), isVisible: true, wasFocused: true))
        window.layoutIfNeeded()
        func frames(in view: NSView) -> [PanelFrameView] {
            if let frame = view as? PanelFrameView { return [frame] }
            return view.subviews.flatMap(frames)
        }
        let all = frames(in: try PanelSessionCheck.panelView(.right, in: window))
        guard let first = all.first(where: { $0.id == ids[0] }), let second = all.first(where: { $0.id == ids[1] }),
              let source = all.first(where: { $0.id == ids[2] }), let panel = source.panel else {
            throw Failure("Restore the three-frame fixture.")
        }
        try PanelSessionCheck.press("Edit.Panel.FrameExpand", in: source.header)
        let saved = try JSONEncoder().encode(panel.snapshot())
        let expanded = try JSONDecoder().decode(TerminalPanelState.self, from: saved)
        guard expanded.spaces.count == 2, expanded.spaces.first?.layout == nested,
              expanded.selectedSpace == expanded.spaces.last?.id, source.header.expanded else {
            throw Failure("Expand into a new space, leaving the nested rows intact.")
        }
        let reopened = app.makeDocument()
        defer { reopened.window.close() }
        reopened.restoreTerminal(.init(panel: expanded, sizes: .init(), isVisible: true, wasFocused: true))
        guard let restored = reopened.window.focusedPanelFrame, restored.id == source.id, restored.header.expanded else {
            throw Failure("Reopen the expanded frame with a return destination.")
        }
        try PanelSessionCheck.press("Edit.Panel.FrameExpand", in: restored.header)
        guard let returned = restored.panel?.snapshot(), returned.spaces.count == 1,
              returned.selectedSpace == space.id, returned.spaces.first?.layout == original else {
            throw Failure("Return to the same side and divider proportions after reopening.")
        }
        try PanelSessionCheck.press("Edit.Panel.FrameExpand", in: source.header)
        window.layoutIfNeeded()
        let rects = [first, second, source].map { $0.convert($0.bounds, to: nil) }
        source.focusChooser()
        let focus = window.firstResponder
        guard panel.beginFrameDrag(source), source.window == nil, first.window === window, second.window === window,
              first.convert(first.bounds, to: nil).maxX == rects[2].maxX,
              second.convert(second.bounds, to: nil).maxX == rects[2].maxX,
              document.sessionDocument().terminal?.panels.first(where: { $0.panel.dock == .right })?.wasFocused == true,
              panel.snapshot().spaces.first?.layout == original else {
            throw Failure("Lift the frame, expand both neighboring rows and keep the complete saved layout and focus.")
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func dragToRightEdge() -> CheckDraggingInfo {
            CheckDraggingInfo(source: source.header,
                              location: first.convert(NSPoint(x: first.bounds.maxX - 2, y: first.bounds.midY), to: nil),
                              pasteboard: pasteboard)
        }
        try PanelFramePresentationCheck.checkDropPreview(from: source.header, onto: first, pasteboard: pasteboard)
        let drag = dragToRightEdge()
        guard first.draggingEntered(drag) == .move else { throw Failure("Offer the newly exposed right edge of the expanded row.") }
        first.draggingExited(drag)
        panel.cancelFrameDrag()
        guard source.window === window, window.firstResponder === focus, panel.snapshot().spaces.first?.layout == original,
              [first, second, source].map({ $0.convert($0.bounds, to: nil) }) == rects else {
            throw Failure("Restore the exact nested tree, divider positions and keyboard target on cancellation.")
        }
        guard panel.beginFrameDrag(source), first.performDragOperation(dragToRightEdge()) else {
            throw Failure("Place the lifted frame into the expanded nested row.")
        }
        window.layoutIfNeeded()
        let firstRect = first.convert(first.bounds, to: nil), moved = source.convert(source.bounds, to: nil)
        guard source.window === window, PanelFrameView.containing(window.firstResponder) === source,
              moved.minX >= firstRect.maxX, abs(moved.midY - firstRect.midY) < 1,
              abs(second.bounds.width - (first.bounds.width + source.bounds.width)) <= 2,
              Set(frames(in: panel.view).map(\.id)) == Set(ids) else {
            throw Failure("Commit the new split once, keeping the same three frames.")
        }

        try PanelSessionCheck.createSpace(in: panel.view)
        try PanelSessionCheck.fill(.terminal, in: document)
        window.setFrameOrigin(NSPoint(x: -12_000, y: -12_000))
        window.orderBack(nil)
        try PanelSessionCheck.resizeInspector(in: window, to: 390)
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive,
              let terminal = window.firstResponder as? LocalProcessTerminalView,
              let lifted = PanelFrameView.containing(terminal),
              let canvas = PanelSessionCheck.find("Edit.Panel.Canvas", in: panel.view) as? PanelSpaceCanvas,
              let button = panel.spaceStrip.subviews.first(where: { $0.toolTip == "Space 1" }) as? NSButton else {
            throw Failure("Find the live terminal and space diagram in the hidden inspector.")
        }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let overDiagram = window.convertPoint(toScreen: point)
        let outside = window.convertPoint(toScreen: canvas.convert(.zero, to: nil))
        let savedLayout = panel.snapshot(.layout)
        let pid = terminal.process.shellPid
        terminal.feed(text: "\r\nDragMarker\r\n")
        // Supply only the pointer position. Run the same timer as a stationary
        // drag in AppKit's tracking loop without sending any destination events.
        func track(until condition: () -> Bool) throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw Failure("React to the held drag in tracking mode.") }
                _ = RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.01))
            }
        }
        func hoverFirstSpace(leaveFirst: Bool = false) throws {
            final class Pointer { var point = NSPoint.zero }
            let pointer = Pointer()
            pointer.point = overDiagram
            guard window.contentView?.superview?.hitTest(point) === button,
                  panel.beginFrameDrag(lifted, pointer: { pointer.point }) else { throw Failure("Lift the terminal frame.") }
            try track { button.isHighlighted }
            if leaveFirst {
                pointer.point = outside
                try track { !button.isHighlighted }
                guard !canvas.isTransitioning, second.window == nil else { throw Failure("Ignore a brief pass over a diagram.") }
                pointer.point = overDiagram
            }
            try track { canvas.stagedSwipeID == space.id || second.window === window }
        }
        try hoverFirstSpace(leaveFirst: true)
        panel.finishClickTransition()
        guard second.window === window, lifted.window == nil, panel.snapshot(.layout) == savedLayout else {
            throw Failure("Preview the live layout without committing the selection or the move.")
        }
        panel.cancelFrameDrag()
        guard second.window == nil, !button.isHighlighted, window.firstResponder === terminal,
              panel.snapshot(.layout) == savedLayout else { throw Failure("Cancel back to the exact source and focus.") }
        try hoverFirstSpace()
        // Stay inside the right split target, clear of the window's resize grip.
        let target = second.convert(NSPoint(x: second.bounds.width * 0.9, y: second.bounds.midY), to: nil)
        let drop = CheckDraggingInfo(source: lifted.header, location: target, pasteboard: pasteboard)
        guard let hit = window.contentView?.superview?.hitTest(target), hit.isDescendant(of: second),
              second.draggingEntered(drop) == .move, second.performDragOperation(drop) else {
            throw Failure("Accept a drop on the intended edge even before the slide settles.")
        }
        let result = panel.snapshot(.layout)
        guard result.selectedSpace == space.id, result.spaces[0].lastPane == lifted.id,
              result.spaces[1].layout.firstFrame(of: .empty) != nil, frames(in: panel.view).count == 4,
              lifted.convert(lifted.bounds, to: nil).minX >= second.convert(second.bounds, to: nil).maxX,
              window.firstResponder === terminal, terminal.process.shellPid == pid,
              terminal.terminalStateSnapshot().visibleRows.contains(where: { $0.text.contains("DragMarker") }) else {
            throw Failure("Move the same focused terminal into the nested split and leave the original space empty.")
        }

        guard let other = panel.spaceStrip.subviews.first(where: { $0.toolTip == "Space 2" }) else {
            throw Failure("Find the second space after the move.")
        }
        let center = other.convert(NSPoint(x: other.bounds.midX, y: other.bounds.midY), to: nil)
        let held = window.convertPoint(toScreen: center)
        guard panel.beginFrameDrag(source, pointer: { held }) else { throw Failure("Lift an empty frame out of the nested split.") }
        try track { canvas.stagedSwipeID == result.spaces[1].id || second.window == nil }
        panel.finishClickTransition()
        guard second.window == nil, source.window == nil, panel.snapshot(.layout) == result else {
            throw Failure("Show the second space under the held empty frame without altering the split.")
        }
        panel.cancelFrameDrag()
        guard source.window === window, window.firstResponder === terminal, panel.snapshot(.layout) == result else {
            throw Failure("Return to the original split and focused sibling on cancellation.")
        }

        guard let plus = PanelSessionCheck.find("Edit.Inspector.NewSpace", in: panel.spaceStrip),
              plus.registeredDraggedTypes.contains(PanelFrameView.pasteboardType) else {
            throw Failure("Register the header plus tile for a frame drop.")
        }
        let plusPoint = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
        func previewNewSpace(from layout: TerminalPanelState) throws -> PanelFrameView {
            let point = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
            let overPlus = window.convertPoint(toScreen: point)
            guard panel.beginFrameDrag(lifted, pointer: { overPlus }) else { throw Failure("Lift the running terminal.") }
            try track { canvas.stagedSwipeID == panel.spaceStrip.newSpaceID || (plus as? NSButton)?.state == .on }
            panel.finishClickTransition()
            guard let empty = frames(in: panel.view).first, empty.kind == .empty,
                  frames(in: panel.view).count == 1, panel.snapshot(.layout) == layout else {
                throw Failure("Preview a new chooser without saving a space or changing the source.")
            }
            return empty
        }
        _ = try previewNewSpace(from: result)
        panel.cancelFrameDrag()
        guard panel.snapshot(.layout) == result, window.firstResponder === terminal, second.window === window else {
            throw Failure("Discard the plus preview and restore the original split and focus.")
        }
        let direct = CheckDraggingInfo(source: lifted.header, location: plusPoint, pasteboard: pasteboard)
        let adjacent = CheckDraggingInfo(source: lifted.header, location: center, pasteboard: pasteboard)
        guard panel.beginFrameDrag(lifted), plus.draggingUpdated(adjacent).isEmpty,
              plus.draggingEntered(direct) == .move,
              plus.draggingUpdated(direct) == .move, plus.prepareForDragOperation(direct), plus.performDragOperation(direct) else {
            throw Failure("Drop on the plus tile without waiting for a hover.")
        }
        let created = panel.snapshot(.layout)
        guard created.spaces.count == 3, created.selectedSpace == created.spaces.last?.id,
              created.spaces[1] == result.spaces[1], created.spaces.last?.lastPane == lifted.id,
              frames(in: panel.view) == [lifted], window.firstResponder === terminal, terminal.process.shellPid == pid else {
            throw Failure("Move the live terminal into a new trailing space and leave the existing empty space alone.")
        }
        let empty = try previewNewSpace(from: created)
        let inside = empty.convert(NSPoint(x: empty.bounds.midX, y: empty.bounds.midY), to: nil)
        let replace = CheckDraggingInfo(source: lifted.header, location: inside, pasteboard: pasteboard)
        guard empty.draggingEntered(replace) == .move, empty.performDragOperation(replace) else {
            throw Failure("Drop inside the empty layout revealed by the plus tile.")
        }
        let movedAgain = panel.snapshot(.layout)
        guard movedAgain.spaces.count == 4, movedAgain.selectedSpace == movedAgain.spaces.last?.id,
              movedAgain.spaces[2].layout.firstFrame(of: .empty) != nil, frames(in: panel.view) == [lifted],
              window.firstResponder === terminal, terminal.process.shellPid == pid,
              terminal.terminalStateSnapshot().visibleRows.contains(where: { $0.text.contains("DragMarker") }) else {
            throw Failure("Commit the new space once and preserve the terminal session across both moves.")
        }
    }
}
