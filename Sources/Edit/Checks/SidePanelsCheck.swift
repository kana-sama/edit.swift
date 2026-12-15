import AppKit

@MainActor
enum SidePanelsCheck {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Side panels: " + message }
    }

    static func run(in app: Edit) async throws {
        try await checkDocumentHeaderGlass(in: app)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -12_000, y: -12_000, width: 1200, height: 700), display: false)
        window.orderBack(nil)
        window.layoutIfNeeded()
        func check(_ condition: Bool, _ message: String) throws {
            guard condition else { throw Failure(message) }
        }
        func click(_ button: NSButton) throws {
            try check(button.sendAction(button.action, to: button.target), "Dispatch the toolbar click.")
        }
        func origin(_ view: NSView) -> CGFloat { view.convert(view.bounds, to: nil).minX }
        func presentedX(_ view: NSView) -> CGFloat? {
            guard let layer = view.layer?.presentation(), let root = window.contentView?.superview?.layer?.presentation() else { return nil }
            return root.convert(layer.bounds, from: layer).minX
        }
        guard let left = document.titleBar.leftHeader?.toggle, let right = document.titleBar.rightHeader?.toggle
        else { throw Failure("Find the pinned sidebar buttons.") }
        let leftX = origin(left)
        let rightX = origin(right)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // This transparent, inactive window exercises the application's local NSCursor.
        // Leave the physical pointer over the owner's window.
        let cursor = EditApplication.ClickCursorTracking()
        let originalCursor = NSCursor.current
        defer { cursor.end(restoreImage: false); originalCursor.set() }
        func movePointer(to point: NSPoint) {
            cursor.dispatch(.mouseMoved, in: window, resolve: { EditApplication.clickCursor(in: window, at: point) }) {}
        }
        for (toggle, behavior) in [(left, NSSplitViewItem.Behavior.sidebar), (right, .inspector)] {
            let leading = behavior == .sidebar
            let toolbar = document.titleBar
            guard let header = toolbar.sidebarMenu,
                  let leftControls = toolbar.leftHeader,
                  let mode = header.modePicker, let file = toolbar.fileTitle,
                  let rightControls = toolbar.rightHeader
            else { throw Failure("Find the toolbar controls to sample during the slide.") }
            let title = leading ? mode as NSView : rightControls.content
            let content = leading ? leftControls.content : rightControls.content
            let neighbor = leading ? file : document.languageFeatures.statusButton
            let closedX = origin(neighbor)
            let buttonRect = toggle.convert(toggle.bounds, to: nil)
            let pointer = NSPoint(x: buttonRect.midX, y: buttonRect.midY)
            var openTitle: CGFloat = 0, openNeighbor: CGFloat = 0
            var overviewPanel: TerminalPanel?
            for opening in [true, false] {
                if behavior == .inspector && !opening {
                    overviewPanel = PanelFrameView.containing(window.firstResponder)?.panel
                    overviewPanel?.showAllSpacesFromKeyboard()
                    try check(overviewPanel?.overviewForCheck != nil, "Open the space overview before hiding the inspector.")
                }
                movePointer(to: pointer)
                try click(toggle)
                guard let split = window.contentViewController as? NSSplitViewController,
                      let item = split.splitViewItems.first(where: { $0.behavior == behavior })
                else { throw Failure("Locate the native split item after the click.") }
                let pane = item.viewController.view
                var seenSliding = false
                var widths: [CGFloat] = []
                var samples: [(offset: CGFloat, title: CGFloat, neighbor: CGFloat)] = []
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
                            if let titleX = presentedX(title), let neighborX = presentedX(neighbor) {
                                let offset = leading ? rect.minX : rect.maxX - root.bounds.maxX
                                samples.append((offset, titleX, neighborX))
                            }
                            try check(window.areCursorRectsEnabled && NSCursor.current === NSCursor.pointingHand,
                                      "Keep the installed hand and native pointer tracking throughout the split animation.")
                            if widths.count == 3 {
                                let emptyHeader = NSPoint(x: window.frame.width / 2, y: pointer.y)
                                movePointer(to: emptyHeader)
                                try check(NSCursor.current === NSCursor.arrow, "Release the hand after leaving the toggle mid-slide.")
                                movePointer(to: pointer)
                                try check(NSCursor.current === NSCursor.pointingHand, "Restore the hand on re-entry mid-slide.")
                            }
                            if let overviewPanel {
                                try check(overviewPanel.overviewForCheck != nil, "Keep the overview on screen while it slides out.")
                            }
                        }
                        if opening && abs(rect.width - exposed.width) < 1 && (seenSliding || reduced)
                            && (reduced || ContinuousClock.now - started >= .milliseconds(320)) { break }
                    } else if !opening && (seenSliding || reduced) { break }
                    try await Task.sleep(for: .milliseconds(6))
                }
                if opening {
                    openTitle = origin(title)
                    openNeighbor = origin(neighbor)
                    try check(leading || window.focusedPanelFrame?.kind == .empty, "Find the empty inspector frame.")
                    cursor.end(restoreImage: false)
                    NSCursor.iBeam.set()
                    movePointer(to: pointer)
                    movePointer(to: pane.convert(NSPoint(x: 28, y: pane.bounds.height * 0.7), to: nil))
                    try check(NSCursor.current === NSCursor.arrow,
                              "Leave the toggle for the \(behavior) background without restoring the editor I-beam.")
                }
                if !reduced {
                    var visibleTitles = 0
                    for sample in samples {
                        let expectedTitle = openTitle + sample.offset
                        let expectedNeighbor = leading ? max(closedX, openNeighbor + sample.offset) : min(closedX, openNeighbor + sample.offset)
                        try check(abs(sample.neighbor - expectedNeighbor) <= 2,
                                  "Move the adjacent control with the divider from the first frame (\(sample.neighbor), expected \(expectedNeighbor)).")
                        if leading ? expectedTitle + title.bounds.width > buttonRect.maxX + 3 : expectedTitle < buttonRect.minX - 3 {
                            try check(abs(sample.title - expectedTitle) <= 2,
                                      "Move the visible title with the panel (\(sample.title), expected \(expectedTitle)).")
                            visibleTitles += 1
                        }
                    }
                    try check(visibleTitles > 1, "Observe the moving header on successive frames.")
                    try check(seenSliding, "Observe the \(behavior) pane sliding on \(opening ? "open" : "close") (collapsed \(item.isCollapsed), exposed \(exposure.sorted()), editor \(editorWidths.sorted())).")
                    try check((widths.max() ?? 0) - (widths.min() ?? 0) <= 2, "Keep sliding contents at their laid-out width.")
                }
                try check(item.isCollapsed != opening && content.isAccessibilityHidden() != opening,
                          "Expose panel header actions to accessibility only while the panel is open.")
                if !opening, let root = window.contentView?.superview {
                    let point = NSPoint(x: openTitle + title.bounds.width / 2, y: pointer.y)
                    let hit = root.hitTest(root.convert(point, from: nil))
                    try check(hit !== title && hit?.isDescendant(of: content) != true,
                              "Release the old title's click target after closing the panel.")
                }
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
        for initiallyFocused in [true, false] {
            document.togglePanel(.right)
            guard let frame = window.focusedPanelFrame else { throw Failure("Find the opened inspector frame.") }
            if !initiallyFocused { document.focusContent() }
            try check(frame.header.showsFocus == initiallyFocused, "Match actual focus before collapsing.")
            try click(right)
            try check(!frame.header.isFocused, "Return keyboard focus when the inspector starts closing.")
            if !reduced {
                try check(frame.header.showsFocus == initiallyFocused, "Preserve the initial appearance on the first closing frame.")
                try await Task.sleep(for: .milliseconds(100))
                try check(frame.header.showsFocus == initiallyFocused, "Preserve the initial appearance mid-slide.")
            }
            try await Task.sleep(for: .milliseconds(360))
            try check(!frame.header.showsFocus, "Release the visual focus when the inspector has closed.")
        }
        let commands = NSApp.mainMenu.map(ControlCommand.fromMenu) ?? []
        guard let split = window.contentViewController as? NSSplitViewController else { throw Failure("Find the panel split.") }
        for (action, behavior) in [(#selector(Edit.toggleRightPanel(_:)), NSSplitViewItem.Behavior.inspector),
                                   (#selector(Edit.toggleSidebar(_:)), .sidebar)] {
            guard let command = commands.first(where: { $0.item.action == action }) else {
                throw Failure("Find the panel command for \(action).")
            }
            for fromControl in [true, false] {
                for opening in [true, false] {
                    if fromControl {
                        command.run(in: document)
                    } else {
                        try check(NSApp.sendAction(action, to: command.item.target, from: command.item), "Dispatch \(action).")
                    }
                    window.layoutIfNeeded()
                    try check(command.toggleState(in: document) == opening, "Toggle \(action) immediately.")
                    // The split item already reports its final state while its pane is still sliding.
                    try await Task.sleep(for: .milliseconds(32))
                    guard let item = split.splitViewItems.first(where: { $0.behavior == behavior }),
                          let root = split.splitView.layer?.presentation() else { throw Failure("Find the presented split.") }
                    let pane = item.viewController.view
                    var exposed: CGFloat = 0
                    if !pane.isHiddenOrHasHiddenAncestor, let layer = pane.layer?.presentation(), layer.superlayer != nil {
                        exposed = layer.convert(layer.bounds, to: root).intersection(root.bounds).width
                    }
                    let expected = opening ? pane.bounds.width : 0
                    let header = behavior == .sidebar ? document.titleBar.leftHeader : document.titleBar.rightHeader
                    try check(abs(exposed - expected) < 1 && header?.content.isAccessibilityHidden() == !opening,
                              "Finish \(action) without a slide (Command Mode \(fromControl), opening \(opening), \(exposed) vs \(expected)).")
                }
            }
        }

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

    private static func checkDocumentHeaderGlass(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(x: -12_000, y: -12_000, width: 1200, height: 700), display: false)
        window.orderBack(nil)
        let row = "Short line\n"
        let editor = document.editor
        editor.string = String(repeating: row, count: 100)
        window.layoutIfNeeded()
        let header = document.titleBar.row
        let point = header.convert(NSPoint(x: header.bounds.midX, y: header.bounds.midY), to: nil)
        func checkFade(to target: Float) async throws {
            let end = ContinuousClock.now + .milliseconds(260)
            var intermediate = false
            while ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(12))
                if let opacity = header.glass.layer?.presentation()?.opacity, opacity > 0, opacity < 1 {
                    intermediate = true
                }
            }
            guard header.glass.layer?.presentation()?.opacity == target,
                  intermediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                throw Failure("Fade the document backdrop to \(target) through intermediate frames.")
            }
        }
        try await Task.sleep(for: .milliseconds(60))
        header.updateHover(at: point)
        try await checkFade(to: 1)
        header.updateHover(at: nil)
        try await checkFade(to: 0)
        document.scrollView.scrollToVisibleContentOrigin(NSPoint(x: 0, y: 140))
        try await checkFade(to: 1)
        header.updateHover(at: point)
        header.updateHover(at: nil)
        guard header.glass.alphaValue == 1 else { throw Failure("Keep the scroll edge after the pointer exits.") }
        for expanded in [true, false] {
            editor.setInlineDiffScrolling(expanded)
            document.scrollView.scrollToVisibleContentOrigin(.zero)
            try await checkFade(to: 0)
            document.scrollView.scrollToVisibleContentOrigin(NSPoint(x: 0, y: 140))
            try await checkFade(to: 1)
        }
        func click(_ controls: PanelToolbarControls) throws {
            guard controls.toggle.sendAction(controls.toggle.action, to: controls.toggle.target) else {
                throw Failure("Click the pinned panel control.")
            }
        }
        func backdrop() throws -> (view: NSView, alpha: CGFloat) {
            guard let root = window.contentView?.superview else { throw Failure("Find the document window frame.") }
            let point = NSPoint(x: root.bounds.midX, y: (root.bounds.maxY + window.contentLayoutRect.maxY) / 2)
            // Sample the scroll-edge tint independently of the invisible test window.
            guard window.titlebarAppearsTransparent else {
                throw Failure("Do not composite the shorter system titlebar over the scroll edge.")
            }
            func backgrounds(in view: NSView) -> [NSView] {
                guard !view.isHiddenOrHasHiddenAncestor, view.convert(view.bounds, to: nil).contains(point) else { return [] }
                if view.identifier?.rawValue == "Edit.Document.Glass" { return [view] }
                return view.subviews.flatMap { backgrounds(in: $0) }
            }
            let matches = backgrounds(in: root)
            guard matches.count == 1, let view = matches.first else {
                throw Failure("Use one background above the middle of the editor (found \(matches.count)).")
            }
            let local = view.convert(point, from: nil)
            let sample = NSRect(x: local.x - 1, y: local.y - 1, width: 2, height: 2)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: sample) else {
                throw Failure("Capture the native document header material.")
            }
            view.cacheDisplay(in: sample, to: bitmap)
            guard let pixel = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2) else {
                throw Failure("Read the native document header opacity.")
            }
            return (view, pixel.alphaComponent)
        }
        guard let left = document.titleBar.leftHeader, let right = document.titleBar.rightHeader
        else { throw Failure("Find both panel controls.") }
        try click(left)
        try await Task.sleep(for: .milliseconds(370))
        let reference = try backdrop()
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        guard reference.view === header.glass, abs(reference.alpha - (reduced ? 1 : 0.8)) < 0.02 else {
            throw Failure("Keep the tint translucent over the live document unless transparency is reduced.")
        }
        var maximumDelta: CGFloat = 0

        func checkGlass(_ step: String) throws {
            let current = try backdrop()
            maximumDelta = max(maximumDelta, abs(current.alpha - reference.alpha))
            guard maximumDelta <= 0.04, current.view === reference.view,
                  reduced || header.glass.backgroundFilters.map(\.name) == ["CIGaussianBlur"] else {
                throw Failure("Keep the same material above the editor \(step) (opacity \(reference.alpha) → \(current.alpha)).")
            }
        }

        try click(right)
        try checkGlass("on the first inspector open frame")
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(16))
            try checkGlass("while the inspector slides in")
        }
        try await Task.sleep(for: .milliseconds(290))
        try checkGlass("with both panels open")
        editor.simulateKeyWindowForCheck = true
        func focusLine() async throws {
            document.focusContent()
            editor.setSelectedRange(NSRange(location: row.utf16.count * 19, length: 0))
            document.scrollView.scrollToVisibleContentOrigin(NSPoint(x: 0, y: 140))
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            editor.refreshCurrentLine()
            try await Task.sleep(for: .milliseconds(60))
        }
        func checkLine() throws {
            let clip = document.scrollView.contentView
            guard editor.hasBufferFocus, let line = editor.laidOutLineBounds(at: editor.selectedRange().location) else {
                throw Failure("Locate the active row during the sidebar slide.")
            }
            let y = Int(clip.convert(line, from: editor).midY - clip.bounds.minY)
            let frame = try EditorCheck.liveViewportBitmap(in: clip)
            for x in stride(from: frame.pixelsWide / 2, to: frame.pixelsWide - 18, by: 8) {
                guard frame.colorAt(x: x, y: y) != frame.colorAt(x: x, y: y + Int(line.height)) else {
                    throw Failure("Keep the active line painted through the inspector at \(x) of \(frame.pixelsWide), y \(y).")
                }
            }
        }
        for (toggle, step) in [(left, "with only the inspector open"), (left, "after opening the left sidebar last"),
                               (right, "with only the left sidebar open again"), (left, "with both panels closed"),
                               (right, "after opening the inspector first"), (left, "after adding the sidebar")] {
            if toggle == left { try await focusLine() }
            try click(toggle)
            try checkGlass("on the first frame \(step)")
            if toggle == left {
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(20))
                    try checkLine()
                }
                try await Task.sleep(for: .milliseconds(130))
                try checkLine()
            } else {
                try await Task.sleep(for: .milliseconds(370))
            }
            try checkGlass(step)
        }
        print("Document header backing opacity: \(reference.alpha), maximum change: \(maximumDelta).")
    }
}
