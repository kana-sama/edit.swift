import AppKit

@MainActor
enum ExternalOpenCheck {
    static func run(in app: Edit, capture: (NSWindow, String) throws -> Void = { _, _ in }) async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "External Open \(UUID())", directoryHint: .isDirectory)
        let project = root.appending(path: "Canvas", directoryHint: .isDirectory)
        let nested = project.appending(path: "Examples", directoryHint: .isDirectory)
        let other = root.appending(path: "Canvas Tools", directoryHint: .isDirectory)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let first = project.appending(path: "Renderer.txt")
        let inner = nested.appending(path: "Shapes.txt")
        let outside = root.appending(path: "Notes #1.txt")
        try "Canvas renderer\n\nDraw each layer in order.\n".write(to: first, atomically: true, encoding: .utf8)
        try "Shapes\n".write(to: inner, atomically: true, encoding: .utf8)
        try "Release notes\n".write(to: outside, atomically: true, encoding: .utf8)

        let oldDocuments = app.documents
        if !app.documents.contains(where: \.canRestoreSession) { _ = app.makeDocument() }
        let pristine = app.documents.filter(\.canRestoreSession)
        defer {
            for window in app.documents where !oldDocuments.contains(where: { $0 === window }) {
                window.window.close()
            }
        }
        func send(_ paths: [URL], _ flags: [String] = []) async throws {
            let received = app.receivedExternalOpenForCheck
            if let bundle = ProcessInfo.processInfo.environment["EDIT_CHECK_CLI_APP"] {
                // A dedicated, nonactivating receiver explicitly started by a launcher integration check.
                guard Bundle.main.bundleIdentifier?.hasPrefix("dev.edit-swift.check.launcher.") == true,
                      Bundle.main.bundleURL.standardizedFileURL.path == URL(fileURLWithPath: bundle).standardizedFileURL.path,
                      let launcher = ProcessInfo.processInfo.environment["EDIT_CHECK_CLI_SCRIPT"] else {
                    throw Failure("unexpected launcher integration target")
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: launcher)
                process.currentDirectoryURL = root
                let relativePaths = paths.map { String($0.path.dropFirst(root.path.count + 1)) }
                process.arguments = [bundle] + flags + ["--"] + relativePaths
                try process.run()
                while process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
                guard process.terminationStatus == 0 else { throw Failure("launcher exited \(process.terminationStatus)") }
            } else {
                let args = flags + ["--"] + paths.map(\.path)
                let request = ExternalOpen(arguments: args[...])
                var link = URLComponents()
                link.scheme = "dev-edit-swift"
                link.host = "open"
                link.queryItems = request.urls.map { URLQueryItem(name: "path", value: $0.path) }
                    + [URLQueryItem(name: "window", value: request.window.rawValue)]
                guard let url = link.url else { throw Failure("build a launcher URL") }
                app.application(NSApp, open: [url])
            }
            let deadline = ContinuousClock.now + .seconds(10)
            while app.receivedExternalOpenForCheck == received || !app.externalOpenIdleForCheck {
                guard ContinuousClock.now < deadline else { throw Failure("timed out opening \(paths.map(\.lastPathComponent))") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func expect(_ condition: Bool, _ message: String) throws {
            if !condition { throw Failure(message) }
        }
        func projectWindow(_ url: URL) throws -> DocumentWindow {
            guard let document = app.documents.first(where: { $0.folderURL?.path == FileBuffer.canonicalURL(url).path })
            else { throw Failure("missing worktree \(url.lastPathComponent)") }
            return document
        }

        try await send([project, first])
        let original = try projectWindow(project)
        try expect(pristine.contains { $0 === original } && original.fileURL == FileBuffer.canonicalURL(first),
                   "a pristine window receives the project and the following file")
        original.toggleSidebarFocus(.worktree)
        original.showTerminal()
        let selection = NSRange(location: 0, length: 6)
        original.editor.setSelectedRange(selection)
        let terminalSpace = original.sessionDocument().terminal?.panel.selectedSpace

        try await send([nested, inner])
        let examples = try projectWindow(nested)
        try expect(examples !== original && examples.fileURL == FileBuffer.canonicalURL(inner) &&
                   original.fileURL == FileBuffer.canonicalURL(first) && original.isTerminalVisible,
                   "a nested worktree gets its own window and owns files inside it")
        try await send([outside])
        guard let standalone = app.documents.first(where: { $0.fileURL == FileBuffer.canonicalURL(outside) }) else {
            throw Failure("no window for the outside file")
        }
        try expect(standalone !== original && standalone !== examples && standalone.folderURL == nil,
                   "an unrelated file opens separately")
        try capture(original.window, "project-preserved")
        try capture(standalone.window, "outside-file")
        let count = app.documents.count
        let link = root.appending(path: "Link to Canvas")
        try manager.createSymbolicLink(at: link, withDestinationURL: project)
        try await send([link])
        try expect(app.documents.count == count && original.editor.selectedRange() == selection &&
                   original.isSidebarVisible && original.isTerminalVisible && terminalSpace != nil &&
                   original.sessionDocument().terminal?.panel.selectedSpace == terminalSpace,
                   "an equivalent worktree brings back its existing document and terminal")
        let hardLink = root.appending(path: "Renderer Alias.txt")
        try manager.linkItem(at: first, to: hardLink)
        try await send([hardLink])
        try expect(app.documents.count == count && original.editor.selectedRange() == selection &&
                   original.window.firstResponder === original.contentResponder, "an open file regains editor focus and selection")

        try await send([outside], ["-n"])
        guard let duplicate = app.documents.last else { throw Failure("missing new window") }
        try expect(app.documents.count == count + 1 && duplicate !== standalone &&
                   duplicate.fileURL == standalone.fileURL, "-n opens a separate copy")
        try await send([other], ["-r"])
        try expect(try projectWindow(other) === duplicate && app.documents.count == count + 1 &&
                   original.folderURL?.path == FileBuffer.canonicalURL(project).path && original.isTerminalVisible,
                   "-r replaces the selected window while other projects stay open")
        let newFile = other.appending(path: "-n")
        try await send([newFile])
        try expect(duplicate.fileURL == FileBuffer.canonicalURL(newFile) && !manager.fileExists(atPath: newFile.path),
                   "a not-yet-created file opens in its worktree")
        let sdk = project.appending(path: "Linked SDK", directoryHint: .isDirectory)
        try manager.createSymbolicLink(at: sdk, withDestinationURL: other)
        let linkedFile = sdk.appending(path: "Brushes.txt")
        try "Brushes\n".write(to: other.appending(path: "Brushes.txt"), atomically: true, encoding: .utf8)
        let (pending, release) = AsyncStream<Void>.makeStream()
        var preparing = false
        original.beforeInstallFileForCheck = { _ in
            preparing = true
            for await _ in pending { break }
        }
        defer { release.finish(); original.beforeInstallFileForCheck = nil }
        let opening = Task { try await send([linkedFile]) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !preparing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(preparing && original.window.title == "Canvas — Renderer.txt" &&
                   original.editor.string.hasPrefix("Canvas renderer"), "the old project document stays visible while opening")
        release.finish()
        try await opening.value
        try expect(original.window.title == "Canvas — Brushes.txt" && original.editor.string == "Brushes\n" &&
                   original.fileURL == FileBuffer.canonicalURL(linkedFile) &&
                   original.worktreeFileURL.map(WorktreeFileOperations.path) == WorktreeFileOperations.path(linkedFile) &&
                   duplicate.fileURL == FileBuffer.canonicalURL(newFile),
                   "a path through a symlink in the project stays in that project's window")
        let externalLink = root.appending(path: "Tools Alias", directoryHint: .isDirectory)
        try manager.createSymbolicLink(at: externalLink, withDestinationURL: other)
        let aliasFile = externalLink.appending(path: "Brush tools.txt")
        try "Tools\n".write(to: aliasFile, atomically: true, encoding: .utf8)
        try await send([aliasFile])
        try expect(duplicate.fileURL == FileBuffer.canonicalURL(aliasFile),
                   "a path through an outside link finds the worktree containing its target")
        let image = other.appending(path: "Swatch.png")
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure("create image fixture") }
        try data.write(to: image)
        try await send([image])
        let preview = duplicate.contentResponder
        try await send([image])
        try expect(duplicate.isShowingFilePreview && duplicate.contentResponder === preview &&
                   duplicate.window.firstResponder === preview, "opening a displayed image raises its existing preview")
        let beforeBlank = app.documents.count
        try await send([], ["--new-window"])
        guard let blank = app.documents.last, app.documents.count == beforeBlank + 1, blank.canRestoreSession
        else { throw Failure("--new-window without a path creates one blank window") }
        try await send([], ["--reuse-window"])
        try expect(app.documents.count == beforeBlank + 1 && blank.window.firstResponder === blank.editor,
                   "--reuse-window without a path focuses the existing window")
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { "External Open: \(message)" }
    }
}
