import AppKit

@MainActor
enum HeaderCheck {
    static func fileIcon(in document: DocumentWindow) -> NSImageView? {
        fileTitle(in: document.window)?.arrangedSubviews.compactMap { $0 as? NSImageView }.first
    }

    private static func fileTitle(in window: NSWindow) -> NSStackView? {
        window.documentHeader?.fileTitle
    }

    static func folderButton(in window: NSWindow) -> NSButton? {
        fileTitle(in: window)?.views.compactMap { $0 as? NSButton }.first
    }

    static func panelControlWidth(in window: NSWindow) throws -> CGFloat {
        window.layoutIfNeeded()
        guard let left = window.documentHeader?.leftHeader, let right = window.documentHeader?.rightHeader,
              left.window === window, right.window === window else { throw Failure("measure the two pinned panel controls") }
        // An open sidebar or inspector provides its own toolbar space for its pinned control.
        let sidebarOpen = !left.content.isHiddenOrHasHiddenAncestor
        let inspectorOpen = !right.content.isHiddenOrHasHiddenAncestor
        let leftSlot = sidebarOpen ? 0 : left.toggle.bounds.width + 8
        return ceil(leftSlot + (inspectorOpen ? 0 : right.toggle.bounds.width))
    }

    private static func fileLabel(in window: NSWindow) -> NSTextField? {
        fileField("Filename", in: window)
    }

    private static func fileField(_ name: String, in window: NSWindow) -> NSTextField? {
        fileTitle(in: window)?.arrangedSubviews.first { $0.identifier?.rawValue == "Edit.DocumentHeader.\(name)" } as? NSTextField
    }

    static func run(in app: Edit, capture: (NSWindow) throws -> Void = { _ in }) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Header check \(UUID())")
        let folder = root.appending(path: "Project")
        let another = root.appending(path: "A")
        let sourceDirectory = folder.appending(path: "Sources")
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: another, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDirectory.appending(path: "Helpers"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDirectory.appending(path: "Main.swift")
        let sibling = sourceDirectory.appending(path: "Notes.txt")
        let destination = another.appending(path: "Destination.txt")
        let destinationText = "Another project\n"
        let sourceText = "func main() {\n    print(\"Hello\")\n}\n"
        try Data(sourceText.utf8).write(to: source)
        try Data("Notes\n".utf8).write(to: sibling)
        try Data(destinationText.utf8).write(to: destination)
        try Data("Finder metadata".utf8).write(to: sourceDirectory.appending(path: ".DS_Store"))
        try Data("Different directory".utf8).write(to: folder.appending(path: "README.md"))
        try Data("Nested file".utf8).write(to: sourceDirectory.appending(path: "Helpers/Helper.swift"))

        let document = app.makeDocument()
        defer { document.window.close() }
        document.window.layoutIfNeeded()
        let initialHeaderHeight = document.window.frame.height - document.window.contentLayoutRect.maxY
        try expect(fileIcon(in: document)?.image != nil, "an untitled buffer has a visible language icon")
        for sidebarVisible in [false, true, false] {
            if document.isSidebarVisible != sidebarVisible { document.performFind(.toggleSidebar) }
            document.window.layoutIfNeeded()
            guard let icon = fileIcon(in: document), let title = fileTitle(in: document.window) else {
                throw Failure("an untitled window has a document title")
            }
            let inset = icon.convert(icon.bounds, to: title).minX - title.bounds.minX
            try expect(abs(inset - 8) < 0.5,
                       "an untitled title has an 8-point inset with the sidebar visible: \(sidebarVisible) (\(inset) pt)")
        }
        _ = try await app.openFile(another, in: document)
        _ = try await app.openFile(destination, in: document)
        _ = try await app.openFile(folder, in: document)
        _ = try await app.openFile(source, in: document)

        document.window.layoutIfNeeded()
        guard let folderTitle = folderButton(in: document.window), let fileTitle = fileLabel(in: document.window),
              let path = fileField("Path", in: document.window), let caret = fileField("Caret", in: document.window),
              let icon = fileIcon(in: document) else { throw Failure("the header shows the folder, icon, path, and caret") }
        try expect(folderTitle.title == "Project" && fileTitle.stringValue == "Main.swift",
                   "the folder appears before the file name")
        document.editor.setSelectedRange(NSRange(location: 26, length: 0))
        document.window.layoutIfNeeded()
        let folderFrame = folderTitle.convert(folderTitle.bounds, to: nil)
        let iconFrame = icon.convert(icon.bounds, to: nil)
        let pathFrame = path.convert(path.bounds, to: nil)
        let nameFrame = fileTitle.convert(fileTitle.bounds, to: nil)
        let caretFrame = caret.convert(caret.bounds, to: nil)
        let iconGap = nameFrame.minX - iconFrame.maxX
        try expect(pathFrame.minX > folderFrame.maxX && pathFrame.maxX <= iconFrame.minX + 2 && (-2...3).contains(iconGap),
                   "place the directory between the project button and the file icon (\(folderFrame), \(pathFrame), \(iconFrame), \(nameFrame))")
        try capture(document.window)
        try expect(!path.isHidden && path.stringValue == "Sources/" && path.toolTip == FileBuffer.canonicalURL(source).path &&
                   abs(caretFrame.minX - nameFrame.maxX) <= 4 && caret.stringValue == ":2:13" && !caret.isHidden,
                   "join the filename and caret suffix after the directory and icon (\(nameFrame), \(caretFrame))")
        let headerHeight = document.window.frame.height - document.window.contentLayoutRect.maxY
        let textFrames = [pathFrame, nameFrame, caretFrame]
        try expect(abs(headerHeight - initialHeaderHeight) <= 0.5 && textFrames.allSatisfy { abs($0.midY - nameFrame.midY) <= 1 },
                   "keep the document address on one line within the original toolbar height")
        let buttonCenter = folderTitle.convert(NSPoint(x: folderTitle.bounds.midX, y: folderTitle.bounds.midY), to: nil)
        try expect(EditApplication.clickCursor(in: document.window, at: buttonCenter) === NSCursor.pointingHand,
                   "the project button shows a pointing hand")
        try titleClick(folderTitle, in: document.window, type: .leftMouseDown)
        try expect(document.titleBar.agentContextMenu?.title == "Recent Worktrees",
                   "activating the project button opens recent worktrees")
        guard let frameView = document.window.contentView?.superview else { throw Failure("the title is in a window frame") }
        for view in [folderTitle, icon, fileTitle] as [NSView] {
            let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            let hit = frameView.hitTest(view.convert(center, to: frameView.superview))
            try expect(hit === view || hit?.isDescendant(of: view) == true,
                       "AppKit routes pointer events to the visible part of the title (\(type(of: view)), hit \(hit.map { String(describing: type(of: $0)) } ?? "none"))")
        }
        let primaryMenu = document.titleBar.agentContextMenu
        try titleClick(folderTitle, in: document.window)
        guard let recentWorktrees = document.titleBar.agentContextMenu, recentWorktrees !== primaryMenu else {
            throw Failure("a secondary click on the folder title opens recent worktrees")
        }
        let folderPaths = recentWorktrees.items.filter { !$0.isAlternate }.compactMap { ($0.representedObject as? URL)?.lastPathComponent }
        try expect(Array(folderPaths.prefix(2)) == ["Project", "A"], "folder menu shows recent worktrees")
        try expect(recentWorktrees.items.first?.state == .on, "the folder menu marks the current project")
        try expect(recentWorktrees.items.allSatisfy { $0.image != nil && $0.preferredImageVisibility == .visible },
                   "all recent worktrees show icons on macOS 27")
        try titleClick(fileTitle, in: document.window, type: .leftMouseDown)
        try await waitFor("a primary click on the file title opens sibling files") {
            document.titleBar.agentContextMenu?.title == "Files in This Folder"
        }
        guard let siblings = document.titleBar.agentContextMenu else { throw Failure("the file menu is available") }
        let siblingTitles = siblings.items.map(\.title)
        try expect(siblingTitles == ["Main.swift", "Notes.txt"],
                   "file menu shows files next to the current file (\(siblingTitles))")
        try expect(siblings.items[0].state == .on, "the file menu marks the current file")
        try expect(siblings.items.allSatisfy { $0.image != nil && $0.preferredImageVisibility == .visible },
                   "all sibling files show icons on macOS 27")

        try await checkHeaderFileMenu(in: document, name: fileTitle)
        try await checkFullScreenHeader(in: document)

        let count = app.documents.count
        siblings.performActionForItem(at: 1)
        try await waitFor("a sibling opens in the same window") {
            document.fileURL?.lastPathComponent == "Notes.txt" && app.documents.count == count
        }
        guard let otherItem = recentWorktrees.items.first(where: {
            !$0.isAlternate && ($0.representedObject as? URL)?.lastPathComponent == "A"
        }) else { throw Failure("the other worktree is available in the header") }
        let otherIndex = recentWorktrees.index(of: otherItem)
        guard let alternate = recentWorktrees.item(at: otherIndex + 1) else { throw Failure("find the Option alternate") }
        try expect(alternate.isAlternate && alternate.keyEquivalentModifierMask == .option &&
                   (alternate.representedObject as? URL) == (otherItem.representedObject as? URL),
                   "the recent worktree has an Option alternate")
        let otherRoot = FileBuffer.canonicalURL(another).path
        let destinationURL = FileBuffer.canonicalURL(destination)
        let currentRoot = FileBuffer.canonicalURL(folder).path
        let oldTitle = document.window.title
        recentWorktrees.performActionForItem(at: otherIndex + 1)
        func alternateWindow() -> DocumentWindow? {
            app.documents.first { $0 !== document && $0.folderURL?.path == otherRoot && $0.fileURL == destinationURL }
        }
        do {
            try await waitFor("the Option alternate opens the remembered file in another window") { alternateWindow() != nil }
            defer { alternateWindow()?.window.close() }
            try expect(app.documents.count == count + 1 && document.folderURL?.path == currentRoot &&
                       document.fileURL == FileBuffer.canonicalURL(sibling), "the Option alternate preserves the source project and file")
        }

        do {
            let (pending, release) = AsyncStream<Void>.makeStream()
            var staged = false
            document.beforeInstallFileForCheck = { file in
                guard file.url == destinationURL else { return }
                staged = true
                for await _ in pending { break }
            }
            defer { release.finish(); document.beforeInstallFileForCheck = nil }
            recentWorktrees.performActionForItem(at: otherIndex)
            try await waitFor("the plain item prepares the other project in this window") { staged }
            document.window.layoutIfNeeded()
            try expect(app.documents.count == count && document.folderURL?.path == currentRoot &&
                       document.window.title == oldTitle && folderButton(in: document.window)?.title == "Project" &&
                       Self.fileLabel(in: document.window)?.stringValue == "Notes.txt" && document.editor.string == "Notes\n",
                       "keep the source project, title, and text visible while the switch is pending")
            release.finish()
            try await waitFor("the remembered file opens in the source window") { document.fileURL == destinationURL }
            document.window.layoutIfNeeded()
            try expect(app.documents.count == count && document.folderURL?.path == otherRoot &&
                       document.window.title.hasSuffix("Destination.txt") && folderButton(in: document.window)?.title == "A" &&
                       Self.fileLabel(in: document.window)?.stringValue == "Destination.txt" && document.editor.string == destinationText,
                       "show the new project, title, and text together in the original window")
        }
        document.closeDocument()
        try await waitFor("close the file in the new project") { document.showsEmptyFolder }
        document.window.layoutIfNeeded()
        let visibleTitleViews = Self.fileTitle(in: document.window)?.arrangedSubviews.filter { !$0.isHiddenOrHasHiddenAncestor }
        try expect(document.showsEmptyFolder && visibleTitleViews?.count == 1 &&
                   visibleTitleViews?.first is NSButton,
                   "an empty project shows only its folder title")
        await document.newBuffer()
        document.window.layoutIfNeeded()

        guard let icon = fileIcon(in: document) else { throw Failure("the file shows a language icon") }
        try titleClick(icon, in: document.window, type: .leftMouseDown)
        try expect(document.titleBar.fileSettingsPopoverForCheck != nil, "the icon opens settings for an untitled buffer")

        document.performFind(.toggleSidebar)
        document.window.layoutIfNeeded()
        try expect(folderButton(in: document.window)?.title == "A" && folderButton(in: document.window)?.window === document.window
                   && fileLabel(in: document.window)?.stringValue == "Untitled" && fileIcon(in: document)?.image != nil,
                   "the folder, file and language icon remain in the toolbar alongside the sidebar")

        document.toggleSidebarFocus(.worktree)
        document.window.layoutIfNeeded()
        guard let split = document.window.contentViewController as? NSSplitViewController,
              let sidebar = split.splitViewItems.first?.viewController.view,
              let visibleFolder = folderButton(in: document.window) else { throw Failure("the folder title sits next to the sidebar") }
        let divider = sidebar.convert(sidebar.bounds, to: nil).maxX
        let gutter = visibleFolder.convert(visibleFolder.bounds, to: nil).minX - divider
        try expect((10...18).contains(gutter), "the folder title clears the sidebar divider (\(gutter) pt)")
        try titleClick(visibleFolder, in: document.window, controlClick: true)
        try expect(document.titleBar.agentContextMenu?.title == "Recent Worktrees",
                   "Control-click opens recent worktrees beside Worktree")

        document.performFind(.toggleSidebar)
        document.window.layoutIfNeeded()
        try expect(!document.isSidebarVisible && visibleFolder.window === document.window && !visibleFolder.isHiddenOrHasHiddenAncestor,
                   "the project button remains visible after closing the sidebar")
        document.performFind(.toggleSidebar)

        let longFolder = root.appending(path: String(repeating: "Long folder name ", count: 7) + "project")
        let longFile = longFolder.appending(path: String(repeating: "File name ", count: 8) + "example.txt")
        try FileManager.default.createDirectory(at: longFolder, withIntermediateDirectories: true)
        try Data("A long filename".utf8).write(to: longFile)
        _ = try await app.openFile(longFolder, in: document)
        _ = try await app.openFile(longFile, in: document)
        var frame = document.window.frame
        frame.size.width = 480
        document.window.setFrame(frame, display: false)
        document.window.layoutIfNeeded()
        guard let compactIcon = fileIcon(in: document) else { throw Failure("the compact toolbar has a language icon") }
        let rect = compactIcon.convert(compactIcon.bounds, to: nil)
        try expect(compactIcon.window === document.window && rect.width > 0 && rect.minX >= 0 &&
                   rect.maxX <= document.window.frame.width,
                   "the file icon stays visible with long names in a narrow window (\(rect), window width \(document.window.frame.width), attached \(compactIcon.window === document.window))")

        // Keep the folder title the same while measuring without a language server button.
        let widthFolder = root.appending(path: "Title width/Project")
        try FileManager.default.createDirectory(at: widthFolder, withIntermediateDirectories: true)
        try await checkFileTitleWidth(in: app, folder: widthFolder)
        try await checkProjectButtonDuringResize(in: app, root: root, sidebarOpen: true)
        try await checkProjectButtonDuringResize(in: app, root: root, sidebarOpen: false)
        try await checkMetadataTransition(in: app, folder: folder, source: source, text: sourceText, root: root)
        try await checkFileSettings(in: app, root: root)
    }

    private static func checkFileSettings(in app: Edit, root: URL) async throws {
        let spaces = root.appending(path: "Spaces.txt")
        let tabs = root.appending(path: "Tabs.txt")
        let sample = "root\n  child\n    grandchild\n"
        try sample.write(to: spaces, atomically: true, encoding: .utf8)
        try "root\n\tchild\n\t\tgrandchild\n".write(to: tabs, atomically: true, encoding: .utf8)
        let tabFile = FileBuffer.canonicalURL(tabs)
        app.fileIndentation[tabFile] = try checkStoredIndentation(for: tabFile)
        let document = app.makeDocument()
        defer { document.window.close() }
        _ = try await app.openFile(spaces, in: document)
        let window = document.window
        let editor = document.editor
        try expect(editor.indentationSettings == Indentation(style: .spaces, width: 2), "detect two-space indentation on open")
        window.layoutIfNeeded()
        guard let icon = fileIcon(in: document) else { throw Failure("file settings have a file icon anchor") }
        let point = icon.convert(NSPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: nil)
        try expect(EditApplication.clickCursor(in: window, at: point) === NSCursor.pointingHand,
                   "the file settings icon displays the pointing hand")
        try titleClick(icon, in: window, type: .leftMouseDown)
        func find(_ identifier: String, in view: NSView) -> NSView? {
            if view.identifier?.rawValue == identifier { return view }
            return view.subviews.lazy.compactMap { find(identifier, in: $0) }.first
        }
        guard let content = document.titleBar.fileSettingsPopoverForCheck,
              let language = find("Edit.FileSettings.LanguageMode", in: content) as? NSButton,
              let style = find("Edit.FileSettings.IndentStyle", in: content) as? ModeSelector,
              let width = find("Edit.FileSettings.TabWidth", in: content) as? ModeSelector,
              let wrap = find("Edit.FileSettings.WordWrap", in: content) as? NSSwitch,
              let unicodeInput = find("Edit.FileSettings.UnicodeInput", in: content) as? NSSwitch,
              let cleanup = find("Edit.FileSettings.CleanUpOnSave", in: content) as? NSSwitch,
              let wrapMenuItem = NSApp.mainMenu?.item(withTitle: "View")?.submenu?.item(withTitle: "Toggle Word Wrap"),
              let wrapMenuAction = wrapMenuItem.action else {
            throw Failure("clicking the file icon opens file settings")
        }
        func choices(_ selector: ModeSelector) -> [String] {
            selector.subviews.compactMap { ($0 as? NSButton)?.title }
        }
        try expect(!window.isVisible && language.title == SyntaxLanguage.plainText.displayName &&
                   choices(style) == ["Auto", "Tabs", "Spaces"] && choices(width) == ["Auto", "2", "4"] &&
                   style.selectedSegment == 0 && width.selectedSegment == 0 && wrap.state == .off &&
                   unicodeInput.state == .off && cleanup.state == .on,
                   "show automatic indentation, the current language, and the default switches on first open")
        content.layoutSubtreeIfNeeded()
        let controls: [NSView] = [language, style, width, wrap, unicodeInput, cleanup]
        let rows = controls.reduce(NSRect.null) { $0.union($1.convert($1.bounds, to: content)) }
        try expect(!rows.isEmpty && rows.minY > content.bounds.minY && rows.maxY < content.bounds.maxY,
                   "leave space above and below the controls on first open (\(rows) in \(content.bounds))")
        let wrapFrame = wrap.convert(wrap.alignmentRect(forFrame: wrap.bounds), to: content)
        let cleanupFrame = cleanup.convert(cleanup.alignmentRect(forFrame: cleanup.bounds), to: content)
        let widthFrame = width.convert(width.bounds, to: content)
        try expect(wrapFrame.midX > widthFrame.midX && abs(wrapFrame.maxX - widthFrame.maxX) < 1 &&
                   abs(cleanupFrame.maxX - widthFrame.maxX) < 1,
                   "wrap and cleanup switches sit at the trailing edge of the settings column")
        func toggleUnicodeInput(_ state: NSControl.StateValue) {
            unicodeInput.state = state
            _ = unicodeInput.sendAction(unicodeInput.action, to: unicodeInput.target)
        }
        toggleUnicodeInput(.on)
        try expect(editor.isUnicodeInputEnabled && document.resolvedSyntaxLanguage == .plainText && !window.isDocumentEdited,
                   "enable Unicode input without changing language or editing the file")
        cleanup.state = .off
        _ = cleanup.sendAction(cleanup.action, to: cleanup.target)
        try expect(!document.isSaveCleanupEnabled && !window.isDocumentEdited, "disable cleanup for this file without editing it")
        width.buttonForCheck(at: 2).performClick(nil)
        try expect(style.selectedSegment == 0 && document.indentationOverride == .init(width: 4) &&
                   editor.indentationSettings == .init(style: .spaces, width: 4),
                   "choosing a tab width leaves indentation style automatic")
        style.buttonForCheck(at: 1).performClick(nil)
        language.performClick(nil)
        try app.checkHeaderLanguagePicker(in: document)
        try titleClick(icon, in: window, type: .leftMouseDown)
        wrap.state = .on
        _ = wrap.sendAction(wrap.action, to: wrap.target)
        try expect(document.resolvedSyntaxLanguage == .rust && language.title == SyntaxLanguage.rust.displayName &&
                   editor.indentationSettings == Indentation(style: .tabs, width: 4) && editor.wrapsWords &&
                   editor.string == sample && !window.isDocumentEdited,
                   "changing file settings applies them without rewriting the file")
        try expect(app.validateUserInterfaceItem(wrapMenuItem) && wrapMenuItem.state == .on &&
                   NSApp.sendAction(wrapMenuAction, to: wrapMenuItem.target, from: wrapMenuItem),
                   "the View menu reflects the popover setting and switches wrapping off")
        try expect(!editor.wrapsWords && wrap.state == .off, "the popover reflects a change from the View menu")
        wrap.state = .on
        _ = wrap.sendAction(wrap.action, to: wrap.target)
        _ = try await app.openFile(tabs, in: document)
        try titleClick(icon, in: window, type: .leftMouseDown)
        try expect(document.resolvedSyntaxLanguage == .plainText && language.title == SyntaxLanguage.plainText.displayName &&
                   document.detectedIndentation == Indentation(style: .tabs, width: 4) &&
                   !editor.wrapsWords && wrap.state == .off && unicodeInput.state == .off && cleanup.state == .on,
                   "a different file keeps its own settings")
        try expect(editor.indentationSettings == .init(style: .tabs, width: 3) && width.selectedSegment == -1,
                   "opening settings preserves a three-column file without selecting another width")
        width.buttonForCheck(at: 1).performClick(nil)
        try expect(editor.indentationSettings == Indentation(style: .tabs, width: 2) && width.selectedSegment == 1,
                   "choosing two columns replaces the legacy width")
        document.setSyntaxLanguage(.lean)
        try expect(unicodeInput.state == .on, "Lean enables Unicode input by default")
        toggleUnicodeInput(.off)
        _ = try await app.openFile(spaces, in: document)
        try titleClick(icon, in: window, type: .leftMouseDown)
        try expect(language.title == SyntaxLanguage.rust.displayName && document.resolvedSyntaxLanguage == .rust &&
                   style.selectedSegment == 1 && width.selectedSegment == 2 && wrap.state == .on && unicodeInput.state == .on &&
                   editor.indentationSettings == Indentation(style: .tabs, width: 4) && editor.wrapsWords && cleanup.state == .off,
                   "reopening the file restores its settings in the editor and popover")
        width.buttonForCheck(at: 0).performClick(nil)
        try expect(document.indentationOverride == .init(style: .tabs) && style.selectedSegment == 1 &&
                   editor.indentationSettings == .init(style: .tabs, width: 2),
                   "automatic width uses the file's detected two columns and keeps explicit tabs")
        style.buttonForCheck(at: 2).performClick(nil)
        try expect(document.indentationOverride == .init(style: .spaces) && width.selectedSegment == 0,
                   "the Spaces segment preserves automatic width")
        width.buttonForCheck(at: 2).performClick(nil)
        style.buttonForCheck(at: 0).performClick(nil)
        try expect(document.indentationOverride == .init(width: 4) && width.selectedSegment == 2 &&
                   editor.indentationSettings == .init(style: .spaces, width: 4),
                   "automatic style restores detected spaces and keeps an explicit width")
        width.buttonForCheck(at: 0).performClick(nil)
        try expect(document.indentationOverride == .init() && editor.indentationSettings == .init(style: .spaces, width: 2),
                   "both Auto segments restore the file's detected indentation")
        _ = try await app.openFile(tabs, in: document)
        try titleClick(icon, in: window, type: .leftMouseDown)
        try expect(document.resolvedSyntaxLanguage == .lean && unicodeInput.state == .off,
                   "reopening a Lean buffer respects an explicit opt-out")
        func type(_ text: String) {
            for character in text {
                editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        type(#"\alpha"#)
        try expect(editor.string.hasSuffix(#"\alpha"#), "disabled Lean input leaves abbreviations intact")
        document.setSyntaxLanguage(.plainText)
        toggleUnicodeInput(.on)
        type(#"\alpha\to"#)
        editor.insertTab(nil)
        try expect(editor.string.hasSuffix("α→"), "complete Unicode symbols immediately and with Tab in plain text")
        type(#"\al"#)
        toggleUnicodeInput(.off)
        toggleUnicodeInput(.on)
        type("pha")
        try expect(editor.string.hasSuffix(#"\alpha"#), "turning off Unicode input cancels a pending abbreviation")
    }

    private static func checkStoredIndentation(for file: URL) throws -> IndentationOverride {
        let suite = "dev.edit-swift.indentation-check.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("create isolated file settings") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = [file.path: Indentation(style: .tabs, width: 3)]
        defaults.set(try JSONEncoder().encode(archive), forKey: "fileIndentationOverrides")
        let store = FileIndentationOverrides(defaults: defaults)
        let legacy = store[file]
        try expect(legacy == .init(style: .tabs, width: 3), "read the previously saved three-column override")
        for partial in [IndentationOverride(style: .tabs), .init(width: 4), .init()] {
            store[file] = partial
            try expect(FileIndentationOverrides(defaults: defaults)[file] == partial,
                       "reloading settings preserves which indentation options are automatic")
        }
        return legacy
    }

    private static func checkMetadataTransition(in app: Edit, folder: URL, source: URL, text: String, root: URL) async throws {
        let outside = root.appending(path: "Outside.txt")
        let outsideText = "First\r\n👍🏽e\u{301}\tZ\n"
        try Data(outsideText.utf8).write(to: outside)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        _ = try await app.openFile(folder, in: document)
        _ = try await app.openFile(outside, in: document)
        let editor = document.editor
        document.chooseIndentation(.init(style: .tabs, width: 8))
        let left = NSRange(location: 1, length: 0)
        let right = NSRange(location: ("First\r\n👍🏽e\u{301}\t" as NSString).length, length: 1)
        editor.setCaretSelections([left, right], primaryAffinity: .upstream)
        let prefix = FileBuffer.canonicalURL(root).path + "/"
        try expect(fileField("Path", in: window)?.stringValue == prefix && fileField("Caret", in: window)?.stringValue == ":2:4",
                   "an external file uses its directory and the active end of the primary selection counts characters")
        editor.setCaretSelections([NSRange(location: right.upperBound, length: 0)])
        _ = try await app.openFile(source, in: document)
        editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        let (pending, release) = AsyncStream<Void>.makeStream()
        var staged = false
        document.beforeInstallFileForCheck = { _ in
            staged = true
            for await _ in pending { break }
        }
        let opening = Task { try await app.openFile(outside, in: document) }
        defer {
            document.beforeInstallFileForCheck = nil
            release.finish()
            opening.cancel()
        }
        try await waitFor("hold an incoming file before presentation") { staged }
        window.layoutIfNeeded()
        try expect(editor.string == text && fileLabel(in: window)?.stringValue == "Main.swift" &&
                   fileField("Path", in: window)?.stringValue == "Sources/" && fileField("Caret", in: window)?.stringValue == ":4:1" &&
                   editor.indentationSettings == Indentation(style: .spaces, width: 4),
                   "the pending switch keeps the previous text, path, filename, and caret together")
        release.finish()
        _ = try await opening.value
        window.layoutIfNeeded()
        try expect(editor.string == outsideText && fileLabel(in: window)?.stringValue == "Outside.txt" &&
                   fileField("Path", in: window)?.stringValue == prefix && fileField("Caret", in: window)?.stringValue == ":2:5" &&
                   editor.indentationSettings == Indentation(style: .tabs, width: 8),
                   "the destination shows its own path and restored position (\(fileField("Caret", in: window)?.stringValue ?? "none"))")
        editor.insertNewline(nil)
        let afterEdit = fileField("Caret", in: window)?.stringValue
        try expect(afterEdit == ":3:1", "inserting a newline updates the caret position (\(afterEdit ?? "none"))")

        document.beforeInstallFileForCheck = nil
        _ = try await app.openFile(folder.appending(path: "README.md"), in: document)
        window.layoutIfNeeded()
        guard let path = fileField("Path", in: window), let caret = fileField("Caret", in: window),
              let filename = fileLabel(in: window) else { throw Failure("find the root file's header labels") }
        let caretY = caret.convert(caret.bounds, to: nil).midY
        let filenameY = filename.convert(filename.bounds, to: nil).midY
        try expect(path.isHidden && !caret.isHiddenOrHasHiddenAncestor && abs(caretY - filenameY) <= 1,
                   "center the caret beside a root filename when its directory is omitted")
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        document.setMarkdownPreview(true, focus: false)
        try expect(fileField("Caret", in: window)?.isHidden == true, "the rendered Markdown header hides the source caret")
        document.setMarkdownPreview(false, focus: false)
        try expect(fileField("Caret", in: window)?.stringValue == ":1:4" && fileField("Caret", in: window)?.isHidden == false,
                   "returning to Markdown source shows its caret position again")
    }

    private static func checkProjectButtonDuringResize(in app: Edit, root: URL, sidebarOpen: Bool) async throws {
        let folder = root.appending(path: sidebarOpen ? "Worktree open/pdtest" : "Worktree closed/pdtest")
        let directory = folder.appending(path: "lib/playdate/graphics")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "tilemap.zig")
        if !sidebarOpen { try Data().write(to: folder.appending(path: "build.zig")) }
        let contents = String(repeating: "\n", count: 68) + "// " + String(repeating: "a", count: 24)
        try Data(contents.utf8).write(to: source)
        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        var frame = NSRect(x: -10_000, y: -10_000, width: 676, height: 480)
        window.setFrame(frame, display: false)
        _ = try await app.openFile(folder, in: document)
        _ = try await app.openFile(source, in: document)
        document.editor.setSelectedRange(NSRange(location: contents.utf16.count, length: 0))
        if sidebarOpen {
            document.toggleSidebarFocus(.worktree)
            document.documentSplitView.setPosition(279, ofDividerAt: 0)
        } else {
            if document.isSidebarVisible { document.performFind(.toggleSidebar) }
            try await waitFor("the Zig project shows Language Servers beside its title") {
                document.languageFeatures.statusButton.window === window
            }
        }
        window.layoutIfNeeded()
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive,
              let toolbar = window.documentHeader,
              let file = toolbar.fileTitle,
              let button = folderButton(in: window), let path = fileField("Path", in: window) else {
            throw Failure("prepare an isolated project window for live toolbar layout")
        }
        try expect(document.isSidebarVisible == sidebarOpen && fileField("Caret", in: window)?.stringValue == ":69:28",
                   "open the nested Zig file at the recorded caret position")
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        CATransaction.flush()
        try await waitFor("the project button appears at its natural size") {
            guard let layer = button.layer?.presentation() else { return false }
            return abs(layer.convert(layer.bounds, to: nil).width - button.intrinsicContentSize.width) <= 1
        }
        var truncated = false
        var hidPath = false
        let full = button.intrinsicContentSize
        let leading = button.convert(button.bounds, to: nil).minX
        guard let initialLayer = button.layer?.presentation() else { throw Failure("measure the rendered project button") }
        let renderedLeading = initialLayer.convert(initialLayer.bounds, to: nil).minX
        let tolerance = 0.5 / window.backingScaleFactor
        let controlsWidth = Int(try panelControlWidth(in: window)) + 8
        let widths = sidebarOpen ? [650, 632, 613, 579, 550, 595, 644, 545, 676, 535, 520, 510, 500, 490, 480, 676]
            : Array(stride(from: 430, through: 320, by: -2)) + Array(stride(from: 320, through: 430, by: 3))
        for titleAreaWidth in widths {
            let width = titleAreaWidth + controlsWidth
            let previousWidth = button.bounds.width
            frame.size.width = CGFloat(width)
            window.setFrame(frame, display: true)
            // Capture the first layout before AppKit can restore the width on the next frame.
            try expect(!file.isHiddenOrHasHiddenAncestor && button.window === window && !button.isHiddenOrHasHiddenAncestor,
                       "keep the project button visible on the first layout at \(width) pt")
            let shouldFit = !sidebarOpen || titleAreaWidth >= 510
            if !sidebarOpen {
                let firstLeading = button.convert(button.bounds, to: nil).minX
                try expect(abs(firstLeading - leading) < tolerance,
                           "keep the project button at \(leading) pt on resize to \(width) pt (got \(firstLeading))")
            }
            let firstWidth = button.bounds.width
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
            hidPath = hidPath || path.isHidden
            truncated = truncated || (!path.isHidden && path.bounds.width + 1 < path.intrinsicContentSize.width)
            guard let layer = button.layer?.presentation() else { throw Failure("the project button lost its backing layer") }
            let rendered = layer.convert(layer.bounds, to: nil)
            if !sidebarOpen {
                try expect(abs(rendered.minX - renderedLeading) < tolerance,
                           "keep the rendered project button at its leading edge at \(width) pt (\(rendered.minX), expected \(renderedLeading))")
            }
            let expectedWidth = shouldFit ? full.width : button.bounds.width
            let transition = min(previousWidth, expectedWidth)...max(previousWidth, expectedWidth)
            try expect(transition.contains(firstWidth),
                       "resize the project button from \(previousWidth) to \(expectedWidth) pt without a dip (first layout \(firstWidth) at \(width) pt)")
            try expect(abs(rendered.width - expectedWidth) < tolerance && abs(rendered.height - full.height) < tolerance,
                       "keep the project button at its fitted size during resize to \(width) pt (\(rendered.size), expected \(expectedWidth) x \(full.height))")
        }
        try expect(truncated && hidPath, "resize through the widths where the path truncates and disappears")
    }

    private static func checkFileTitleWidth(in app: Edit, folder: URL) async throws {
        let short = folder.appending(path: "build.txt")
        let longer = folder.appending(path: "windows_tests.txt")
        let wide = folder.appending(path: "project-configuration-for-a-wide-editor.txt.txt")
        for url in [short, longer, wide] { try Data("Sample\n".utf8).write(to: url) }

        let document = app.makeDocument()
        let window = document.window
        defer { window.close() }
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 1072, height: 630), display: false)
        _ = try await app.openFile(folder, in: document)
        _ = try await app.openFile(short, in: document)
        document.toggleSidebarFocus(.worktree)
        document.restoreTerminal(DocumentTerminalState(
            panel: TerminalPanelState(dock: .right, spaces: [], selectedSpace: nil, nextSpaceNumber: 1),
            sizes: TerminalDockSizes(rightWidth: 425), isVisible: true, wasFocused: false
        ))
        window.layoutIfNeeded()
        let split = document.documentSplitView
        guard document.worktreeSidebar != nil, document.isTerminalDockedRight,
              let leading = split.arrangedSubviews.first, let terminal = split.arrangedSubviews.last else {
            throw Failure("put the file title between Worktree and the terminal sidebar")
        }
        let divider = split.arrangedSubviews.count - 2
        split.setPosition(219, ofDividerAt: 0)
        split.setPosition(636, ofDividerAt: divider)
        window.layoutIfNeeded()
        let leadingEdge = split.convert(leading.bounds, from: leading).maxX
        let terminalDivider = split.convert(terminal.bounds, from: terminal).minX - split.dividerThickness

        func expectTitle(_ url: URL, fits: Bool) throws {
            window.layoutIfNeeded()
            guard let label = fileLabel(in: window), label.stringValue == url.lastPathComponent,
                  label.window === window, !label.isHiddenOrHasHiddenAncestor else {
                throw Failure("show the current file in the visible title")
            }
            let width = label.visibleRect.intersection(label.bounds).width
            let naturalWidth = label.intrinsicContentSize.width
            try expect((width + 0.5 >= naturalWidth) == fits,
                       "use the available title width for \(url.lastPathComponent) (\(width) of \(naturalWidth) points)")
        }

        for url in [longer, wide] {
            _ = try await app.openFile(url, in: document)
            try expectTitle(url, fits: true)
        }
        split.setPosition(leadingEdge + 270, ofDividerAt: divider)
        try expectTitle(wide, fits: false)
        _ = try await app.openFile(longer, in: document)
        split.setPosition(terminalDivider, ofDividerAt: divider)
        try expectTitle(longer, fits: true)
        _ = try await app.openFile(wide, in: document)
        try expectTitle(wide, fits: true)

        // Resize in both directions with the same file open, without flushing the toolbar between moves.
        _ = try await app.openFile(longer, in: document)
        split.setPosition(leadingEdge + 170, ofDividerAt: divider)
        try expect(split.convert(terminal.bounds, from: terminal).minX < terminalDivider - 100,
                   "widen the terminal enough to compress the editor title")
        split.setPosition(terminalDivider, ofDividerAt: divider)
        try expectTitle(longer, fits: true)

        let nestedFolder = folder.appending(path: "Sources/Editor/Commands/Configuration")
        try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
        let nestedFile = nestedFolder.appending(path: "Brewfile")
        try Data("Sample\n".utf8).write(to: nestedFile)
        guard let right = window.documentHeader?.rightHeader?.toggle,
              right.window === window, right.visibleRect.contains(right.bounds) else {
            throw Failure("keep the right panel control visible alongside the file title")
        }
        let widePosition = terminalDivider + 65 + right.bounds.width
        split.setPosition(widePosition, ofDividerAt: divider)
        _ = try await app.openFile(nestedFile, in: document)
        try expectTitle(nestedFile, fits: true)
        guard let path = fileField("Path", in: window), let caret = fileField("Caret", in: window) else {
            throw Failure("the nested file has path and caret labels")
        }
        try expect(!path.isHidden && path.bounds.width + 0.5 >= path.intrinsicContentSize.width,
                   "the wide editor shows the complete relative path (\(path.bounds.width) of \(path.intrinsicContentSize.width) pt)")
        split.setPosition(leadingEdge + 320, ofDividerAt: divider)
        try expectTitle(nestedFile, fits: true)
        try expect(!path.isHidden && path.bounds.width + 0.5 < path.intrinsicContentSize.width && !caret.isHidden,
                   "the narrow editor truncates the path while keeping the filename and caret visible (\(path.bounds.width) pt)")
        split.setPosition(widePosition, ofDividerAt: divider)
        try expectTitle(nestedFile, fits: true)
        try expect(!path.isHidden && path.bounds.width + 0.5 >= path.intrinsicContentSize.width,
                   "the path expands again as the editor regains room")
    }

    private static func checkHeaderFileMenu(in document: DocumentWindow, name: NSTextField) async throws {
        let window = document.window
        if document.isSidebarVisible { document.performFind(.toggleSidebar) }
        try titleClick(name, in: window)
        guard let header = document.titleBar.agentContextMenu, let rename = header.item(withTitle: "Rename…") else {
            throw Failure("the title offers Worktree actions before opening the sidebar")
        }
        try expect(!document.isSidebarVisible, "opening the context menu leaves the sidebar closed")
        header.performActionForItem(at: header.index(of: rename))
        try await waitFor("Rename reveals the nested file and selects its basename in the Worktree row") {
            guard let editor = window.firstResponder as? NSTextView else { return false }
            return document.isSidebarVisible && editor.isFieldEditor && editor.string == "Main.swift" &&
                editor.selectedRange() == NSRange(location: 0, length: 4)
        }
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        guard let browser = document.worktreeSidebar, browser.outline.selectedRow >= 0,
              let rowMenu = browser.menu(at: browser.outline.selectedRow) else {
            throw Failure("compare the file title menu with the selected Worktree row")
        }
        try expect(header.items.map(\.title) == rowMenu.items.map(\.title) &&
                   header.items.map(\.isEnabled) == rowMenu.items.map(\.isEnabled),
                   "the header and Worktree offer the same file commands and access (header \(header.items.map(\.title)), row \(rowMenu.items.map(\.title)))")
        document.performFind(.toggleSidebar)
    }

    private static func checkFullScreenHeader(in document: DocumentWindow) async throws {
        let host = document.window
        document.startFullScreenCheck()
        defer { document.endFullScreenCheck() }
        guard let folder = folderButton(in: host), let file = fileLabel(in: host),
              let icon = fileTitle(in: host)?.arrangedSubviews.compactMap({ $0 as? NSImageView }).first,
              [folder, file, icon].allSatisfy({ $0.window === host }) else {
            throw Failure("the full-screen header hosts the real folder, file, and language icon")
        }

        for controlClick in [false, true] {
            let previous = document.titleBar.agentContextMenu
            try titleClick(folder, in: host, controlClick: controlClick)
            let recent = document.titleBar.agentContextMenu
            try expect(recent !== previous && recent?.title == "Recent Worktrees",
                       "opening recent worktrees from the full-screen header")
            for target in [file, icon] as [NSView] {
                try titleClick(target, in: host, controlClick: controlClick)
                guard let menu = document.titleBar.agentContextMenu, menu !== recent,
                      menu.item(withTitle: "Rename…")?.isEnabled == true,
                      menu.item(withTitle: "Copy Relative Path") != nil else {
                    throw Failure("open the Worktree file context menu from the full-screen header")
                }
            }
        }
        try titleClick(file, in: host, type: .leftMouseDown)
        try await waitFor("a plain click opens sibling files from the full-screen header") {
            document.titleBar.agentContextMenu?.items.map(\.title) == ["Main.swift", "Notes.txt"]
        }
        try titleClick(icon, in: host, type: .leftMouseDown)
        try expect(document.titleBar.fileSettingsPopoverForCheck != nil, "open file settings from the full-screen header")
    }

    private static func titleClick(_ view: NSView, in window: NSWindow, type: NSEvent.EventType = .rightMouseDown,
                                   controlClick: Bool = false) throws {
        let location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: controlClick ? .control : [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
            else { throw Failure("create a click in the title bar") }
            return event
        }
        if type == .leftMouseDown { NSApp.postEvent(try mouse(.leftMouseUp), atStart: true) }
        NSApp.sendEvent(try mouse(controlClick ? .leftMouseDown : type))
        if type == .leftMouseDown,
           let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(up)
        }
    }

    private static func waitFor(_ detail: String, condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(detail)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ detail: String) throws {
        guard condition() else { throw Failure(detail) }
    }

    private struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { "Title bar: \(detail)" }
    }
}
