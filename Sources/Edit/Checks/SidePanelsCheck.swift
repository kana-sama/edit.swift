import AppKit

@MainActor
enum SidePanelsCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Side panels: " + message }
    }

    static func run(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -12_000, y: -12_000, width: 1200, height: 700), display: false)
        window.orderBack(nil)
        window.layoutIfNeeded()
        func check(_ condition: Bool, _ message: String) throws {
            guard condition else { throw Failure(message) }
        }
        func button(_ id: NSToolbarItem.Identifier) throws -> NSButton {
            guard let button = window.toolbar?.items.first(where: { $0.itemIdentifier == id })?.view as? NSButton
            else { throw Failure("Find the pinned sidebar button.") }
            return button
        }
        func click(_ button: NSButton) throws {
            try check(button.sendAction(button.action, to: button.target), "Dispatch the toolbar click.")
        }
        func origin(_ button: NSButton) -> CGFloat { button.convert(button.bounds, to: nil).minX }
        let left = try button(DocumentTitleBar.leftPanelItemIdentifier)
        let right = try button(DocumentTitleBar.rightPanelItemIdentifier)
        let leftX = origin(left)
        let rightX = origin(right)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (toggle, behavior) in [(left, NSSplitViewItem.Behavior.sidebar), (right, .inspector)] {
            var overviewPanel: TerminalPanel?
            for opening in [true, false] {
                if behavior == .inspector && !opening {
                    overviewPanel = PanelFrameView.containing(window.firstResponder)?.panel
                    overviewPanel?.showAllSpacesFromKeyboard()
                    try check(overviewPanel?.overviewForCheck != nil, "Open the space overview before hiding the inspector.")
                }
                try click(toggle)
                guard let split = window.contentViewController as? NSSplitViewController,
                      let item = split.splitViewItems.first(where: { $0.behavior == behavior })
                else { throw Failure("Locate the native split item after the click.") }
                let pane = item.viewController.view
                var seenSliding = false
                var widths: [CGFloat] = []
                var exposure = Set<Int>()
                var editorWidths = Set<Int>()
                let started = ContinuousClock.now
                let deadline = started + .seconds(1)
                while ContinuousClock.now < deadline {
                    if let editor = document.editorContentView.layer?.presentation() {
                        editorWidths.insert(Int(editor.bounds.width.rounded()))
                    }
                    if let layer = pane.layer?.presentation(), let root = split.splitView.layer?.presentation(),
                       layer.superlayer != nil {
                        let rect = layer.convert(layer.bounds, to: root)
                        let exposed = rect.intersection(root.bounds)
                        exposure.insert(Int(exposed.width.rounded()))
                        if !exposed.isNull && exposed.width > 2 && exposed.width < rect.width - 2 {
                            seenSliding = true
                            widths.append(rect.width)
                            if let overviewPanel {
                                try check(overviewPanel.overviewForCheck != nil, "Keep the overview on screen while it slides out.")
                            }
                        }
                        if opening && abs(rect.width - exposed.width) < 1 && (seenSliding || reduced)
                            && (reduced || ContinuousClock.now - started >= .milliseconds(320)) { break }
                    } else if !opening && (seenSliding || reduced) { break }
                    try await Task.sleep(for: .milliseconds(6))
                }
                if !reduced {
                    try check(seenSliding, "Observe the \(behavior) pane sliding on \(opening ? "open" : "close") (collapsed \(item.isCollapsed), exposed \(exposure.sorted()), editor \(editorWidths.sorted())).")
                    try check((widths.max() ?? 0) - (widths.min() ?? 0) <= 2, "Keep sliding contents at their laid-out width.")
                }
                try check(item.isCollapsed != opening, "Reach the requested visibility.")
                try check(abs(origin(left) - leftX) <= 2 && abs(origin(right) - rightX) <= 2,
                          "Keep each button fixed against its window edge.")
            }
        }
        // Repeated clicks can reach AppKit before its preceding animation has finished.
        for (toggle, behavior) in [(left, NSSplitViewItem.Behavior.sidebar), (right, .inspector)] {
            try click(toggle)
            try await Task.sleep(for: .milliseconds(110))
            try click(toggle)
            try await Task.sleep(for: .milliseconds(60))
            try click(toggle)
            try await Task.sleep(for: .milliseconds(360))
            let split = window.contentViewController as? NSSplitViewController
            let item = split?.splitViewItems.first(where: { $0.behavior == behavior })
            try check(item?.isCollapsed == false && toggle.state == .on, "Keep the final visibility after rapid clicks.")
            try click(toggle)
            try await Task.sleep(for: .milliseconds(360))
            try check(item?.isCollapsed == true && toggle.state == .off, "Finish closing after reversing direction.")
        }
        document.performFind(.toggleSidebar)
        try check(document.isSidebarVisible, "Open the sidebar immediately from the keyboard.")
        document.performFind(.toggleSidebar)
        document.togglePanel(.right)
        try check(document.isTerminalDockedRight, "Open the inspector immediately from a command.")
        document.togglePanel(.right)
        try check(!document.isSidebarVisible && !document.isTerminalDockedRight, "Hide both sides immediately.")

        func space() -> TerminalSpaceState {
            let id = UUID()
            return TerminalSpaceState(id: UUID(), name: "", layout: .frame(id: id, content: .empty, directory: nil), lastPane: id)
        }
        let bottom = space()
        let trailing = space()
        let old = DocumentTerminalState(
            panel: .init(dock: .below, spaces: [bottom], selectedSpace: bottom.id, nextSpaceNumber: 2),
            sizes: .init(rightWidth: 315), isVisible: true, wasFocused: true,
            otherPanel: .init(panel: .init(dock: .right, spaces: [trailing], selectedSpace: trailing.id, nextSpaceNumber: 2),
                              isVisible: false, wasFocused: false))
        let restored = app.makeDocument()
        defer { restored.window.close() }
        let data = try JSONEncoder().encode(old)
        restored.restoreTerminal(try JSONDecoder().decode(DocumentTerminalState.self, from: data))
        let current = restored.sessionDocument().terminal
        try check(current?.otherPanel == nil && current?.panel.dock == .right && current?.isVisible == true,
                  "Restore the old docks as one visible inspector.")
        try check(current?.panel.spaces.map(\.id) == [trailing.id, bottom.id] && current?.panel.selectedSpace == bottom.id,
                  "Keep both layouts and select the previously visible space.")
    }
}
