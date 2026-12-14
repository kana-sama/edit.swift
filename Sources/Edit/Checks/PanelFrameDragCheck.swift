import AppKit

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
    }
}
