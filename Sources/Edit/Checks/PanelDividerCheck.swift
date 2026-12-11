import AppKit

@MainActor
enum PanelDividerCheck {
    static func run(in app: Edit) throws {
        for direction in [TerminalSplitDirection.right, .down] {
            for nestedFirst in [true, false] {
                try check(in: app, direction: direction, nestedFirst: nestedFirst, mixed: false)
            }
        }
        try check(in: app, direction: .right, nestedFirst: true, mixed: true)
    }

    private static func check(in app: Edit, direction: TerminalSplitDirection, nestedFirst: Bool, mixed: Bool) throws {
        let selected = UUID()
        let frame = TerminalLayoutState.frame(id: selected, content: .empty, directory: nil)
        func empty() -> TerminalLayoutState { .frame(id: UUID(), content: .empty, directory: nil) }
        func pair(_ first: TerminalLayoutState, _ second: TerminalLayoutState, fraction: CGFloat = 0.5) -> TerminalLayoutState {
            .split(direction: direction, firstFraction: fraction, first: first, second: second)
        }
        var nested = pair(frame, empty())
        if mixed {
            nested = .split(direction: .down, firstFraction: 0.5, first: nested,
                            second: pair(empty(), empty(), fraction: 0.6))
        }
        let layout = nestedFirst ? pair(nested, empty()) : pair(empty(), nested)
        let space = TerminalSpaceState(id: UUID(), name: "Split", layout: layout, lastPane: selected)
        let panel = TerminalPanelState(dock: .right, spaces: [space], selectedSpace: space.id, nextSpaceNumber: 2)
        let state = DocumentTerminalState(panel: panel, sizes: TerminalDockSizes(), isVisible: true, wasFocused: false)
        func open(_ state: DocumentTerminalState) -> DocumentWindow {
            let document = app.makeDocument()
            document.window.setContentSize(NSSize(width: 960, height: 680))
            document.restoreTerminal(state)
            document.window.layoutIfNeeded()
            return document
        }
        let document = open(state)
        defer { document.window.close() }
        let splits = panelSplits(in: try PanelSessionCheck.panelView(.right, in: document.window))
        guard splits.count == (mixed ? 4 : 2), let root = splits.first else { throw Failure("find the test dividers") }
        let inner = splits.dropFirst().filter { $0.isVertical == root.isVertical }
        func position(_ split: NSSplitView) -> CGFloat {
            let point = root.convert(dividerPoint(split), from: split)
            return split.isVertical ? point.x : point.y
        }

        let rootStart = position(root)
        var fixed = inner.map(position)
        let delta: CGFloat = 5
        try drag(root, by: delta, in: document.window)
        try same(position(root), rootStart + delta, "move the outer divider with the mouse")
        for (split, before) in zip(inner, fixed) {
            try same(position(split), before, "keep a nested divider fixed during the outer drag")
        }

        guard let inside = inner.first else { throw Failure("find the inner divider") }
        try drag(inside, by: -delta, in: document.window)
        try same(position(inside), fixed[0] - delta, "move the inner divider in a standard-size right panel")
        try same(position(root), rootStart + delta, "keep the outer divider fixed during the inner drag")

        let beforeSave = splits.map(position)
        guard let saved = document.sessionDocument().terminal else { throw Failure("save the resized layout") }
        let restored = open(saved)
        defer { restored.window.close() }
        let reopened = panelSplits(in: try PanelSessionCheck.panelView(.right, in: restored.window))
        guard reopened.count == splits.count, let restoredRoot = reopened.first else { throw Failure("restore all splits") }
        for (split, before) in zip(reopened, beforeSave) {
            let point = restoredRoot.convert(dividerPoint(split), from: split)
            try same(split.isVertical ? point.x : point.y, before, "restore the divider position")
        }
        if direction == .right {
            let columns = reopened.filter(\.isVertical)
            let fractions = columns.map { $0.arrangedSubviews[0].frame.width / ($0.bounds.width - $0.dividerThickness) }
            let originalWidth = restoredRoot.bounds.width
            try PanelSessionCheck.resizeInspector(in: restored.window, to: originalWidth + 96)
            guard restoredRoot.bounds.width > originalWidth else { throw Failure("resize the entire panel") }
            for (split, fraction) in zip(columns, fractions) {
                try same(split.arrangedSubviews[0].frame.width, (split.bounds.width - split.dividerThickness) * fraction,
                         "scale the saved proportions when the panel grows")
            }
        }

        // The narrower of the frames along a shared edge limits further motion.
        fixed = inner.map(position)
        root.setPosition(nestedFirst ? 0 : 10_000, ofDividerAt: 0)
        document.window.layoutIfNeeded()
        let touching = inner.map { $0.arrangedSubviews[nestedFirst ? 1 : 0].frame }
        let smallest = touching.map { root.isVertical ? $0.width : $0.height }.min() ?? 0
        try same(smallest, root.isVertical ? 72 : 32, "stop at the adjacent frame's minimum size")
        for (split, before) in zip(inner, fixed) {
            try same(position(split), before, "keep every other parallel divider fixed at the limit")
        }
    }

    private static func panelSplits(in view: NSView) -> [NSSplitView] {
        let split = view.identifier?.rawValue == "Edit.Terminal.Split" ? view as? NSSplitView : nil
        return (split.map { [$0] } ?? []) + view.subviews.flatMap(panelSplits)
    }

    private static func dividerPoint(_ split: NSSplitView) -> NSPoint {
        let first = split.arrangedSubviews[0].frame
        return split.isVertical
            ? NSPoint(x: first.maxX + split.dividerThickness / 2, y: first.midY)
            : NSPoint(x: first.midX, y: first.maxY + split.dividerThickness / 2)
    }

    private static func drag(_ split: NSSplitView, by delta: CGFloat, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType, by offset: CGFloat) throws -> NSEvent {
            var point = dividerPoint(split)
            if split.isVertical { point.x += offset } else { point.y += offset }
            guard let event = NSEvent.mouseEvent(with: type, location: split.convert(point, to: nil), modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 1, clickCount: 1, pressure: 1) else {
                throw Failure("create the divider mouse event")
            }
            return event
        }
        let down = try event(.leftMouseDown, by: 0)
        NSApp.postEvent(try event(.leftMouseDragged, by: delta / 2), atStart: false)
        NSApp.postEvent(try event(.leftMouseDragged, by: delta), atStart: false)
        NSApp.postEvent(try event(.leftMouseUp, by: delta), atStart: false)
        split.mouseDown(with: down)
        window.layoutIfNeeded()
    }

    private static func same(_ actual: CGFloat, _ expected: CGFloat, _ operation: String) throws {
        guard abs(actual - expected) < 1 else { throw Failure("\(operation) (got \(actual), expected \(expected))") }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = "Panel divider check could not \(description)." }
    }
}
