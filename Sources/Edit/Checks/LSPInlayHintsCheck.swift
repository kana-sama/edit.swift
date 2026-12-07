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
                return sum(12, 34);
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
        let typeOffset = (source as NSString).range(of: "inferred").upperBound
        let parameterOffset = (source as NSString).range(of: "12, 34").location
        func hasHint(_ label: String, at offset: Int) -> Bool {
            editor.inlayHints.hints.contains { $0.offset == offset && $0.label == label }
        }
        try await wait("show live zig-analyzer type and parameter hints at their UTF-16 offsets") {
            hasHint(": u32", at: typeOffset) && hasHint("first:", at: parameterOffset)
        }
        try expect(features.session(for: .zigAnalyzer)?.supportsInlayHints == true, "negotiate inlay hints")
        let selection = NSRange(location: parameterOffset, length: 2)
        editor.setSelectedRange(selection)
        func parameterRect() -> NSRect {
            editor.layoutViewportPreservingScroll()
            return editor.highlightRects(for: [selection]).first ?? .zero
        }
        let shown = parameterRect()
        try expect(!shown.isEmpty, "lay out the argument")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try capture(document.window)
        editor.setSelectedRange(selection)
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
        try expect(peer.areInlayHintsEnabled && editor.string == source && editor.selectedRange() == selection
                   && editor.undoManager?.canUndo == false,
                   "isolate the preference and preserve the buffer, selection and Undo")
        toggle.run(in: document)
        try await wait("re-enable hints without restarting zig-analyzer") { hasHint(": u32", at: typeOffset) }
        let originalFrame = document.window.frame
        document.window.setContentSize(NSSize(width: 500, height: 470))
        editor.setWordWrap(true)
        editor.layoutViewportPreservingScroll()
        let initializerEnd = (source as NSString).range(of: "u32, 4").upperBound
        let wrapped = editor.laidOutLineBounds(at: initializerEnd)
        let greeting = (source as NSString).range(of: "greeting").location
        try expect(wrapped != nil && (wrapped?.minY ?? 0) > (editor.laidOutLineBounds(at: greeting)?.minY ?? 0) &&
                   editor.string == source && hasHint("first:", at: parameterOffset),
                   "wrap the inline labels with the source at a narrow width")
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
        editor.undoManager?.beginUndoGrouping()
        editor.insertText("i32", replacementRange: NSRange(location: type.location, length: 3))
        editor.undoManager?.endUndoGrouping()
        try expect(hasHint("first:", at: parameterOffset), "keep a surviving hint on the first edited frame")
        try await wait("receive an inlay response for an unsaved edit") { pending }
        hold = false
        try await wait("update the inferred type") { hasHint(": i32", at: typeOffset) }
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
        let opening = Task { try await app.openFile(plain, in: document) }
        defer { opening.cancel() }
        try await wait("hold the incoming file before replacing the editor") { filePending }
        try expect(document.window.title == title && editor.string == source && hasHint(": u32", at: typeOffset),
                   "keep the outgoing buffer, title and inlay hints together")
        installFile = true
        try expect(try await opening.value === document && document.window.title != title
                   && editor.string == "Plain text\n" && editor.inlayHints.isEmpty,
                   "install the new title and buffer without hints from the previous file")

        let index = LSPTextIndex("🧩x\r\n")
        let labels = """
            [{"position":{"line":0,"character":2},"label":[{"value":"a"},{"value":":"}],"paddingRight":true},
             {"position":{"line":0,"character":1},"label":"invalid"}]
            """
        let decoded = try JSONDecoder().decode([LSPInlayHintResponse].self, from: Data(labels.utf8)).compactMap { $0.hint(in: index) }
        try expect(decoded == [.init(offset: 2, label: "a:", paddingLeft: false, paddingRight: true)],
                   "decode composite labels and reject a split surrogate")
    }
}
