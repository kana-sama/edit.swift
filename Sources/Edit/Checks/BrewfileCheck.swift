import AppKit

@MainActor
enum BrewfileCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = "Brewfile check failed to \(text)." }
    }

    static func run(in app: Edit, document: DocumentWindow, capture: (NSWindow) throws -> Void = { _ in }) async throws {
        func expect(_ value: Bool, _ message: String) throws {
            if !value { throw Failure(message) }
        }
        let source = """
        # 🫖 Development tools
          # cask 'gcc-arm-embedded', pin: true # Playdate SDK
        tap "owner/repo", trusted: true

        brew "jj"
        brew 'node' # JavaScript tools
        cask("kana-sama/tap/playdate-sdk")
        cargo "ripgrep"
        npm "@scope/tool"
        uv "ruff"
        """
        let unsafe = """
        # cask "comment"
        # brew("incomplete"
        # brew "conditional" if OS.mac?
        # brew "hook", postinstall: "exit 1"
        # brew "other"; system("oops")
        note = 'brew "string"'
        brew "conditional" if OS.mac?
        brew "#{system('bad')}"
        brew "name" + "suffix"
        brew "--force"
        brew "safe", postinstall: "exit 1" # brew "tree"
        """
        let tree = SyntaxEngine.Tree(source: unsafe, language: .ruby, previous: nil)
        let parsed = tree?.brewfile()
        try expect(parsed?.rows.map(\.package.name) == ["safe"] && parsed?.rows.first?.hasOtherOptions == true &&
                   parsed?.complete == false && parsed?.commented.map(\.package.name) == ["comment"],
                   "ignore Ruby expressions, comments and options with side effects")
        try expect(Brewfile.Package(declaration: #"cargo "tool", source: "https://example.org/#{bad}""#) == nil &&
                   Brewfile.Package(declaration: #"npm "--force""#) == nil, "reject unsafe generated entries")
        try expect(Brewfile.Package(declaration: #"brew "db", restart_service: :changed, link: false"#)?.options ==
                   ", restart_service: :changed, link: false", "retain literal service and linking options")
        let files = FileManager.default
        let root = FileBuffer.canonicalURL(files.temporaryDirectory.appending(path: "Brew \(UUID())"))
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "Brewfile")
        let plain = root.appending(path: "Other.rb")
        let empty = root.appending(path: ".Brewfile")
        let window = document.window
        let editor = document.editor
        let previous = app.brewState
        let state = BrewState(isolated: true)
        app.brewState = state
        defer {
            app.brewState = previous
            window.close()
            try? files.removeItem(at: root)
        }
        try source.write(to: file, atomically: true, encoding: .utf8)
        try source.write(to: plain, atomically: true, encoding: .utf8)
        try "".write(to: empty, atomically: true, encoding: .utf8)
        var changes: [BrewCommand] = []
        var node = false
        var failNpm = false
        var failCommand = false
        var manyTools = false
        var probes = 0
        let (pending, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        state.run = { command in
            let args = command.arguments
            func result(_ text: String = "", error: String = "") -> JJCommand.Output {
                JJCommand.Output(status: error.isEmpty ? 0 : 1, stdout: Data(text.utf8), stderr: Data(error.utf8))
            }
            if command.changesSystem {
                changes.append(command)
                if failCommand { throw Failure("uninstall cask") }
                node = command.packages.first?.name == "node"
                return result()
            }
            if args.contains("info") {
                probes += 1
                if probes == 1 { for await _ in pending { break } }
                let extra = node ? #",{"name":"node","full_name":"node","installed":[{"version":"22","installed_on_request":true}],"versions":{"stable":"22"},"outdated":false}"# : ""
                return result("""
                {"formulae":[
                {"name":"jujutsu","full_name":"jujutsu","aliases":["jj"],"installed":[{"version":"0.47.1","installed_on_request":true}],"versions":{"stable":"0.48.0"},"outdated":true},
                {"name":"lib","full_name":"lib","installed":[{"version":"8","installed_on_request":false}],"versions":{"stable":"8"},"outdated":false},
                {"name":"tree","full_name":"owner/tap/tree","installed":[{"version":"2.3.2","installed_on_request":true}],"versions":{"stable":"2.3.2"},"outdated":false}\(extra)],
                "casks":[{"token":"playdate-sdk","full_token":"kana-sama/tap/playdate-sdk","installed":"3.1.2","version":"3.1.2","outdated":false},
                {"token":"gcc-arm-embedded","full_token":"gcc-arm-embedded","installed":"1","version":"1","outdated":false}]}
                """)
            }
            if args.contains("check") {
                return command.packages.first?.kind == .cargo ? result(error: "→ Cargo Package ripgrep needs to be upgraded.") : result()
            }
            switch args.last {
            case "--cargo": return result("cargo \"ripgrep\"\ncargo \"fd\", source: \"https://example.org/fd?tag=v1\"")
            case "--npm":
                if failNpm { throw Failure("read npm") }
                return result("npm \"@scope/tool\"\nnpm \"extra\"")
            case "--uv":
                if manyTools { return result((100...199).map { "uv \"tool-\($0)\"" }.joined(separator: "\n")) }
                return result("uv \"ruff\"\nuv \"black\", with: [\"extra\"]")
            default: throw Failure("recognize \(args)")
            }
        }

        func buttons() -> [NSButton] {
            editor.subviews.compactMap { $0 as? NSButton }.filter { $0.identifier?.rawValue == "Edit.Brewfile.Lens" }
        }
        func button(_ title: String) -> NSButton? { buttons().first { $0.title == title } }
        func item(_ title: String, at word: String) throws -> NSMenuItem {
            let index = (editor.string as NSString).range(of: word).location
            let items = editor.brewfile?.menuItems(at: index) ?? []
            guard let match = items.first(where: { $0.title == title }) else { throw Failure("find \(title) in \(items.map(\.title))") }
            return match
        }
        func click(_ item: NSMenuItem) throws {
            guard let selector = item.action else { throw Failure("activate \(item.title)") }
            _ = NSApp.sendAction(selector, to: item.target, from: item)
        }
        window.setContentSize(NSSize(width: 700, height: 480))
        editor.setFontSize(15)
        document.setFolder(root)
        try expect(try await app.openFile(file, in: document) === document, "open Brewfile")
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await LanguageServerCheck.wait("show pending status") { button("Checking…") != nil }
        let title = window.title
        let jj = (source as NSString).range(of: "brew \"jj\"")
        let before = editor.laidOutLineBounds(at: jj.location)
        finish.finish()
        try await LanguageServerCheck.wait("place Brewfile actions") { button("Add all") != nil && button("Outdated") != nil }
        guard let before, let row = button("Outdated 0.47.1 → 0.48.0") else { throw Failure("show the aliased version") }
        try expect(before == editor.laidOutLineBounds(at: jj.location) && title == window.title && row.frame.minX > before.maxX &&
                   abs(row.frame.minY - before.minY) < 0.5 && button("Not installed") != nil && button("Installed 3.1.2") != nil &&
                   button("Outdated") != nil && button("Installed 3.1.2")?.frame.minX == row.frame.minX &&
                   button("Not installed")?.frame.minX == row.frame.minX, "align status on the first populated frame")
        _ = try item("Upgrade 2 outdated…", at: "ruff")
        let menuTitle = try item("Uninstall kana-sama/tap/playdate-sdk…", at: "kana-sama/tap/playdate-sdk").attributedTitle
        let face = menuTitle?.attribute(.font, at: "Uninstall ".count, effectiveRange: nil) as? NSFont
        try expect(face?.fontName == MonospaceFont.medium.at(NSFont.systemFontSize).fontName, "typeset package names as code")
        guard let spare = button("cask \"gcc-arm-embedded\"") as? BrewfileButton, let more = spare.more?() else {
            throw Failure("show the individual cask suggestion")
        }
        try expect(more.items.first?.title == "Uncomment gcc-arm-embedded" && more.items.last?.title == "Uninstall gcc-arm-embedded…" &&
                   editor.string == source, "distinguish virtual rows from text and expose individual actions")
        spare.mouseEntered(with: NSEvent())
        window.displayIfNeeded()
        try capture(window)
        spare.mouseExited(with: NSEvent())
        let restored = source.replacingOccurrences(of: "# cask 'gcc-arm-embedded'", with: "cask 'gcc-arm-embedded'")
        spare.performClick(nil)
        try expect(editor.string == restored, "uncomment exactly the original declaration")
        try await LanguageServerCheck.wait("remove the restored suggestion") { button("cask \"gcc-arm-embedded\"") == nil }
        editor.undoManager?.undo()
        try await LanguageServerCheck.wait("undo restoration") { editor.string == source && button("cask \"gcc-arm-embedded\"") != nil }
        button("brew \"owner/tap/tree\"")?.performClick(nil)
        try expect(editor.string == source + "\nbrew \"owner/tap/tree\"\n", "append one package after an unterminated line")
        try await LanguageServerCheck.wait("remove the appended suggestion") { button("brew \"owner/tap/tree\"") == nil }
        editor.undoManager?.undo()
        try await LanguageServerCheck.wait("undo a single addition") { editor.string == source && button("brew \"owner/tap/tree\"")?.isEnabled == true }
        let method = NSRange(location: jj.location, length: 4)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let bounds = editor.highlightRects(for: [method]).first,
              let move = NSEvent.mouseEvent(with: .mouseMoved, location: editor.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil),
                                             modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 0, pressure: 0) else { throw Failure("reach the method") }
        editor.mouseMoved(with: move)
        try await LanguageServerCheck.wait("show local documentation") { editor.languageHoverWindowForCheck != nil }
        editor.invalidateLanguageInteraction()
        let stale = try item("Install node…", at: "node")
        button("Add all")?.performClick(nil)
        let suffix = """

        brew "owner/tap/tree"
        cask "gcc-arm-embedded"
        cargo "fd", source: "https://example.org/fd?tag=v1"
        npm "extra"
        uv "black", with: ["extra"]

        """
        try expect(editor.string == restored + suffix.replacingOccurrences(of: "cask \"gcc-arm-embedded\"\n", with: ""),
                   "restore and append exactly the unlisted packages after an unterminated line")
        try await LanguageServerCheck.wait("remove the extra actions") { button("Add all") == nil }
        try click(stale)
        editor.undoManager?.undo()
        try await LanguageServerCheck.wait("undo the insertion") { editor.string == source && button("Add all") != nil }
        try expect(probes == 1 && changes.isEmpty, "keep editing local and ignore stale actions")
        try click(item("Remove from Brewfile", at: "node"))
        try expect(!editor.string.contains("node") && editor.string.contains("# JavaScript tools") && changes.isEmpty, "edit only the declaration")
        editor.undoManager?.undo()
        try await LanguageServerCheck.wait("restore actions") { editor.string == source && (try? item("Install node…", at: "node")) != nil }
        editor.brewfile?.confirmForCheck = { _ in false }
        try click(item("Install node…", at: "node"))
        try expect(changes.isEmpty && state.progress == nil, "honor Cancel")
        editor.brewfile?.confirmForCheck = { _ in true }
        try click(item("Install node…", at: "node"))
        try await LanguageServerCheck.wait("refresh after installation") { button("Installed 22") != nil }
        try expect(changes.count == 1 && changes.first?.packages.map(\.declaration) == ["brew \"node\""] && editor.string == source,
                   "install just one generated declaration")
        failNpm = true
        try click(item("Uninstall node…", at: "node"))
        try await LanguageServerCheck.wait("surface a failed provider") { button("Unavailable") != nil && button("Check failed…") != nil }
        try expect(changes.last?.arguments == ["brew", "uninstall", "--formula", "node"] && editor.string == source &&
                   button("Installed 3.1.2") != nil && button("npm \"extra\"") == nil, "uninstall the selected package and isolate failures")
        failNpm = false
        try click(item("Refresh", at: "ruff"))
        try await LanguageServerCheck.wait("recover npm state") { button("npm \"extra\"") != nil }
        let remove = try item("Uninstall 5 extras…", at: "ruff")
        var reviewed = ""
        editor.brewfile?.confirmForCheck = { alert in
            let list = alert.accessoryView as? NSScrollView
            reviewed = (list?.documentView as? NSTextView)?.string ?? ""
            return true
        }
        try click(remove)
        try await LanguageServerCheck.wait("finish uninstalling extras") { changes.count == 7 && state.pending.isEmpty && state.progress == nil }
        try expect(reviewed == suffix.trimmingCharacters(in: .newlines) && changes.suffix(5).map(\.arguments) == [
            ["brew", "uninstall", "--formula", "owner/tap/tree"], ["brew", "uninstall", "--cask", "gcc-arm-embedded"],
            ["cargo", "uninstall", "fd"], ["npm", "uninstall", "--global", "--", "extra"], ["uv", "tool", "uninstall", "black"]
        ], "review and uninstall only the listed extras across five managers")
        failCommand = true
        try click(item("Uninstall kana-sama/tap/playdate-sdk…", at: "kana-sama/tap/playdate-sdk"))
        try await LanguageServerCheck.wait("report a command error and reload inventory") { button("Command failed…") != nil && button("Add all") != nil }
        try click(item("Refresh", at: "ruff"))
        try await LanguageServerCheck.wait("recover after command failure") { button("Command failed…") == nil && button("Add all") != nil }
        window.setContentSize(NSSize(width: 420, height: 360))
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await LanguageServerCheck.wait("fit the controls in a narrow window") {
            guard let add = button("Add all"), let more = button("•••"), let entry = button("brew \"owner/tap/tree\"") else { return false }
            return more.frame.minX >= add.frame.maxX && editor.bounds.contains(more.frame) && entry.frame.minY >= add.frame.maxY
        }
        let (held, release) = AsyncStream<Void>.makeStream()
        var waiting = false
        document.beforeInstallFileForCheck = { _ in
            waiting = true
            for await _ in held { break }
        }
        let opening = Task { try await app.openFile(plain, in: document) }
        defer { release.finish(); opening.cancel() }
        try await LanguageServerCheck.wait("hold the Ruby file switch") { waiting }
        try expect(window.title == title && button("Add all") != nil, "retain outgoing Brewfile lenses")
        release.finish()
        try expect(try await opening.value === document && window.title.hasSuffix("Other.rb") && buttons().isEmpty &&
                   editor.brewfile == nil, "remove all Brewfile actions with the previous title")
        document.beforeInstallFileForCheck = nil
        window.setContentSize(NSSize(width: 700, height: 550))
        try expect(try await app.openFile(empty, in: document) === document, "open .Brewfile")
        try await LanguageServerCheck.wait("offer actions in an empty file") { button("Add all") != nil }
        button("Add all")?.performClick(nil)
        try expect(editor.string.hasPrefix("brew ") && !editor.string.contains("\"lib\""), "start an empty file without dependencies")
        try await LanguageServerCheck.wait("place the footer below the final empty line") {
            guard let refresh = button("Refresh"), let end = editor.laidOutFinalEmptyLineMetrics() else { return false }
            return refresh.frame.minY >= end.bounds.maxY - 0.5 && editor.bounds.contains(refresh.frame)
        }
        manyTools = true
        button("Refresh")?.performClick(nil)
        try await LanguageServerCheck.wait("extend the document for suggestions") {
            button("uv \"tool-100\"") != nil && editor.bounds.height > 3 * editor.visibleRect.height
        }
        guard let scroll = editor.enclosingScrollView else { throw Failure("find the editor scroll view") }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: editor.bounds.maxY - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try await LanguageServerCheck.wait("reach the last suggestion after scrolling past the text") {
            guard let last = button("uv \"tool-199\"") else { return false }
            return editor.visibleRect.contains(last.frame) && button("uv \"tool-100\"") == nil
        }
        button("uv \"tool-199\"")?.performClick(nil)
        try expect(editor.string.hasSuffix("\nuv \"tool-199\"\n"), "add the correct package from a recycled button")
        print("Edit passed its isolated Brewfile checks.")
    }
}
