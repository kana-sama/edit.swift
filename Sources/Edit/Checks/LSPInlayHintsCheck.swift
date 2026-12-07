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
            const std = @import("std");

            fn f(solve: u32, input: u32) void { _ = solve + input; }
            fn readInput() !u32 { return 1; }
            fn sum(first: u32, second: u32) u32 { return first + second; }
            fn h(gender: u32) u32 { return gender; }
            fn g(name: u32, surname: u32, age: u32) u32 { return name + surname + age; }

            pub fn example(gpa: std.mem.Allocator) !u32 {
                const greeting = "🧩"; const inferred = @as(u32, 4);
                _ = greeting;
                _ = inferred;
                const abc: u32 = 7;
                const x = abc;
                const y = g(x, 2, h(3));
                const z = h(y);
                const long_name_for_the_right_column_alignment_check = h(z);
                const total = g(long_name_for_the_right_column_alignment_check, long_name_for_the_right_column_alignment_check, z);
                const final = h(total);
                _ = final;
                const solve1: u32 = 12;
                const input = readInput;
                f(solve1, try input());
                f(solve1, 10);
                const n = try std.fmt.parseInt(u32, "42", 10);
                const bytes = try gpa.alloc(u8, n);
                defer gpa.free(bytes);
                _ = @sin(1.0);
                var map = std.AutoHashMap(u32, u32).init(gpa);
                defer map.deinit();
                try map.put(n, 42);
                _ = map.get(7);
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
        window.setContentSize(NSSize(width: 1150, height: 675))
        let typeOffset = (source as NSString).range(of: "inferred").location
        let clickedLine = (source as NSString).range(of: "const x = abc;").location
        let clickedHint = clickedLine + "const ".utf16.count
        let abcOffset = clickedLine + "const x = ".utf16.count
        let selection = (source as NSString).range(of: "solve1", options: .backwards)
        let parameterOffset = selection.location
        let sumOffset = (source as NSString).range(of: "sum(", options: .backwards).location
        let callOffset = (source as NSString).range(of: "g(x").location
        let nested = (source as NSString).range(of: "h(3)").location
        let single = (source as NSString).range(of: "h(y)").location
        func hasHint(_ label: String, at offset: Int) -> Bool {
            editor.inlayHints.hints.contains { $0.offset == offset && $0.label == label }
        }
        try await wait("show live zig-analyzer type and parameter hints at their UTF-16 offsets") {
            hasHint("inferred: u32", at: typeOffset) && hasHint("x: u32", at: clickedHint) && hasHint("sum(first, second)", at: sumOffset)
        }
        try expect(features.session(for: .zigAnalyzer)?.supportsInlayHints == true, "negotiate inlay hints")
        func parameterRect() -> NSRect {
            editor.layoutViewportPreservingScroll()
            return editor.highlightRects(for: [selection]).first ?? .zero
        }
        func hasFullOpacityHint(onRowAt offset: Int) -> Bool {
            editor.layoutViewportPreservingScroll()
            guard let row = editor.laidOutLineBounds(at: offset) else { return false }
            return editor.inlayHints.visibleForCheck.contains {
                $0.opacity == 1 && $0.frame.minY <= row.midY && row.midY < $0.frame.maxY
            }
        }
        func caret(_ offset: Int) -> NSRange { NSRange(location: offset, length: 0) }
        let shown = parameterRect()
        try expect(!shown.isEmpty, "lay out the argument")
        try expect(hasHint("g(name, surname, age: h(gender))", at: callOffset)
                   && hasHint("h(gender)", at: single) && hasHint("y: u32", at: callOffset - 4),
                   "combine type, single and nested signatures: \(editor.inlayHints.hints.map(\.label))")
        func frames(_ offset: Int) -> [NSRect] {
            guard let row = editor.laidOutLineBounds(at: offset) else { return [] }
            return editor.inlayHints.visibleForCheck.map(\.frame).filter { $0.minY <= row.midY && row.midY < $0.maxY }
        }
        func firstFrame(_ offset: Int) -> NSRect? { frames(offset).first }
        guard let frame = firstFrame(parameterOffset), let row = editor.laidOutLineBounds(at: parameterOffset),
              let x = firstFrame(clickedHint), let y = firstFrame(callOffset), let z = firstFrame(single) else {
            throw Failure("locate the inferred types and signatures beside their source rows")
        }
        let longLine = (source as NSString).range(of: "const total").location
        let following = (source as NSString).range(of: "const final").location
        guard let longFrame = firstFrame(longLine), let longRow = editor.laidOutLineBounds(at: longLine),
              let scroll = editor.enclosingScrollView else { throw Failure("locate the wide call and buffer") }
        guard let nestedRow = editor.laidOutLineBounds(at: callOffset),
              let followingRow = editor.laidOutLineBounds(at: following), let followingFrame = firstFrame(following)
        else { throw Failure("locate the rows on both sides of a wide call") }
        try expect(x.minX == y.minX && y.minX == z.minX && abs(y.minX - nestedRow.maxX - 32) < 1,
                   "align consecutive hints a short distance after the longest similar line")
        try expect(abs(longFrame.minX - longRow.maxX - 32) < 1 && abs(followingFrame.minX - followingRow.maxX - 32) < 1
                   && abs(frame.minX - row.maxX - 32) < 1 && followingFrame.minX < x.minX,
                   "break alignment at wide calls and gaps instead of shifting the shorter rows")
        let binding = (source as NSString).range(of: "long_name_for_the_right_column_alignment_check").location
        let wide = frames(binding)
        let rightEdge = scroll.contentView.bounds.maxX - scroll.contentInsets.right - 8
        let nestedFrames = frames(callOffset)
        try expect(nestedFrames.count == 2 && nestedFrames[1].maxX <= rightEdge + 0.01 && wide.count == 2,
                   "fit both the inferred type and the call signature beside the code")
        try expect(!editor.inlayHints.hints.contains { $0.label.hasPrefix("abc:") },
                   "leave an explicitly typed binding unannotated")
        for (offset, name) in [(callOffset + 2, "name"), (callOffset + 5, "surname"), (nested, "age"),
                               (nested + 2, "gender")] {
            editor.setSelectedRange(caret(offset))
            let highlighted = frames(callOffset)
            try expect(editor.inlayHints.activeForCheck == [name] && highlighted.count == nestedFrames.count &&
                       zip(highlighted, nestedFrames).allSatisfy { abs($0.minX - $1.minX) < 0.01 && $0.minY == $1.minY },
                       "highlight only \(name) without moving the hint: \(editor.inlayHints.activeForCheck), \(nestedFrames) -> \(highlighted)")
        }
        let mixed = (source as NSString).range(of: "f(solve1, 10)").location
        let parse = (source as NSString).range(of: "parseInt").location
        let base = (source as NSString).range(of: "10);", options: .backwards).location
        try await wait("show the full signature when the base is a literal") {
            hasHint("parseInt(T, buf, base)", at: parse)
        }
        try expect(hasHint("f(solve, input)", at: mixed) &&
                   editor.inlayHints.hints.filter { $0.label == "f(solve, input)" }.count == 1 &&
                   !editor.inlayHints.hints.contains { $0.label.hasPrefix("@sin(") || $0.label.hasPrefix("alloc(") },
                   "omit simple Zig calls and keep both parameter names for a mixed call")
        try expect(editor.inlayHints.hints.contains { $0.label.hasPrefix("map: ") } &&
                   !editor.inlayHints.hints.contains { ["AutoHashMap(", "init(", "put(", "get("].contains(where: $0.label.hasPrefix) },
                   "keep the inferred map type without routine constructor or method signatures")
        editor.setSelectedRange(caret(base))
        try expect(editor.inlayHints.activeForCheck == ["base"], "highlight the integer base")
        try expect(editor.inlayHints.visibleForCheck.filter { $0.opacity == 1 }.count == 2 && hasFullOpacityHint(onRowAt: parse),
                   "give only the caret row full opacity before the pointer approaches")
        func movePointer(_ point: NSPoint) throws {
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: editor.convert(point, to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 0, pressure: 0) else { throw Failure("create a pointer move") }
            editor.mouseMoved(with: event)
        }
        func opacities(_ frame: NSRect) -> [CGFloat] {
            editor.inlayHints.visibleForCheck.filter { $0.frame.minY == frame.minY }.map(\.opacity)
        }
        let resting = opacities(y)
        try expect(resting == [0.02, 0.02],
                   "leave a faint trace of both labels without the pointer")
        try movePointer(NSPoint(x: row.minX, y: y.minY - 8 * y.height))
        try expect(opacities(y) == resting, "return to resting opacity eight line heights away")
        try movePointer(NSPoint(x: row.minX, y: y.minY - 4 * y.height))
        let halfway = opacities(y)
        try expect(halfway.count == 2 && halfway.allSatisfy { abs($0 - (1 + resting[0]) / 2) < 0.01 },
                   "fade both labels together halfway through the vertical radius")
        try movePointer(NSPoint(x: row.minX, y: y.midY))
        let fromCode = editor.inlayHints.visibleForCheck.map(\.opacity)
        try expect(opacities(y) == [1, 1] && (opacities(x).first ?? 0) > resting[0] && opacities(x).first != 1
                   && opacities(frame) == [resting[0]] && hasFullOpacityHint(onRowAt: parse),
                   "reveal the row from the code, dim neighbors and preserve the distant caret row")
        try movePointer(NSPoint(x: rightEdge, y: y.midY))
        try expect(editor.inlayHints.visibleForCheck.map(\.opacity) == fromCode,
                   "moving horizontally across the buffer leaves all opacities unchanged")
        try capture(document.window)
        editor.inlayHints.pointerMoved(to: nil)
        try expect(editor.inlayHints.visibleForCheck.filter { $0.opacity == 1 }.count == 2 && opacities(y) == resting,
                   "restore resting opacity on exit without dimming the caret row")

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
            try expect(!hasFullOpacityHint(onRowAt: abcOffset), "keep the inferred type dim until the pointer gesture places a caret")
            NSApp.postEvent(try mouse(.leftMouseUp, at: end), atStart: true)
            if end != abcOffset {
                NSApp.postEvent(try mouse(.leftMouseDragged, at: end), atStart: true)
            }
            editor.mouseDown(with: try mouse(.leftMouseDown, at: abcOffset))
            let expected = NSRange(abcOffset..<end)
            try expect(editor.selectedRange() == expected && hasFullOpacityHint(onRowAt: abcOffset),
                       "finish a gesture at source range \(expected) and keep its hint, got \(editor.selectedRange())")
        }

        editor.setSelectedRange(caret(parameterOffset))
        try expect(parameterRect() == shown && editor.inlayHints.activeForCheck == ["first"],
                   "keep the source at its original position and highlight the current parameter")
        editor.setSelectedRange(selection)
        try expect(editor.selectedRange() == selection && hasFullOpacityHint(onRowAt: parameterOffset),
                   "keep the source selection and its signature")
        editor.setSelectedRanges([NSValue(range: NSRange(typeOffset..<selection.upperBound))],
                                 affinity: .downstream, stillSelecting: true)
        try expect(!hasFullOpacityHint(onRowAt: typeOffset) && hasFullOpacityHint(onRowAt: parameterOffset),
                   "show hints at the active end of a live selection")
        editor.setCaretSelections([caret(nested + 2), caret(parameterOffset)], record: false)
        try expect(editor.inlayHints.activeForCheck == ["gender", "first"] && editor.inlayHints.visibleForCheck.filter { $0.opacity == 1 }.count == 3
                   && !hasFullOpacityHint(onRowAt: single), "brighten just the rows of both carets and highlight their arguments")
        editor.setCaretSelections([caret(0)], record: false)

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
        try expect(hidden == shown,
                   "toggle without changing source geometry")
        try expect(editor.inlayHints.isEmpty && toggle.toggleState(in: document) == false && !peer.areInlayHintsEnabled,
                   "hide hints and mirror the same-folder switch")
        peer.setFolder(other)
        try expect(peer.areInlayHintsEnabled && editor.string == source && editor.selectedRange() == preservedSelection
                   && editor.undoManager?.canUndo == false,
                   "isolate the preference and preserve the buffer, selection and Undo")
        toggle.run(in: document)
        try await wait("re-enable hints without restarting zig-analyzer") { hasHint("inferred: u32", at: typeOffset) }
        let originalFrame = document.window.frame
        document.window.setContentSize(NSSize(width: 760, height: 675))
        editor.layoutViewportPreservingScroll()
        guard let bindingRow = editor.laidOutLineBounds(at: binding), let limited = firstFrame(binding) else {
            throw Failure("locate the wide type in the narrower buffer")
        }
        try expect(abs(limited.minX - bindingRow.maxX - 32) < 1 && limited.width < wide[0].width
                   && firstFrame(clickedHint)?.minX == x.minX,
                   "truncate the long label at the edge without moving the adjacent short group")
        document.window.setContentSize(NSSize(width: 460, height: 470))
        editor.setWordWrap(true)
        editor.layoutViewportPreservingScroll()
        let initializerEnd = (source as NSString).range(of: "u32, 4").upperBound
        let wrapped = editor.laidOutLineBounds(at: initializerEnd)
        try expect(firstFrame(clickedHint)?.minX == x.minX
                   && editor.inlayHints.visibleForCheck.allSatisfy { $0.frame.maxX <= editor.visibleRect.maxX },
                   "keep short hints aligned and all visible hints inside the resized editor")
        toggle.run(in: document)
        editor.layoutViewportPreservingScroll()
        try expect(wrapped != nil && wrapped == editor.laidOutLineBounds(at: initializerEnd),
                   "toggling hints leaves soft wraps unchanged")
        toggle.run(in: document)
        try await wait("restore labels after the wrap check") { hasHint("inferred: u32", at: typeOffset) }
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
        editor.setSelectedRange(caret(type.location))
        try expect(hasFullOpacityHint(onRowAt: typeOffset), "draw the type before editing its line")
        editor.setSelectedRange(NSRange(location: type.location, length: 3))
        editor.undoManager?.beginUndoGrouping()
        editor.insertText("i32", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.undoManager?.endUndoGrouping()
        try expect(hasFullOpacityHint(onRowAt: typeOffset) && !hasFullOpacityHint(onRowAt: parameterOffset),
                   "keep the current row visible while editing the initializer")
        try await wait("receive an inlay response for an unsaved edit") { pending }
        hold = false
        try await wait("update the inferred type") { hasHint("inferred: i32", at: typeOffset) }
        try expect(hasFullOpacityHint(onRowAt: typeOffset), "update the type while the caret remains on the line")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try expect(!hasFullOpacityHint(onRowAt: typeOffset), "dim the new hint after leaving the edited line")
        editor.undoManager?.undo()
        try await wait("restore the inferred type with Undo") { editor.string == source && hasHint("inferred: u32", at: typeOffset) }

        hold = true
        pending = false
        features.updateInlayHints(refresh: true)
        try await wait("hold a refresh in flight") { pending }
        toggle.run(in: document)
        hold = false
        try expect(editor.inlayHints.isEmpty && !document.areInlayHintsEnabled, "hide hints while a refresh is pending")
        toggle.run(in: document)
        try await wait("apply the next result after re-enabling hints") { hasHint("inferred: u32", at: typeOffset) }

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
        try expect(document.window.title == title && editor.string == source && hasHint("inferred: u32", at: typeOffset),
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
        try await checkZigSignatureFilters()
        let sample = #"send("),", value); missing(value); next(1);"#
        let quoted = NSRange(location: 5, length: 4)
        let second = (sample as NSString).range(of: "value").location
        let one = (sample as NSString).range(of: "1").location
        let partial = try await InlaySignatures.labels([
            .init(offset: second, label: "data:"), .init(offset: one, label: "size:"),
        ], in: sample, language: .zig, ignoring: [quoted])
        try expect(partial.map(\.label) == ["send(data)", "next(size)"] &&
                   partial[0].parameters.first?.argument.location == second - 1,
                   "skip punctuation in strings and never guess missing parameter names")
    }

    private static func checkZigSignatureFilters() async throws {
        func check(_ source: String, _ names: [String], _ expected: [String], language: SyntaxLanguage = .zig) async throws {
            // Mark each position for which the server supplies a name.
            let pieces = source.components(separatedBy: "|")
            try expect(pieces.count == names.count + 1, "match the server labels in \(source)")
            var offset = 0
            let hints = zip(pieces, names).map { piece, name in
                offset += piece.utf16.count
                return LSPInlayHint(offset: offset, label: name + ":")
            }
            let labels = try await InlaySignatures.labels(hints, in: pieces.joined(), language: language, ignoring: [])
            try expect(labels.map(\.label) == expected, "filter \(source), got \(labels.map(\.label))")
        }
        for builtin in ["@import", "@abs", "@splat", "@sin", "@intCast", "@sizeOf"] {
            try await check("\(builtin)(|x)", ["value"], [])
        }
        try await check("@max(|x, |y)", ["a", "b"], [])
        try await check("@memcpy(|a, |b)", ["dest", "source"], ["@memcpy(dest, source)"])
        try await check("std.mem.eql(|u8, |a, |b)", ["T", "a", "b"], [])
        try await check("custom.mem.eql(|u8, |a, |b)", ["T", "a", "b"], ["eql(T, a, b)"])
        for name in ["AutoHashMap", "std.AutoHashMap", "std.hash_map.AutoHashMapUnmanaged", "std.array_hash_map.Auto"] {
            try await check("\(name)(|u32, |usize)", ["K", "V"], [])
        }
        try await check("std.AutoHashMap(|u32, usize)", ["K"], [])
        try await check("custom.AutoHashMap(|u32, |usize)", ["K", "V"], ["AutoHashMap(K, V)"])
        try await check("AutoHashMap(|a, |b)", ["source", "flags"], ["AutoHashMap(source, flags)"])
        try await check("std.HashMap(|u32, |u8, |C, |80)", ["K", "V", "Context", "max_load_percentage"],
                        ["HashMap(K, V, Context, max_load_percentage)"])
        try await check("std.ArrayList(|u8)", ["T"], [])
        try await check("std.StringHashMap(|std.ArrayList(|u8))", ["V", "T"], [])
        try await check("std.EnumMap(|Color, |u32)", ["E", "V"], [])
        try await check("std.atomic.Value(|bool)", ["T"], [])
        try await check("assert(|n > 0)", ["ok"], [])
        try await check("assert(|42)", ["status"], ["assert(status)"])
        try await check("std.mem.splitScalar(|u8, |s, |sep)", ["T", "buffer", "delimiter"], [])
        try await check("mem.startsWith(|u8, |s, |p)", ["T", "haystack", "needle"], [])
        try await check("std.meta.Child(|Ptr)", ["T"], [])
        try await check("std.math.cast(|u8, |42)", ["T", "x"], [])
        try await check("std.ascii.isDigit(|ch)", ["c"], [])
        try await check("std.fs.path.basename(|p)", ["path"], [])
        try await check("custom.fs.path.basename(|p)", ["path"], ["basename(path)"])
        try await check("std.fmt.allocPrint(|a, |template, |tuple)", ["gpa", "fmt", "args"], [])
        try await check("std.mem.copyForwards(|u8, |a, |b)", ["T", "dest", "source"], ["copyForwards(T, dest, source)"])
        try await check("std.math.atan2(|a, |b)", ["y", "x"], ["atan2(y, x)"])
        try await check("std.mem.window(|u8, |s, |3, |1)", ["T", "buffer", "size", "advance"], ["window(T, buffer, size, advance)"])
        try await check("map.put(|a, |k, |42,)", ["gpa", "key", "value"], [])
        try await check("map.put(|k, |42)", ["key", "value"], [])
        try await check("map.put(|k, extra, |42)", ["key", "value"], ["put(key, value)"])
        try await check("other.put(|a, |42)", ["path", "mode"], ["put(path, mode)"])
        try await check("list.append(|a, |std.fmt.parseInt(|u32, |s, |10))", ["gpa", "item", "T", "buf", "base"],
                        ["parseInt(T, buf, base)"])
        try await check("std.AutoHashMap(|u32, |usize)", ["K", "V"], ["AutoHashMap(K, V)"], language: .swift)
        try await check("std.mem.Allocator.alloc(|a, |u8, |4)", ["self", "T", "n"], [])
        try await check("a.alloc(|u8, |4)", ["T", "n"], [])
        try await check("other.alloc(|x, |4)", ["flags", "index"], ["alloc(flags, index)"])
        try await check("f(|solve1, |try input(),)", ["solve", "input"], [])
        try await check("f(|self.allocator, |try input())", ["gpa", "input"], [])
        try await check("f(|self.allocator, |10)", ["gpa", "size"], ["f(gpa, size)"])
        try await check("f(|solve1, unknown)", ["solve"], ["f(solve)"])
        try await check("f(|solve1 + other)", ["solve"], ["f(solve)"])
        try await check(#"f(|"solve1")"#, ["solve"], ["f(solve)"])
        try await check("fmt.parseInt(|T, |buf, |10)", ["T", "buf", "base"], ["parseInt(T, buf, base)"])
        try await check("@abs(|h(|3))", ["value", "gender"], ["h(gender)"])
        try await check("h(|@abs(|x))", ["gender", "value"], ["h(gender)"])
        try await check("f(|solve1, |input)", ["solve", "input"], ["f(solve, input)"], language: .swift)
    }

    private static func checkZigInlayLabels() throws {
        let source = LSPTextIndex("self.allocator, 0\nsolve1, 0\nsolve1 + other, 0\n\"solve1\", 0\n")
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
