import AppKit

@MainActor
enum WindowTabsCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func run(_ app: Edit, initial: DocumentWindow, path: String?) async throws {
        try checkPanelLayouts(in: app)
        try await checkDetachedClose(in: app, selected: false)
        try await checkDetachedClose(in: app, selected: true)
        try await checkRecentWorktree(in: app)
        try checkPreference(in: app, initial: initial)
        let docs = [initial, app.makeDocument(), app.makeDocument()]
        defer { app.documents.forEach { $0.window.close() } }
        let bounds = NSRect(x: -12000, y: -12000, width: 1000, height: 255)
        for (d, name) in zip(docs, ["edit.swift", "zig-analyzer", "odin-pg"]) {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("Notes.txt")
            try "Window tabs\n\nEach workspace keeps its own editor and panels.\n".write(to: file, atomically: true, encoding: .utf8)
            _ = try await app.openFile(root, in: d)
            _ = try await app.openFile(file, in: d)
            d.window.animationBehavior = .none
            d.window.appearance = NSAppearance(named: .darkAqua)
            d.window.setFrame(bounds, display: false)
            d.window.layoutIfNeeded()
        }
        let a = docs[0].window, b = docs[1].window, c = docs[2].window
        func report(_ stage: String, _ d: DocumentWindow, overlay: Bool = false) throws {
            let w = d.window
            w.layoutIfNeeded()
            let tab = w.tabAccessory?.view
            let bar = tab?.subviews.first
            let row = d.titleBar.row
            func frame(_ v: NSView?) -> NSRect { v.map { $0.convert($0.bounds, to: nil) } ?? .zero }
            let tabs = (w.tabGroup?.windows.count ?? 0) > 1
            let top: CGFloat = tabs && !overlay ? 80 : 40
            guard !NSApp.isActive, w.ignoresMouseEvents, w.alphaValue == 0,
                  w.titlebarAppearsTransparent == !overlay, frame(row).minY == w.frame.height - top, frame(row.glass).height == top,
                  d.scrollView.contentInsets.top == top else { throw Failure("Bad insets at " + stage) }
            let background = d.titleBar.windowControls.tabBackground
            if overlay, let tab, !tab.isHidden {
                guard let background, background.isOpaque, !background.isHiddenOrHasHiddenAncestor,
                      frame(background) == frame(row),
                      background.hitTest(.zero) == nil else { throw Failure("Back the buttons and tabs at " + stage) }
            } else if let background, background.superview != nil, !background.isHidden {
                throw Failure("Uncover the document header at " + stage)
            }
            if tabs {
                let button = w.standardWindowButton(.zoomButton)
                let zoom = frame(button)
                let leading = zoom.maxX
                guard let bar, frame(bar).minX == leading,
                      frame(bar).maxX == w.frame.width, abs(frame(bar).midY - zoom.midY) <= 0.5 else {
                    throw Failure("Misaligned tab strip at \(stage), bar \(frame(bar)), zoom \(zoom)")
                }
            }
            guard !w.isVisible, let path, let v = w.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-" + stage + ".png"))
        }
        let options: NSApplication.PresentationOptions = [.fullScreen, .autoHideMenuBar, .autoHideDock]
        guard initial.window(a, willUseFullScreenPresentationOptions: options).contains(.autoHideToolbar) else {
            throw Failure("Allow a tab added after entering full screen to use the native overlay")
        }
        try report("single", initial)
        a.addTabbedWindow(b, ordered: .above)
        b.addTabbedWindow(c, ordered: .above)
        a.tabGroup?.selectedWindow = a
        try await Task.sleep(for: .milliseconds(350))
        try report("merged", initial)
        initial.windowWillEnterFullScreen(.init(name: NSWindow.willEnterFullScreenNotification, object: a))
        initial.windowDidEnterFullScreen(.init(name: NSWindow.didEnterFullScreenNotification, object: a))
        try report("overlay", initial, overlay: true)
        guard let background = initial.titleBar.windowControls.tabBackground,
              let bitmap = background.bitmapImageRepForCachingDisplay(in: background.bounds) else {
            throw Failure("Capture the full-screen tab background")
        }
        background.cacheDisplay(in: background.bounds, to: bitmap)
        for x in [1, bitmap.pixelsWide / 2, bitmap.pixelsWide - 2] {
            guard bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.alphaComponent == 1 else {
                throw Failure("The document shows through the full-screen tab background")
            }
        }
        initial.windowWillExitFullScreen(.init(name: NSWindow.willExitFullScreenNotification, object: a))
        initial.windowDidExitFullScreen(.init(name: NSWindow.didExitFullScreenNotification, object: a))
        a.setFrame(NSRect(x: -12000, y: -12000, width: 660, height: 255), display: false)
        try report("narrow", initial)
        a.setFrame(bounds, display: false)
        initial.toggleSidebarFocus(.worktree)
        try await Task.sleep(for: .milliseconds(420))
        try report("sidebar", initial)
        guard let bar = a.tabAccessory?.view.subviews.first else { throw Failure("Missing tab bar") }
        a.orderBack(nil)
        let point = bar.convert(NSPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: a.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0.5)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: true)
        a.sendEvent(event(.leftMouseDown))
        try await Task.sleep(for: .milliseconds(320))
        guard a.tabGroup?.selectedWindow === b else { throw Failure("Select second tab by click") }
        try report("clicked", docs[1])
        b.moveTabToNewWindow(nil)
        try await Task.sleep(for: .milliseconds(350))
        guard a.tabGroup?.windows.count == 2, b.tabGroup?.windows.count == 1 else {
            throw Failure("Detach one of three tabs")
        }
        try report("detached", docs[1])
        let remaining = a.tabGroup?.selectedWindow === a ? initial : docs[2]
        try report("remaining", remaining)
        a.tabGroup?.selectedWindow = c
        let store = SessionStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("tabs.json"))
        try store.write(app.sessionSnapshot())
        c.mergeAllWindows(nil)
        try await Task.sleep(for: .milliseconds(450))
        guard let group = a.tabGroup, group.windows.count == 3,
              let merged = docs.first(where: { $0.window === group.selectedWindow }) else { throw Failure("Merge all windows") }
        try report("again", merged)
        let original = merged.window
        let others = group.windows.filter { $0 !== original }
        group.removeWindow(others[1])
        group.selectedWindow = original
        try await Task.sleep(for: .milliseconds(320))
        guard !merged.window(original, willUseFullScreenPresentationOptions: [.fullScreen]).contains(.autoHideToolbar),
              merged.window(original, willUseFullScreenPresentationOptions: options).contains(.autoHideToolbar) else {
            throw Failure("Use native auto-hide together with the menu bar")
        }
        merged.windowWillEnterFullScreen(.init(name: NSWindow.willEnterFullScreenNotification, object: merged.window))
        merged.windowDidEnterFullScreen(.init(name: NSWindow.didEnterFullScreenNotification, object: merged.window))
        guard let accessory = original.tabAccessory?.view, let toggle = merged.titleBar.leftHeader?.toggle else {
            throw Failure("Configure the system toolbar for full-screen reveal")
        }
        try report("fullscreenDelegate", merged, overlay: true)
        let position = merged.scrollView.contentView.bounds.origin
        // Model the detached frame's visibility without changing Spaces.
        for hidden in [true, false, true, false] {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                original.standardWindowButton(kind)?.isHidden = hidden
            }
            accessory.isHidden = hidden
            merged.windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: original))
            try report(hidden ? "hidden" : "revealed", merged, overlay: true)
            guard merged.scrollView.contentView.bounds.origin == position,
                  toggle.convert(toggle.bounds, to: nil).minX < 20,
                  original.headerButtons.isEmpty, !merged.titleBar.row.isHidden else {
                throw Failure("Keep the document and header in place under the native tab row")
            }
        }
        group.selectedWindow = others[0]
        try await Task.sleep(for: .milliseconds(250))
        others[0].close()
        try await Task.sleep(for: .milliseconds(320))
        try report("afterClose", merged)
        original.newWindowForTab(nil)
        guard let added = app.documents.last, added !== merged, original.tabGroup?.windows.count == 2 else {
            throw Failure("Reopen a second tab after closing one")
        }
        added.windowWillEnterFullScreen(.init(name: NSWindow.willEnterFullScreenNotification, object: added.window))
        added.windowDidEnterFullScreen(.init(name: NSWindow.didEnterFullScreenNotification, object: added.window))
        for d in [added, merged, added, merged] {
            original.tabGroup?.selectedWindow = d.window
            try await Task.sleep(for: .milliseconds(250))
            guard original.tabGroup?.selectedWindow === d.window else { throw Failure("Select reopened tab") }
            try report(d === merged ? "returned" : "added", d, overlay: true)
        }
        added.windowWillExitFullScreen(.init(name: NSWindow.willExitFullScreenNotification, object: added.window))
        added.windowDidExitFullScreen(.init(name: NSWindow.didExitFullScreenNotification, object: added.window))
        merged.windowWillExitFullScreen(.init(name: NSWindow.willExitFullScreenNotification, object: merged.window))
        merged.windowDidExitFullScreen(.init(name: NSWindow.didExitFullScreenNotification, object: merged.window))
        try report("exitDelegate", merged)
        original.tabGroup?.removeWindow(added.window)
        try await Task.sleep(for: .milliseconds(300))
        try report("last", merged)
        app.documents.forEach { $0.window.close() }
        try await checkRestore(in: app, store: store)
        app.documents.forEach { $0.window.close() }
        // Install the full-screen controller probe only after exercising
        // normal window ordering and session restoration.
        try await CameraHeaderCheck.run(in: app, path: path)
    }

    private static func checkDetachedClose(in app: Edit, selected: Bool) async throws {
        let a = app.makeDocument().window, b = app.makeDocument().window
        defer {
            for w in [a, b] where app.documents.contains(where: { $0.window === w }) { w.close() }
        }
        for w in [a, b] {
            w.animationBehavior = .none
            w.setFrame(NSRect(x: -12000, y: -12000, width: 1000, height: 400), display: false)
        }
        a.addTabbedWindow(b, ordered: .above)
        a.tabGroup?.selectedWindow = a
        a.layoutIfNeeded()
        guard let tabs = a.tabAccessory?.view else { throw Failure("Find the native tab strip") }

        // Move the live accessory to a separate host as AppKit does on full-screen reveal.
        let host = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: tabs.frame.width, height: 40),
                            styleMask: .borderless, backing: .buffered, defer: false)
        host.alphaValue = 0
        host.ignoresMouseEvents = true
        host.isReleasedWhenClosed = false
        defer { host.close() }
        tabs.removeFromSuperview()
        host.contentView = tabs
        host.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        func buttons(_ view: NSView) -> [NSButton] {
            if let button = view as? NSButton, button.action == NSSelectorFromString("_closeButtonClicked:") {
                return [button]
            }
            return view.subviews.flatMap { buttons($0) }
        }
        let closes = buttons(tabs).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        guard closes.count == 2 else { throw Failure("Find both native close buttons") }
        let close = closes[selected ? 0 : 1]
        // Model hover with the button's own press recognizer missing the click.
        guard let tab = close.target as? NSView, tab.responds(to: NSSelectorFromString("setShowingCloseButton:")) else {
            throw Failure("Reveal the native close button")
        }
        tab.setValue(true, forKey: "showingCloseButton")
        close.alphaValue = 1
        close.gestureRecognizers.forEach { $0.isEnabled = false }
        let frame = close.convert(close.bounds, to: nil)
        let point = NSPoint(x: frame.midX, y: frame.midY)
        func click(release: NSPoint) {
            func mouse(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0.5)!
            }
            NSApp.postEvent(mouse(.leftMouseUp, release), atStart: true)
            NSApp.sendEvent(mouse(.leftMouseDown, point))
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(up)
            }
        }
        click(release: NSPoint(x: frame.maxX + 10, y: point.y))
        guard a.tabGroup?.windows == [a, b], a.tabGroup?.selectedWindow === a else {
            throw Failure("Releasing outside Close must neither close nor select the tab")
        }
        click(release: point)
        let survivor = selected ? b : a
        guard survivor.tabGroup?.windows == [survivor], !app.documents.contains(where: { $0.window === (selected ? a : b) }) else {
            throw Failure("Close the clicked \(selected ? "selected" : "background") tab in the detached strip")
        }
    }

    private static func checkPanelLayouts(in app: Edit) throws {
        let a = app.makeDocument(), b = app.makeDocument()
        defer {
            if app.documents.contains(where: { $0 === a }) { a.window.close() }
            b.window.close()
        }
        for document in [a, b] {
            document.window.animationBehavior = .none
            document.window.setFrame(NSRect(x: -12000, y: -12000, width: 1200, height: 700), display: false)
        }
        a.window.orderBack(nil)
        a.toggleSidebarFocus(.search)
        a.togglePanel(.right)
        a.window.addTabbedWindow(b.window, ordered: .above)
        guard let group = a.window.tabGroup else { throw Failure("Group the panel fixtures") }
        group.selectedWindow = a.window
        a.window.layoutIfNeeded()
        let panel = try PanelSessionCheck.panelView(.right, in: a.window)
        let widths = a.documentSplitView.arrangedSubviews.map { $0.frame.width }
        group.selectedWindow = b.window
        b.window.layoutIfNeeded()
        guard !b.isSidebarVisible, !b.isTerminalDockedRight else {
            throw Failure("Switching tabs opened empty panels in the destination")
        }
        b.togglePanel(.right)
        try PanelSessionCheck.resizeInspector(in: b.window, to: 450)
        let inspectorWidth = b.documentSplitView.arrangedSubviews.last?.frame.width
        group.selectedWindow = a.window
        a.window.layoutIfNeeded()
        guard a.isSidebarVisible, a.isTerminalDockedRight, panel.window === a.window, !panel.isHiddenOrHasHiddenAncestor,
              a.documentSplitView.arrangedSubviews.map({ $0.frame.width }) == widths,
              inspectorWidth != widths.last else { throw Failure("Keep both panel widths on return") }
        a.window.close()
        b.window.layoutIfNeeded()
        guard !b.isSidebarVisible, b.isTerminalDockedRight,
              b.documentSplitView.arrangedSubviews.last?.frame.width == inspectorWidth else {
            throw Failure("Keep the surviving tab's inspector when closing its neighbor")
        }
    }

    private static func checkRecentWorktree(in app: Edit) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RecentProject")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "Main.txt")
        try "remembered".write(to: file, atomically: true, encoding: .utf8)
        await app.recentFiles.recordWorktree(root, opening: file)
        guard let menu = NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: "Open Recent")?.submenu
        else { throw Failure("Find File → Open Recent") }
        enum EmptyTab: CaseIterable { case fresh, newBuffer, sidebar }
        for state in EmptyTab.allCases {
            let left = app.makeDocument(), right = app.makeDocument()
            defer {
                left.beforeInstallFileForCheck = nil
                right.beforeInstallFileForCheck = nil
                left.window.close()
                right.window.close()
            }
            left.window.addTabbedWindow(right.window, ordered: .above)
            left.window.tabGroup?.selectedWindow = left.window
            switch state {
            case .fresh: break
            case .newBuffer: await left.newBuffer()
            case .sidebar: left.toggleSidebarFocus(.worktree)
            }
            app.menuWillOpen(menu)
            guard let item = menu.items.first(where: { !$0.isAlternate && $0.action == #selector(Edit.openRecentWorktree(_:)) }),
                  let action = item.action else { throw Failure("Find the recent project") }
            weak var pending: DocumentWindow?
            let (gate, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            for document in [left, right] {
                document.beforeInstallFileForCheck = { [weak document] _ in
                    pending = document
                    for await _ in gate { break }
                }
            }
            guard NSApp.sendAction(action, to: item.target, from: item) else { throw Failure("Choose the recent worktree") }
            for _ in 0..<300 where pending == nil { try await Task.sleep(for: .milliseconds(10)) }
            guard pending != nil, left.window.tabGroup?.selectedWindow === left.window,
                  left.window.title == "Untitled", left.editor.string.isEmpty, right.editor.string.isEmpty else {
                throw Failure("Keep the selected empty tab while the project loads")
            }
            release.finish()
            for _ in 0..<300 where pending?.isBusy == true { try await Task.sleep(for: .milliseconds(10)) }
            guard pending === left, left.window.tabGroup?.windows == [left.window, right.window],
                  left.window.tabGroup?.selectedWindow === left.window, left.window.tab.title == "RecentProject",
                  left.editor.string == "remembered", right.folderURL == nil else {
                throw Failure("Open the project in the selected empty tab with its original order (\(state))")
            }
            let existing = try await app.openPickedURL(root, isWorktree: true, in: right, window: .automatic,
                                                       shouldFocus: { true })
            guard existing === left, right.folderURL == nil else { throw Failure("Prefer an already open worktree") }
        }
    }

    private static func checkPreference(in app: Edit, initial: DocumentWindow) throws {
        guard let menu = NSApp.windowsMenu,
              let merge = menu.items.firstIndex(where: { $0.action == #selector(NSWindow.mergeAllWindows(_:)) }),
              menu.items.indices.contains(merge + 1) else { throw Failure("Find Merge All Windows") }
        let toggle = menu.items[merge + 1]
        guard let action = toggle.action, action == #selector(Edit.toggleOpenNewWindowsInTabs(_:)),
              app.validateUserInterfaceItem(toggle), toggle.state == .off else { throw Failure("Start with separate windows") }
        app.newWindow(nil)
        guard let separate = app.documents.last, separate !== initial,
              separate.window.tabGroup !== initial.window.tabGroup else { throw Failure("Create a separate window") }
        separate.window.close()
        guard NSApp.sendAction(action, to: toggle.target, from: toggle),
              app.validateUserInterfaceItem(toggle), toggle.state == .on else { throw Failure("Toggle new windows in tabs") }
        app.newWindow(nil)
        guard let tab = app.documents.last, initial.window.tabGroup?.windows == [initial.window, tab.window] else {
            throw Failure("Create a tab from New Window")
        }
        tab.window.close()
        app.toggleOpenNewWindowsInTabs(nil)
    }

    private static func checkRestore(in app: Edit, store: SessionStore) async throws {
        app.toggleOpenNewWindowsInTabs(nil)
        var shown: [DocumentWindow] = []
        // Hold the selected file until the detached window has its complete first frame.
        app.holdSessionFileReadForCheck = { url in
            guard url.deletingLastPathComponent().lastPathComponent == "odin-pg" else { return }
            let deadline = ContinuousClock.now + .seconds(5)
            while shown.isEmpty && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        app.observeStartupPresentationForCheck = { shown.append($0) }
        defer {
            app.holdSessionFileReadForCheck = nil
            app.toggleOpenNewWindowsInTabs(nil)
            app.observeStartupPresentationForCheck = nil
        }
        await app.restoreStartupSession(from: app.readStartupSession(from: store))
        let docs = app.documents
        guard docs.count == 3, shown == [docs[1], docs[2]],
              docs[0].window.tabGroup?.windows == [docs[0].window, docs[2].window],
              docs[0].window.tabGroup?.selectedWindow === docs[2].window,
              docs[2].window.tab.title == "odin-pg", docs[2].editor.string.hasPrefix("Window tabs"),
              docs[1].window.tabGroup?.windows == [docs[1].window],
              docs[1].window.tabAccessory == nil, docs[2].window.tabAccessory != nil,
              docs.map({ $0.folderURL?.lastPathComponent }) == ["edit.swift", "zig-analyzer", "odin-pg"],
              !NSApp.isActive else { throw Failure("Restore two windows and the selected second tab after detaching the middle tab") }
        docs.forEach { $0.window.close() }
        shown.removeAll()
        guard var saved = try store.read() else { throw Failure("Read the saved tab group") }
        for index in [0, 2] { saved.documents[index].placement.isFullScreen = true }
        await app.restore(saved)
        guard shown.count == 2, app.documents.count == 3, app.documents[2].placement.isFullScreen,
              !app.documents[0].placement.isFullScreen, app.documents[2].window.tabGroup?.windows.count == 2 else {
            throw Failure("Stage just the selected tab for full screen")
        }
        let selected = app.documents[2]
        selected.windowDidFailToEnterFullScreen(selected.window)
        app.documents.forEach { $0.window.close() }
        shown.removeAll()
        saved.documents[0].placement.isFullScreen = false
        saved.documents[2].folderPath = nil
        saved.documents[2].path = store.url.appendingPathExtension("missing").path
        await app.restore(saved)
        guard shown.count == 2, app.documents.count == 2, shown.allSatisfy({ $0.window.tabAccessory == nil }) else {
            throw Failure("A missing selected tab leaves the surviving window standalone")
        }
    }
}
