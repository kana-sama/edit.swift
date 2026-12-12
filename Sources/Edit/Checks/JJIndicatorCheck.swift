import AppKit

@MainActor
enum JJIndicatorCheck {
    static func run(in app: Edit, render: (NSWindow) throws -> Void) async throws {
        guard let executable = await JJRepository.executable else {
            print("Edit skipped native jj checks because jj is unavailable.")
            return
        }
        let fixture = FileManager.default.temporaryDirectory.appending(path: "Edit jj \(UUID())")
        let folder = fixture.appending(path: "Project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try await checkHeaderNavigation(in: app, executable: executable, folder: fixture.appending(path: "Navigation"))
        try await JJCommandCheck.run(in: fixture)
        try await command(executable, in: folder, ["git", "init", "--colocate"])

        let added = folder.appending(path: "Added")
        let tracked = folder.appending(path: "Tracked.txt")
        let base = (0..<150).map { "Line \($0)\n" }.joined()
        try Data(base.utf8).write(to: tracked)
        try await command(executable, in: folder, ["new", "-m", "Indicator check"])
        try FileManager.default.createDirectory(at: added, withIntermediateDirectories: true)
        try Data("New file\n".utf8).write(to: added.appending(path: "New.txt"))
        let changed = base.replacingOccurrences(of: "Line 70\n", with: "Line 70 changed\n")
        try Data(changed.utf8).write(to: tracked)
        try await command(executable, in: folder, ["util", "snapshot"])

        let document = app.makeDocument()
        defer { document.window.close() }
        let openedAt = ContinuousClock.now
        _ = try await app.openFile(folder, in: document)
        _ = try await app.openFile(tracked, in: document)
        document.toggleSidebarFocus(.worktree)
        guard let tree = document.worktreeSidebar?.outline else { throw Failure("open a jj worktree") }
        let operations = try operationObjects(in: folder)
        let recordedMark = JJLineMark(kind: .replacement, lines: 70..<71)
        var worktreeLatency: Duration?
        var lineLatency: Duration?
        try await waitFor("show the recorded editor and collapsed folder status", interval: .milliseconds(10)) {
            if worktreeLatency == nil, hasStatus("Added, Added", in: tree), hasStatus("Tracked.txt, Changed", in: tree) {
                worktreeLatency = openedAt.duration(to: .now)
            }
            if lineLatency == nil, document.editor.jjLineMarks.contains(recordedMark),
               document.editor.jjInlineDiff?.canToggle(recordedMark) == true {
                lineLatency = openedAt.duration(to: .now)
            }
            return worktreeLatency != nil && lineLatency != nil
        }
        if let worktreeLatency, let lineLatency {
            print("Jujutsu opening: Worktree \(worktreeLatency), editor \(lineLatency).")
        }
        try render(document.window)

        let previousMarks = document.editor.jjLineMarks
        let typedAt = ContinuousClock.now
        document.editor.insertText("First line\n", replacementRange: NSRange(location: 0, length: 0))
        try expect(document.editor.jjLineMarks == previousMarks, "typing keeps the last rendered marks while refreshing")
        try await waitFor("update the diff after typing", interval: .milliseconds(10)) {
            document.editor.jjLineMarks.contains(JJLineMark(kind: .insertion, lines: 0..<1))
        }
        print("Jujutsu typing: editor \(typedAt.duration(to: .now)).")
        for _ in 0..<7 {
            try await Task.sleep(for: .milliseconds(45))
            document.editor.insertText(">", replacementRange: NSRange(location: 0, length: 0))
            try expect(!document.editor.jjLineMarks.isEmpty, "consecutive edits do not flash an empty gutter")
        }
        try await waitFor("show a second mark from unsaved text") {
            document.editor.jjLineMarks.contains(JJLineMark(kind: .insertion, lines: 0..<1)) &&
                document.editor.jjLineMarks.contains(JJLineMark(kind: .replacement, lines: 71..<72))
        }
        await document.flushAutosave()
        try expect(try operationObjects(in: folder) == operations, "reading and autosave create no jj operations")
        try expect(document.editor.jjLineMarks.count == 2, "autosave preserves equivalent marks")

        try await command(executable, in: folder, ["new", "-m", "Clean working copy"])
        try await waitFor("follow an external jj new") {
            document.editor.jjLineMarks.isEmpty && hasStatus("Tracked.txt", in: tree) && hasStatus("Added", in: tree)
        }
        try await command(executable, in: folder, ["edit", "@-"])
        try await waitFor("show a newly edited change with existing modifications") {
            document.editor.jjLineMarks.count == 2 && hasStatus("Tracked.txt, Changed", in: tree)
        }
        try await checkPresentationDeadline(in: app, tracked: tracked)
        try await checkSnapshotCadence(executable, in: folder, tracked: tracked)
        try await checkRefreshDuringSnapshot(executable, in: folder)
        try await checkOperationWatch(executable, in: folder)
    }

    private static func checkHeaderNavigation(in app: Edit, executable: URL, folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await command(executable, in: folder, ["git", "init", "--colocate"])
        let mixed = folder.appending(path: "Mixed.txt")
        let ordinary = folder.appending(path: "Ordinary.txt")
        let base = (0..<130).map { "Row \($0)\n" }.joined()
        try base.write(to: mixed, atomically: true, encoding: .utf8)
        try base.write(to: ordinary, atomically: true, encoding: .utf8)
        try await command(executable, in: folder, ["bookmark", "create", "base"])
        for side in ["left", "right"] {
            try await command(executable, in: folder, ["new", "base"])
            let text = base.replacingOccurrences(of: "Row 10\n", with: "\(side) 10\n")
                .replacingOccurrences(of: "Row 112\n", with: "\(side) 112\n")
            try text.write(to: mixed, atomically: true, encoding: .utf8)
            try await command(executable, in: folder, ["bookmark", "create", side])
        }
        try await command(executable, in: folder, ["new", "left", "right"])
        let materialized = try String(contentsOf: mixed, encoding: .utf8)
        try materialized.replacingOccurrences(of: "Row 63\n", with: "Middle edit\n")
            .write(to: mixed, atomically: true, encoding: .utf8)
        try base.replacingOccurrences(of: "Row 120\n", with: "")
            .write(to: ordinary, atomically: true, encoding: .utf8)
        try await command(executable, in: folder, ["util", "snapshot"])

        let document = app.makeDocument()
        defer { document.window.close() }
        let editor = document.editor
        _ = try await app.openFile(folder, in: document)
        _ = try await app.openFile(mixed, in: document)
        guard let panel = document.conflictPanel, panel.navigation.mode == .conflicts,
              let first = document.displayedConflicts.first, let last = document.displayedConflicts.last,
              document.displayedConflicts.count == 2 else { throw Failure("open directly in Conflicts") }
        let preview = ControlSymbolPreview(url: ordinary, source: .init(base), in: document, app: app, prepared: nil)
        document.showSymbolPreview(preview)
        document.window.layoutIfNeeded()
        try expect(panel.window == nil || panel.isHiddenOrHasHiddenAncestor, "hide source conflict controls for an external symbol")
        document.showSymbolPreview(nil)
        document.window.layoutIfNeeded()
        try expect(panel.window != nil && !panel.isHiddenOrHasHiddenAncestor && document.conflictPanel === panel,
                   "restore the same visible conflict controls after dismissing a symbol preview")

        func control<T: NSControl>(_ id: String, in view: NSView) -> T? {
            if let match = view as? T, match.identifier?.rawValue == id { return match }
            return view.subviews.lazy.compactMap { control(id, in: $0) as T? }.first
        }
        guard let picker: NSPopUpButton = control("JujutsuNavigationMode", in: panel),
              let next: NSButton = control("JujutsuNextConflict", in: panel),
              let previous: NSButton = control("JujutsuPreviousConflict", in: panel),
              let counter: NSTextField = control("JujutsuConflictCount", in: panel) else {
            throw Failure("find the header controls")
        }
        try await waitFor("offer one ordinary hunk alongside two inherited conflicts") {
            !picker.isHidden && editor.jjInlineDiff?.hunks.count == 1
        }
        document.window.layoutIfNeeded()
        let conflictFill = panel.navigation.fillColor
        try expect(panel.navigation.borderWidth == 0 && counter.frame.maxX <= previous.frame.minX &&
                   previous.frame.maxX <= next.frame.minX, "show a flat conflict group with both arrows after the count")
        try expect(!previous.isEnabled && next.isEnabled && counter.stringValue == "2", "start before the first conflict")

        let selection = editor.selectedRange()
        let viewport = document.scrollView.documentVisibleRect
        let original = panel.navigation.convert(panel.navigation.bounds, to: nil)
        let word = (editor.string as NSString).range(of: "Row 1\n")
        editor.setDiagnostics([.init(range: word, lineEnd: word.upperBound - 1, message: "Misspelled identifier")])
        func checkBothNavigators() throws {
            document.window.layoutIfNeeded()
            let items = document.titleBar.toolbar.visibleItems ?? []
            guard let index = items.firstIndex(where: { $0.itemIdentifier == DocumentTitleBar.conflictsItemIdentifier }),
                  index > 0, items[index - 1].itemIdentifier == DocumentTitleBar.diagnosticErrorsItemIdentifier,
                  let item = items[index - 1].view, let errors = document.titleBar.errorNavigation,
                  errors.isDescendant(of: item), let host = panel.window, host === errors.window else {
                throw Failure("place the error navigator just before the change navigator in the visible toolbar")
            }
            let changes = panel.navigation.convert(panel.navigation.bounds, to: nil)
            let errorRect = errors.convert(errors.bounds, to: nil)
            try expect(changes.minX - errorRect.maxX >= 4 && abs(changes.midY - errorRect.midY) < 2 &&
                       errors.visibleRect.width >= errors.intrinsicContentSize.width,
                       "leave visible space between the error and change badges on the same row")
            try expect(abs(changes.minX - original.minX) <= 0.5 && document.scrollView.documentVisibleRect == viewport &&
                       editor.selectedRange() == selection, "keep the change navigator and code stationary when errors appear")
        }
        try checkBothNavigators()
        // The repository can also publish its first changes after errors have arrived.
        document.titleBar.setDocumentStatus(revision: nil, conflict: nil)
        document.titleBar.setDocumentStatus(revision: nil, conflict: panel)
        try checkBothNavigators()
        editor.setDiagnostics([])
        document.window.layoutIfNeeded()
        try expect(document.conflictPanel === panel && next.isEnabled &&
                   abs(panel.navigation.convert(panel.navigation.bounds, to: nil).minX - original.minX) <= 0.5,
                   "clearing diagnostics keeps the conflict controls active and in place")
        next.performClick(nil)
        try expect(editor.selectedRange().location == first.range.location && counter.stringValue == "1/2",
                   "jump to the first conflict from above it")
        next.performClick(nil)
        try expect(editor.selectedRange().location == last.range.location && !next.isEnabled && previous.isEnabled,
                   "stop at the last conflict")
        let before = editor.selectedRange()
        let origin = document.scrollView.visibleContentOrigin
        picker.selectItem(withTitle: "Changes")
        picker.sendAction(picker.action, to: picker.target)
        try expect(panel.navigation.mode == .changes && panel.navigation.fillColor != conflictFill &&
                   editor.selectedRange() == before && document.scrollView.visibleContentOrigin == origin,
                   "switch scope without moving the caret or viewport")
        previous.performClick(nil)
        let change = (editor.string as NSString).range(of: "Middle edit")
        try expect(editor.selectedRange().location == change.location && counter.stringValue == "1/1" &&
                   !next.isEnabled && !previous.isEnabled && editor.jjInlineDiff?.hasExpandedHunks == true,
                   "expand the nearest ordinary hunk in projected source coordinates")
        _ = try await app.openFile(ordinary, in: document)
        try await waitFor("show Changes alone after switching files") {
            document.conflictPanel?.navigation.mode == .changes && editor.jjInlineDiff?.hunks.count == 1
        }
        guard let ordinaryPanel = document.conflictPanel,
              let down: NSButton = control("JujutsuNextChange", in: ordinaryPanel),
              let single: NSPopUpButton = control("JujutsuNavigationMode", in: ordinaryPanel) else {
            throw Failure("find deletion navigation")
        }
        down.performClick(nil)
        let deletion = (editor.string as NSString).range(of: "Row 121\n")
        try expect(editor.selectedRange().location == deletion.location && !down.isEnabled && single.isHidden,
                   "reach an isolated zero-length deletion and stop")
        _ = try await app.openFile(mixed, in: document)
        try expect(document.conflictPanel?.navigation.mode == .conflicts, "reset the default on reopening a mixed file")
        try await waitFor("restore the mixed comparison") { editor.jjInlineDiff?.hunks.count == 1 }
        for _ in 0..<2 {
            guard let conflict = document.displayedConflicts.first else { throw Failure("find the next block to resolve") }
            editor.jjConflictDecorations?.onAction?(conflict, .markResolved)
        }
        try await waitFor("use Changes after resolving the last conflict") {
            document.displayedConflicts.isEmpty && document.conflictPanel?.navigation.mode == .changes &&
                editor.jjInlineDiff?.current == true
        }
    }

    private static func checkOperationWatch(_ executable: URL, in folder: URL) async throws {
        let secondary = folder.deletingLastPathComponent().appending(path: "Secondary")
        try await command(executable, in: folder, ["workspace", "add", secondary.path])
        guard let primary = await JJRepository.discover(at: folder),
              let shared = await JJRepository.discover(at: secondary), primary.repository == shared.repository else {
            throw Failure("resolve the shared repository from both workspaces")
        }
        let monitor = JJChangeMonitor(checkInterval: .seconds(20))
        var primaryOperation: String?
        var sharedOperation: String?
        let first = monitor.subscribe(to: primary, updated: { primaryOperation = $0?.repository.operationID })
        let second = monitor.subscribe(to: shared, updated: { sharedOperation = $0?.repository.operationID })
        defer {
            monitor.unsubscribe(first)
            monitor.unsubscribe(second)
        }
        let before = try await JJRepository.operation(in: primary)
        try await waitFor("read the initial operation in both workspaces") {
            primaryOperation == before && sharedOperation == before
        }
        let publishedAt = ContinuousClock.now
        try await command(executable, in: secondary, ["describe", "-m", "Published in the second workspace"])
        let after = try await JJRepository.operation(in: primary)
        try expect(before != after, "the shared workspace publishes its own operation")
        try await waitFor("follow the operation event in both workspaces before polling", timeout: .seconds(3),
                          interval: .milliseconds(10)) {
            primaryOperation == after && sharedOperation == after
        }
        print("Jujutsu shared operation: Worktree status \(publishedAt.duration(to: .now)).")
    }

    private static func checkRefreshDuringSnapshot(_ executable: URL, in folder: URL) async throws {
        guard let workspace = await JJRepository.discover(at: folder) else { throw Failure("resolve workspace for slow snapshot") }
        var writing: CheckedContinuation<Void, Never>?
        var displayedOperation: String?
        let monitor = JJChangeMonitor(checkInterval: .milliseconds(40), snapshotInterval: .milliseconds(150)) { _ in
            await withCheckedContinuation { writing = $0 }
        }
        let subscription = monitor.subscribe(to: workspace, updated: { displayedOperation = $0?.repository.operationID })
        defer {
            monitor.unsubscribe(subscription)
            writing?.resume()
        }
        try await waitFor("begin a scheduled snapshot") { writing != nil }
        let before = try await JJRepository.operation(in: workspace)
        try await command(executable, in: folder, ["describe", "-m", "Read during snapshot"])
        let after = try await JJRepository.operation(in: workspace)
        try expect(before != after, "the external command publishes a new operation")
        try await waitFor("refresh status while the scheduled snapshot is still waiting") { displayedOperation == after }
    }

    private static func checkPresentationDeadline(in app: Edit, tracked: URL) async throws {
        @MainActor
        final class Presentation {
            var text: String?
            var marks: [JJLineMark] = []
            var localStatus: JJWorktreeDecorations.Override?
        }

        let file = try FileBuffer.read(tracked)
        let presentation = Presentation()
        presentation.text = file.text
        let changes = JJDocumentChanges(monitor: app.jjChanges, text: { presentation.text }, showMarks: { result, _ in
            presentation.marks = result?.marks ?? []
        }, suspendMarkerNavigation: {}, showWorktree: { decorations in
            presentation.localStatus = decorations?.override
        })
        defer { changes.stop() }
        changes.update(file: file.url, revision: file.revision, folder: tracked.deletingLastPathComponent())
        try await waitFor("install marks and local status before delaying the next diff") {
            !presentation.marks.isEmpty && presentation.localStatus != nil
        }

        presentation.text = nil
        changes.bufferChanged()
        try expect(!presentation.marks.isEmpty && presentation.localStatus != nil,
                   "keep the old result during the short transition")
        let deadline = ContinuousClock.now + .seconds(2)
        while !presentation.marks.isEmpty && ContinuousClock.now < deadline {
            changes.bufferChanged()
            try await Task.sleep(for: .milliseconds(80))
        }
        try expect(presentation.marks.isEmpty && presentation.localStatus == nil,
                   "continued changes cannot extend the old result's deadline")

        presentation.text = file.text
        changes.bufferChanged()
        try await waitFor("show the current result when it becomes available") {
            !presentation.marks.isEmpty && presentation.localStatus != nil
        }
    }

    private static func checkSnapshotCadence(_ executable: URL, in folder: URL, tracked: URL) async throws {
        guard let workspace = await JJRepository.discover(at: folder) else { throw Failure("resolve snapshot workspace") }
        let before = try operationObjects(in: folder)
        let monitor = JJChangeMonitor(checkInterval: .milliseconds(40), snapshotInterval: .milliseconds(600))
        let first = monitor.subscribe(to: workspace, updated: { _ in })
        let second = monitor.subscribe(to: workspace, updated: { _ in })
        defer {
            monitor.unsubscribe(first)
            monitor.unsubscribe(second)
        }
        try Data("First saved version\n".utf8).write(to: tracked)
        try Data("Second saved version\n".utf8).write(to: tracked)
        try await Task.sleep(for: .milliseconds(200))
        try expect(try operationObjects(in: folder) == before, "reads do not create even unpublished operations")
        try await waitFor("one scheduled operation shared by two observers") {
            try operationObjects(in: folder).subtracting(before).count == 1
        }
        let operation = try await JJRepository.operation(in: workspace)
        let recorded = try await command(executable, in: folder, [
            "--at-op=\(operation)", "--ignore-working-copy", "file", "show", "Tracked.txt",
        ])
        try expect(recorded == "Second saved version\n", "published snapshot contains the latest saved text")
        try await Task.sleep(for: .milliseconds(750))
        try expect(try operationObjects(in: folder).subtracting(before).count == 1, "clean interval adds no operation")
    }

    private static func hasStatus(_ label: String, in tree: NSOutlineView) -> Bool {
        for row in 0..<tree.numberOfRows {
            let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView
            if let field = cell?.textField, (field.accessibilityLabel() ?? field.stringValue) == label { return true }
        }
        return false
    }

    private static func operationObjects(in folder: URL) throws -> Set<String> {
        let directory = folder.appending(path: ".jj/repo/op_store/operations")
        return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    @concurrent @discardableResult
    private static func command(_ executable: URL, in folder: URL, _ arguments: [String]) async throws -> String {
        let command = Process()
        command.executableURL = executable
        command.currentDirectoryURL = folder
        command.arguments = ["--no-pager", "--color=never"] + arguments
        let pipe = Pipe()
        command.standardOutput = pipe
        command.standardError = pipe
        command.standardInput = FileHandle.nullDevice
        try command.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { throw Failure("jj \(arguments.joined(separator: " ")): \(output)") }
        return output
    }

    private static func waitFor(_ message: String, timeout: Duration = .seconds(8), interval: Duration = .milliseconds(50),
                                _ condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        repeat {
            if try condition() { return }
            try await Task.sleep(for: interval)
        } while ContinuousClock.now < deadline
        throw Failure(message)
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw Failure(message) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Jujutsu indicators: \(message)" }
    }
}
