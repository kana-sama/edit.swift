import AppKit
@_spi(Checks) import EditHost

@MainActor
enum CameraHeaderCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func run(in app: Edit, path: String?) async throws {
        try checkCameraTileFit()
        try await checkSingleTab(in: app)
        try await checkCameraTabFrames(in: app)
        try checkCameraMenuHide()
        try await checkNotch(in: app, path: path)
    }

    private static func checkSingleTab(in app: Edit) async throws {
        let d = app.makeDocument()
        let w = d.window
        defer { w.close() }
        w.animationBehavior = .none
        let display = NSRect(x: -12000, y: -12000, width: 1470, height: 956)
        w.setFrame(display, display: false)
        w.simulatedFullScreenDisplay = display
        d.windowWillEnterFullScreen(.init(name: NSWindow.willEnterFullScreenNotification, object: w))
        d.windowDidEnterFullScreen(.init(name: NSWindow.didEnterFullScreenNotification, object: w))
        w.layoutIfNeeded()
        let position = d.scrollView.contentView.bounds.origin.y
        let separate = app.makeDocument()
        defer { separate.window.close() }
        guard separate.window.tabGroup?.isTabBarVisible == false else {
            throw Failure("Keep the single-tab reveal local to the full-screen group")
        }
        for stage in ["entry", "sidebar", "both", "closed"] {
            switch stage {
            case "sidebar": d.toggleSidebarFocus(.worktree)
            case "both": d.togglePanel(.right)
            case "closed":
                w.newWindowForTab(nil)
                guard let other = app.documents.last, other !== d, w.tabGroup?.windows.count == 2 else {
                    throw Failure("Add a second tab from the single-tab overlay")
                }
                other.window.close()
                try await Task.sleep(for: .milliseconds(100))
            default: break
            }
            d.windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: w))
            try checkSingleTabOverlay(d, stage)
            guard d.scrollView.contentView.bounds.origin.y == position else {
                throw Failure("Scrolled at \(stage) from \(position) to \(d.scrollView.contentView.bounds.origin.y)")
            }
        }
        d.windowWillExitFullScreen(.init(name: NSWindow.willExitFullScreenNotification, object: w))
        w.simulatedFullScreenDisplay = nil
        d.windowDidExitFullScreen(.init(name: NSWindow.didExitFullScreenNotification, object: w))
        guard w.tabAccessory == nil, w.tabGroup?.isTabBarVisible == false,
              d.titleBar.windowControls.tabBackground?.superview == nil, d.scrollView.contentInsets.top == 40 else {
            throw Failure("Return to a single windowed header")
        }
    }

    private static func checkSingleTabOverlay(_ d: DocumentWindow, _ stage: String) throws {
        let w = d.window
        w.layoutIfNeeded()
        func rect(_ view: NSView?) -> NSRect { view.map { $0.convert($0.bounds, to: nil) } ?? .zero }
        guard w.tabGroup?.windows == [w], w.tabGroup?.isTabBarVisible == true,
              let bar = w.tabAccessory?.view.subviews.first, bar.window === w,
              let zoom = w.standardWindowButton(.zoomButton),
              let fill = d.titleBar.windowControls.tabBackground, fill.window === w,
              !fill.isHiddenOrHasHiddenAncestor, fill.isOpaque,
              rect(fill).minX == 0, rect(fill).maxX == w.frame.width,
              rect(fill).contains(rect(zoom)), rect(fill).contains(rect(bar)),
              rect(bar).minX == rect(zoom).maxX, rect(bar).maxX == w.frame.width,
              rect(d.titleBar.row).height == 33, rect(d.titleBar.row).maxY == w.frame.height,
              // The fixture keeps its 40-point titled frame instead of entering a Space.
              d.scrollView.contentInsets.top == 40 else {
            throw Failure("Show one native tab over a full-width background at " + stage)
        }
        // Sample the composed strip outside the rounded tab and traffic lights.
        guard let strip = fill.superview, let bitmap = strip.bitmapImageRepForCachingDisplay(in: fill.frame) else {
            throw Failure("Capture tab strip at " + stage)
        }
        strip.cacheDisplay(in: fill.frame, to: bitmap)
        let y = Int(2 * w.backingScaleFactor)
        let center = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)
        guard center?.alphaComponent == 1, bitmap.colorAt(x: 40, y: y) == center,
              bitmap.colorAt(x: bitmap.pixelsWide - 80, y: y) == center else {
            throw Failure("Keep one opaque background across the tab strip at " + stage)
        }
    }

    private static func checkCameraTileFit() throws {
        let display = NSRect(x: 0, y: 0, width: 1470, height: 956)
        let safe = NSSize(width: 1470, height: 923)
        let half = NSRect(x: 0, y: 0, width: 735, height: 956)
        for (tile, size, inset, expected) in [
            (display, safe, 33, display.size), (display, safe, 32, display.size),
            (display, display.size, 33, display.size), (display, safe, 0, safe),
            (NSRect(origin: .zero, size: safe), safe, 33, display.size),
            (half, safe, 33, safe), (half, half.size, 33, half.size),
            (display, NSSize(width: 1470, height: 900), 33, NSSize(width: 1470, height: 900)),
        ] {
            guard NotchWindow.cameraFit(size, tile: tile, display: display, inset: CGFloat(inset)) == expected else {
                throw Failure("Wrong tab fit for \(size) in \(tile)")
            }
        }
    }

    // Exercise AppKit's actual size comparison. There is no live Space for
    // these windows. Stub only the toolbar host and the request to resize the
    // Space after a failed comparison, so we can count failures safely.
    private static func cameraReshapeProbe() throws -> (NSWindow, NSRect, NSRect) throws -> Void {
        typealias Reshape = @convention(c) (NSObject, Selector, NSRect, NSRect, NSRect) -> Void
        let reshape = NSSelectorFromString("reshapeContentForTileFrame:contentFrame:fromFrame:")
        let retry = NSSelectorFromString("performTileResizeToFit:acceptIncorrectSize:")
        guard let base = NSClassFromString("_NSFullScreenContentController"),
              let cls = objc_allocateClassPair(base, "EditOffscreenTileController", 0),
              let method = class_getInstanceMethod(base, reshape) else { throw Failure("Create tile controller fixture") }
        var failures = 0
        let noHost: @convention(block) (NSObject) -> NSObject? = { _ in nil }
        let record: @convention(block) (NSObject, NSSize, Bool) -> Bool = { _, _, _ in failures += 1; return true }
        class_addMethod(cls, NSSelectorFromString("menuBarCompanionController"), imp_implementationWithBlock(noHost), "@16@0:8")
        class_addMethod(cls, retry, imp_implementationWithBlock(record), "B36@0:8{CGSize=dd}16B32")
        objc_registerClassPair(cls)
        let resize = unsafeBitCast(method_getImplementation(method), to: Reshape.self)
        return { window, tile, content in
            guard let controller = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeRetainedValue() as? NSObject,
                  controller.perform(NSSelectorFromString("initWithWindow:"), with: window) != nil else {
                throw Failure("Prepare offscreen controller")
            }
            defer { _ = controller.perform(NSSelectorFromString("dispose")) }
            resize(controller, reshape, tile, content, window.frame)
            let target = tile == (window as? NotchWindow)?.simulatedFullScreenDisplay ? tile : content
            guard (window as? NotchWindow)?.lastReshapeContent == target, window.frame == target else {
                throw Failure("Wrong tile fit. Expected \(target), got \(window.frame)")
            }
            guard failures == 0 else { throw Failure("AppKit rejected the camera frame and requested a fallback tile resize") }
        }
    }

    private static func checkCameraTabFrames(in app: Edit) async throws {
        guard NotchWindow.cameraFrameHooksAvailable else {
            print("Full-screen controller unavailable. Using the ordinary header.")
            return
        }
        let reshape = try cameraReshapeProbe()
        let docs = [app.makeDocument(), app.makeDocument()]
        defer {
            for d in docs where app.documents.contains(where: { $0 === d }) { d.window.close() }
        }
        let display = NSRect(x: -12000, y: -12000, width: 1470, height: 956)
        let safe = NSRect(origin: display.origin, size: NSSize(width: display.width, height: 923))
        for d in docs {
            d.window.animationBehavior = .none
            d.window.simulatedFullScreenDisplay = display
            d.window.setFrame(display, display: false)
        }
        let a = docs[0].window, b = docs[1].window
        a.addTabbedWindow(b, ordered: .above)
        guard let group = a.tabGroup else { throw Failure("Group camera test tabs") }
        for d in docs {
            d.windowWillEnterFullScreen(.init(name: NSWindow.willEnterFullScreenNotification, object: d.window))
            d.windowDidEnterFullScreen(.init(name: NSWindow.didEnterFullScreenNotification, object: d.window))
        }
        func check(_ d: DocumentWindow) throws {
            let row = d.titleBar.row
            d.window.layoutIfNeeded()
            guard d.window.frame == display, d.window.usesCameraBand, row.window === d.window,
                  !row.isHiddenOrHasHiddenAncestor, row.bounds.height == 33,
                  d.window.convertToScreen(row.convert(row.bounds, to: nil)).maxY == display.maxY else {
                throw Failure("Lost camera row on tab change: \(d.window.frame), row \(row.convert(row.bounds, to: nil))")
            }
        }
        _ = docs[0].window(a, willUseFullScreenPresentationOptions: [.fullScreen])
        docs[0].windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: a))
        a.layoutIfNeeded()
        guard !a.usesCameraBand, docs[0].titleBar.row.bounds.height == 40 else {
            throw Failure("Leave the top band to a permanently visible menu")
        }
        _ = docs[0].window(a, willUseFullScreenPresentationOptions: [.fullScreen, .autoHideMenuBar, .autoHideDock])
        docs[0].windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: a))
        try check(docs[0])
        // No resize notification when the incoming tab learns which screen
        // owns it. Both the compact height and the tab overlay must update.
        a.simulatedFullScreenDisplay = nil
        docs[0].titleBar.resize()
        a.layoutIfNeeded()
        guard docs[0].titleBar.row.bounds.height == 40 else { throw Failure("Prepare ordinary header") }
        a.simulatedFullScreenDisplay = display
        docs[0].windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: a))
        try check(docs[0])
        for d in Array(repeating: docs, count: 6).joined() {
            group.selectedWindow = d.window
            try check(d)
            for _ in 0..<3 {
                try reshape(d.window, display, safe)
                try check(d)
                d.window.setFrame(safe, display: false)
                try check(d)
                try await Task.sleep(for: .milliseconds(17))
                try check(d)
            }
        }
        b.close()
        docs[0].windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: a))
        try checkSingleTabOverlay(docs[0], "merged group reduced to one")
        try reshape(a, display, safe)
        try check(docs[0])
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: a)
        guard !a.usesCameraBand else { throw Failure("Release the band when leaving full screen") }
        docs[0].windowDidFailToExitFullScreen(a)
        try check(docs[0])
        // Unorder the fixture before changing its simulated screen. AppKit
        // otherwise repositions visible offscreen windows onto the real screen.
        a.orderOut(nil)
        // A resized tile with a different top edge is not a camera fit.
        // Even an identical 923pt request must succeed during validation.
        var smaller = display
        smaller.size.height -= 12
        try reshape(a, smaller, safe)
        docs[0].windowDidUpdate(.init(name: NSWindow.didUpdateNotification, object: a))
        try check(docs[0])
        let split = NSRect(origin: display.origin, size: NSSize(width: 735, height: 923))
        try reshape(a, split, split)
        guard a.frame == split, !a.usesCameraBand else { throw Failure("Honor a real Split View resize, got \(a.frame)") }
        a.simulatedFullScreenDisplay = nil
        a.setFrame(safe, display: false)
        guard a.frame == safe else { throw Failure("Allow the same height in windowed mode, got \(a.frame)") }
    }

    private static func checkCameraMenuHide() throws {
        // Model a detached toolbar being parked and replaced mid-fade without
        // ordering either window or touching the session's real menu bar.
        func host() -> NSWindow {
            let w = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1470, height: 32),
                             styleMask: .borderless, backing: .buffered, defer: false)
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            return w
        }
        let a = host(), b = host()
        defer { a.close(); b.close() }
        // A second show/hide from the replacement host is not a new
        // pointer visit. Replay it both during and after the first fade.
        for delay in [0.08, 0.15, 0.18, 0.4] {
            var transition = CameraMenuReveal()
            transition.setRequest(true)
            transition.update(menu: true, toolbar: true, duration: 0, now: 0)
            transition.update(menu: false, toolbar: false, duration: 0.3, now: 1)
            let reference = transition
            transition.update(menu: true, toolbar: false, duration: 0.3, now: 1 + delay)
            for frame in 0...40 {
                let t = 1 + delay + Double(frame) / 120
                if frame == 1 { transition.update(menu: true, toolbar: true, duration: 0.3, now: t) }
                if frame == 2 { transition.update(menu: false, toolbar: false, duration: 0.3, now: t) }
                transition.applyToolbar(b)
                guard !transition.allowsReveal, transition.alpha(at: t) == reference.alpha(at: t), b.ignoresMouseEvents,
                      b.contentView?.isHiddenOrHasHiddenAncestor == true else {
                    throw Failure("Second menu flash after tab switch at +\(delay), frame \(frame)")
                }
            }
        }

        for (menu, toolbar) in [(false, false), (false, true), (true, false)] {
            var reveal = CameraMenuReveal()
            reveal.setRequest(true)
            reveal.update(menu: true, toolbar: true, duration: 0.3, now: 0)
            reveal.applyToolbar(a)
            guard a.contentView?.isHiddenOrHasHiddenAncestor == false, !a.ignoresMouseEvents else {
                throw Failure("Allow tabs while the menu is open")
            }
            reveal.update(menu: menu, toolbar: toolbar, duration: 0.3, now: 1)
            var last: Float = 1
            for i in 0...48 {
                let t = 1 + Double(i) / 120
                if i == 1 { reveal.update(menu: false, toolbar: false, duration: 0.3, now: t) }
                let window = i == 2 ? b : a
                reveal.applyToolbar(window)
                let alpha = reveal.alpha(at: t)
                guard window.contentView?.isHiddenOrHasHiddenAncestor == true, window.ignoresMouseEvents,
                      alpha <= last, i != 4 || alpha > 0 else { throw Failure("Tab flash at menu fade frame \(i)") }
                last = alpha
            }
            guard last == 0 else { throw Failure("Menu still covers the header after the fade") }
            for (target, t) in [(true, 2.0), (false, 2.1), (true, 2.12)] {
                if target { reveal.setRequest(true) }
                reveal.update(menu: target, toolbar: target, duration: 0.3, now: t)
                reveal.applyToolbar(a)
            }
            guard reveal.alpha(at: 3) == 1, !a.ignoresMouseEvents else { throw Failure("Stale hide after re-entry") }
            reveal.update(menu: false, toolbar: false, duration: 0, now: 4)
            guard reveal.alpha(at: 4) == 0 else { throw Failure("Immediate menu hide with Reduce Motion") }
        }
    }

    private static func checkNotch(in app: Edit, path: String?) async throws {
        let d = app.makeDocument()
        let w = d.window
        defer { w.close() }
        w.animationBehavior = .none
        w.setFrame(NSRect(x: -12000, y: -12000, width: 1470, height: 450), display: false)
        let row = d.titleBar.row
        row.cameraGapForCheck = 637...833
        let root = FileManager.default.temporaryDirectory.appending(path: "Glass")
        let file = root.appending(path: "Sources/DocumentHeaderRow.swift")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try String(repeating: "let value = 1\n", count: 120).write(to: file, atomically: true, encoding: .utf8)
        _ = try await app.openFile(root, in: d)
        _ = try await app.openFile(file, in: d)
        if !d.isSidebarVisible { d.toggleSidebarFocus(.worktree) }
        let errors = [LSPError(range: NSRange(location: 1, length: 2), lineEnd: 10, message: "Sample")]
        d.titleBar.setDiagnostics(errors)
        d.titleBar.resize()
        w.layoutIfNeeded()
        let top = d.scrollView.contentInsets.top
        let panel = JJConflictPanel()
        func check(_ name: String) throws {
            w.layoutIfNeeded()
            guard let gap = row.cameraGap, let title = d.titleBar.fileTitle else { throw Failure("Missing notch") }
            let status = d.languageFeatures.statusButton
            let actions = [d.titleBar.errorNavigation].compactMap { $0 } + panel.headerControls + [status]
            let views = (title.arrangedSubviews + actions)
                .filter { $0.window === w && !$0.isHiddenOrHasHiddenAncestor }
            let frames = views.map { $0.convert($0.alignmentRect(forFrame: $0.bounds), to: nil) }
            if name.hasPrefix("left-") {
                guard let error = d.titleBar.errorNavigation, views.contains(error),
                      let caret = views.first(where: { $0.identifier?.rawValue == "Edit.DocumentHeader.Caret" }),
                      let file = views.first(where: { $0.identifier?.rawValue == "Edit.DocumentHeader.Filename" })
                else { throw Failure("Missing diagnostic, caret or filename at " + name) }
                let fileX = file.convert(file.bounds, to: nil).minX
                let caretX = caret.convert(caret.bounds, to: nil).minX
                if name == "left-260" || name == "left-340" {
                    guard fileX < gap.lowerBound, caretX < gap.lowerBound else { throw Failure("Keep file and caret left") }
                }
                if name == "left-355" {
                    guard fileX < gap.lowerBound, caretX >= gap.upperBound - 2 else { throw Failure("Move caret alone") }
                }
                if name == "left-440" {
                    guard fileX > gap.upperBound, let project = views.first, project is NSButton,
                          project.convert(project.bounds, to: nil).maxX <= gap.lowerBound else { throw Failure("Split project and file") }
                }
            }
            guard frames.allSatisfy({ $0.maxX <= gap.lowerBound + 1 || $0.minX >= gap.upperBound - 1 }),
                  zip(frames, frames.dropFirst()).allSatisfy({ $0.maxX <= $1.minX + 1 }),
                  top == d.scrollView.contentInsets.top else { throw Failure("Notch overlap: " + name) }
            if let path, ["left-355", "left-440", "merge", "restore-440", "restore-490", "slide"].contains(name),
               let rep = row.bitmapImageRepForCachingDisplay(in: row.bounds) {
                row.cacheDisplay(in: row.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-" + name + ".png"))
            }
        }
        // Count just the visible digits. Changing from a total to an index
        // grows the badge toward the filename without moving its arrows.
        let ten = (1...10).map { LSPError(range: NSRange(location: $0, length: 1), lineEnd: 11, message: "Sample") }
        d.titleBar.setDiagnostics(ten)
        try check("total")
        guard let badge = d.titleBar.errorNavigation,
              let count = badge.contents.subviews.compactMap({ $0 as? NSTextField }).first,
              count.stringValue == "10", count.bounds.width >= count.intrinsicContentSize.width,
              badge.bounds.width <= 92 else { throw Failure("Fit a two-digit total without space for an index") }
        let arrow = badge.next.convert(badge.next.bounds, to: nil)
        for (index, text) in [(1, "1/10"), (10, "10/10"), (0, "10")] {
            d.editor.setCaretSelections([NSRange(location: index, length: 0)])
            try check("index-\(index)")
            guard count.stringValue == text, count.bounds.width == ceil(count.intrinsicContentSize.width),
                  badge.next.convert(badge.next.bounds, to: nil) == arrow else {
                throw Failure("Fit \(text) without clipping or moving the arrows. Got \(count.stringValue) at \(count.frame)")
            }
        }
        d.titleBar.setDiagnostics(errors)
        for x in [260, 310, 340, 355, 365, 380, 405, 440, 548, 600, 650] {
            d.documentSplitView.setPanelPosition(CGFloat(x), ofDividerAt: 0)
            try check("left-\(x)")
        }
        d.documentSplitView.setPanelPosition(280, ofDividerAt: 0)
        d.togglePanel(.right)
        for width in [280, 570, 620, 688, 805, 900] {
            try PanelSessionCheck.resizeInspector(in: w, to: CGFloat(width))
            try check("right-\(width)")
        }
        try PanelSessionCheck.resizeInspector(in: w, to: 300)
        d.togglePanel(.right)
        w.orderBack(nil)
        w.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(90))
        guard let left = d.titleBar.leftHeader?.toggle, let right = d.titleBar.rightHeader?.toggle,
              let navigation = d.titleBar.errorNavigation else { throw Failure("Find notch controls") }
        d.documentSplitView.setPanelPosition(260, ofDividerAt: 0)
        for button in [left, left, right, right] {
            let split = d.documentSplitView
            let pane = button === left ? split.arrangedSubviews.first : split.arrangedSubviews.last
            guard button.sendAction(button.action, to: button.target) else { throw Failure("Panel action") }
            var widths = Set<Int>()
            for _ in 0..<34 {
                try await Task.sleep(for: .milliseconds(12))
                if let layer = pane?.layer?.presentation(), let root = split.layer?.presentation(), layer.superlayer != nil {
                    let frame = layer.convert(layer.bounds, to: root)
                    widths.insert(Int(frame.intersection(root.bounds).width))
                }
                guard navigation.window === w, !navigation.isHiddenOrHasHiddenAncestor,
                      navigation.layer?.presentation()?.isHidden != true,
                      (navigation.layer?.presentation()?.opacity ?? 1) > 0.95 else {
                    throw Failure("Lost counter during panel slide")
                }
            }
            guard widths.count > 2 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                throw Failure("Panel did not animate")
            }
            try check("slide")
        }
        let second = app.makeDocument()
        second.window.animationBehavior = .none
        w.addTabbedWindow(second.window, ordered: .above)
        guard w.tabGroup?.windows.count == 2 else { throw Failure("Group notch windows") }
        second.window.close()
        for _ in 0..<36 {
            w.layoutIfNeeded()
            guard row.window === w, !row.isHiddenOrHasHiddenAncestor, row.frame.height >= 30,
                  row.convert(row.bounds, to: nil).maxY >= w.frame.height - 1,
                  w.tabAccessory == nil, navigation.window === w else {
                throw Failure("Lost header after closing the second tab")
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        try check("last")
        let merge = root.appending(path: "Sources/Layout.swift")
        let sample = "<<<<<<< example\n+++++++ First\na\n%%%%%%% diff from: Base\n-b\n+c\n context\n>>>>>>> example ends\n"
        guard let block = JJLineDiff.parseConflict(sample, at: 0) else { throw Failure("Parse a diff conflict") }
        let conflicts = Array(repeating: block, count: 6)
        try sample.write(to: merge, atomically: true, encoding: .utf8)
        _ = try await app.openFile(merge, in: d)
        func showConflicts(_ mode: JJNavigationMode, canSwitch: Bool, position: HeaderNavigationPosition) {
            panel.update(conflicts, selected: 0, mode: mode, canSwitch: canSwitch,
                         position: position, available: true, conflictCurrent: true,
                         hasDraft: false, pendingChanges: false, canShowPending: true)
        }
        showConflicts(.conflicts, canSwitch: false, position: .init(conflicts, range: \.range, caret: sample.utf16.count + 1))
        d.titleBar.setDocumentStatus(revision: nil, conflict: panel)
        d.titleBar.setDiagnostics(errors)
        try check("merge")
        guard panel.window === w, !panel.isHiddenOrHasHiddenAncestor,
              d.titleBar.errorNavigation?.window === w else { throw Failure("Missing merge or diagnostics") }
        guard !panel.navigation.icon.isHidden, panel.navigation.icon.image != nil,
              panel.navigation.mode == .conflicts else { throw Failure("Show the conflict symbol in the header") }
        d.togglePanel(.right)
        var splits = Set<Int>()
        for width in stride(from: 240, through: 850, by: 10) {
            try PanelSessionCheck.resizeInspector(in: w, to: CGFloat(width))
            try check("conflict-\(width)")
            let nav = panel.navigation
            if !panel.isHiddenOrHasHiddenAncestor {
                if let gap = row.cameraGap, panel.headerControls.count == 3 {
                    let controls = panel.headerControls.map { $0.convert($0.bounds, to: nil) }
                    let leftCount = controls.prefix { $0.maxX <= gap.lowerBound + 1 }.count
                    splits.insert(leftCount)
                    let room = controls[2].maxX - gap.upperBound
                    if leftCount == 1 {
                        let labeled = panel.width(for: .menu) - controls[0].width - 4
                        guard room < labeled || !panel.presentation.dimTitle.isEmpty else {
                            throw Failure("Restore Dim after navigation crosses at \(width), with \(room) pt available")
                        }
                    }
                    guard zip(controls, controls.dropFirst()).allSatisfy({ $1.minX - $0.maxX >= 4 }) else {
                        throw Failure("Lost minimum spacing at \(width)")
                    }
                }
                guard nav.previous.frame.width >= 22, nav.next.frame.width >= 22,
                      nav.next.frame.maxX <= nav.bounds.maxX - 3,
                      let count = nav.contents.subviews.compactMap({ $0 as? NSTextField }).first,
                      count.bounds.width >= count.intrinsicContentSize.width else {
                    throw Failure("Lost conflict navigation padding at \(width)")
                }
            }
        }
        guard splits == [0, 1, 2, 3] else { throw Failure("Missing individual crossings: \(splits)") }
        try PanelSessionCheck.resizeInspector(in: w, to: 620)
        guard panel.presentation == .withoutDim, panel.headerControls.count == 2 else {
            throw Failure("Retain both navigators and format after hiding Dim")
        }
        var checkedProject = false
        var sawNavigationOnly = false
        for width in stride(from: 290, through: 430, by: 5) {
            d.documentSplitView.setPanelPosition(CGFloat(width), ofDividerAt: 0)
            try check("project-\(width)")
            if panel.presentation == .navigationOnly && !panel.isHiddenOrHasHiddenAncestor { sawNavigationOnly = true }
            guard let project = d.titleBar.fileTitle?.arrangedSubviews.first as? NSButton,
                  !project.isHiddenOrHasHiddenAncestor, project.bounds.width < project.intrinsicContentSize.width - 4,
                  let rep = project.bitmapImageRepForCachingDisplay(in: project.bounds) else { continue }
            project.cacheDisplay(in: project.bounds, to: rep)
            // Inside the rounded corners, only the translucent fill should
            // reach the first and last eight points even with a shortened title.
            let inset = Int(8 * w.backingScaleFactor)
            for x in 0..<inset {
                for y in (rep.pixelsHigh / 4)..<(rep.pixelsHigh * 3 / 4) {
                    for pixel in [x, rep.pixelsWide - x - 1] {
                        if let color = rep.colorAt(x: pixel, y: y), color.alphaComponent > 0.25 {
                            throw Failure("Project text reached the button edge at \(width)")
                        }
                    }
                }
            }
            checkedProject = true
        }
        guard sawNavigationOnly else { throw Failure("Show navigation when the format no longer fits") }
        guard checkedProject else { throw Failure("Exercise a compressed project title") }
        d.documentSplitView.setPanelPosition(260, ofDividerAt: 0)
        d.titleBar.setDiagnostics([])
        showConflicts(.conflicts, canSwitch: false, position: .init(count: 6, current: 0))
        var restored = [Int]()
        var expandedAfterCrossing = false
        var expandedIndividually = false
        for width in stride(from: 620, through: 260, by: -10) {
            try PanelSessionCheck.resizeInspector(in: w, to: CGFloat(width))
            try check("restore-\(width)")
            guard let gap = row.cameraGap, panel.headerControls.count == 3 else {
                throw Failure("Lost a conflict control without diagnostics at \(width)")
            }
            let n = panel.headerControls.prefix { $0.convert($0.bounds, to: nil).maxX <= gap.lowerBound + 1 }.count
            if restored.last != n { restored.append(n) }
            if n == 1 {
                let controls = panel.headerControls
                let available = controls[2].convert(controls[2].bounds, to: nil).maxX - gap.upperBound
                guard available < panel.width(for: .compactMenu) else {
                    throw Failure("Move navigation only after compacting at \(width)")
                }
                let dimLabeled = (controls[1] as? NSButton)?.title.isEmpty == false
                let formatLabeled = (controls[2] as? NSPopUpButton)?.imagePosition != .imageOnly
                if dimLabeled != formatLabeled { expandedIndividually = true }
                if available >= panel.width(for: .menu) - controls[0].bounds.width - 4 {
                    guard dimLabeled, formatLabeled else {
                        throw Failure("Use the free space to the right of the camera at \(width)")
                    }
                    expandedAfterCrossing = true
                }
            }
        }
        guard expandedAfterCrossing, expandedIndividually, restored == [3, 2, 1, 0], panel.presentation == .segments else {
            throw Failure("Restore controls individually and use the space on each side: \(restored)")
        }
        d.titleBar.setDiagnostics(errors)
        for mode in JJNavigationMode.allCases {
            showConflicts(mode, canSwitch: true, position: .init(count: 6, current: 0))
            try check("picker-" + mode.rawValue)
        }
    }

}

private extension JJConflictPanel {
    var headerControls: [NSView] {
        let dim = subviews.flatMap(\.subviews).first { $0.identifier?.rawValue == "JujutsuPendingChanges" }
        let format = subviews.first { !$0.isHidden && ["JujutsuConflictFormat", "JujutsuConflictFormatMenu"].contains($0.identifier?.rawValue ?? "") }
        return [navigation, dim, format].compactMap { $0 }.filter { !$0.isHiddenOrHasHiddenAncestor }
    }
}
