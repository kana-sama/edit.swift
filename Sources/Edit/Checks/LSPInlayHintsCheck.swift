import AppKit

extension LanguageServerCheck {
    static func checkInlayHints(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void) async throws {
        let root = FileBuffer.canonicalURL(FileManager.default.temporaryDirectory.appending(path: "Inlay hints \(UUID())"))
        let other = root.appending(path: "Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let peer = app.makeDocument()
        defer {
            peer.window.close()
            document.window.close()
            try? FileManager.default.removeItem(at: root)
        }
        let zig = root.appending(path: "Fixture.zig")
        let plain = root.appending(path: "Plain.txt")
        let source = """
            fn sum(first: u32, second: u32) u32 { return first + second; }
            pub fn example() u32 {
                const greeting = "🧩"; const inferred = @as(u32, 4);
                _ = greeting;
                _ = inferred;
                const abc: u32 = 7;
                const x = abc;
                _ = x;
                const solve1: u32 = 12;
                return sum(solve1, 34);
            }

            """
        try source.write(to: zig, atomically: true, encoding: .utf8)
        try "Plain text\n".write(to: plain, atomically: true, encoding: .utf8)
        app.workspaceLanguageServers.setStopped(true, for: .zls, in: root)
        document.setFolder(root)
        peer.setFolder(root)
        try expect(try await app.openFile(zig, in: document) === document, "open the Zig inlay fixture")
        let editor = document.editor
        let features = document.languageFeatures
        let window = document.window
        let typeOffset = (source as NSString).range(of: "inferred").upperBound
        let clickedLine = (source as NSString).range(of: "const x = abc;").location
        let clickedHint = clickedLine + "const x".utf16.count
        let abcOffset = clickedLine + "const x = ".utf16.count
        let selection = (source as NSString).range(of: "solve1", options: .backwards)
        let parameterOffset = selection.location
        func hasHint(_ label: String, at offset: Int) -> Bool {
            editor.inlayHints.hints.contains { $0.offset == offset && $0.label == label }
        }
        try await wait("show live zig-analyzer type and parameter hints at their UTF-16 offsets") {
            hasHint(": u32", at: typeOffset) && hasHint(": u32", at: clickedHint) && hasHint("first:", at: parameterOffset)
        }
        try expect(features.session(for: .zigAnalyzer)?.supportsInlayHints == true, "negotiate inlay hints")
        func parameterRect() -> NSRect {
            editor.layoutViewportPreservingScroll()
            return editor.highlightRects(for: [selection]).first ?? .zero
        }
        func hasVisibleHint(onRowAt offset: Int) -> Bool {
            editor.layoutViewportPreservingScroll()
            guard let row = editor.laidOutLineBounds(at: offset) else { return false }
            return editor.inlayHints.gapsForCheck.contains { $0.minY <= row.midY && row.midY < $0.maxY }
        }
        func caret(_ offset: Int) -> NSRange { NSRange(location: offset, length: 0) }
        let shown = parameterRect()
        try expect(!shown.isEmpty, "lay out the argument")
        guard let gap = editor.inlayHints.gapsForCheck.first(where: { $0.intersects(shown.insetBy(dx: -1, dy: 0)) }) else {
            throw Failure("locate the first parameter hint before the argument")
        }
        let opening = editor.highlightRects(for: [NSRange(location: selection.location - 1, length: 1)])
        try expect(!opening.isEmpty && opening.allSatisfy { $0.maxX <= gap.minX + 0.01 } && shown.minX >= gap.maxX - 0.01,
                   "exclude the inlay from both the opening-bracket box and the argument highlight")
        func pixel(at point: NSPoint) throws -> NSColor {
            let rect = NSRect(origin: point, size: NSSize(width: 1, height: 1))
            guard let bitmap = editor.bitmapImageRepForCachingDisplay(in: rect) else {
                throw Failure("capture the inlay spacing")
            }
            editor.cacheDisplay(in: rect, to: bitmap)
            guard let color = bitmap.colorAt(x: 0, y: 0) else { throw Failure("sample the inlay spacing") }
            return color
        }
        let rowY = floor(gap.midY)
        let background = try pixel(at: NSPoint(x: editor.textContainerOrigin.x + 1, y: rowY))
        try expect(try pixel(at: NSPoint(x: ceil(gap.minX + 0.5), y: rowY)) == background
                   && pixel(at: NSPoint(x: floor(gap.maxX - 1.25), y: rowY)) == background
                   && pixel(at: NSPoint(x: ceil(gap.minX + 3), y: rowY)) != background,
                   "keep a visible outer gap before and after the painted hint")
        try capture(document.window)

        func mouse(_ type: NSEvent.EventType, at offset: Int) throws -> NSEvent {
            let rect = editor.firstRect(forCharacterRange: caret(offset), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.minX, y: rect.midY))
            guard rect.height > 0,
                  let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                 clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            else { throw Failure("create the click at source offset \(offset)") }
            return event
        }
        for end in [abcOffset, abcOffset + 2] {
            editor.setSelectedRange(caret(0))
            try expect(hasVisibleHint(onRowAt: abcOffset), "show the inferred type before the pointer gesture")
            NSApp.postEvent(try mouse(.leftMouseUp, at: end), atStart: true)
            if end != abcOffset {
                NSApp.postEvent(try mouse(.leftMouseDragged, at: end), atStart: true)
            }
            editor.mouseDown(with: try mouse(.leftMouseDown, at: abcOffset))
            let expected = NSRange(abcOffset..<end)
            try expect(editor.selectedRange() == expected && !hasVisibleHint(onRowAt: abcOffset),
                       "finish a gesture at source range \(expected) and remove its hint, got \(editor.selectedRange())")
        }

        editor.setSelectedRange(caret(parameterOffset))
        let unadorned = parameterRect()
        try expect(!hasVisibleHint(onRowAt: parameterOffset) && hasVisibleHint(onRowAt: typeOffset)
                   && shown.minX > unadorned.minX + 12, "remove hint paint and width on a caret's line")
        editor.setSelectedRange(selection)
        try expect(editor.selectedRange() == selection && !hasVisibleHint(onRowAt: parameterOffset),
                   "keep the source selection and hide hints on its line")

        let parameterLine = LineEditing.line(at: parameterOffset, in: source as NSString).start
        editor.setSelectedRange(NSRange(typeOffset..<parameterLine))
        try expect(!hasVisibleHint(onRowAt: typeOffset) && hasVisibleHint(onRowAt: parameterOffset),
                   "keep the hints at an exclusive selection boundary on the next line")
        editor.setSelectedRanges([NSValue(range: NSRange(typeOffset..<selection.upperBound))],
                                 affinity: .downstream, stillSelecting: true)
        try expect(!hasVisibleHint(onRowAt: typeOffset) && !hasVisibleHint(onRowAt: parameterOffset),
                   "hide all covered lines during a live selection")
        editor.setCaretSelections([caret(0)], record: false)
        editor.setCaretSelections([caret(typeOffset), caret(parameterOffset)], record: false)
        try expect(!hasVisibleHint(onRowAt: typeOffset) && !hasVisibleHint(onRowAt: parameterOffset),
                   "hide hints at primary and secondary carets")
        editor.setCaretSelections([caret(parameterOffset)], record: false)
        try expect(hasVisibleHint(onRowAt: typeOffset) && !hasVisibleHint(onRowAt: parameterOffset),
                   "restore hints when only the secondary caret leaves")
        editor.setCaretSelections([caret(0)], record: false)
        try expect(hasVisibleHint(onRowAt: parameterOffset), "restore hints when the primary caret leaves")

        let preservedSelection = (source as NSString).range(of: "sum")
        editor.setSelectedRange(preservedSelection)
        guard let menu = NSApp.mainMenu,
              let toggle = ControlCommand.fromMenu(menu).first(where: { $0.title == "Toggle Inlay Hints" }) else {
            throw Failure("find Toggle Inlay Hints in View and Command Mode")
        }
        try expect(toggle.isAvailable(in: document, focus: editor) && toggle.toggleState(in: document) == true,
                   "expose an enabled inlay hint switch")
        toggle.run(in: document)
        let hidden = parameterRect()
        try expect(!hidden.isEmpty && shown.minX > hidden.minX + 12 && abs(shown.minY - hidden.minY) < 1,
                   "remove the native inline space without changing line height")
        try expect(editor.inlayHints.isEmpty && toggle.toggleState(in: document) == false && !peer.areInlayHintsEnabled,
                   "hide hints and mirror the same-folder switch")
        peer.setFolder(other)
        try expect(peer.areInlayHintsEnabled && editor.string == source && editor.selectedRange() == preservedSelection
                   && editor.undoManager?.canUndo == false,
                   "isolate the preference and preserve the buffer, selection and Undo")
        toggle.run(in: document)
        try await wait("re-enable hints without restarting zig-analyzer") { hasHint(": u32", at: typeOffset) }
        let originalFrame = document.window.frame
        document.window.setContentSize(NSSize(width: 460, height: 470))
        editor.setWordWrap(true)
        editor.layoutViewportPreservingScroll()
        let initializerEnd = (source as NSString).range(of: "u32, 4").upperBound
        let wrapped = editor.laidOutLineBounds(at: initializerEnd)
        let greeting = (source as NSString).range(of: "greeting").location
        try expect(wrapped != nil && (wrapped?.minY ?? 0) > (editor.laidOutLineBounds(at: greeting)?.minY ?? 0) &&
                   editor.string == source && hasHint("first:", at: parameterOffset),
                   "wrap the inline labels with the source at a narrow width")
        editor.setSelectedRange(caret(initializerEnd))
        try expect(!hasVisibleHint(onRowAt: greeting), "hide hints on the other wrapped row of the caret's line")
        editor.setSelectedRange(preservedSelection)
        editor.setWordWrap(false)
        document.window.setFrame(originalFrame, display: false)

        var hold = true
        var pending = false
        features.beforeApplyInlayHintsForCheck = {
            pending = true
            while hold && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        }
        defer {
            hold = false
            features.beforeApplyInlayHintsForCheck = nil
            document.beforeInstallFileForCheck = nil
        }
        let type = (source as NSString).range(of: "u32, 4")
        try expect(hasVisibleHint(onRowAt: typeOffset), "draw the type before editing its line")
        editor.setSelectedRange(NSRange(location: type.location, length: 3))
        editor.undoManager?.beginUndoGrouping()
        editor.insertText("i32", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.undoManager?.endUndoGrouping()
        try expect(!hasVisibleHint(onRowAt: typeOffset) && hasVisibleHint(onRowAt: parameterOffset),
                   "hide the edited line's hints in the first frame and keep the other line's hints")
        try await wait("receive an inlay response for an unsaved edit") { pending }
        hold = false
        try await wait("update the inferred type") { hasHint(": i32", at: typeOffset) }
        try expect(!hasVisibleHint(onRowAt: typeOffset), "keep the edited line clear when the server replies")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try expect(hasVisibleHint(onRowAt: typeOffset), "show the new hint after leaving the edited line")
        editor.undoManager?.undo()
        try await wait("restore the inferred type with Undo") { editor.string == source && hasHint(": u32", at: typeOffset) }

        hold = true
        pending = false
        features.updateInlayHints(refresh: true)
        try await wait("hold a refresh in flight") { pending }
        toggle.run(in: document)
        hold = false
        try expect(editor.inlayHints.isEmpty && !document.areInlayHintsEnabled, "hide hints while a refresh is pending")
        toggle.run(in: document)
        try await wait("apply the next result after re-enabling hints") { hasHint(": u32", at: typeOffset) }

        var filePending = false
        var installFile = false
        document.beforeInstallFileForCheck = { _ in
            filePending = true
            while !installFile && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        }
        let title = document.window.title
        let openingFile = Task { try await app.openFile(plain, in: document) }
        defer { openingFile.cancel() }
        try await wait("hold the incoming file before replacing the editor") { filePending }
        try expect(document.window.title == title && editor.string == source && hasHint(": u32", at: typeOffset),
                   "keep the outgoing buffer, title and inlay hints together")
        installFile = true
        try expect(try await openingFile.value === document && document.window.title != title
                   && editor.string == "Plain text\n" && editor.inlayHints.isEmpty,
                   "install the new title and buffer without hints from the previous file")

        let index = LSPTextIndex("🧩x\r\n")
        let labels = """
            [{"position":{"line":0,"character":2},"label":[{"value":"   a"},{"value":":   "}],"paddingLeft":true,"paddingRight":true},
             {"position":{"line":0,"character":1},"label":"invalid"}]
            """
        let decoded = try JSONDecoder().decode([LSPInlayHintResponse].self, from: Data(labels.utf8))
            .compactMap { $0.hint(in: index, language: .swift) }
        try expect(decoded == [.init(offset: 2, label: "a:")], "decode composite labels, trim spacing and reject a split surrogate")
        try checkZigInlayLabels()
    }

    private static func checkZigInlayLabels() throws {
        let source = LSPTextIndex("self.allocator, 0\nsolve1, 0\nsolve1 + other, 0\n\"solve1\", 0\n")
        for (line, label, expected) in [(0, "gpa:", nil), (1, "solve:", nil),
                                        (2, "solve:", "solve:"), (3, "solve:", "solve:")] {
            let wire = """
                {"position":{"line":\(line),"character":0},"kind":2,"label":"\(label)"}
                """
            let item = try JSONDecoder().decode(LSPInlayHintResponse.self, from: Data(wire.utf8))
            try expect(item.hint(in: source, language: .zig)?.label == expected,
                       "filter the redundant Zig parameter hint on fixture line \(line + 1)")
        }
        for (label, expected) in [
            (": error{OutOfMemory,Unexpected}!*Custom(u64, usize, AutoContext(u32), null)", ": error{...}!*Custom(...)"),
            (": *ArrayList(u64)", ": *ArrayList(u64)"),
            (": error{One}!ArrayList(u64)", ": error{...}!ArrayList(u64)"),
        ] {
            let wire = """
                {"position":{"line":0,"character":0},"kind":1,"label":"\(label)"}
                """
            let item = try JSONDecoder().decode(LSPInlayHintResponse.self, from: Data(wire.utf8))
            try expect(item.hint(in: source, language: .zig)?.label == expected, "shorten the Zig type \(label)")
        }
    }
}
