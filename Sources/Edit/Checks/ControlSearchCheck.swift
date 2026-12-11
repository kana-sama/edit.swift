import AppKit

@MainActor
enum ControlSearchCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Control search: \(message)" }
    }

    static func run(in app: Edit, capture: ((NSView, String) throws -> Void)? = nil) async throws {
        try ControlPinsCheck.run()
        let temporary = URL(filePath: "/tmp", directoryHint: .isDirectory)
            .appending(path: "Edit-review-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let root = FileBuffer.canonicalURL(temporary).appending(path: "Development", directoryHint: .isDirectory)
        func file(_ path: String) throws -> URL {
            let url = root.appending(path: path, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
            return url
        }

        let readme = try file("Editor/README.md")
        let nested = try file("Editor/Vendor/README.md")
        let deep = try file("Editor/Vendor/Deep/README.md")
        let fuzzy = try file("Editor/Read_me.md")
        let foreign = try file("Documentation/README.md")
        let global = try file("README.md")
        let external = try file("Editor notes.txt")
        let project = readme.deletingLastPathComponent()
        let otherProject = foreign.deletingLastPathComponent()
        let other = app.makeDocument()
        let document = app.makeDocument()
        defer { document.window.close(); other.window.close() }

        _ = try await app.openFile(foreign, in: other)
        _ = try await app.openFile(otherProject, in: other)
        _ = try await app.openFile(foreign, in: other)
        _ = try await app.openFile(project, in: document)
        _ = try await app.openFile(nested, in: document)
        _ = try await app.openFile(deep, in: document)
        _ = try await app.openFile(external, in: document)
        _ = try await app.openFile(foreign, in: document)
        let folderless = app.makeDocument()
        defer { folderless.window.close() }
        _ = try await app.openFile(global, in: folderless)

        let panel = ControlPanel(app: app)
        try await panel.checkFileOrder(in: document, within: root, query: "", expected: [global, external, deep, nested])
        try await panel.checkFileOrder(in: document, within: root, query: "Vendor/readme.md", expected: [nested, deep])
        try await panel.checkFileOrder(in: other, within: root, query: "readme.md", expected: [foreign, global])
        try await panel.checkFileOrder(in: folderless, within: root, query: "", expected: [global])
        try await panel.checkFileOrder(in: folderless, within: root, query: "readme.md", expected: [global])
        try await ControlPanel(app: app).checkProjectPins(for: global, in: document, other: other, standalone: folderless)
        try await panel.checkFileOrder(in: document, within: root, query: "readme.md",
                                       expected: [readme, nested, deep, global, fuzzy], openFirst: true) { view in
            try capture?(view, "")
        }

        guard let fileMenu = NSApp.mainMenu?.item(withTitle: "File")?.submenu,
              let recentMenu = fileMenu.item(withTitle: "Open Recent")?.submenu else { throw Failure("missing Open Recent menu") }
        let candidates: Set = [readme.path, nested.path, deep.path, foreign.path, global.path, external.path]
        func menuFiles() -> [String] {
            app.menuWillOpen(fileMenu)
            return recentMenu.items.filter { !$0.isAlternate }.compactMap { ($0.representedObject as? URL).map(FileBuffer.canonicalURL)?.path }
                .filter(candidates.contains)
        }
        let sharedMenuFiles = menuFiles()
        guard sharedMenuFiles == [global.path] else {
            throw Failure("folderless Open Recent should list just the shared README, got \(recentMenu.items.map(\.title))")
        }
        guard try await app.openFile(project, in: folderless) === folderless else {
            throw Failure("open \(project.path) in the previously standalone window")
        }
        let projectMenuFiles = menuFiles()
        guard projectMenuFiles == [readme, global, external, deep, nested].map(\.path) else {
            throw Failure("project Open Recent in \(folderless.folderURL?.path ?? "Untitled") should list this project and shared files, got \(projectMenuFiles), cached \(app.recentFiles.entries(in: folderless.folderURL).map(\.url.path))")
        }
        try await checkMenuAlternates(in: app, menu: recentMenu, source: folderless, worktree: otherProject, file: readme)

        try await checkHistory(at: root.appending(path: "History.json"), project: project, other: otherProject,
                               local: nested, foreign: foreign, global: global, external: external)
        try checkSymbols(in: project, rootFile: readme, nested: nested, foreign: foreign)

        let compilerFile = try file("Editor/src/main.zig")
        let compilerPrefix = String(repeating: "// line\n", count: 110)
        try (compilerPrefix + "// " + String(repeating: "x", count: 40)).write(to: compilerFile, atomically: true, encoding: .utf8)
        _ = try await app.openFile(nested, in: document)
        try await panel.checkFileLocation("src/main.zig:111:34", in: document,
                                          file: compilerFile, caret: compilerPrefix.utf16.count + 33)
        try await panel.checkFileLocation("src/main.zig:2", in: document, file: compilerFile, caret: "// line\n".utf16.count)

        try await panel.checkDistantSymbol(in: document, url: compilerFile, external: external)

        let literal = try file("Editor/src/main.zig:111:34")
        try await panel.checkFileLocation("src/main.zig:111:34", in: document, file: literal, caret: 0)

        let standalone = app.makeDocument()
        defer { standalone.window.close() }
        _ = try await app.openFile(external, in: standalone)
        try await panel.checkFileLocation("Editor/src/main.zig:111:33", in: standalone,
                                          file: compilerFile, caret: compilerPrefix.utf16.count + 32)
        try await panel.checkRecentWorktrees(in: document, other: other, file: readme) { view in
            try capture?(view, "-worktrees")
        }
        let focusFile = try file("Editor/Window focus.txt")
        try await panel.checkPendingPickFocus(in: document, file: focusFile, other: other)
        let olderPin = try file("Editor/Pin project/Older pin.txt")
        let unopenedPin = try file("Editor/Unopened pin.txt")
        try await panel.checkPinnedFileRecency(in: document, older: olderPin, newer: deep,
                                              ordinary: readme, unopened: unopenedPin)
        try FileManager.default.removeItem(at: temporary)
        await app.recentFiles.prune()
    }

    private static func checkMenuAlternates(in app: Edit, menu: NSMenu, source: DocumentWindow,
                                            worktree: URL, file: URL) async throws {
        let project = source.folderURL
        let sourceFile = source.fileURL
        for (url, isWorktree) in [(worktree, true), (file, false)] {
            guard let alternate = menu.items.first(where: {
                $0.isAlternate && ($0.representedObject as? URL).map(FileBuffer.canonicalURL)?.path == url.path
            }), alternate.keyEquivalentModifierMask == .option else {
                throw Failure("Option alternate for \(url.path), items: \(menu.items.map { ($0.title, $0.isAlternate) })")
            }
            let existing = Set(app.documents.map(ObjectIdentifier.init))
            menu.performActionForItem(at: menu.index(of: alternate))
            func destination() -> DocumentWindow? {
                app.documents.first { !existing.contains(ObjectIdentifier($0)) &&
                    (isWorktree ? $0.folderURL?.path == url.path : $0.folderURL == nil && $0.fileURL?.path == url.path) }
            }
            let deadline = ContinuousClock.now + .seconds(4)
            while destination() == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            guard let opened = destination(), source.fileURL == sourceFile, source.folderURL == project else {
                throw Failure("Option-click opens \(url.lastPathComponent) in another window and keeps the source project")
            }
            opened.window.close()
        }
    }

    private static func checkHistory(at archive: URL, project: URL, other: URL,
                                     local: URL, foreign: URL, global: URL, external: URL) async throws {
        let history = RecentFiles(url: archive)
        await history.recordWorktree(project)
        await history.recordWorktree(other)
        await history.record(local, in: project)
        await history.record(foreign, in: other)
        await history.record(global)
        await history.record(external, in: project)
        await history.finishWrites()

        let restored = RecentFiles(url: archive)
        await restored.load()
        guard restored.entries(in: project).map(\.canonicalURL.path) == [external, global, local].map(\.path),
              restored.entries(in: other).map(\.canonicalURL.path) == [global, foreign].map(\.path),
              restored.entries(in: nil).map(\.canonicalURL.path) == [global.path] else {
            throw Failure("saved project ownership survives restart")
        }

        // Simulate an archive written before project ownership was stored.
        guard var old = try JSONSerialization.jsonObject(with: Data(contentsOf: archive)) as? [String: Any],
              let files = old["files"] as? [[String: Any]], (old["folders"] as? [Any])?.count == 2 else {
            throw Failure("read history with the original worktree archive key")
        }
        old["files"] = files.dropFirst().map { $0.filter { $0.key != "project" } }
        try JSONSerialization.data(withJSONObject: old).write(to: archive, options: .atomic)
        let migrated = RecentFiles(url: archive)
        await migrated.load()
        guard migrated.entries(in: project).map(\.canonicalURL.path) == [global, local].map(\.path),
              migrated.entries(in: other).map(\.canonicalURL.path) == [global, foreign].map(\.path),
              migrated.entries(in: nil).map(\.canonicalURL.path) == [global.path],
              let recent = migrated.entries(in: project).last else { throw Failure("isolate known roots in the old archive") }
        migrated.dismiss(recent)
        guard migrated.entries(in: other).map(\.canonicalURL.path) == [global, foreign].map(\.path) else {
            throw Failure("removing a search history item does not change other projects")
        }
        let changedFile = project.appendingPathComponent("Converted file")
        let changedWorktree = project.appendingPathComponent("Converted worktree")
        try Data().write(to: changedFile)
        try FileManager.default.createDirectory(at: changedWorktree, withIntermediateDirectories: false)
        await migrated.record(changedFile, in: project)
        await migrated.recordWorktree(changedWorktree)
        try FileManager.default.removeItem(at: changedFile)
        try FileManager.default.removeItem(at: changedWorktree)
        try FileManager.default.createDirectory(at: changedFile, withIntermediateDirectories: false)
        try Data().write(to: changedWorktree)
        await migrated.prune()
        guard !migrated.entries.contains(where: { $0.url.path == changedFile.path }),
              !migrated.worktrees.contains(where: { $0.url.path == changedWorktree.path }) else {
            throw Failure("remove stale entries when a file becomes a directory or a worktree becomes a file")
        }
        await migrated.finishWrites()
    }

    private static func checkSymbols(in project: URL, rootFile: URL, nested: URL, foreign: URL) throws {
        let start = LSPPosition(line: 0, character: 0)
        func symbol(_ name: String, _ url: URL) -> LSPSymbol {
            LSPSymbol(name: name, detail: nil, kind: 12,
                      location: LSPLocation(url: url, range: LSPRange(start: start, end: start)))
        }
        let symbols = [symbol("ServerOnly", foreign), symbol("findEntry", foreign), symbol("findEntry", nested),
                       symbol("findEntry", rootFile), symbol("findExact", nested), symbol("find_Exact", rootFile)]
        let results = ControlNavigation.symbolResults(symbols, query: "findEntry", workspace: true, folder: project,
                                                      alternateCharacters: [:])
        let expected = ["README.md", "Vendor/README.md", foreign.path]
        guard results.prefix(3).compactMap(\.entry.detail) == expected,
              results.dropFirst(3).map(\.entry.title) == ["ServerOnly", "findExact", "find_Exact"] else {
            throw Failure("workspace symbol location breaks ties without changing server-only order")
        }
        let exact = ControlNavigation.symbolResults(symbols, query: "findExact", workspace: true, folder: project,
                                                    alternateCharacters: [:])
        guard exact.first?.entry.title == "findExact" else { throw Failure("exact symbol match beats proximity") }
    }
}
