import AppKit
import SwiftTerm

@MainActor
enum RunCodeLensCheck {
    private struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { "Run CodeLens check: \(detail)" }
    }

    static func runOdin(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void) async throws {
        let scopes = """
        package sample
        @(note = test)
        normal :: proc() { main :: proc() {} }
        when ODIN_OS == .Darwin {
            @(test)
            selected :: proc(t: ^testing.T) {}
        } else {
            main :: proc() {}
        }
        """
        let declarations = SyntaxEngine.Tree(source: scopes, language: .odin, previous: nil)?.runDeclarations()
        try expect(declarations?.map(\.label) == ["Run test “selected”", "Run main"],
                   "read package conditions and skip local procedures and attribute values")
        let files = FileManager.default
        let root = FileBuffer.canonicalURL(files.temporaryDirectory.appending(path: "Odin runs \(UUID())"))
        let folder = root.appending(path: "demo")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? files.removeItem(at: root)
        }
        let file = folder.appending(path: "main.odin")
        let plain = root.appending(path: "notes.txt")
        let existing = folder.appending(path: "demo")
        let library = root.appending(path: "shared library/numbers")
        try files.createDirectory(at: library, withIntermediateDirectories: true)
        try "package numbers\nanswer :: 42\n".write(to: library.appending(path: "numbers.odin"), atomically: true, encoding: .utf8)
        let settings = #"{"collections":[{"name":"fixtures","path":"shared library"}],"checker_args":"-target:freestanding_arm32"}"#
        try settings.write(to: root.appending(path: "ols.json"), atomically: true, encoding: .utf8)
        try "Existing build".write(to: existing, atomically: true, encoding: .utf8)
        try "Plain text".write(to: plain, atomically: true, encoding: .utf8)
        try "package sample\nimport \"fixtures:numbers\"\nanswer :: numbers.answer\n"
            .write(to: folder.appending(path: "helper.odin"), atomically: true, encoding: .utf8)
        let fixture = #"""
        package sample

        import "core:fmt"
        import "core:testing"

        @(test)
        my_test :: proc(t: ^testing.T) {
            fmt.println("SELECTED", answer)
            testing.expect(t, answer == 41)
        }

        @test
        my_test_more :: proc(t: ^testing.T) {
            fmt.println("NEIGHBOR")
            testing.expect(t, false)
        }

        main :: proc() {
            fmt.println("PROGRAM", answer)
        }

        // @(test) fake :: proc() {}
        text :: "main :: proc() {}"
        ordinary :: proc() {}
        """# + "\n"
        try fixture.write(to: file, atomically: true, encoding: .utf8)
        app.workspaceLanguageServers.setStopped(true, for: .odin, in: root)
        document.setFolder(root)
        try expect(try await app.openFile(file, in: document) === document, "open the Odin package")
        let editor = document.editor
        let window = document.window
        window.setContentSize(NSSize(width: 800, height: 610))
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        func mainButton() -> NSButton? { buttons(in: editor).first { $0.title == "Run main" } }
        func positioned() -> Bool {
            let main = (editor.string as NSString).range(of: "main :: proc")
            guard let button = mainButton(), let row = editor.laidOutLineBounds(at: main.location) else { return false }
            return abs(button.frame.minY - row.minY) < 0.5 && button.frame.minX > row.maxX &&
                isPositioned("my_test", keyword: "@(test)", in: editor) &&
                isPositioned("my_test_more", keyword: "@test", in: editor) && buttons(in: editor).count == 3
        }
        try await wait("place Run test beside each test attribute and Run main beside main with OLS stopped", until: positioned)
        try capture(window)
        if document.isHighlightingEnabled(.treeSitter) { document.toggleHighlighting(.treeSitter) }
        editor.insertText("// 🧪\n", replacementRange: NSRange(location: 0, length: 0))
        try await wait("track Odin actions after a UTF-16 edit without highlighting", until: positioned)
        let main = (editor.string as NSString).range(of: "main :: proc")
        try expect(editor.testCodeLens?.menuItems(at: main.location).map(\.title) == ["Run main"],
                   "offer Run main on the declaration row")
        let attribute = (editor.string as NSString).range(of: "@(test)").location
        let stale = try require(editor.testCodeLens?.menuItems(at: attribute).first, "offer Run test on the attribute row")
        editor.insertText("// ", replacementRange: NSRange(location: attribute, length: 0))
        try await wait("remove the button when the test annotation is commented out") { button("my_test", in: editor) == nil }
        let action = try require(stale.action, "find the original test action")
        _ = NSApp.sendAction(action, to: stale.target, from: stale)
        editor.undoManager?.undo()
        try await wait("restore the test button after undo", until: positioned)
        editor.insertText("42", replacementRange: (editor.string as NSString).range(of: "41"))
        document.focusContent()
        try require(button("my_test", in: editor), "find the selected test").performClick(nil)
        try await waitForOutput("save and run just the chosen Odin test", in: window) { text in
            text.contains("odin test .") && text.contains("-tests:sample.my_test") && text.contains("SELECTED 42")
                && text.contains("-collection:fixtures=") && !text.contains("-target:freestanding_arm32")
                && text.contains("Odin exited with status 0.")
        }
        try expect(try String(contentsOf: file, encoding: .utf8) == editor.string && window.firstResponder === editor &&
                   !output(in: window).contains("NEIGHBOR") && !output(in: window).contains("PROGRAM"),
                   "save the edit, exclude the neighbor and main, and preserve editor focus")
        let rerun = try require(PanelSessionCheck.find("Edit.Tests.Rerun", in: window.contentView) as? NSButton, "find rerun")
        try expect(rerun.isEnabled && rerun.toolTip == "Rerun Last Test", "offer a test rerun")
        try require(button("my_test_more", in: editor), "find the failing neighbor").performClick(nil)
        try await waitForOutput("show the failing neighbor and its exit status", in: window) {
            $0.contains("NEIGHBOR") && $0.contains("Odin exited with status 1.")
        }
        editor.insertText("SAVED_PROGRAM", replacementRange: (editor.string as NSString).range(of: "PROGRAM"))
        try require(mainButton(), "find Run main").performClick(nil)
        try await waitForOutput("run main with the sibling source in the same Tests frame", in: window) {
            $0.contains("odin run .") && $0.contains("SAVED_PROGRAM 42") && $0.components(separatedBy: "Odin exited with status 0.").count == 3
        }
        try expect(try String(contentsOf: existing, encoding: .utf8) == "Existing build" && rerun.toolTip == "Rerun Main",
                   "preserve the existing package executable and offer to rerun main")
        let title = window.title
        let (held, release) = AsyncStream<Void>.makeStream()
        var waiting = false
        document.beforeInstallFileForCheck = { _ in
            waiting = true
            for await _ in held { break }
        }
        let opening = Task { try await app.openFile(plain, in: document) }
        defer {
            document.beforeInstallFileForCheck = nil
            release.finish()
            opening.cancel()
        }
        try await wait("hold the file switch") { waiting }
        try expect(window.title == title && mainButton() != nil && editor.string.contains("SAVED_PROGRAM"), "keep outgoing Odin actions")
        release.finish()
        try expect(try await opening.value === document && window.title.hasSuffix("notes.txt") && buttons(in: editor).isEmpty,
                   "remove the actions with the outgoing source")
        rerun.performClick(nil)
        try await waitForOutput("rerun main from disk without switching documents", in: window) {
            $0.components(separatedBy: "SAVED_PROGRAM 42").count == 3 && $0.components(separatedBy: "Odin exited with status 0.").count == 4
        }
        try expect(document.fileURL == plain && editor.string == "Plain text", "leave the current document open")

        document.beforeInstallFileForCheck = nil
        let game = root.appending(path: "game")
        try files.createDirectory(at: game, withIntermediateDirectories: true)
        let script = game.appending(path: "build.odin")
        let scriptSource = """
        #!/usr/bin/env -S odin run -file
        package build
        main :: proc() {}
        """
        try scriptSource.write(to: script, atomically: true, encoding: .utf8)
        try "source asset".write(to: game.appending(path: "message.txt"), atomically: true, encoding: .utf8)
        try """
        package game
        import "fixtures:numbers"
        answer :: numbers.answer
        message :: #load("message.txt", string)
        """.write(to: game.appending(path: "helper.odin"), atomically: true, encoding: .utf8)
        let gameFile = game.appending(path: "game.odin")
        try """
        package game
        import "core:fmt"
        import "core:testing"
        @(test)
        game_test :: proc(t: ^testing.T) {
            fmt.println("GAME", answer, message)
            testing.expect(t, answer == 42 && message == "source asset")
        }
        """.write(to: gameFile, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(gameFile, in: document) === document, "open the game package")
        try await wait("offer Run test beside the game test") { button("game_test", in: editor) != nil }
        try require(button("game_test", in: editor), "find the game test").performClick(nil)
        try await waitForOutput("run the game test with the helper, collection and asset, excluding the build script", in: window) {
            $0.contains("odin test .") && $0.contains("-overlay:") && $0.contains("-tests:game.game_test")
                && $0.contains("GAME 42 source asset")
                && $0.components(separatedBy: "Odin exited with status 0.").count == 5
        }
        try expect(try String(contentsOf: script, encoding: .utf8) == scriptSource, "keep the build script on disk")
    }

    static func runZig(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void) async throws {
        let files = FileManager.default
        let root = FileBuffer.canonicalURL(files.temporaryDirectory.appending(path: "Zig tests \(UUID())"))
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            document.window.close()
            try? files.removeItem(at: root)
        }
        try checkCachePruning(under: root)
        let zig = root.appending(path: "Selected tests.zig")
        let plain = root.appending(path: "Plain.txt")
        try "Plain text\n".write(to: plain, atomically: true, encoding: .utf8)
        let fixture = #"""
        const std = @import("std");
        // test "comment" {}
        const text = "test \"literal\" {}";
        test
            "exact"
        {
            try std.testing.expect(false);
        }
        test "exactExtra" { return error.NeighborRan; }
        test { return error.UnnamedRan; }
        """# + "\n"
        try fixture.write(to: zig, atomically: true, encoding: .utf8)
        document.setFolder(root)
        try expect(try await app.openFile(zig, in: document) === document, "open the Zig buffer")
        document.languageFeatures.perform(.stop)
        if document.isHighlightingEnabled(.treeSitter) { document.toggleHighlighting(.treeSitter) }
        document.window.layoutIfNeeded()
        let editor = document.editor
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await wait("discover three actual tests with syntax highlighting out of use") { buttons(in: editor).count == 3 }
        try expect(isPositioned("exact", keyword: "\ntest\n", in: editor), "anchor to the keyword above the name and brace")
        try expect(isPositioned("exactExtra", keyword: "\ntest \"exactExtra\"", in: editor), "place the button after the code")
        try capture(document.window)
        let testsFrame = try configureTestsFrame(in: document)
        document.window.layoutIfNeeded()
        let rerun = try require(PanelSessionCheck.find("Edit.Tests.Rerun", in: testsFrame.header) as? NSButton,
                                "find the rerun button in the Tests header")
        try expect(!rerun.isHidden && !rerun.isEnabled, "show an unavailable rerun action on a fresh frame")

        let incomplete = "test \"partial\" {\n"
        let end = (editor.string as NSString).length
        editor.insertText(incomplete, replacementRange: NSRange(location: end, length: 0))
        try await wait("keep discovery while the final test body is still open") { button("partial", in: editor) != nil }
        editor.insertText("", replacementRange: NSRange(location: end, length: incomplete.utf16.count))
        try await wait("clear the removed test action") { buttons(in: editor).count == 3 }

        editor.insertText("// 🧪 a new first line\n", replacementRange: NSRange(location: 0, length: 0))
        try await wait("move the button after the UTF-16 edit above it") {
            isPositioned("exact", keyword: "\ntest\n", in: editor)
        }
        let failing = (editor.string as NSString).range(of: "false")
        editor.insertText("true", replacementRange: failing)
        try expect(isPositioned("exact", keyword: "\ntest\n", in: editor), "retain the button while the body changes")
        try expect(try String(contentsOf: zig, encoding: .utf8).contains("false"), "keep the edit pending before Run test")
        editor.setWordWrap(true)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await wait("keep the button on the first row with word wrap enabled") {
            isPositioned("exact", keyword: "\ntest\n", in: editor)
        }
        let run = try require(button("exact", in: editor), "find the Run test button")
        let point = NSPoint(x: run.frame.midX, y: run.frame.midY)
        try expect(editor.hitTest(editor.convert(point, to: editor.superview)) === run, "hit the same-row button")
        document.focusContent()
        run.performClick(nil)
        try await waitForOutput("save the file and run only the selected declaration", in: document.window) { text in
            text.contains("Selected tests.test.exact") && text.contains("Passed") && text.contains("status 0") &&
                text.contains("$ cd ") && text.contains("zig test ")
        }
        try expect(try String(contentsOf: zig, encoding: .utf8) == editor.string, "write the live buffer before testing")
        try expect(!output(in: document.window).contains("NeighborRan") && !output(in: document.window).contains("UnnamedRan"),
                   "leave similarly named and unnamed siblings unexecuted")
        try expect(document.window.firstResponder === editor, "keep keyboard focus in the editor")
        try expect(testsFrame.window === document.window && testsFrame.panel?.snapshot().spaces.count == 2 &&
                   !document.isPanelVisible(.right), "reuse the configured Tests frame in the visible split")
        try checkRestoredFrame(testsFrame, in: document, app: app)

        let edited = (editor.string as NSString).range(of: "true")
        editor.insertText("2 + 2 == 4", replacementRange: edited)
        try expect(rerun.isEnabled, "offer rerun after the first test exits")
        rerun.performClick(nil)
        try await waitForOutput("rerun the exact test in the same frame", in: document.window) { text in
            text.components(separatedBy: "Zig exited with status 0.").count == 3
        }
        try expect(try String(contentsOf: zig, encoding: .utf8) == editor.string,
                   "save the active test file before rerunning")
        try expect(!output(in: document.window).contains("NeighborRan") && rerun.isEnabled,
                   "keep the same test selection and make it available again after exit")

        try require(button("exactExtra", in: editor), "find the neighboring test").performClick(nil)
        try await waitForOutput("run again in the same terminal and retain the failure", in: document.window) { text in
            return text.contains("NeighborRan") && text.contains("status 1") && text.contains("Passed")
        }
        try require(button("Unnamed test", in: editor), "find the unnamed block").performClick(nil)
        try await waitForOutput("select the unnamed block by its compiler identity", in: document.window) { text in
            text.contains("Selected tests.test_0") && text.contains("UnnamedRan") &&
                text.components(separatedBy: "Zig exited with status 1.").count == 3
        }

        let renamed = root.appending(path: "Renamed tests.zig")
        try expect(await document.save(asNew: true, to: renamed), "save under a new Zig filename")
        try await wait("discover actions for the new filename") { button("exact", in: editor) != nil }
        try require(button("exact", in: editor), "find the test after Save As").performClick(nil)
        try await waitForOutput("use the new file and its compiler name", in: document.window) { text in
            text.contains("Renamed tests.test.exact") &&
                text.components(separatedBy: "Zig exited with status 0.").count == 4
        }

        let title = document.window.title
        let (heldOpen, finishOpen) = AsyncStream<Void>.makeStream()
        var pending = false
        document.beforeInstallFileForCheck = { incoming in
            guard incoming.url == plain else { return }
            pending = true
            for await _ in heldOpen { break }
        }
        let opening = Task { try await app.openFile(plain, in: document) }
        defer {
            document.beforeInstallFileForCheck = nil
            finishOpen.finish()
            opening.cancel()
        }
        try await wait("hold the incoming plain-text file") { pending }
        try expect(document.window.title == title && button("exact", in: editor) != nil,
                   "keep the test action with the outgoing text and title while opening")
        finishOpen.finish()
        try expect(try await opening.value === document, "open the plain-text file")
        try expect(document.window.title.hasSuffix("Plain.txt") && buttons(in: editor).isEmpty,
                   "clear the action on the first presentation of the new file")
        rerun.performClick(nil)
        try await waitForOutput("rerun the last test after switching to a different file", in: document.window) { text in
            text.components(separatedBy: "\nRenamed tests.test.exact\n").count == 3 &&
                text.components(separatedBy: "Zig exited with status 0.").count == 5
        }
        try expect(document.window.title.hasSuffix("Plain.txt") && testsFrame.window === document.window,
                   "keep the current document and the original Tests frame during rerun")

        try await checkDeclarationTests(in: app, document: document, under: root)
        try await checkProject(in: app, document: document, under: root)
    }

    private static func checkDeclarationTests(in app: Edit, document: DocumentWindow, under root: URL) async throws {
        let file = root.appending(path: "Declaration tests.zig")
        try """
        const std = @import("std");
        pub fn qwe() bool { return false; }
        test qwe { try std.testing.expect(qwe()); }
        test answer {}
        const answer = 42;
        fn textOnly() void {}
        test "textOnly" { return error.OtherTestRan; }
        fn sameRow() void {} test sameRow {}

        """.write(to: file, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(file, in: document) === document, "open the declaration tests")
        let editor = document.editor
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await wait("show both actions for declaration tests and one for a shared row") {
            buttons(in: editor).count == 6
        }
        try expect(isPositioned("qwe", keyword: "fn qwe", in: editor) &&
                   isPositioned("qwe", keyword: "test qwe", in: editor) &&
                   isPositioned("answer", keyword: "const answer", in: editor) &&
                   !isPositioned("textOnly", keyword: "fn textOnly", in: editor),
                   "match top-level declarations in either order and leave string-named tests on their own rows")
        let answer = (editor.string as NSString).range(of: "test answer")
        editor.insertText("test \"answer\"", replacementRange: answer)
        try await wait("remove the definition action when the test name becomes a string") {
            buttons(in: editor).count == 5 && !isPositioned("answer", keyword: "const answer", in: editor)
        }

        editor.insertText("// 🧪 Shift both actions\n", replacementRange: NSRange(location: 0, length: 0))
        try await wait("move both actions after an edit") {
            isPositioned("qwe", keyword: "fn qwe", in: editor) && isPositioned("qwe", keyword: "test qwe", in: editor)
        }
        let definition = (editor.string as NSString).range(of: "fn qwe").location
        try expect(editor.testCodeLens?.menuItems(at: definition).map(\.title) == ["Run test"],
                   "make the test available from the definition row's context menu")
        let previousButton = try require(positionedButton("qwe", keyword: "fn qwe", in: editor),
                                         "find the definition's Run test button before editing")
        let previousX = previousButton.frame.minX
        let failing = (editor.string as NSString).range(of: "false")
        editor.insertText("true", replacementRange: failing)
        try await wait("place the definition action after the edited code") {
            guard let button = positionedButton("qwe", keyword: "fn qwe", in: editor) else { return false }
            return button.frame.minX < previousX
        }
        try require(positionedButton("qwe", keyword: "fn qwe", in: editor),
                    "find the updated definition action").performClick(nil)
        try await waitForOutput("run the declaration test from the definition", in: document.window) { text in
            guard let selected = text.range(of: "Declaration tests.decltest.qwe\nPassed") else { return false }
            return text[selected.upperBound...].contains("Zig exited with status 0.")
        }
        try expect(try String(contentsOf: file, encoding: .utf8) == editor.string &&
                   !output(in: document.window).contains("OtherTestRan"),
                   "save latest edits and run only the linked test")
    }

    private static func configureTestsFrame(in document: DocumentWindow) throws -> PanelFrameView {
        document.togglePanel(.below)
        try PanelSessionCheck.fill(.tests, in: document)
        let panel = try require(PanelFrameView.containing(document.window.firstResponder)?.panel, "find the bottom panel")
        try PanelSessionCheck.createSpace(in: panel.view)
        try PanelSessionCheck.fill(.terminal, in: document)
        try PanelSessionCheck.frameAction("Split Right", in: panel.view)
        try PanelSessionCheck.fill(.tests, in: document)
        let frame = try require(PanelFrameView.containing(document.window.firstResponder), "choose Tests beside the shell")
        try expect(frame.kind == .tests, "identify Tests separately from the shell")
        // The most recently focused panel also has a Tests frame, but is now hidden.
        document.togglePanel(.right)
        try PanelSessionCheck.fill(.tests, in: document)
        document.togglePanel(.right)
        return frame
    }

    private static func checkRestoredFrame(_ original: PanelFrameView, in document: DocumentWindow, app: Edit) throws {
        let saved = try require(document.sessionDocument().terminal, "save the configured Tests frame")
        let restored = app.makeDocument()
        defer { restored.window.close() }
        restored.restoreTerminal(saved)
        restored.window.layoutIfNeeded()
        let terminal = try require(testsTerminal(in: restored.window.contentView), "restore a Tests frame in the visible split")
        try expect(PanelFrameView.containing(terminal)?.id == original.id && !terminal.process.running &&
                   output(in: restored.window).contains("Zig exited with status 0."),
                   "restore test output in its original frame after the process has finished")
    }

    private static func checkProject(in app: Edit, document: DocumentWindow, under root: URL) async throws {
        let project = root.appending(path: "Project with modules", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let projectCache = project.appending(path: ".zig-cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: projectCache, withIntermediateDirectories: false)
        try Data().write(to: projectCache.appending(path: "existing"))
        try """
        const std = @import("std");
        pub fn build(b: *std.Build) void {
            const library = b.createModule(.{ .root_source_file = b.path("value.zig"), .target = b.graph.host });
            const tests = b.addTest(.{ .root_module = b.createModule(.{
                .root_source_file = b.path("project.t.zig"),
                .target = b.graph.host,
                .imports = &.{.{ .name = "value", .module = library }},
            }) });
            b.step("test", "Run tests").dependOn(&b.addRunArtifact(tests).step);
        }
        """.write(to: project.appending(path: "build.zig"), atomically: true, encoding: .utf8)
        try "pub const answer = 42;\n".write(to: project.appending(path: "value.zig"), atomically: true, encoding: .utf8)
        let file = project.appending(path: "project.t.zig")
        try """
        const std = @import("std");
        const value = @import("value");
        test "project import" {
            try std.testing.expectEqual(42, value.answer);
        }
        test "project import neighbor" { return error.WholeSuiteRan; }
        pub const Vector = struct {
            fn projectedOnto() u32 { return value.answer; }
            test projectedOnto {
                try std.testing.expectEqual(42, projectedOnto());
            }
        };
        """.write(to: file, atomically: true, encoding: .utf8)
        try await runProjectCase(project: project, file: file, name: "project import", in: app, document: document)
        try expect(!output(in: document.window).contains("WholeSuiteRan"), "leave the project test's neighbor unexecuted")
        try await wait("show both Run test actions inside Vector") {
            isPositioned("projectedOnto", keyword: "fn projectedOnto", in: document.editor) &&
                isPositioned("projectedOnto", keyword: "test projectedOnto", in: document.editor)
        }
        let nested = try await runProjectTest(named: "projectedOnto", in: document)
        try expect(nested.contains("project.t.Vector.decltest.projectedOnto\nPassed") &&
                   nested.contains("Zig exited with status 0.") && compileLine(in: nested)?.contains("cached") == true,
                   "run the nested declaration test from the same cached project binary\n\(nested)")

        let makers = makerBinaries()
        try expect(!makers.isEmpty, "find Zig's cached Maker binary")
        let added = #"test "\u{2603} added" { return error.AddedTestRan; }"#
        document.editor.insertText("\n\(added)\n", replacementRange: NSRange(location: document.editor.string.utf16.count, length: 0))
        let afterEdit = try await runProjectTest(named: "project import", in: document)
        let start = ContinuousClock.now
        let switched = try await runProjectTest(named: #"\u{2603} added"#, in: document)
        let returned = try await runProjectTest(named: "project import", in: document)
        let elapsed = start.duration(to: .now)
        try expect(compileLine(in: afterEdit)?.contains("cached") == false &&
                   afterEdit.contains("Passed") && !afterEdit.contains("AddedTestRan"),
                   "build the changed source and run only the original test\n\(afterEdit)")
        try expect(compileLine(in: switched)?.contains("cached") == true &&
                   switched.contains(".test.☃ added") && switched.contains("AddedTestRan") &&
                   switched.contains("Zig exited with status 1."),
                   "run the new escaped test from the cached binary\n\(switched)")
        try expect(compileLine(in: returned)?.contains("cached") == true && returned.contains("Passed") &&
                   returned.contains("Zig exited with status 0.") && !returned.contains("AddedTestRan"),
                   "return to the original test using the same cached binary\n\(returned)")
        print("Zig CodeLens switch and return in \(elapsed): \(compileLine(in: switched) ?? "missing compile summary") → \(compileLine(in: returned) ?? "missing compile summary")")

        let loose = project.appending(path: "Loose test.zig")
        try """
        test "loose" { return error.RootTestRan; }
        pub const Outer = struct {
            pub const @"Inner scope" = struct {
                test "loose" {}
            };
        };
        """.write(to: loose, atomically: true, encoding: .utf8)
        try expect(try await app.openFile(loose, in: document) === document, "open a Zig file outside the project's test artifacts")
        let fallback = try await runProjectTest(named: "loose", keyword: "test \"loose\" {}", in: document)
        try expect(fallback.contains("Loose test.Outer.Inner scope.test.loose\nPassed") &&
                   !fallback.contains("RootTestRan") && fallback.contains("Zig exited with status 0."),
                   "pass the selection to a loose file inside a project\n\(fallback)")
        try expect(makerBinaries() == makers, "use one Maker across selections and source files")
        try expect(try await app.openFile(file, in: document) === document, "return to the test artifact")

        try "pub const answer = 43;\n".write(to: project.appending(path: "value.zig"), atomically: true, encoding: .utf8)
        let rebuilt = try await runProjectTest(named: "project import", in: document)
        try expect(rebuilt.contains("expected 42, found 43") && rebuilt.contains("Zig exited with status 1.") &&
                   compileLine(in: rebuilt)?.contains("cached") == false,
                   "rebuild after an imported module changes\nTerminal output:\n\(rebuilt)")
        try expect(try FileManager.default.contentsOfDirectory(atPath: projectCache.path) == ["existing"],
                   "store the CodeLens build artifacts in Edit's cache")
        try await checkWorkspacePanelLayout(in: app, document: document, folder: project, file: file)

        let environment = ProcessInfo.processInfo.environment
        if let fixture = environment["EDIT_ZIG_TEST_PROJECT_FILE"], let name = environment["EDIT_ZIG_TEST_PROJECT_CASE"] {
            let file = FileBuffer.canonicalURL(URL(filePath: fixture))
            let parent = file.deletingLastPathComponent()
            let root = LanguageServer.zls.projectRoot(in: parent, activeFile: file, previousRoot: nil, searchesParents: true) ?? parent
            try await runProjectCase(project: root, file: file, name: name, in: app, document: document)
        }
    }

    private static func checkWorkspacePanelLayout(in app: Edit, document: DocumentWindow, folder: URL, file: URL) async throws {
        let previous = document.sessionDocument()
        let outputFrame = try require(PanelFrameView.containing(testsTerminal(in: document.window.contentView)),
                                      "find the test output frame")
        let bottom = try require(outputFrame.panel, "find the starting bottom panel")
        try expect(bottom.dock == .below, "start a fresh project's Tests below the editor")

        document.togglePanel(.right)
        let destination = try require(PanelFrameView.containing(document.window.firstResponder), "focus the right panel chooser")
        document.window.layoutIfNeeded()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let drag = CheckDraggingInfo(source: outputFrame.header, location: destination.convert(
            NSPoint(x: destination.bounds.midX, y: destination.bounds.midY), to: nil), pasteboard: pasteboard)
        try expect(bottom.beginFrameDrag(outputFrame) && destination.performDragOperation(drag),
                   "drag the Tests frame from the bottom into the right panel")
        document.togglePanel(.below)
        try await wait("save the changed workspace layout while the original window is still open") {
            guard let saved = app.workspacePanelLayouts.read(for: folder) else { return false }
            return saved.state.panel.dock == .right && saved.state.isVisible && saved.state.otherPanel?.isVisible == false
        }

        var legacy = previous
        legacy.panelLayoutWindowID = nil
        legacy.panelLayoutRevision = nil
        let session = SessionStore(url: folder.deletingLastPathComponent().appending(path: "stale-session.json"))
        for record in [previous, legacy] {
            try session.write(.init(documents: [record], activeIndex: 0, lastWindow: nil))
            let old = try require(session.read(), "read the session saved before the panel move")
            let restored = app.makeDocument()
            defer { restored.window.close() }
            await app.restore(old, reusing: restored)
            let right = try PanelSessionCheck.panelView(.right, in: restored.window)
            let priorOutput = try require(testsTerminal(in: right), "restore Tests on the right from an older session")
            try expect(!restored.isPanelVisible(.below) && PanelFrameView.containing(priorOutput)?.id == outputFrame.id &&
                       output(in: restored.window).contains("expected 42, found 43"),
                       "apply the saved right-hand layout while preserving the older session's transcript")
        }

        document.closeWorkspace()
        try await wait("close the original workspace") { document.folderURL == nil }
        await app.recentFiles.recordWorktree(folder, opening: file)
        let reopened = app.makeDocument()
        defer { reopened.window.close() }
        let plain = folder.deletingLastPathComponent().appending(path: "Plain.txt")
        _ = try await app.openFile(plain, in: reopened)
        let outgoingTitle = reopened.window.title
        let (hold, release) = AsyncStream<Void>.makeStream()
        var isPending = false
        reopened.beforeInstallFileForCheck = { incoming in
            guard incoming.url == file else { return }
            isPending = true
            for await _ in hold { break }
        }
        let opening = Task { try await app.openFile(folder, in: reopened) }
        defer {
            release.finish()
            opening.cancel()
            reopened.beforeInstallFileForCheck = nil
        }
        try await wait("hold the remembered file before reopening the workspace") { isPending }
        try expect(reopened.fileURL == plain && reopened.window.title == outgoingTitle && !reopened.isPanelVisible(.right),
                   "keep the outgoing file, title and panel layout while the workspace is pending")
        release.finish()
        try expect(try await opening.value === reopened, "reopen the folder in a new window")
        let reopenedRight = try PanelSessionCheck.panelView(.right, in: reopened.window)
        try expect(reopened.fileURL == file && reopened.window.title.hasSuffix(file.lastPathComponent) &&
                   !reopened.isPanelVisible(.below) &&
                   !output(in: reopened.window).contains("Zig exited with status"),
                   "reopen the workspace with its right-hand Tests frame and a fresh transcript")
        let result = try await runProjectTest(named: "project import", in: reopened)
        try expect(result.contains("expected 42, found 43") && testsTerminal(in: reopenedRight) != nil &&
                   !reopened.isPanelVisible(.below), "route a fresh test run to the restored right-hand frame")
    }

    private static func runProjectCase(project: URL, file: URL, name: String, in app: Edit, document: DocumentWindow) async throws {
        // Keep language server build work from warming the cache before the first test.
        for server: LanguageServer in [.zls, .zigAnalyzer] { app.workspaceLanguageServers.setStopped(true, for: server, in: project) }
        document.setFolder(project)
        try expect(try await app.openFile(file, in: document) === document, "open the module-dependent test file")
        let first = try await runProjectTest(named: name, in: document)
        let second = try await runProjectTest(named: name, in: document)
        for text in [first, second] {
            try expect(text.contains("zig build ") && text.contains(".test.\(name)") && text.contains("Passed") &&
                       text.contains("Zig exited with status 0."),
                       "run the selected test with the Zig build configuration\nTerminal output:\n\(text)")
        }
        let commands = { (text: String) in text.split(separator: "\n").filter { $0.hasPrefix("$ ") } }
        try expect(commands(first) == commands(second), "keep the terminal command and generated paths stable")
        let initialCompile = try require(compileLine(in: first), "observe the initial compilation in Zig's summary")
        let cachedCompile = try require(compileLine(in: second), "observe the cached compilation in Zig's summary")
        try expect(!initialCompile.contains("cached") && cachedCompile.contains("cached"),
                   "execute the test again using a cached binary\nFirst: \(initialCompile)\nSecond: \(cachedCompile)")
        print("Zig CodeLens \(file.lastPathComponent), \(name): \(initialCompile.trimmingCharacters(in: .whitespaces)) → \(cachedCompile.trimmingCharacters(in: .whitespaces))")
    }

    private static func compileLine(in output: String) -> Substring? {
        output.split(separator: "\n").first { $0.contains("compile test ") }
    }

    private static func makerBinaries() -> Set<URL> {
        let root = ZigTestCache.location(isolated: true)
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var binaries: Set<URL> = []
        for case let entry as URL in entries where entry.lastPathComponent == "maker" {
            binaries.insert(entry)
        }
        return binaries
    }

    private static func runProjectTest(named name: String, keyword: String? = nil, in document: DocumentWindow) async throws -> String {
        let completion = "Zig exited with status "
        let previous = output(in: document.window).components(separatedBy: completion).count
        let editor = document.editor
        func action() -> NSButton? {
            if let keyword { return positionedButton(name, keyword: keyword, in: editor) }
            return button(name, in: editor)
        }
        if action() == nil {
            let range = (editor.string as NSString).range(of: keyword ?? "\"\(name)\"")
            if range.location != NSNotFound { editor.scrollRangeToVisible(range) }
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        try await wait("discover \(name) in \(document.window.title)") { action() != nil }
        try require(action(), "find the project test button").performClick(nil)
        try await waitForOutput("finish the project test", in: document.window, seconds: 120) { text in
            let parts = text.components(separatedBy: completion)
            return parts.count == previous + 1 && parts.last?.contains(".") == true
        }
        let text = output(in: document.window)
        let parts = text.components(separatedBy: completion)
        return parts[parts.count - 2] + completion + parts[parts.count - 1]
    }

    private static func checkCachePruning(under root: URL) throws {
        let files = FileManager.default
        let cacheRoot = root.appending(path: "Cache cleanup", directoryHint: .isDirectory)
        let (active, _) = try ZigTestCache.prepare(in: cacheRoot, project: root, executable: URL(filePath: "/usr/bin/true"),
                                                   inputs: ["test"]) { _, _ in [] }
        func mark(_ directory: URL, age: TimeInterval) throws {
            let marker = directory.appending(path: "last-use")
            if !files.fileExists(atPath: marker.path) { try Data().write(to: marker) }
            try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: marker.path)
        }
        func group(named digit: Character, age: TimeInterval) throws -> URL {
            let group = cacheRoot.appending(path: String(repeating: digit, count: 64))
            try files.createDirectory(at: group, withIntermediateDirectories: false)
            try mark(group, age: age)
            try Data(repeating: 1, count: 4_096).write(to: group.appending(path: "artifact"))
            return group
        }
        let expired = try group(named: "a", age: 30 * 24 * 60 * 60)
        let older = try group(named: "b", age: 240)
        let recent = try group(named: "c", age: 60)
        try mark(active.directory, age: 30 * 24 * 60 * 60)
        try ZigTestCache.prune(in: cacheRoot, maximumGroups: 2)
        try expect(!files.fileExists(atPath: expired.path) && !files.fileExists(atPath: older.path),
                   "expire old groups and remove the least recently used group at the count limit")
        try expect(files.fileExists(atPath: recent.path), "retain a recently used cache group")
        try ZigTestCache.prune(in: cacheRoot, maximumBytes: 0)
        try expect(!files.fileExists(atPath: recent.path), "remove an inactive cache group at the disk budget")
        try expect(files.fileExists(atPath: active.directory.path), "keep an active cache group through both sweeps")
        withExtendedLifetime(active) {}
    }

    private static func buttons(in editor: EditorTextView) -> [NSButton] {
        editor.subviews.compactMap { $0 as? NSButton }.filter { $0.identifier?.rawValue == "Edit.TestCodeLens.Run" }
    }

    private static func button(_ name: String, in editor: EditorTextView) -> NSButton? {
        buttons(in: editor).first { $0.toolTip == "Run test “\(name)”" }
    }

    private static func isPositioned(_ name: String, keyword: String, in editor: EditorTextView) -> Bool {
        positionedButton(name, keyword: keyword, in: editor) != nil
    }

    private static func positionedButton(_ name: String, keyword: String, in editor: EditorTextView) -> NSButton? {
        let start = (editor.string as NSString).range(of: keyword).location
        guard start != NSNotFound, let row = editor.laidOutLineBounds(at: start + 1) else { return nil }
        return buttons(in: editor).first { button in
            button.toolTip == "Run test “\(name)”" && abs(button.frame.minY - row.minY) < 0.5 && button.frame.minX > row.maxX
        }
    }

    private static func testsTerminal(in root: NSView?) -> LocalProcessTerminalView? {
        guard let root else { return nil }
        if let terminal = root as? LocalProcessTerminalView, PanelFrameView.containing(terminal)?.kind == .tests {
            return terminal
        }
        return root.subviews.lazy.compactMap { testsTerminal(in: $0) }.first
    }

    private static func output(in window: NSWindow) -> String {
        guard let terminal = testsTerminal(in: window.contentView) else { return "" }
        return terminal.terminalContentSnapshot(region: .all)?.rows.reduce(into: "") { text, row in
            if !row.isWrapped { text += "\n" }
            text += row.text
        } ?? ""
    }

    private static func wait(_ detail: String, seconds: Int = 5, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw Failure(detail: detail) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func waitForOutput(_ detail: String, in window: NSWindow, seconds: Int = 35,
                                      until ready: (String) -> Bool) async throws {
        do { try await wait(detail, seconds: seconds) { ready(output(in: window)) } }
        catch { throw Failure(detail: "\(detail)\nTerminal output:\n\(output(in: window))") }
    }

    private static func require<T>(_ value: T?, _ detail: String) throws -> T {
        guard let value else { throw Failure(detail: detail) }
        return value
    }

    private static func expect(_ value: Bool, _ detail: String) throws {
        guard value else { throw Failure(detail: detail) }
    }
}
