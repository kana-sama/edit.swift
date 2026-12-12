import AppKit

extension NSWindow {
    var documentHeader: DocumentTitleBar? { (delegate as? DocumentWindow)?.titleBar }
}

// Exercise the normal window delegate path with the titleless content frame,
// without entering a Space or activating this process.
extension DocumentWindow {
    func startFullScreenCheck() {
        windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        window.styleMask.remove(.titled)
        windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
    }

    func endFullScreenCheck() {
        windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification, object: window))
        window.styleMask.insert(.titled)
        windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
    }
}

extension SidePanelsCheck {
    // Reproduce AppKit's detached frame without entering a Space. The hidden
    // window can change opacity between two updates of the document window.
    private static func checkWindowControls(_ document: DocumentWindow) throws {
        let window = document.window
        let title = document.titleBar
        let controls = title.windowControls
        guard let left = title.leftHeader?.toggle, let right = title.rightHeader?.toggle else {
            throw Failure("Find both header buttons.")
        }
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        let positions = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { kind in
            window.standardWindowButton(kind).map(frame)
        }
        let start = frame(left)
        let overlay = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: window.frame.width, height: 40),
                               styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isReleasedWhenClosed = false
        defer { overlay.close() }
        let native = positions.map { rect in
            // A detached frame can have different insets from the compact window.
            let button = NSButton(frame: rect.offsetBy(dx: 6, dy: 40 - window.frame.height))
            button.isEnabled = false
            overlay.contentView?.addSubview(button)
            return button
        }
        guard positions.count == 3, !overlay.isVisible else { throw Failure("Prepare an unordered button strip.") }
        let opacity = overlay.alphaValue
        let ignoresMouse = overlay.ignoresMouseEvents
        let screen = NSRect(x: -1470, y: 0, width: 1470, height: 956)
        let band = NSRect(x: -1470, y: 883, width: 1100, height: 40)
        let edge = NSPoint(x: -1000, y: 955)
        let below = NSPoint(x: -1390, y: 820)
        var now: TimeInterval = 0
        func step(_ point: NSPoint, menu: Bool = false, animated: Bool = true) {
            now += 1.0 / 60
            controls.update(pointer: point, screen: screen, band: band, active: true, now: now,
                            animated: animated, holding: menu)
        }

        let entering = Notification(name: NSWindow.willEnterFullScreenNotification, object: window)
        document.windowWillEnterFullScreen(entering)
        controls.synchronizeFrame(sources: native)
        guard overlay.contentView?.isHidden == true else { throw Failure("Prepare a cancelled transition.") }
        document.windowDidFailToEnterFullScreen(window)
        guard frame(left) == start, window.headerButtons.isEmpty, overlay.contentView?.isHidden == false,
              overlay.alphaValue == opacity, overlay.ignoresMouseEvents == ignoresMouse else {
            throw Failure("Restore both frames when entering full screen is cancelled.")
        }

        document.windowWillEnterFullScreen(entering)
        window.styleMask.remove(.titled)
        controls.synchronizeFrame(sources: native)
        let hidden = frame(left)
        guard native.allSatisfy(\.isHiddenOrHasHiddenAncestor), overlay.ignoresMouseEvents,
              hidden.minX < start.minX, title.row.window === window else {
            throw Failure("Release the leading slot at the same time as the native strip.")
        }
        document.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        let buttons = window.headerButtons
        guard buttons.count == 3 else { throw Failure("Mount three controls in the existing header.") }
        let edited = window.isDocumentEdited
        window.isDocumentEdited = true
        controls.synchronizeFrame()
        guard buttons[0].isAccessibilityEdited() else { throw Failure("Indicate unsaved changes on Close.") }
        window.isDocumentEdited = edited
        controls.synchronizeFrame()
        let trailing = frame(right)
        for i in 1...20 {
            overlay.alphaValue = CGFloat(i) / 20
            step(NSPoint(x: -200, y: 955))
            guard native.allSatisfy(\.isHiddenOrHasHiddenAncestor), buttons.allSatisfy(\.isHiddenOrHasHiddenAncestor),
                  frame(left) == hidden else { throw Failure("Do not flash controls on entry or over another split.") }
        }
        var origins = Set<CGFloat>()
        for _ in 0..<20 {
            step(edge)
            origins.insert(frame(left).minX)
            guard frame(buttons[2]).maxX <= frame(left).minX, frame(right) == trailing,
                  title.row.glass.superview === document.scrollView.superview else {
                throw Failure("Slide controls together without disturbing the glass or inspector.")
            }
        }
        guard origins.count > 8, frame(left).minX == start.minX, buttons.map(\.isEnabled) == [true, false, true],
              buttons[0].target === window, buttons[0].action == #selector(NSWindow.performClose(_:)),
              buttons[2].target === window, buttons[2].action == #selector(NSWindow.toggleFullScreen(_:)),
              window.accessibilityFullScreenButton() as? NSButton === buttons[2] else {
            throw Failure("Keep the document actions available independently of the detached buttons.")
        }
        for (original, button) in zip(positions, buttons) {
            let rect = frame(button)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            guard let container = title.row.superview, original.minX == rect.minX,
                  title.row.hitTest(container.convert(point, from: nil)) === button,
                  EditApplication.clickCursor(in: window, at: point) === NSCursor.arrow else {
                throw Failure("Keep window button positions, hit targets and arrow cursors.")
            }
        }
        let anchor = frame(buttons[2])
        for _ in 0..<60 {
            step(below, menu: true)
            guard frame(buttons[2]) == anchor else { throw Failure("Keep the green button under its menu.") }
        }
        for _ in 0..<24 { step(below) }
        guard frame(left) == hidden else { throw Failure("Release controls after menu dismissal.") }
        step(edge, animated: false)
        guard frame(buttons[2]) == anchor else { throw Failure("Respect Reduce Motion.") }
        document.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification, object: window))
        document.windowDidFailToExitFullScreen(window)
        guard frame(buttons[2]) == anchor, overlay.contentView?.isHidden == true else {
            throw Failure("Preserve the controls when exiting full screen is cancelled.")
        }
        overlay.setContentSize(NSSize(width: window.frame.width, height: 300))
        controls.synchronizeFrame()
        guard window.headerButtons.isEmpty, overlay.contentView?.isHidden == false,
              overlay.alphaValue == opacity, overlay.ignoresMouseEvents == ignoresMouse else {
            throw Failure("Leave an unfamiliar system frame alone and remove duplicate buttons.")
        }
        document.endFullScreenCheck()
        guard frame(left) == start, window.headerButtons.isEmpty else { throw Failure("Restore the compact frame.") }
    }

    static func checkHeaderLayout(in app: Edit, capture: (NSWindow, String) throws -> Void = { _, _ in }) async throws {
        let previous = NSApp.appearance
        NSApp.appearance = NSAppearance(named: .darkAqua)
        defer { NSApp.appearance = previous }
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(x: -12000, y: -12000, width: 1200, height: 600), display: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("Example")
        let file = project.appendingPathComponent("src/test/main.odin")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let code = "package main\n\n" + String(repeating: "// Text scrolling under the document header\n", count: 80)
        try code.write(to: file, atomically: true, encoding: .utf8)
        _ = try await app.openFile(project, in: document)
        _ = try await app.openFile(file, in: document)
        document.languageFeatures.perform(.stop)
        document.toggleSidebarFocus(.worktree)
        if document.isSidebarVisible { document.performFind(.toggleSidebar) }
        window.layoutIfNeeded()
        let headers = [document.titleBar.leftHeader, document.titleBar.rightHeader].compactMap { $0 }
        guard headers.count == 2,
              let fileTitle = document.titleBar.fileTitle,
              let split = window.contentViewController as? NSSplitViewController else { throw Failure("Locate the title row.") }
        let status = document.languageFeatures.statusButton
        func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

        func trafficLights() -> [NSRect] {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
                guard let button = window.standardWindowButton(type), button.window === window else { return nil }
                let rect = frame(button)
                return rect.offsetBy(dx: 0, dy: -window.frame.height)
            }
        }
        let normalLights = trafficLights()
        guard normalLights.count == 3, normalLights.allSatisfy({ abs($0.midY + 20) < 0.5 }) else {
            throw Failure("Center window controls in the compact frame.")
        }

        try checkWindowControls(document)

        func snapshot(_ phase: String) throws {
            window.layoutIfNeeded()
            // Removing .titled in this fixture also detaches the toolbar.
            if window.styleMask.contains(.titled) {
                guard window.toolbar === document.titleBar.toolbar, window.toolbar?.isVisible == true,
                      trafficLights() == normalLights else {
                    throw Failure("Restore the compact toolbar and all window controls after \(phase): \(trafficLights()).")
                }
            }
            let row = document.titleBar.row
            let glass = frame(row.glass)
            let scrolled = document.scrollView.visibleContentOrigin.y > 0
            guard window.titlebarAppearsTransparent, row.glass.alphaValue == (scrolled ? 1 : 0),
                  row.glass.superview === document.scrollView.superview else {
                throw Failure("Keep the live glass beside the scroll view and show it only after scrolling at " + phase)
            }
            let editor = document.editorContentView
            let safe = editor.convert(editor.safeAreaRect, to: nil)
            guard abs(document.scrollView.contentInsets.top - 40) < 0.5,
                  abs(glass.minX - safe.minX) < 0.5, abs(glass.maxX - safe.maxX) < 0.5,
                  abs(glass.minY - safe.maxY) < 0.5,
                  headers.allSatisfy({ $0.toggle.window === window && abs(frame($0.toggle).midY - glass.midY) < 0.5 }),
                  fileTitle.window === window && status.window === window else { throw Failure("Align the header at " + phase) }
            if document.isSidebarVisible, let panes = document.sidebar.worktreePanel?.panes {
                guard abs(frame(panes).maxY - glass.minY) < 0.5 else { throw Failure("Align the sidebar content at " + phase) }
            }
            try capture(window, phase)
        }

        func slides(fullScreen: Bool) async throws {
            guard let root = window.contentView?.superview else { throw Failure("Locate the frame.") }
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(170))
            if fullScreen {
                let row = document.titleBar.row
                guard row.glass.layer?.presentation()?.opacity == 1 else { throw Failure("Complete the scroll edge fade.") }
            }
            func presented(_ view: NSView) throws -> NSRect {
                guard let layer = view.layer?.presentation(), let base = root.layer?.presentation(),
                      layer.superlayer != nil else { throw Failure("Keep title controls attached during a slide.") }
                return base.convert(layer.bounds, from: layer)
            }
            let pinned = headers.map { frame($0.toggle) }
            guard pinned[0].minX == (fullScreen ? 11 : 90), pinned[1].maxX == window.frame.width - 9 else {
                throw Failure("Match the compact toolbar margins.")
            }
            var samples = 0
            let order = fullScreen ? [1, 0, 1, 0, 0, 1, 0, 1] : [0, 1, 0, 1, 1, 0, 1, 0]
            for i in order {
                let header = headers[i]
                let opening = header.toggle.state == .off
                let pane = split.splitViewItems[i * 2].viewController.view
                let point = NSPoint(x: pinned[i].midX, y: pinned[i].midY)
                guard root.hitTest(point) === header.toggle else { throw Failure("Reach the toggle.") }
                try TerminalCheck.click(at: point, in: window)
                let end = ContinuousClock.now + .milliseconds(400)
                var steps = Set<Int>()
                while ContinuousClock.now < end {
                    if fullScreen {
                        let row = document.titleBar.row
                        let surface = try presented(row.glass)
                        let expected = document.editorContentView.convert(document.editorContentView.safeAreaRect, to: nil)
                        guard window.titlebarAppearsTransparent, abs(surface.height - 40) < 0.5,
                              row.glass.layer?.presentation()?.opacity == 1,
                              abs(surface.minX - expected.minX) < 1, abs(surface.maxX - expected.maxX) < 1 else {
                            throw Failure("Keep the full backdrop while sliding the inspector, got \(surface), offset \(document.scrollView.visibleContentOrigin).")
                        }
                    }
                    for (index, h) in headers.enumerated() {
                        let actual = try presented(h.toggle)
                        guard abs(actual.midX - pinned[index].midX) < 0.5, abs(actual.midY - pinned[index].midY) < 0.5,
                              root.hitTest(NSPoint(x: pinned[index].midX, y: pinned[index].midY)) === h.toggle else {
                            throw Failure("Keep the hit target and the drawn toggle fixed.")
                        }
                    }
                    if !pane.isHiddenOrHasHiddenAncestor, let rect = try? presented(pane) {
                        steps.insert(Int(rect.minX.rounded()))
                        let leading = i == 0
                        let safe = document.editorContentView.safeAreaRect
                        let edge = leading ? safe.minX : safe.maxX
                        let neighbor = try presented(leading ? fileTitle : status)
                        let expected = leading ? max(pinned[0].maxX + 5, edge + 4) : min(pinned[1].minX - 36, edge - 34)
                        guard abs(neighbor.minX - expected) < 1 else { throw Failure("Track the moving panel edge (\(neighbor.minX) expected \(expected), side \(i)).") }
                        if !header.content.isHiddenOrHasHiddenAncestor, let clip = header.content.superview {
                            let bounds = try presented(clip)
                            let cutoff = leading ? pinned[0].maxX : pinned[1].minX - 5
                            guard abs((leading ? bounds.minX : bounds.maxX) - cutoff) < 1, clip.clipsToBounds else {
                                throw Failure("Clip the moving title behind the button.")
                            }
                        }
                    }
                    try await Task.sleep(for: .milliseconds(7))
                }
                guard header.toggle.state == (opening ? .on : .off), header.content.isHiddenOrHasHiddenAncestor != opening,
                      steps.count > 3 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                    throw Failure("Complete the slide and update its controls.")
                }
                samples += steps.count
            }
            print("Header motion, full screen \(fullScreen), 8 clicks, \(samples) pane positions.")
        }

        try await Task.sleep(for: .milliseconds(160))
        try snapshot("closed")
        document.startFullScreenCheck()
        document.scrollView.scrollToVisibleContentOrigin(.init(x: 0, y: 120))
        try await slides(fullScreen: true)
        document.scrollView.scrollToVisibleContentOrigin(.zero)
        document.endFullScreenCheck()
        document.performFind(.toggleSidebar)
        try snapshot("left")
        document.togglePanel(.right)
        try snapshot("both")
        document.titleBar.setDiagnostics([LSPError(range: NSRange(location: 0, length: 4), lineEnd: 22, message: "example")])
        try snapshot("error")
        document.titleBar.setDiagnostics([])
        window.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(200))
        try snapshot("light")
        window.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(200))
        document.scrollView.scrollToVisibleContentOrigin(.init(x: 0, y: 110))
        try snapshot("scroll")
        // cacheDisplay draws the tint but cannot capture a Core Animation background filter.
        let material = document.titleBar.row.glass
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            guard material.backgroundFilters.map(\.name) == ["CIGaussianBlur"],
                  material.layer?.backgroundFilters?.count == 1, material.clipsToBounds else {
                throw Failure("Keep the native blur behind the header after the full-screen transition.")
            }
        }
        document.scrollView.scrollToVisibleContentOrigin(.init(x: 0, y: -40))
        window.setFrame(NSRect(x: -12000, y: -12000, width: 1030, height: 600), display: false)
        try snapshot("narrow")
        let changes = JJConflictPanel()
        changes.update([], selected: nil, mode: .changes, canSwitch: false, position: .init(count: 4, current: 0),
                       available: true, conflictCurrent: false, hasDraft: false, pendingChanges: false, canShowPending: false)
        document.titleBar.setDocumentStatus(revision: nil, conflict: changes)
        guard let folder = HeaderCheck.folderButton(in: window),
              let filename = fileTitle.arrangedSubviews.first(where: { $0.identifier?.rawValue == "Edit.DocumentHeader.Filename" })
        else { throw Failure("Find the project and file labels.") }
        let metadata = fileTitle.arrangedSubviews.filter { ["Edit.DocumentHeader.Path", "Edit.DocumentHeader.Caret"].contains($0.identifier?.rawValue ?? "") }
        for width in [736, 850, 1030] {
            window.setFrame(NSRect(x: -12000, y: -12000, width: width, height: 600), display: false)
            try snapshot("changes-\(width)")
            guard !filename.isHiddenOrHasHiddenAncestor, frame(filename).width >= filename.intrinsicContentSize.width,
                  !folder.isHidden, !status.isHiddenOrHasHiddenAncestor,
                  !changes.isHiddenOrHasHiddenAncestor || metadata.allSatisfy(\.isHidden) else {
                throw Failure("Keep the file and project ahead of Changes, and Changes ahead of metadata.")
            }
            let limits = frame(document.titleBar.row.glass)
            var previous = limits.minX
            for view in [fileTitle, changes, status] where !view.isHiddenOrHasHiddenAncestor {
                let rect = frame(view)
                guard rect.minX >= previous - 0.5, rect.maxX <= limits.maxX + 0.5 else {
                    throw Failure("Keep title controls in \(limits) after \(previous), got \(rect).")
                }
                previous = rect.maxX
            }
            if width == 736 {
                split.splitView.setPosition(450, ofDividerAt: 1)
                try snapshot("changes-minimum")
                guard changes.isHiddenOrHasHiddenAncestor, folder.isHidden,
                      frame(filename).width >= filename.intrinsicContentSize.width else {
                    throw Failure("Keep the full file name ahead of the project and Changes.")
                }
            }
            if width == 1030 && changes.isHiddenOrHasHiddenAncestor { throw Failure("Restore Changes after expansion.") }
        }
        document.titleBar.setDocumentStatus(revision: nil, conflict: nil)
        window.setFrame(NSRect(x: -12000, y: -12000, width: 1200, height: 600), display: false)
        document.performFind(.toggleSidebar)
        try snapshot("right")
        document.togglePanel(.right)
        try await slides(fullScreen: false)
        document.startFullScreenCheck()
        try snapshot("full-closed")
        document.performFind(.toggleSidebar)
        document.togglePanel(.right)
        try snapshot("full-both")
        // Model the text cursor still displayed by the detached frame even
        // though NSCursor.current in the document already says pointing hand.
        window.orderBack(nil)
        var displayed = NSCursor.iBeam
        let tracking = EditApplication.ClickCursorTracking(currentCursor: { .pointingHand }, setCursor: { displayed = $0 })
        for header in headers {
            let rect = frame(header.toggle)
            for y in [rect.minY - 1, rect.minY + 1, rect.midY] {
                let point = NSPoint(x: rect.minX + 5, y: y)
                let screen = window.convertPoint(toScreen: point)
                guard let target = EditApplication.fullScreenHeaderWindow(window, at: screen), target === window
                else { throw Failure("Route cursor updates across the entire row.") }
                tracking.dispatch(.mouseMoved, in: target, refreshImage: true, resolve: {
                    EditApplication.clickCursor(in: target, at: target.convertPoint(fromScreen: screen))
                }) { displayed = .iBeam }
                guard displayed === (y < rect.minY ? NSCursor.arrow : NSCursor.pointingHand) else {
                    throw Failure("Leave the text cursor on entering the header from below.")
                }
            }
        }
        tracking.end(restoreImage: false)
        window.orderOut(nil)
        let menu = document.titleBar.sidebarMenu
        for target in [headers[0].toggle, headers[1].toggle, headers[1].content, menu?.modePicker,
                       menu?.options?.view, status, HeaderCheck.folderButton(in: window)].compactMap({ $0 }) {
            let rect = frame(target)
            for x in [rect.minX + 2, rect.midX, rect.maxX - 2] {
                let point = NSPoint(x: x, y: rect.midY)
                guard EditApplication.clickCursor(in: window, at: point) === NSCursor.pointingHand else {
                    throw Failure("Use a pointing hand across \(target) at \(point).")
                }
            }
        }
        document.performFind(.toggleSidebar)
        document.togglePanel(.right)
        document.endFullScreenCheck()
        try snapshot("restored")
        document.performFind(.toggleSidebar)
        document.togglePanel(.right)
        document.startFullScreenCheck()
        try snapshot("entered-open")
        document.endFullScreenCheck()
        try snapshot("restored-open")
        let pane = split.splitViewItems[0].viewController.view
        let divider = split.splitView
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let start = frame(pane).maxX + divider.dividerThickness / 2
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 200), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            else { throw Failure("Create the divider drag.") }
            return event
        }
        var sawCollapse = false
        let observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification,
                                                               object: divider, queue: nil) { _ in
            MainActor.assumeIsolated {
                if split.splitViewItems[0].isCollapsed || pane.convert(pane.bounds, to: nil).maxX < 1 { sawCollapse = true }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let down = try mouse(.leftMouseDown, start)
        for x: CGFloat in [240, 110, 2, 40, 180, 264, 330, 290] {
            NSApp.postEvent(try mouse(.leftMouseDragged, x), atStart: false)
        }
        NSApp.postEvent(try mouse(.leftMouseUp, 290), atStart: false)
        divider.mouseDown(with: down)
        window.layoutIfNeeded()
        guard sawCollapse else { throw Failure("Drag the divider through the collapse threshold.") }
        guard let picker = document.titleBar.sidebarMenu?.modePicker,
              !picker.isHiddenOrHasHiddenAncestor, picker.visibleRect.width >= picker.bounds.width - 1,
              frame(picker).minX >= frame(headers[0].toggle).maxX else {
            throw Failure("Reveal the complete title after reopening within one divider drag.")
        }
    }
}
