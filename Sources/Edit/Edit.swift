import AppKit
import EditHost
import UniformTypeIdentifiers

struct OpenFilePreview: Sendable {
    let url: URL
    let identity: FileIdentity?
    let reason: String
    let details: FilePreviewDetails
    var mediaBacking: FilePreviewMediaBacking? = nil
    var allowsReveal = true
}

enum FileOpeningLocation {
    case position(LSPPosition)
    case symbol(LSPRange, from: NavigationHistory.Location?)

    var range: LSPRange {
        switch self {
        case .position(let position): LSPRange(start: position, end: position)
        case .symbol(let range, _): range
        }
    }

    @MainActor
    func reveal(_ caret: NSRange, in document: DocumentWindow) {
        switch self {
        case .position:
            document.revealFileCaret(caret)
        case .symbol(_, let origin):
            guard document.hasEditableTextDocument, document.editor.conflictEdits.isEmpty else { return }
            document.navigate(to: NSRange(location: caret.location, length: 0), from: origin)
        }
    }
}

enum OpenedFile: Sendable {
    case text(FileBuffer)
    case preview(OpenFilePreview)

    var url: URL {
        switch self {
        case .text(let file): file.url
        case .preview(let preview): preview.url
        }
    }

    var identity: FileIdentity? {
        switch self {
        case .text(let file): file.identity
        case .preview(let preview): preview.identity
        }
    }

    @MainActor
    func destination(focusEditor: Bool, scratch: ScratchFile? = nil, folder: URL? = nil,
                     filePosition: FileOpeningLocation? = nil) -> DocumentWindow.CloseDestination {
        switch self {
        case .text(let file):
            .buffer(file, focusEditor: focusEditor, scratch: scratch, folder: folder, filePosition: filePosition)
        case .preview(let preview):
            .preview(preview, focusEditor: focusEditor, folder: folder)
        }
    }
}

@_cdecl("edit_create_runtime_v1")
@MainActor
public func createEditorRuntime() -> UnsafeMutableRawPointer {
    Unmanaged.passRetained(Edit()).toOpaque()
}

@MainActor
final class Edit: NSObject, NSApplicationDelegate, NSUserInterfaceValidations, NSMenuDelegate, EditorRuntime {
    private struct OpenRequest {
        let document: DocumentWindow
        let generation: UInt64
        let mutationGeneration: UInt64
        let isWanted: () -> Bool
    }

    private struct ClosedFile {
        let time = ContinuousClock.now
        let url: URL
        let folder: URL?
        let markdown: EditorPosition?
        let revision: MarkdownRevisionRecord?
        let syntax: String?
        weak var document: DocumentWindow?
    }

#if EDIT_AGENT_CHECKS
    let isAgentCheck = CommandLine.arguments.dropFirst().first == "--agent-check"
    var holdSessionFileReadForCheck: ((URL) async -> Void)?
    var observeStartupPresentationForCheck: ((DocumentWindow) -> Void)?
    var observeOpenPresentationForCheck: ((DocumentWindow, Bool) -> Void)?
    var beforeCommitRuntimeForCheck: (() async -> Void)?
    var confirmRestartForCheck: ((NSAlert) -> NSApplication.ModalResponse)?
    var receivedExternalOpenForCheck = 0
    var externalOpenIdleForCheck: Bool { externalRequests.isEmpty && !processingExternalRequests }
    var externalOpenDeferredForCheck: Bool { !externalRequests.isEmpty && !processingExternalRequests }
#else
    let isAgentCheck = false
#endif
    private lazy var sessionStore: SessionStore = isAgentCheck
        ? SessionStore(url: storageFolder.appending(path: "session.json"))
        : .application()
    lazy var draftRecovery = DraftRecoveryStore(directory: storageFolder.appending(path: "DraftRecovery", directoryHint: .isDirectory))
    private static let tabsPreference = "openNewWindowsInTabs"
    private lazy var openNewWindowsInTabs = !isAgentCheck && UserDefaults.standard.bool(forKey: Self.tabsPreference)
    lazy var brewState = BrewState(isolated: isAgentCheck)
    lazy var syntaxOverrides = SyntaxLanguageOverrides(defaults: isAgentCheck ? nil : .standard)
    lazy var leanGoalPreferences = LeanGoalPreferences(defaults: isAgentCheck ? nil : .standard)
    lazy var fileWordWrap = FileWordWrap(defaults: isAgentCheck ? nil : .standard)
    lazy var fileUnicodeInput = FileUnicodeInput(defaults: isAgentCheck ? nil : .standard)
    lazy var markdownPreviewZoom = MarkdownPreviewZoom(defaults: isAgentCheck ? nil : .standard)
    lazy var fileSaveCleanup = FileSaveCleanup(defaults: isAgentCheck ? nil : .standard)
    lazy var fileIndentation = FileIndentationOverrides(defaults: isAgentCheck ? nil : .standard)
    lazy var workspaceLanguageServers = WorkspaceLanguageServers(defaults: isAgentCheck ? nil : .standard)
    lazy var workspaceHighlighting = WorkspaceHighlighting(defaults: isAgentCheck ? nil : .standard)
    lazy var workspaceFormatOnSave = WorkspaceFormatOnSave(defaults: isAgentCheck ? nil : .standard)
    lazy var workspaceFindPreferences = WorkspaceFindPreferences(defaults: isAgentCheck ? nil : .standard)
    lazy var workspacePanelLayouts = WorkspacePanelLayouts(directory: storageFolder.appending(path: "WorkspacePanels", directoryHint: .isDirectory))
    private weak var recentMenu: NSMenu?
    private weak var insertLineAboveItem: NSMenuItem?
    private weak var leanInfoviewItem: NSMenuItem?
    private weak var focusJujutsuItem: NSMenuItem?
    private var controlPanel: ControlPanel?
    private var pickedWindowFocusGeneration: UInt64 = 0
    private var windowEventMonitor: Any?
    private var openFilePanel: OpenFilePanel?
    private weak var openPanelDocument: DocumentWindow?
    private(set) lazy var recentFiles = RecentFiles(url: recentHistoryURL)
    lazy var jjChanges = JJChangeMonitor()
    private(set) lazy var processUsage = ProcessUsageMonitor { [weak self] in
        self?.processUsageGroups ?? [:]
    }
    lazy var sourceControlRevsets = SourceControlRevsetStore(url: storageFolder.appending(path: "jujutsu-revsets.json"))
    lazy var scratchStore = ScratchStore(
        root: storageFolder.appending(path: "Scratches", directoryHint: .isDirectory),
        trashDirectoryForChecks: isAgentCheck ? storageFolder.appending(path: "ScratchTrash", directoryHint: .isDirectory) : nil
    )

    private var storageFolder: URL {
        isAgentCheck
            ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
            : sessionStore.url.deletingLastPathComponent()
    }
    private var recentHistoryURL: URL { storageFolder.appendingPathComponent("recent-files.json") }
    private var startup: Task<Void, Never>?
    private var receivedInitialSession = false
    private var externalRequests: [ExternalOpen] = []
    private var processingExternalRequests = false
    private var closedFiles: [ClosedFile] = []
    private var reopeningClosedFile = false
    private var saveTargets: [URL: FileIdentity?] = [:]
    private var worktreeMutationPaths: [URL] = []
    private var worktreeMutationGeneration: UInt64 = 0
    private(set) var isPerformingScratchOperation = false
    private var lastPlacement: WindowPlacement?
    private let runtimeLoader = EditorRuntimeLoader.shared
    private var sessionReadFailed = false
    private var pendingFullScreen: [DocumentWindow] = []
    private weak var enteringFullScreen: DocumentWindow?

    private(set) var documents: [DocumentWindow] = []
    var processUsageGroups: [pid_t: ProcessUsageGroup] {
        var groups: [pid_t: ProcessUsageGroup] = [:]
        for document in documents {
            for pid in document.terminalProcessIDs { groups[pid] = .terminals }
            for pid in document.languageFeatures.languageServerProcessIDs { groups[pid] = .languageServer(pid) }
        }
        return groups
    }

    var canStopTerminalSessions: Bool {
        !isQuitting && documents.contains(where: \.hasStoppableTerminalSessions)
    }

    func stopTerminalSessions() {
        guard !isQuitting else { return }
        for document in documents { document.stopTerminalSessions() }
    }

    private(set) var isQuitting = false
    private var awaitingTerminationReply = false
    private var restartRequested = false
    private(set) var aboutPanel: AboutEditPanel?

    private func selectedDocument(in window: NSWindow?) -> DocumentWindow? {
        guard let window = window as? EditorDocumentWindow else { return nil }
        let selected = window.tabGroup?.selectedWindow ?? window
        return documents.first { $0.window === selected }
    }

    private var focusedDocument: DocumentWindow? {
        selectedDocument(in: NSApp.keyWindow) ?? selectedDocument(in: NSApp.mainWindow)
    }

    private var activeDocument: DocumentWindow? {
        // During menu tracking the last created window can be a background tab.
        focusedDocument ?? selectedDocument(in: documents.last?.window)
    }

    private var externalOpenDocument: DocumentWindow? {
        focusedDocument ?? NSApp.orderedWindows.lazy.filter(\.isVisible).compactMap { window in
            self.selectedDocument(in: window)
        }.first ?? selectedDocument(in: documents.last?.window)
    }

    func run() throws {
        if try ShellEnvironment.printIfRequested() { return }
        if OpenFilePanelHelper.runIfRequested() { return }
        let app = EditApplication.shared
        app.delegate = self
        (app as? EditApplication)?.resolveClickCursor = EditApplication.pointerMoved
        app.setActivationPolicy(isAgentCheck ? .prohibited : .regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = NSApplication.shared
        // Begin reading the one atomic session file before building the launch UI.
        let saved = isAgentCheck ? nil : readStartupSession(from: sessionStore)
        let shellResolution = ShellEnvironment.shared.resolution
        connectApplication(app)
#if EDIT_AGENT_CHECKS
        if isAgentCheck {
            receivedInitialSession = true
            let initial = makeDocument()
            Task { @MainActor in
                do {
                    let arguments = CommandLine.arguments.dropFirst(2)
                    if arguments.first == "--only" {
                        try await checkOnly(arguments.dropFirst(), in: initial)
                        exit(EXIT_SUCCESS)
                    }
                    try await ShellEnvironmentCheck.run()
                    let playdateWindow = makeDocument()
                    try await PlaydateCheck.run(in: playdateWindow)
                    playdateWindow.window.close()
                    try EditorCheck.run(in: initial)
                    aboutPanel?.close()
                    // The text editor check uses its own undo grouping and sample text.
                    initial.window.close()
                    makeDocument()
                    try await SidePanelsCheck.run(in: self)
                    try await TerminalCheck.run(in: self)
                    print("Edit passed its native terminal checks without activation.")
                    let sample = try await FilesCheck.run(in: self)
                    try await ControlPanel(app: self).checkHidden(in: sample)
                    try await ControlPanel(app: self).checkPins(in: sample)
                    try await ControlSearchCheck.run(in: self)
                    try await SyntaxCheck.run(in: self)
                    try await BrewfileCheck.run(in: self, document: makeDocument())
                    try await MarkdownCheck.run(in: self)
                    try await BracketCheck.run(in: self)
                    try await OccurrenceCheck.run(in: self)
                    try await FindCheck.run(in: self)
                    try await WorkspaceFindCheck.run(in: self) { _, _ in }
                    try ReferencesCheck.run(in: makeDocument()) { _, _ in }
                    try await NavigationHistoryCheck.run(in: self)
                    try await FocusCheck.run(in: self)
                    try checkWindow(sample.window, screenshot: arguments.first)
                    try MultiCaretCheck.runComposition(in: sample.editor)
                    try await checkEditorViewport()
                    try await WordWrapCheck.run(in: self) { window, _ in
                        try checkWindow(window, screenshot: nil)
                    }
                    let folderWindow = try await FolderCheck.run(in: self)
                    try checkWindow(folderWindow, screenshot: nil)
                    try await FolderCheck.checkCloseWorkspace(in: self) { _, _ in }
                    try await ExternalOpenCheck.run(in: self)
                    try await HeaderCheck.run(in: self)
                    try await SidePanelsCheck.checkHeaderLayout(in: self)
                    try await WorktreeCheck.run(in: self)
                    try await checkJJ()
                    try await FilesCheck.checkFilePreview(in: self)
                    try await ScratchCheck.run(in: self)
                    try await ScratchTreeCheck.run(in: self)
                    try MultiCaretCheck.checkBlink()
                    try await OpenFilePanelCheck.run(in: self)
                    try await StartupRestoreCheck.run(in: self)
                    try await TerminalCheck.checkFolderSessions(in: self)
                    print("Edit passed its native editing and file-session checks without activation.")
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data("Edit check: \(error.localizedDescription)\n".utf8))
                    exit(EXIT_FAILURE)
                }
            }
            return
        }

#endif
        app.activate()

        let arguments = ShellEnvironment.launchArguments
        let request = ExternalOpen(arguments: arguments[...])
        if !request.urls.isEmpty || request.window != .automatic { externalRequests.append(request) }

        guard let saved else { return }
        startup = Task { @MainActor in
            await restoreStartupSession(from: saved)
            startup = nil
            receivedInitialSession = true
            processExternalRequests()
            if let warning = await shellResolution?.value.warning, !isQuitting {
                await activeDocument?.showError("Could Not Load Shell Environment",
                    detail: "\(warning) Edit is using its launch environment. Check your shell startup files and restart Edit.")
            }
        }
    }

    private func connectApplication(_ app: NSApplication) {
        app.delegate = self
        processUsage.start()
        (app as? EditApplication)?.resolveClickCursor = EditApplication.pointerMoved
        installMenus(in: app)
        windowEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            return routeWindowEvent(event)
        }
    }

    func readStartupSession(from store: SessionStore) -> Task<EditorSession?, any Error> {
        Task.detached(priority: .userInitiated) { try store.read() }
    }

    func restoreStartupSession(from sessionRead: Task<EditorSession?, any Error>) async {
        async let recovery = draftRecovery.read()
        Task { await recentFiles.prune() }

        var saved: EditorSession?
        var sessionError: String?
        do {
            saved = try await sessionRead.value
        } catch {
            sessionReadFailed = true
            sessionError = error.localizedDescription
        }
        var checkpoints: [DraftCheckpoint] = []
        var recoveryError: String?
        do {
            let result = try await recovery
            checkpoints = result.checkpoints
            if result.unreadable > 0 { recoveryError = "Some draft recovery files could not be read." }
        } catch {
            recoveryError = error.localizedDescription
        }
        let activeDraftIDs = Set(documents.compactMap(\.draftRecoveryID))
        checkpoints.removeAll { activeDraftIDs.contains($0.revision.id) }
        let previous = EditorSession.recovering(checkpoints, into: saved)
            ?? EditorSession(documents: [], activeIndex: nil, lastWindow: nil)
        await restore(previous)

        if !isQuitting, let document = activeDocument {
            if let sessionError {
                Task { await document.showError("Could Not Restore Session", detail: sessionError) }
            }
            if let recoveryError {
                Task { await document.showError("Could Not Recover Some Drafts", detail: recoveryError) }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            if url.isFileURL {
                files.append(url)
            } else if let request = ExternalOpen(launcherURL: url) {
                if !files.isEmpty { externalRequests.append(ExternalOpen(urls: files)); files = [] }
                externalRequests.append(request)
            }
        }
        if !files.isEmpty { externalRequests.append(ExternalOpen(urls: files)) }
#if EDIT_AGENT_CHECKS
        receivedExternalOpenForCheck += 1
#endif
        processExternalRequests()
    }

    private func processExternalRequests() {
        // A restored window can reclaim tab selection as AppKit finishes entering full screen.
        guard receivedInitialSession, enteringFullScreen == nil, pendingFullScreen.isEmpty,
              !externalRequests.isEmpty, !processingExternalRequests, !isQuitting else { return }
        processingExternalRequests = true
        Task {
            defer { processingExternalRequests = false }
            while !externalRequests.isEmpty && !isQuitting {
                let request = externalRequests.removeFirst()
                if request.urls.isEmpty {
                    let document = request.window == .new ? makeDocument() : externalOpenDocument ?? makeDocument()
                    presentForOpen(document)
                    continue
                }
                for url in request.urls {
                    do {
                        let target = await OpenFileTarget.resolve(url)
                        guard try await openRoutedTarget(target, choice: request.window,
                                                         allowMissing: request.allowMissing) != nil else { break }
                    } catch {
                        await recentFiles.removeIfMissing(url)
                        if !isQuitting && !isAgentCheck {
                            await activeDocument?.showError("Could Not Open “\(url.lastPathComponent)”",
                                                            detail: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        for document in documents { document.checkForExternalFileChanges() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let windowEventMonitor { NSEvent.removeMonitor(windowEventMonitor) }
        documents.forEach { $0.closeTerminalSessions() }
    }

    func routeWindowEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .keyDown:
            let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
            if event.characters(byApplyingModifiers: []) == "-",
               modifiers == .control || modifiers == [.control, .shift] {
                let direction: NavigationHistory.Direction = modifiers.contains(.shift) ? .forward : .back
                if let document = navigationDocument(for: event.window ?? NSApp.keyWindow), canNavigate(direction, in: document) {
                    Task { await navigate(direction, in: document) }
                    return nil
                }
            }
            if event.charactersIgnoringModifiers?.lowercased() == "g",
               modifiers == [.command, .shift] {
                updateJujutsuShortcut()
            }
            let document = documents.first { $0.window === event.window }
            // AppKit can match the earlier Command-Return line command in another submenu.
            if modifiers == [.command, .shift], event.keyCode == 36,
               let document, document.resolvedSyntaxLanguage == .lean, document.window.attachedSheet == nil {
                if !event.isARepeat { document.toggleLeanInfoview() }
                return nil
            }
            if modifiers.isEmpty, event.keyCode == 53, document?.handleMarkdownEscape() == true { return nil }
            if document?.handleBufferFindKey(event) == true { return nil }
            if (modifiers == .command || modifiers == [.command, .shift]),
               event.charactersIgnoringModifiers?.lowercased() == "z",
               document?.handleMarkdownUndo(redo: modifiers.contains(.shift)) == true { return nil }
            return document?.handleTerminalKey(event) == true ? nil : event
        default:
            return routeTitleClick(event)
        }
    }

    private func routeTitleClick(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        guard !isQuitting, let window = event.window else { return event }
        let secondary = event.type == .rightMouseDown || (event.type == .leftMouseDown && modifiers == .control)
        let primary = event.type == .leftMouseDown && modifiers.isEmpty && event.clickCount == 1
        guard primary || secondary else { return event }

        // AppKit can host the fullscreen toolbar in a different window from the document.
        for document in documents {
            // In the detached strip the tab's selection gesture can win even over
            // a visible close button. Track that button and keep its native action.
            if primary, window !== document.window,
               let tabs = document.window.tabAccessory?.view, tabs.window === window,
               let button = window.contentView?.superview?.hitTest(event.locationInWindow) as? NSButton,
               button.isDescendant(of: tabs), button.action == NSSelectorFromString("_closeButtonClicked:"),
               button.isEnabled, button.alphaValue > 0 {
                button.trackClickInBounds(with: event)
                return nil
            }
            let handled = primary
                ? document.titleBar.handlePrimaryClick(at: event.locationInWindow, in: window)
                : document.titleBar.handleSecondaryClick(at: event.locationInWindow, in: window)
            if handled { return nil }
        }
        return event
    }

    func dismissControlForTitleClick() {
        controlPanel?.dismiss(restoreFocus: false)
    }

    func applicationWillResignActive(_ notification: Notification) {
        supersedePickedWindowFocus()
        activeDocument?.requestAutosave()
    }

    func menuWillOpen(_ menu: NSMenu) {
        activeDocument?.requestAutosave()
        if menu is ApplicationMenu {
            for item in menu.items where item.action == #selector(hotSwapEdit(_:)) || item.action == #selector(restartEdit(_:)) {
                item.isEnabled = canRunEditorActions
            }
        }
        if menu === focusJujutsuItem?.menu { updateJujutsuShortcut() }
        guard let recentMenu, menu === recentMenu || menu === recentMenu.supermenu else { return }
        let files = Array(recentFiles.entries(in: activeDocument?.folderURL).prefix(10))
        let worktrees = Array(recentFiles.worktrees.prefix(10))
        populateRecentMenu(recentMenu, files: files, worktrees: worktrees)
        if menu === recentMenu { Task { await recentFiles.prune(files: files, worktrees: worktrees) } }
    }

    private func populateRecentMenu(_ menu: NSMenu, files: [RecentFile], worktrees: [RecentWorktree]) {
        menu.removeAllItems()
        if !worktrees.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent Worktrees"))
            for recent in worktrees {
                let item = NSMenuItem(title: recent.displayPath, action: #selector(openRecentWorktree(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = recent.url
                item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                menu.addItemWithNewWindowAlternate(item)
            }
            if !files.isEmpty { menu.addItem(.separator()) }
        }
        if !files.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent Files"))
        }
        for recent in files {
            let item = NSMenuItem(title: recent.displayPath, action: #selector(openRecentDocument(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = recent.url
            item.image = FileIcons.image(for: recent.url, appearance: NSApplication.shared.effectiveAppearance,
                                        language: manualIconLanguage(for: recent))
            menu.addItemWithNewWindowAlternate(item)
        }
    }

    @objc func openRecentDocument(_ sender: NSMenuItem) {
        openRecentItem(sender, isWorktree: false, in: activeDocument)
    }

    @objc func openRecentWorktree(_ sender: NSMenuItem) {
        openRecentItem(sender, isWorktree: true, in: activeDocument)
    }

    @objc func showGoToFile(_ sender: Any?) { showControl(.files) }
    @objc func showCommandMode(_ sender: Any?) { showControl(.commands) }
    @objc func showLanguageModes(_ sender: Any?) { showControl(.languages) }
    @objc func showDocumentSymbols(_ sender: Any?) { showControl(.documentSymbols) }
    @objc func showWorkspaceSymbols(_ sender: Any?) { showControl(.workspaceSymbols) }

#if EDIT_AGENT_CHECKS
    func checkHeaderLanguagePicker(in document: DocumentWindow) throws {
        guard let controlPanel else { throw CocoaError(.featureUnsupported) }
        try controlPanel.checkHeaderLanguagePicker(in: document)
    }

#endif

    func showLanguageModes(in document: DocumentWindow) {
        showControl(.languages, in: document)
    }

    private func showControl(_ mode: ControlPanel.Mode, in source: DocumentWindow? = nil) {
        guard let document = source ?? activeDocument, !isQuitting,
              mode != .languages && mode != .documentSymbols || document.hasTextDocument else { return }
        let panel = controlPanel ?? ControlPanel(app: self)
        controlPanel = panel
        panel.toggle(in: document, mode: mode)
    }

    func languageServerStateDidChange(in document: DocumentWindow) {
        controlPanel?.languageServerStateDidChange(in: document)
    }

    var pathsWithLanguageErrors: Set<String> {
        documents.reduce(into: Set<String>()) { $0.formUnion($1.languageFeatures.pathsWithErrors) }
    }

    func worktreeDiagnosticsDidChange() {
        let paths = pathsWithLanguageErrors
        for document in documents { document.worktreeSidebar?.setDiagnosticPaths(paths) }
    }

    func scratchesDidChange(updated: [ScratchFile] = []) {
        let byID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
        for document in documents {
            if let id = document.scratchFile?.id, let file = byID[id] { document.updateScratch(file) }
            document.reloadScratches()
        }
        controlPanel?.scratchesDidChange()
    }

    @discardableResult
    private func recordScratchOpen(_ file: ScratchFile) async -> ScratchFile? {
        do {
            let current = try await scratchStore.recordOpen(file.id, at: Date())
            controlPanel?.scratchesDidChange(recencyOnly: true)
            return current
        } catch {
            NSLog("Could not save scratch recency: %@", error.localizedDescription)
            return nil
        }
    }

    func beginScratchOperation() -> Bool {
        guard !isQuitting, !isPerformingScratchOperation else { return false }
        isPerformingScratchOperation = true
        return true
    }

    func endScratchOperation() { isPerformingScratchOperation = false }

    @objc func newDocument(_ sender: Any?) {
        guard let document = activeDocument, !isQuitting else { return }
        Task { await document.newBuffer() }
    }

    @objc func toggleOpenNewWindowsInTabs(_ sender: Any?) {
        openNewWindowsInTabs.toggle()
        if !isAgentCheck { UserDefaults.standard.set(openNewWindowsInTabs, forKey: Self.tabsPreference) }
    }

    @objc func newWindow(_ sender: Any?) {
        openNewWindow(asTabOf: openNewWindowsInTabs ? activeDocument : nil)
    }

    func openNewWindow(asTabOf source: DocumentWindow?) {
        guard !isQuitting else { return }
        let document = makeDocument(placement: documents.isEmpty ? lastPlacement : nil)
        source?.window.addTabbedWindow(document.window, ordered: .above)
        if !isAgentCheck { document.present() }
    }

    @objc func revealDataLocation(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, !isAgentCheck else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    @objc func showAbout(_ sender: Any?) {
        let panel = aboutPanel ?? AboutEditPanel()
        aboutPanel = panel
        if isAgentCheck {
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            return
        }
        if !panel.isVisible { panel.center() }
        panel.makeKeyAndOrderFront(sender)
    }

    @objc func closeDocument(_ sender: Any?) {
        if let panel = NSApp.keyWindow as? AboutEditPanel {
            panel.performClose(sender)
            return
        }
        activeDocument?.closeDocument()
    }

    @objc func closeWorkspace(_ sender: Any?) {
        activeDocument?.closeWorkspace()
    }

    func workspaceDidClose(in document: DocumentWindow) {
        controlPanel?.folderDidChange(in: document)
    }

    @objc func openDocument(_ sender: Any?) {
        guard !isQuitting else { return }
        if let openFilePanel, openFilePanel.isOpening {
            openFilePanel.bringForward()
            return
        }
        guard let document = activeDocument, document.canReplaceBuffer else { return }
        document.requestAutosave()
        let panel = openFilePanel ?? OpenFilePanel()
        openFilePanel = panel
        openPanelDocument = document
        let directory = document.folderURL ?? document.displayedFileURL?.deletingLastPathComponent()
        panel.open(in: directory) { [weak self, weak document] result in
            guard let self else { return }
            openPanelDocument = nil
            guard !isQuitting, let document, documents.contains(where: { $0 === document }) else { return }
            switch result {
            case .success(.some(let selection)):
                if selection.inAnotherWindow {
                    Task {
                        do {
                            _ = try await openInAnotherWindow(selection.url)
                        } catch {
                            if !isQuitting && documents.contains(where: { $0 === document }) {
                                await document.showError("Could Not Open “\(selection.url.lastPathComponent)”",
                                                         detail: error.localizedDescription)
                            }
                        }
                    }
                } else {
                    requestOpen([selection.url], in: document)
                }
            case .success(nil): break
            case .failure(let error):
                Task { await document.showError("Could Not Open", detail: error.localizedDescription) }
            }
        }
    }

    func supersedePickedWindowFocus() { pickedWindowFocusGeneration &+= 1 }

    func focusForPick(in source: DocumentWindow) -> () -> Bool {
        supersedePickedWindowFocus()
        let generation = pickedWindowFocusGeneration
        let sourceGeneration = source.openRequestGeneration
        let keyWindow = NSApp.keyWindow
        return { [weak self, weak source, weak keyWindow] in
            guard let self, let source, generation == pickedWindowFocusGeneration,
                  source.openRequestGeneration == sourceGeneration, documents.contains(where: { $0 === source }),
                  !source.window.isMiniaturized, source.window.attachedSheet == nil else { return false }
            return isAgentCheck || (NSApp.isActive && (NSApp.keyWindow === keyWindow || NSApp.keyWindow === source.window))
        }
    }

    func openInWorktreeWindow(_ url: URL, from source: DocumentWindow, choice: OpenWindowChoice,
                              shouldFocus: () -> Bool) async throws -> DocumentWindow? {
        let request = choice == .reuse ? beginOpening(in: source, while: { true }) : nil
        if choice == .reuse, request == nil { return nil }
        let target = await OpenFileTarget.resolve(url)
        if let request, !isCurrent(request, at: target.canonical) { return nil }
        guard target.isDirectory else { throw FileBufferError.invalidPath(url) }
        if let request {
            if source.folderURL?.path == target.canonical.path {
                await recentFiles.recordWorktree(url)
                return source
            }
            return try await openFile(url, allowMissing: false, request: request, focusEditor: true, resolvedTarget: target)
        }
        return try await openRoutedTarget(target, choice: choice, from: source, shouldFocus: shouldFocus)
    }

    func openInAnotherWindow(_ url: URL, folder: URL? = nil, filePosition: LSPPosition? = nil,
                             filesOnly: Bool = false, shouldFocus: () -> Bool = { true }) async throws -> DocumentWindow? {
        let target = await OpenFileTarget.resolve(url)
        guard !filesOnly || !target.isDirectory else { throw FileBufferError.invalidPath(url) }
        return try await openRoutedTarget(target, choice: .new, folder: folder, filePosition: filePosition, shouldFocus: shouldFocus)
    }

    private func openRoutedTarget(_ target: OpenFileTarget, choice: OpenWindowChoice,
                                  from source: DocumentWindow? = nil, allowMissing: Bool = false,
                                  folder: URL? = nil, filePosition: LSPPosition? = nil,
                                  shouldFocus: () -> Bool = { true }) async throws -> DocumentWindow? {
        guard !isQuitting, !Task.isCancelled else { return nil }
        let existing: DocumentWindow?
        switch choice {
        case .automatic: existing = windowForOpening(target, from: source)
        case .new: existing = nil
        case .reuse: existing = source ?? externalOpenDocument
        }
        if let existing, target.isDirectory, existing.folderURL?.path == target.canonical.path {
            if shouldFocus() { presentForOpen(existing, focusContent: false) }
            await recentFiles.recordWorktree(target.url)
            return existing
        }
        if let existing, existing.isShowingFilePreview, let displayed = existing.displayedFileURL,
           let identity = target.identity, identity == existing.fileIdentity {
            existing.setWorktreeFilePath(target.url, for: displayed)
            if shouldFocus() { presentForOpen(existing) }
            await recentFiles.record(target.url, in: existing.folderURL)
            return existing
        }

        let tabSource = choice == .automatic && openNewWindowsInTabs ? source ?? externalOpenDocument : nil
        let document = existing ?? makeDocument()
        if existing == nil, let folder { document.setFolder(folder) }
        if let existing, shouldFocus() { presentForOpen(existing, focusContent: !target.isDirectory) }
        guard let request = beginOpening(in: document, while: { true }) else {
            if existing == nil { document.window.close() }
            return nil
        }
        var opened = false
        defer {
            if !opened, existing == nil, document.openRequestGeneration == request.generation { document.window.close() }
        }
        guard try await openFile(target.url, allowMissing: allowMissing, request: request, focusEditor: true,
                                 filePosition: filePosition.map(FileOpeningLocation.position), resolvedTarget: target) != nil,
              isCurrent(request, at: target.canonical) else { return nil }
        opened = true
        if existing == nil {
            let focus = shouldFocus()
            if focus, let tabSource, documents.contains(where: { $0 === tabSource }) {
                tabSource.window.addTabbedWindow(document.window, ordered: .above)
            }
            presentForOpen(document, takingFocus: focus)
        }
        return document
    }

    private func windowForOpening(_ target: OpenFileTarget, from source: DocumentWindow?) -> DocumentWindow? {
        var candidates = Array(documents.reversed())
        if let preferred = source ?? externalOpenDocument, let index = candidates.firstIndex(where: { $0 === preferred }) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        if target.isDirectory {
            if let same = candidates.first(where: { $0.folderURL?.path == target.canonical.path }) { return same }
            // Open Recent has an explicit source. A fresh buffer there can have prior window history.
            if let source, candidates.first === source, source.canOpenRecentWorktree { return source }
        } else {
            if let same = candidates.first(where: { document in
                guard let displayed = document.displayedFileURL else { return false }
                return displayed == target.canonical || (target.identity != nil && document.fileIdentity == target.identity)
            }) { return same }
            func owner(of path: URL) -> DocumentWindow? {
                var deepest: DocumentWindow?
                for document in candidates {
                    guard let folder = document.folderURL, WorktreeFileOperations.contains(path, in: folder),
                          folder.path.count > (deepest?.folderURL?.path.count ?? 0) else { continue }
                    deepest = document
                }
                return deepest
            }
            if let local = owner(of: target.url) { return local }
            if target.url.path != target.canonical.path, let physical = owner(of: target.canonical) { return physical }
        }
        return candidates.first { $0.canRestoreSession }
    }

    private func presentForOpen(_ document: DocumentWindow, focusContent: Bool = true, takingFocus: Bool = true) {
#if EDIT_AGENT_CHECKS
        observeOpenPresentationForCheck?(document, takingFocus)
#endif
        if !takingFocus {
            if !isAgentCheck { document.orderNewWindowInBackground() }
            return
        }
        if focusContent && document.window.attachedSheet == nil { document.focusContent() }
        guard !isAgentCheck else { return }
        NSApp.activate()
        if document.window.isMiniaturized { document.window.deminiaturize(nil) }
        document.present()
    }

    private var panelToReopen: DocumentWindow? {
        guard let document = activeDocument, let panel = document.lastPanelClose else { return nil }
        if let file = closedFiles.last, file.time > panel.time { return nil }
        return document
    }

    var reopenTitle: String { panelToReopen?.lastPanelClose?.title ?? "Reopen Closed File" }

    private var canReopen: Bool {
        guard !isQuitting, !reopeningClosedFile, activeDocument?.window.attachedSheet == nil else { return false }
        if let document = panelToReopen { return !document.isBusy }
        return !closedFiles.isEmpty
    }

    @objc func reopenClosedFile(_ sender: Any?) {
        guard canReopen else { return }
        if let document = panelToReopen {
            document.reopenPanelItem()
            return
        }
        guard let entry = closedFiles.last else { return }
        let index = closedFiles.count - 1
        reopeningClosedFile = true
        Task {
            defer { reopeningClosedFile = false }
            do {
                if let revision = entry.revision {
                    let loaded = try await revision.load()
                    guard !isQuitting else { return }
                    let document: DocumentWindow
                    if let previous = entry.document, documents.contains(where: { $0 === previous }),
                       previous.showsEmptyFolder, previous.folderURL == entry.folder, previous.canReplaceBuffer {
                        document = previous
                    } else {
                        document = makeDocument()
                        if let folder = entry.folder { document.setFolder(folder) }
                    }
                    document.restoreMarkdownRevision(loaded, syntax: entry.syntax)
                    document.restoreEditorPosition(entry.markdown)
                    if !isAgentCheck { document.present() }
                } else if let document = entry.document, documents.contains(where: { $0 === document }),
                   document.folderURL == entry.folder, document.showsEmptyFolder, document.canReplaceBuffer {
                    guard try await openFile(entry.url, in: document, filesOnly: true, shouldOpen: {
                        document.showsEmptyFolder && document.folderURL == entry.folder
                    }) != nil else { return }
                    if entry.markdown != nil { document.restoreEditorPosition(entry.markdown) }
                    if !isAgentCheck && !isQuitting { document.present() }
                } else {
                    guard let document = try await openInAnotherWindow(entry.url, folder: entry.folder, filesOnly: true) else { return }
                    if entry.markdown != nil { document.restoreEditorPosition(entry.markdown) }
                }
                // New closes can append entries while the reopen is preparing the file.
                closedFiles.remove(at: index)
            } catch {
                if !isQuitting {
                    await activeDocument?.showError("Could Not Reopen “\(entry.url.lastPathComponent)”",
                                                    detail: error.localizedDescription)
                }
            }
        }
    }

    @objc func saveDocument(_ sender: Any?) {
        guard let document = activeDocument, !document.isBusy, !isQuitting else { return }
        Task { await document.save() }
    }

    @objc func saveDocumentWithoutFormat(_ sender: Any?) {
        guard let document = activeDocument, !document.isBusy, !isQuitting else { return }
        Task { await document.save(formatIfEnabled: false) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard let document = activeDocument, !document.isBusy, !isQuitting else { return }
        Task { await document.save(asNew: true) }
    }

    @objc func saveDocumentAsScratch(_ sender: Any?) {
        guard let document = activeDocument else { return }
        Task { await document.saveAsScratch() }
    }

    @objc func openFind(_ sender: Any?) {
        guard let document = activeDocument, document.canPerformFind(.find) else { return }
        controlPanel?.dismiss(restoreFocus: true)
        document.performFind(.find)
    }

    @objc func openWorkspaceFind(_ sender: Any?) {
        guard let document = activeDocument, document.canPerformFind(.findWorkspace) else { return }
        controlPanel?.dismiss(restoreFocus: true)
        document.performFind(.findWorkspace)
    }

    @objc func openSidebarFind(_ sender: Any?) {
        guard let document = activeDocument, document.canPerformFind(.findInSidebar) else { return }
        controlPanel?.dismiss(restoreFocus: true)
        document.performFind(.findInSidebar)
    }

    @objc func openReplace(_ sender: Any?) {
        controlPanel?.dismiss(restoreFocus: true)
        activeDocument?.performFind(.replace)
    }

    @objc func findNext(_ sender: Any?) { activeDocument?.performFind(.next) }
    @objc func findPrevious(_ sender: Any?) { activeDocument?.performFind(.previous) }

    @objc func toggleLeanInfoview(_ sender: Any?) {
        controlPanel?.dismiss(restoreFocus: true)
        activeDocument?.toggleLeanInfoview()
    }

    @objc func toggleRightPanel(_ sender: Any?) {
        guard let document = activeDocument else { return }
        controlPanel?.dismiss(restoreFocus: true)
        document.togglePanel(.right)
    }

    // Keep the selector used by existing Control pins and command history.
    @objc(toggleFindSidebar:) func toggleSidebar(_ sender: Any?) { activeDocument?.performFind(.toggleSidebar) }

    // Keep the selector used by existing Control pins and command history.
    @objc func toggleWorktreeSidebar(_ sender: Any?) {
        focusSidebar(.worktree)
    }



    @objc func focusJujutsu(_ sender: Any?) {
        focusSidebar(.sourceControl)
    }

    func updateLeanShortcut() {
        let lean = activeDocument?.resolvedSyntaxLanguage == .lean
        leanInfoviewItem?.keyEquivalent = lean ? "\r" : ""
        insertLineAboveItem?.keyEquivalent = lean ? "" : "\r"
    }

    func updateJujutsuShortcut() {
        let document = activeDocument
        let inWorkspace = document?.hasJujutsuWorkspace == true
        document?.recheckJujutsuSidebar(available: inWorkspace)
        focusJujutsuItem?.keyEquivalent = inWorkspace ? "g" : ""
        focusJujutsuItem?.keyEquivalentModifierMask = [.command, .shift]
    }

    private func focusSidebar(_ mode: SidebarMode) {
        guard let document = activeDocument, document.canFocusSidebar(mode) else { return }
        controlPanel?.dismiss(restoreFocus: true)
        document.toggleSidebarFocus(mode)
    }

    @objc func performFindControlAction(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? FindCommand { activeDocument?.performFind(command) }
    }

    @objc func focusSelection(_ sender: Any?) { activeDocument?.focusSelection() }
    @objc func exitFocus(_ sender: Any?) { activeDocument?.exitFocus() }
    @objc func toggleMarkdownPreview(_ sender: Any?) { activeDocument?.toggleMarkdownPreview() }
    @objc func toggleWordWrap(_ sender: Any?) { activeDocument?.toggleWordWrap() }
    @objc func toggleFormatOnSave(_ sender: Any?) { activeDocument?.toggleFormatOnSave() }
    @objc func toggleLSPHighlight(_ sender: Any?) { activeDocument?.toggleHighlighting(.lsp) }
    @objc func toggleTreeSitterHighlight(_ sender: Any?) { activeDocument?.toggleHighlighting(.treeSitter) }

    @objc func nextDiagnosticError(_ sender: Any?) { activeDocument?.titleBar.errorNavigation?.navigate(by: 1) }
    @objc func previousDiagnosticError(_ sender: Any?) { activeDocument?.titleBar.errorNavigation?.navigate(by: -1) }

    @objc func goBack(_ sender: Any?) { navigateInCurrentWindow(.back) }
    @objc func goForward(_ sender: Any?) { navigateInCurrentWindow(.forward) }

    private var currentNavigationDocument: DocumentWindow? {
        navigationDocument(for: NSApp.keyWindow ?? NSApp.mainWindow)
    }

    private func navigationDocument(for window: NSWindow?) -> DocumentWindow? {
        guard let window else { return nil }
        // Control is a child window of the document it serves.
        return documents.first { $0.window === window || $0.window === window.parent }
    }

    private func navigateInCurrentWindow(_ direction: NavigationHistory.Direction) {
        guard let document = currentNavigationDocument else { return }
        Task { await navigate(direction, in: document) }
    }

    func recordNavigation(in document: DocumentWindow, reason: NavigationHistory.Reason = .selection) {
        guard let location = document.navigationLocation else { return }
        recordNavigation(location, in: document, reason: reason)
    }

    func recordNavigation(_ location: NavigationHistory.Location, in document: DocumentWindow, reason: NavigationHistory.Reason) {
        guard !isQuitting, !document.isReplayingNavigation, documents.contains(where: { $0 === document }) else { return }
        document.navigationHistory.record(location, reason: reason)
    }

    func retargetNavigation(from source: URL, to destination: URL) {
        for document in documents {
            document.navigationHistory.moveFiles { url in
                guard let suffix = DocumentWindow.worktreePathSuffix(from: source, to: url) else { return nil }
                return (suffix.isEmpty ? destination : destination.appending(path: suffix, directoryHint: .notDirectory))
                    .standardizedFileURL
            }
        }
    }

    func removeNavigationFiles(under urls: [URL]) {
        for document in documents {
            document.navigationHistory.removeFiles { file in
                urls.contains { DocumentWindow.worktreePathSuffix(from: $0, to: file) != nil }
            }
        }
    }

    func canNavigate(_ direction: NavigationHistory.Direction, in document: DocumentWindow) -> Bool {
        !isQuitting && document.window.attachedSheet == nil && documents.contains { $0 === document } &&
            document.navigationHistory.canGo(direction)
    }

    func navigate(_ direction: NavigationHistory.Direction, in document: DocumentWindow) async {
        let history = document.navigationHistory
        while !Task.isCancelled, canNavigate(direction, in: document), let move = history.begin(direction) {
            guard await skipOrNavigate(to: move, in: document) else { return }
        }
    }

    /// A location discarded while looking it up should not block the remaining stack.
    private func skipOrNavigate(to move: NavigationHistory.Move, in document: DocumentWindow) async -> Bool {
        let history = document.navigationHistory
        let location = move.location
        let isCurrent = {
            !self.isQuitting && !Task.isCancelled && history.isPending(move) && self.documents.contains { $0 === document }
        }
        var opened = false
        defer { history.finish(move, opened: opened) }

        if document.navigationLocation?.resource != location.resource {
            if case .revision(let key) = location.resource {
                let reopened = await document.reopenMarkdownRevision(key, while: isCurrent)
                guard isCurrent() else { return false }
                if !reopened {
                    history.remove(resource: location.resource)
                    return true
                }
            } else if case .file(let url) = location.resource {
                let missing = await Self.navigationFileIsMissing(url)
                guard isCurrent() else { return false }
                if missing {
                    history.remove(resource: location.resource)
                    return true
                }
                do {
                    guard try await openFile(url, in: document, focusEditor: false, filesOnly: true, shouldOpen: isCurrent) === document else { return false }
                } catch {
                    guard isCurrent() else { return false }
                    await document.showError("Could Not Open “\(url.lastPathComponent)”", detail: error.localizedDescription)
                    return false
                }
            } else {
                history.remove(resource: location.resource)
                return true
            }
        }
        guard isCurrent() else { return false }
        document.isReplayingNavigation = true
        defer { document.isReplayingNavigation = false }
        controlPanel?.dismiss(in: document, restoreFocus: false)
        if let markdown = location.markdown { document.restoreMarkdownState(markdown) }
        if let selection = location.selection, document.hasTextDocument, location.markdown?.showsPreview != true {
            document.restoreNavigationSelection(selection)
        } else {
            document.focusContent()
        }
        opened = true
        return false
    }

    @concurrent private nonisolated static func navigationFileIsMissing(_ url: URL) async -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return false
        } catch let error as CocoaError {
            return error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
        } catch {
            return false
        }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard !isQuitting else { return false }
        switch item.action {
        case #selector(toggleOpenNewWindowsInTabs(_:)):
            (item as? NSMenuItem)?.state = openNewWindowsInTabs ? .on : .off
            return true
        case #selector(focusSelection(_:)): return activeDocument?.canFocusSelection ?? false
        case #selector(exitFocus(_:)): return activeDocument?.canExitFocus ?? false
        case #selector(toggleMarkdownPreview(_:)): return activeDocument?.canToggleMarkdownPreview ?? false
        case #selector(toggleWordWrap(_:)):
            (item as? NSMenuItem)?.state = activeDocument?.editor.wrapsWords == true ? .on : .off
            return activeDocument?.canToggleWordWrap ?? false
        case #selector(toggleFormatOnSave(_:)):
            (item as? NSMenuItem)?.state = activeDocument?.isFormatOnSaveEnabled == true ? .on : .off
            return activeDocument?.canChangeWorkspaceSettings ?? false
        case #selector(toggleLSPHighlight(_:)), #selector(toggleTreeSitterHighlight(_:)):
            let layer: HighlightingLayer = item.action == #selector(toggleLSPHighlight(_:)) ? .lsp : .treeSitter
            (item as? NSMenuItem)?.state = activeDocument?.isHighlightingEnabled(layer) == true ? .on : .off
            return activeDocument?.canChangeWorkspaceSettings ?? false
        case #selector(nextDiagnosticError(_:)), #selector(previousDiagnosticError(_:)):
            return activeDocument?.titleBar.errorNavigation?.canNavigate(by: item.action == #selector(nextDiagnosticError(_:)) ? 1 : -1) == true
        case #selector(goBack(_:)), #selector(goForward(_:)):
            guard let document = currentNavigationDocument else { return false }
            return canNavigate(item.action == #selector(goBack(_:)) ? .back : .forward, in: document)
        case #selector(newDocument(_:)): return activeDocument?.canReplaceBuffer ?? false
        case #selector(closeDocument(_:)):
            return NSApp.keyWindow is AboutEditPanel || activeDocument?.canCloseDocument == true
        case #selector(closeWorkspace(_:)): return activeDocument?.canCloseWorkspace ?? false
        case #selector(showGoToFile(_:)), #selector(showCommandMode(_:)), #selector(showWorkspaceSymbols(_:)):
            return activeDocument.map { $0.window.attachedSheet == nil } ?? false
        case #selector(showLanguageModes(_:)), #selector(showDocumentSymbols(_:)):
            return activeDocument.map { $0.hasTextDocument && $0.window.attachedSheet == nil } ?? false
        case #selector(newWindow(_:)), #selector(showAbout(_:)), #selector(revealDataLocation(_:)): return true
        case #selector(hotSwapEdit(_:)), #selector(restartEdit(_:)): return canRunEditorActions
        case #selector(openDocument(_:)):
            return openFilePanel?.isOpening == true || activeDocument?.canReplaceBuffer == true
        case #selector(openRecentDocument(_:)), #selector(openRecentWorktree(_:)):
            return activeDocument?.canReplaceBuffer ?? false
        case #selector(reopenClosedFile(_:)):
            (item as? NSMenuItem)?.title = reopenTitle
            return canReopen
        case #selector(saveDocument(_:)), #selector(saveDocumentWithoutFormat(_:)),
             #selector(saveDocumentAs(_:)), #selector(saveDocumentAsScratch(_:)):
            return activeDocument.map { $0.hasEditableTextDocument && !$0.isBusy && $0.window.attachedSheet == nil } ?? false
        case #selector(openFind(_:)): return activeDocument?.canPerformFind(.find) ?? false
        case #selector(openSidebarFind(_:)): return activeDocument?.canPerformFind(.findInSidebar) ?? false
        case #selector(openWorkspaceFind(_:)): return activeDocument?.canPerformFind(.findWorkspace) ?? false
        case #selector(openReplace(_:)): return activeDocument?.canPerformFind(.replace) ?? false
        case #selector(toggleSidebar(_:)),
             #selector(toggleRightPanel(_:)):
            return activeDocument.map { $0.window.attachedSheet == nil } ?? false
        case #selector(toggleLeanInfoview(_:)):
            return activeDocument.map { ($0.resolvedSyntaxLanguage == .lean || $0.leanInfoview.model.isPresented)
                && $0.window.attachedSheet == nil } ?? false
        case #selector(toggleWorktreeSidebar(_:)):
            return activeDocument?.canFocusSidebar(.worktree) == true
        case #selector(focusJujutsu(_:)):
            return activeDocument?.canFocusSidebar(.sourceControl) ?? false
        case #selector(findNext(_:)): return activeDocument?.canPerformFind(.next) ?? false
        case #selector(findPrevious(_:)): return activeDocument?.canPerformFind(.previous) ?? false
        case #selector(performFindControlAction(_:)):
            guard let command = (item as? NSMenuItem)?.representedObject as? FindCommand else { return false }
            return activeDocument?.canPerformFind(command) ?? false
        default: return false
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !isAgentCheck
    }

    private var canTerminate: Bool {
        worktreeMutationPaths.isEmpty && !isPerformingScratchOperation &&
            !documents.contains { $0.isBusy || $0.window.attachedSheet != nil }
    }

    var canRunEditorActions: Bool {
        !isQuitting && startup == nil && !documents.isEmpty && canTerminate &&
            enteringFullScreen == nil && pendingFullScreen.isEmpty && !processingExternalRequests &&
            !documents.contains(where: \.isChangingFullScreen)
    }

    @objc func hotSwapEdit(_ sender: Any?) {
        guard canRunEditorActions else { return }
        Task { await replaceEditorRuntime() }
    }

    @objc func restartEdit(_ sender: Any?) {
        guard canRunEditorActions else { return }
        restartRequested = true
        defer { restartRequested = false }
        NSApp.terminate(sender)
    }

    func replaceEditorRuntime() async {
        guard canRunEditorActions else { return }
        openFilePanel?.cancel()
        controlPanel?.dismiss(restoreFocus: true)
        do {
            let info = try runtimeLoader.readBuildInfo()
            guard let hostVersion = info["EditHostVersion"] as? String,
                  hostVersion == runtimeLoader.buildInfo["EditHostVersion"] as? String else {
                if let document = activeDocument { offerRestartAfterHotSwap(in: document) }
                return
            }
            isQuitting = true
            for document in documents {
                if document.editor.hasMarkedText() { document.editor.unmarkText() }
                document.editor.isEditable = false
            }
            let next = try runtimeLoader.makeRuntime(from: info)
            for document in documents { await document.flushAutosave() }
            for document in documents { document.finishWorkspacePanelSave() }
            await recentFiles.finishWrites()
            let snapshot = sessionSnapshot()
            let revisions = documents.map(\.editGeneration)
            let openGenerations = documents.map(\.openRequestGeneration)
            let documentIDs = documents.map(ObjectIdentifier.init)
            let state = try JSONEncoder().encode(snapshot)
            let activate = try await next.prepareUpdate(state)
#if EDIT_AGENT_CHECKS
            await beforeCommitRuntimeForCheck?()
#endif
            try await writeSession(snapshot)
            guard externalRequests.isEmpty else { throw RestartFailure("A new file request arrived. Try Hot Swap Edit again.") }
            guard canTerminate, documents.map(ObjectIdentifier.init) == documentIDs,
                  documents.map(\.editGeneration) == revisions, documents.map(\.openRequestGeneration) == openGenerations,
                  !documents.contains(where: \.isChangingFullScreen) else {
                throw RestartFailure("A window changed while preparing the update. Try Hot Swap Edit again.")
            }
            let windows = documents.map { $0.runtimeWindow() }
            if let windowEventMonitor { NSEvent.removeMonitor(windowEventMonitor) }
            windowEventMonitor = nil
            processUsage.stop()
            aboutPanel?.close()
            let oldDocuments = documents
            PanelLayout.withoutAnimation {
                for document in oldDocuments { document.disconnectForUpdate() }
                runtimeLoader.install(next, buildInfo: info)
                activate(windows)
                for document in oldDocuments { document.closeTerminalSessions() }
                documents.removeAll()
            }
        } catch {
            isQuitting = false
            for document in documents { document.editor.isEditable = document.hasEditableTextDocument }
            await activeDocument?.showError("Could Not Hot Swap Edit", detail: error.localizedDescription)
            processExternalRequests()
        }
    }

    private func offerRestartAfterHotSwap(in document: DocumentWindow) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Hot Swap Requires a Restart"
        alert.informativeText = "This update changes the window and terminal host. Restart Edit to apply it."
        alert.addButton(withTitle: "Restart Edit")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let respond: (NSApplication.ModalResponse) -> Void = { [self] response in
            guard response == .alertFirstButtonReturn else { return }
            // End the sheet before the restart action enters AppKit's termination run loop.
            RunLoop.main.perform { MainActor.assumeIsolated { self.restartEdit(nil) } }
        }
#if EDIT_AGENT_CHECKS
        if isAgentCheck {
            respond(confirmRestartForCheck?(alert) ?? .alertSecondButtonReturn)
            return
        }
#endif
        alert.beginSheetModal(for: document.window, completionHandler: respond)
    }

    private struct RestartFailure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func writeSession(_ session: EditorSession) async throws {
        let store = sessionStore
        let preserveUnreadableSession = sessionReadFailed
        try await Task.detached {
            if preserveUnreadableSession {
                let backup = store.url.deletingLastPathComponent()
                    .appendingPathComponent("unrestored-session-\(UUID().uuidString).json")
                do {
                    try FileManager.default.copyItem(at: store.url, to: backup)
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    // The file may have been removed after the error was shown.
                }
            }
            try store.write(session)
        }.value
        await draftRecovery.removeSaved(in: session)
    }

    func prepareUpdate(_ state: Data) async throws -> @MainActor ([EditorRuntimeWindow]) -> Void {
        let snapshot = try JSONDecoder().decode(EditorSession.self, from: state)
        var prepared: [Int: SessionOpening] = [:]
        try await withThrowingTaskGroup(of: (Int, SessionOpening).self) { group in
            for (index, record) in snapshot.documents.enumerated() {
                group.addTask {
                    let (opening, warnings) = await self.prepareSessionOpening(record)
                    guard let opening, warnings.isEmpty else {
                        throw RestartFailure(warnings.first ?? "A window could not be prepared.")
                    }
                    return (index, opening)
                }
            }
            for try await (index, opening) in group { prepared[index] = opening }
        }
        let openings = snapshot.documents.indices.compactMap { prepared[$0] }
        return { [self] windows in
            lastPlacement = snapshot.lastWindow
            for (opening, transfer) in zip(openings, windows) {
                let document = DocumentWindow(app: self, placement: opening.record.placement, reusing: transfer.window)
                documents.append(document)
                installSessionOpening(opening, in: document, useLegacyWorkspaceLayout: false, terminalTransfer: transfer)
                document.showMarkdownDuringUpdate(transfer.renderedMarkdown)
            }
            receivedInitialSession = true
            connectApplication(NSApp)
        }
    }

    private func launchReplacement() async throws {
        // Resolve the current bundle on disk, which may have been replaced by the installer.
        _ = try runtimeLoader.readBuildInfo()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
#if EDIT_AGENT_CHECKS
        if isAgentCheck {
            configuration.activates = false
            configuration.addsToRecentItems = false
            configuration.arguments = ["--agent-check", "--only", "full-restart-restore"]
            configuration.environment = ["TMPDIR": storageFolder.path + "/"]
        }
#endif
        let replacement = try await NSWorkspace.shared.openApplication(at: runtimeLoader.applicationURL,
                                                                        configuration: configuration)
        guard replacement.processIdentifier != getpid() else { throw CocoaError(.executableLoad) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let restart = restartRequested
        if isAgentCheck && !restart { return .terminateNow }
        if isQuitting { return awaitingTerminationReply ? .terminateLater : .terminateCancel }
        guard canTerminate else { return .terminateCancel }
        // Quitting before any window has opened must not overwrite the saved session.
        if startup != nil && documents.isEmpty { return .terminateNow }
        isQuitting = true
        awaitingTerminationReply = true
        openFilePanel?.cancel()
        controlPanel?.dismiss(restoreFocus: true)
        for document in documents {
            if document.editor.hasMarkedText() { document.editor.unmarkText() }
            document.editor.isEditable = false
        }
        Task { @MainActor in
            await startup?.value
            for document in documents { await document.flushAutosave() }
            for document in documents { document.finishWorkspacePanelSave() }
            let session = sessionSnapshot()
            for index in documents.indices where index != session.activeIndex {
                documents[index].rememberFilePosition(session.documents[index].editorPosition)
            }
            if let index = session.activeIndex {
                // The active view is the most recent when several windows have the same file open.
                documents[index].rememberFilePosition(session.documents[index].editorPosition)
            }
            await recentFiles.finishWrites()
            var failureTitle = "Could Not Save Session"
            do {
                try await writeSession(session)
                if sender.isActive, let document = activeDocument {
                    let failures = documents.compactMap { $0.takeAutosaveFailure() }
                    if !failures.isEmpty {
                        await document.showError("Could Not Autosave Some Files",
                                                 detail: failures.joined(separator: "\n") +
                                                    "\n\nYour edits are available as drafts the next time you open Edit.")
                    }
                }
                if restart {
                    failureTitle = "Could Not Restart Edit"
                    guard externalRequests.isEmpty else {
                        throw RestartFailure("A new file request arrived. Try Restart Edit again.")
                    }
                    try await launchReplacement()
                }
                for document in documents { document.languageFeatures.close() }
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                isQuitting = false
                awaitingTerminationReply = false
                for document in documents {
                    document.editor.isEditable = document.hasEditableTextDocument
                    if !isAgentCheck, !document.window.isVisible, document.window.tabbedWindows == nil {
                        document.window.orderFront(nil)
                    }
                }
                let document = activeDocument ?? makeDocument(placement: lastPlacement)
                if !isAgentCheck { document.present() }
                sender.reply(toApplicationShouldTerminate: false)
                await document.showError(failureTitle, detail: error.localizedDescription)
                processExternalRequests()
            }
        }
        return .terminateLater
    }

    func scheduleFullScreenRestore(for document: DocumentWindow) {
        guard !isQuitting, enteringFullScreen !== document,
              !pendingFullScreen.contains(where: { $0 === document }) else { return }
        pendingFullScreen.append(document)
        Task { @MainActor in restoreNextFullScreenWindow() }
    }

    func didFinishFullScreenRestore(for document: DocumentWindow) {
        guard enteringFullScreen === document else { return }
        enteringFullScreen = nil
        Task { @MainActor in restoreNextFullScreenWindow() }
    }

    private func restoreNextFullScreenWindow() {
        guard enteringFullScreen == nil && !isQuitting else { return }
        while !pendingFullScreen.isEmpty {
            let document = pendingFullScreen.removeFirst()
            // AppKit switches Spaces asynchronously. Start one transition at a time.
            enteringFullScreen = document
            if document.restoreFullScreen() { return }
            enteringFullScreen = nil
        }
        processExternalRequests()
    }

    func recordClosedFile(in document: DocumentWindow) {
        let revision = document.markdownRevisionRecord
        guard !isQuitting, let url = document.worktreeFileURL ?? (revision == nil ? nil : document.fileIconURL) else { return }
        closedFiles.append(ClosedFile(url: url, folder: document.folderURL, markdown: document.markdownPositionForClose,
                                      revision: revision, syntax: document.manualSyntaxLanguage?.rawValue, document: document))
    }

    func didClose(_ document: DocumentWindow) {
        if openPanelDocument === document { openFilePanel?.cancel() }
        lastPlacement = document.placement
        pendingFullScreen.removeAll { $0 === document }
        didFinishFullScreenRestore(for: document)
        documents.removeAll { $0 === document }
        updateLeanShortcut()
        updateJujutsuShortcut()
    }

    func reserveSave(
        to url: URL, identity: FileIdentity?, for document: DocumentWindow, duringWorkspaceMutation: Bool = false
    ) -> Bool {
        // Buffers already associated with a path compare their revisions before writing.
        // Save As must not claim a path owned by another window.
        guard !isWorktreeMutationPath(url) || (duringWorkspaceMutation && url == document.fileURL) else { return false }
        guard url == document.fileURL || !documents.contains(where: {
            $0 !== document && ($0.fileURL == url || (identity != nil && $0.fileURL != nil && $0.fileIdentity == identity))
        }) else { return false }
        guard !saveTargets.keys.contains(url),
              identity == nil || !saveTargets.values.contains(identity)
        else { return false }
        saveTargets.updateValue(identity, forKey: url)
        return true
    }

    func finishSave(to url: URL) {
        saveTargets.removeValue(forKey: url)
    }

    func performWorktreeMutation<T>(
        affecting sources: [URL], preservingRenameIn renameOrigin: DocumentWindow? = nil,
        operation: @MainActor () async throws -> T
    ) async throws -> T {
        let affected = documents.filter { $0.worktreeMutationAffects(sources) }
        guard !isQuitting, worktreeMutationPaths.isEmpty, affected.allSatisfy(\.canReplaceBuffer) else {
            throw worktreeBusyError()
        }
        worktreeMutationPaths = sources
        worktreeMutationGeneration &+= 1
        for document in affected { document.beginWorktreeMutation(preservingRename: document === renameOrigin) }
        defer {
            worktreeMutationPaths = []
            for document in affected { document.finishWorktreeMutation() }
        }
        for document in affected { await document.waitForWorktreeWrites() }
        guard !isQuitting, !saveTargets.keys.contains(where: isWorktreeMutationPath) else {
            throw worktreeBusyError()
        }
        return try await operation()
    }

    private func isWorktreeMutationPath(_ url: URL) -> Bool {
        worktreeMutationPaths.contains { DocumentWindow.worktreePathSuffix(from: $0, to: url) != nil }
    }

    private func worktreeBusyError() -> CocoaError {
        CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Edit is busy with another file operation."])
    }

    func sessionSnapshot() -> EditorSession {
        let active = activeDocument
        var records = documents.map { $0.sessionDocument() }
        let indices: [NSWindow: Int] = Dictionary(uniqueKeysWithValues: documents.enumerated().map {
            ($0.element.window, $0.offset)
        })
        for (index, document) in documents.enumerated() {
            guard let group = document.window.tabGroup, group.windows.count > 1,
                  group.windows.first === document.window else { continue }
            let selected = group.selectedWindow ?? document.window
            let placement = records[indices[selected] ?? index].placement
            for (order, window) in group.windows.enumerated() {
                guard let member = indices[window] else { continue }
                records[member].tab = .init(group: index, order: order, selected: window === selected)
                records[member].placement = placement
            }
        }
        return EditorSession(
            documents: records,
            activeIndex: documents.firstIndex { $0 === active },
            lastWindow: active?.placement ?? lastPlacement
        )
    }

    // Preparing a window does not touch its live AppKit presentation.
    private struct SessionOpening: Sendable {
        let record: SessionDocument
        let url: URL?
        let folder: URL?
        let isScratch: Bool
        let scratch: ScratchFile?
        let historical: MarkdownRevisionRecord.Loaded?
        let opened: OpenedFile?
        let identity: FileIdentity?
        let syntax: SyntaxSnapshot?
        let openingConflicts: JJOpeningConflicts?
        let restoredConflicts: (text: String, edits: [JJConflictEdit])?
    }

    private func prepareSessionOpening(_ savedRecord: SessionDocument) async -> (SessionOpening?, [String]) {
        var warnings: [String] = []
        var record = savedRecord
        let historical: MarkdownRevisionRecord.Loaded?
        if let revision = record.markdownRevision {
            do { historical = try await revision.load() }
            catch {
                historical = nil
                warnings.append("“\(revision.path)” — \(error.localizedDescription)")
            }
        } else {
            historical = nil
        }
        let url = record.path.map { URL(fileURLWithPath: $0) }
        let isScratch = url.map(scratchStore.identifiesScratch(at:)) ?? false
        let scratch: ScratchFile?
        if isScratch, let url {
            scratch = try? await scratchStore.file(at: url)
        } else {
            scratch = nil
        }
        let opened: OpenedFile?
        if record.draft == nil, let url {
#if EDIT_AGENT_CHECKS
            await holdSessionFileReadForCheck?(url)
#endif
            do {
                opened = try await Self.readForOpening(
                    url,
                    allowsPreview: !isScratch && record.isFilePreview == true
                )
            } catch {
                warnings.append("“\(scratch?.name ?? url.lastPathComponent)” — \(error.localizedDescription)")
                guard record.folderPath != nil || record.terminal != nil || record.inactiveTerminals?.isEmpty == false
                else { return (nil, warnings) }
                opened = nil
            }
        } else {
            opened = nil
        }
        let folder = record.folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let path = record.linkedWorktreePath {
            let link = URL(filePath: path)
            let resolved = await Task.detached { FileBuffer.canonicalURL(link) }.value
            if resolved != url || folder.map({ WorktreeFileOperations.contains(link, in: $0) }) != true {
                record.linkedWorktreePath = nil
            }
        }
        let identity: FileIdentity?
        let syntax: SyntaxSnapshot?
        let openingConflicts: JJOpeningConflicts?
        let restoredConflicts: (text: String, edits: [JJConflictEdit])?
        if let draft = record.draft {
            if let drafts = record.conflictDrafts, !drafts.isEmpty {
                restoredConflicts = await JJConflictEdit.restore(drafts, in: draft)
                if restoredConflicts == nil {
                    let name = url?.lastPathComponent ?? "Untitled"
                    warnings.append("“\(name)” opened as untitled because its conflict draft could not be restored.")
                    record.path = nil
                    record.revision = nil
                }
            } else {
                restoredConflicts = nil
            }
            let draftURL = record.path == nil ? nil : url
            let conflictURL = isScratch || restoredConflicts != nil ? nil : draftURL
            async let conflicts = JJOpeningConflicts.prepare(draft, at: conflictURL)
            identity = await Task.detached { draftURL.flatMap { FileIdentity.at($0) } }.value
            syntax = nil
            openingConflicts = await conflicts
        } else {
            identity = nil
            restoredConflicts = nil
            if case .text(let file) = opened, folder == nil || file.identity != nil {
                async let conflicts = JJOpeningConflicts.prepare(file.text, at: isScratch ? nil : file.url)
                syntax = await DocumentWindow.prepareOpeningSyntax(
                    file, position: record.editorPosition, folder: folder,
                    storedSyntaxLanguage: record.syntaxLanguage, scratch: scratch, app: self,
                    visibleLines: Int(ceil(record.placement.openingHeight / 18)) + 2
                )
                openingConflicts = await conflicts
            } else {
                syntax = nil
                openingConflicts = nil
            }
        }

        return (SessionOpening(record: record, url: url, folder: folder, isScratch: isScratch, scratch: scratch,
                               historical: historical, opened: opened, identity: identity, syntax: syntax,
                               openingConflicts: openingConflicts, restoredConflicts: restoredConflicts), warnings)
    }

    private func installSessionOpening(_ opening: SessionOpening, in document: DocumentWindow, useLegacyWorkspaceLayout: Bool,
                                       terminalTransfer: EditorRuntimeWindow? = nil) {
        var record = opening.record
        if let data = terminalTransfer?.terminalState {
            record.terminal = (try? JSONDecoder().decode(DocumentTerminalState?.self, from: data)) ?? nil
        }
        let folder = opening.folder
        let scratch = opening.scratch
        if let folder { document.setFolder(folder, restoringSession: true) }
        if let path = record.linkedWorktreePath, let url = opening.url {
            document.setWorktreeFilePath(URL(filePath: path), for: url)
        }
        if let historical = opening.historical {
            document.restoreMarkdownRevision(historical, syntax: record.syntaxLanguage)
        } else if let draft = record.draft {
            document.restoreDraft(record, text: opening.restoredConflicts?.text ?? draft, identity: opening.identity, scratch: scratch,
                                  openingConflicts: opening.openingConflicts, restoredConflicts: opening.restoredConflicts?.edits ?? [])
        } else if let opened = opening.opened, document.folderURL == nil || opened.identity != nil {
            switch opened {
            case .text(let file):
                document.load(file, storedSyntaxLanguage: record.syntaxLanguage, preparedSyntax: opening.syntax,
                              openingConflicts: opening.openingConflicts, scratch: scratch)
            case .preview(let preview):
                document.loadPreview(preview)
                document.focusContent()
            }
        } else if document.folderURL != nil && (record.path != nil || record.showsEmptyFolder != false) {
            document.loadEmptyFolder()
            document.focusContent()
        } else if record.path == nil, record.syntaxLanguage != nil {
            document.restoreDraft(record, text: "")
        }
        document.restoreSidebar(record)
        document.restoreTerminals(from: record, useLegacyWorkspaceLayout: useLegacyWorkspaceLayout,
                                  liveTerminals: terminalTransfer?.terminals ?? [:])
        document.restoreEditorPosition(record.editorPosition)
    }

    func restore(_ previous: EditorSession, reusing placeholder: DocumentWindow? = nil) async {
        lastPlacement = previous.lastWindow
        var restored: [(index: Int, document: DocumentWindow)] = []
        var warnings: [String] = []
        var recent: [(index: Int, url: URL?, folder: URL?, scratch: ScratchFile?)] = []
        let windowsByFolder = Dictionary(grouping: previous.documents.compactMap(\.folderPath), by: { $0 })

        func install(_ opening: SessionOpening, at index: Int, selected: Bool) -> DocumentWindow {
            // Only the selected window stages a full-screen transition for the group.
            var placement = opening.record.placement
            if !selected { placement.isFullScreen = false }
            let document: DocumentWindow
            if let placeholder, restored.isEmpty, documents.contains(where: { $0 === placeholder }),
               placeholder.canRestoreSession {
                document = placeholder
                document.restorePlacement(placement)
            } else {
                document = DocumentWindow(app: self, placement: placement)
                let successor = restored.first { $0.index > index }?.document
                let insertion = successor.flatMap { successor in documents.firstIndex { $0 === successor } }
                documents.insert(document, at: insertion ?? documents.endIndex)
            }
            let uniqueFolder = opening.record.folderPath.flatMap { windowsByFolder[$0] }?.count == 1
            installSessionOpening(opening, in: document, useLegacyWorkspaceLayout: uniqueFolder)
            if isQuitting { document.editor.isEditable = false }
            let insertion = restored.firstIndex { $0.index > index } ?? restored.endIndex
            restored.insert((index, document), at: insertion)
            if let scratch = opening.scratch {
                recent.append((index, nil, opening.folder, scratch))
            } else if !opening.isScratch, let url = opening.url, opening.record.path != nil {
                recent.append((index, document.worktreeFileURL ?? url, opening.folder, nil))
            }
            return document
        }

        // Prepare files concurrently, then present each group once, with its final selection.
        let tabs = previous.documents.compactMap(\.tab)
        var remaining = Dictionary(grouping: tabs, by: \.group).mapValues(\.count)
        typealias Member = (index: Int, opening: SessionOpening)
        var pending: [Int: [Member]] = [:]
        func ready(_ opening: SessionOpening?, at index: Int) {
            var members: [Member] = []
            if let tab = previous.documents[index].tab {
                if let opening { pending[tab.group, default: []].append((index, opening)) }
                remaining[tab.group, default: 0] -= 1
                guard remaining[tab.group] == 0 else { return }
                members = pending.removeValue(forKey: tab.group) ?? []
                members.sort { ($0.opening.record.tab?.order ?? 0) < ($1.opening.record.tab?.order ?? 0) }
            } else if let opening {
                members = [(index, opening)]
            }
            guard !members.isEmpty else { return }
            let selected = members.firstIndex { $0.opening.record.tab?.selected == true } ?? 0
            let key = NSApp.keyWindow
            let isRestoredKey = restored.contains { $0.document.window === key }
            let preferred = members.contains { $0.index == previous.activeIndex } && isRestoredKey
            let windows = members.enumerated().map { offset, member in
                install(member.opening, at: member.index, selected: offset == selected)
            }
            let document = windows[selected]
            // Setting selectedWindow would order it immediately, before full-screen staging.
            // Insert the other tabs around the window that AppKit already has selected.
            for (index, member) in windows.enumerated() where index != selected {
                document.window.tabGroup?.insertWindow(member.window, at: index)
            }
            presentRestoredWindow(document, behind: preferred ? nil : key)
        }

        await withTaskGroup(of: (Int, SessionOpening?, [String]).self) { group in
            for (index, record) in previous.documents.enumerated() {
                group.addTask {
                    let (opening, warnings) = await self.prepareSessionOpening(record)
                    return (index, opening, warnings)
                }
            }
            var waiting: [Int: (SessionOpening?, [String])] = [:]
            var next = 0
            for await (index, opening, issues) in group {
                if placeholder == nil {
                    warnings += issues
                    ready(opening, at: index)
                } else {
                    // A caller supplying a reusable window expects it to receive the first surviving record.
                    waiting[index] = (opening, issues)
                    while let (opening, issues) = waiting.removeValue(forKey: next) {
                        warnings += issues
                        ready(opening, at: next)
                        next += 1
                    }
                }
            }
        }

        if restored.isEmpty {
            if let placeholder, documents.contains(where: { $0 === placeholder }), placeholder.canRestoreSession {
                if let placement = previous.lastWindow { placeholder.restorePlacement(placement) }
            } else if documents.isEmpty && externalRequests.isEmpty && !isQuitting {
                let document = makeDocument(placement: previous.lastWindow)
                presentRestoredWindow(document)
            }
        }
        if !isAgentCheck && !isQuitting && !warnings.isEmpty {
            let detail = warnings.joined(separator: "\n")
            Task { await activeDocument?.showError("Could Not Reopen Some Files", detail: detail) }
        }
        // Persist recency after ordering the windows, never on the path to their first frame.
        for entry in recent.sorted(by: { $0.index < $1.index }) {
            if let scratch = entry.scratch {
                await recordScratchOpen(scratch)
            } else if let url = entry.url {
                await recentFiles.record(url, in: entry.folder, rememberInFolder: false)
            }
        }
    }

    private func presentRestoredWindow(_ document: DocumentWindow, behind frontWindow: NSWindow? = nil) {
        guard !isQuitting else { return }
#if EDIT_AGENT_CHECKS
        if isAgentCheck {
            guard let observeStartupPresentationForCheck else { return }
            document.present(behind: frontWindow)
            observeStartupPresentationForCheck(document)
            return
        }
#endif
        document.present(behind: frontWindow)
    }

    @discardableResult
    func openFiles(
        _ urls: [URL], allowMissing: Bool = false, in sourceDocument: DocumentWindow? = nil,
        focusEditor: Bool = true, filesOnly: Bool = false, shouldOpen: @escaping () -> Bool = { true }
    ) async -> Bool {
        guard !urls.isEmpty, let request = beginOpening(in: sourceDocument, while: shouldOpen) else { return false }
        let document = request.document
        var allOpened = true
        for url in urls {
            do {
                guard try await openFile(url, allowMissing: allowMissing, request: request, focusEditor: focusEditor,
                                         filesOnly: filesOnly) != nil
                else { return false }
            } catch is CancellationError {
                return false
            } catch {
                allOpened = false
                await recentFiles.removeIfMissing(url)
                if !isAgentCheck && isCurrent(request, at: url) && document.canReplaceBuffer {
                    await document.showError("Could Not Open “\(url.lastPathComponent)”", detail: error.localizedDescription)
                }
            }
        }
        return allOpened
    }

    @discardableResult
    func openFile(
        _ url: URL, allowMissing: Bool = false, in sourceDocument: DocumentWindow? = nil,
        focusEditor: Bool = true, markdownLink: MarkdownLinkOpening? = nil, matchingText: String? = nil,
        filePosition: FileOpeningLocation? = nil, filesOnly: Bool = false,
        shouldOpen: @escaping () -> Bool = { true }
    ) async throws -> DocumentWindow? {
        guard let request = beginOpening(in: sourceDocument, while: shouldOpen) else { return nil }
        return try await openFile(url, allowMissing: allowMissing, request: request, focusEditor: focusEditor,
                                  markdownLink: markdownLink, matchingText: matchingText, filePosition: filePosition,
                                  filesOnly: filesOnly)
    }

    func openTerminalLink(_ link: FileReference, relativeTo directory: URL, in document: DocumentWindow) {
        guard let request = beginOpening(in: document, while: { true }) else { return }
        Task {
            guard let target = await link.resolve(in: directory), isCurrent(request, at: target.file) else { return }
            do {
                guard try await openFile(target.file, allowMissing: false, request: request, focusEditor: true,
                                         filePosition: target.position.map(FileOpeningLocation.position), filesOnly: true) != nil,
                      isCurrent(request, at: target.file) else { return }
                document.focusContent()
            } catch {
                if !isAgentCheck && isCurrent(request, at: target.file) {
                    await document.showError("Could Not Open “\(target.file.lastPathComponent)”", detail: error.localizedDescription)
                }
            }
        }
    }

    private func beginOpening(in source: DocumentWindow?, while isWanted: @escaping () -> Bool) -> OpenRequest? {
        guard !isQuitting, !Task.isCancelled, let document = source ?? activeDocument, document.canRequestOpen,
              documents.contains(where: { $0 === document }), isWanted() else { return nil }
        return OpenRequest(document: document, generation: document.beginOpenRequest(),
                           mutationGeneration: worktreeMutationGeneration, isWanted: isWanted)
    }

    private func isCurrent(_ request: OpenRequest, at target: URL) -> Bool {
        !isQuitting && !Task.isCancelled && request.generation == request.document.openRequestGeneration &&
            request.mutationGeneration == worktreeMutationGeneration && documents.contains { $0 === request.document } &&
            !isWorktreeMutationPath(target) && request.isWanted()
    }

    private func openFile(
        _ url: URL, allowMissing: Bool, request: OpenRequest, focusEditor: Bool,
        markdownLink: MarkdownLinkOpening? = nil, matchingText: String? = nil, filePosition: FileOpeningLocation? = nil,
        filesOnly: Bool = false, resolvedTarget: OpenFileTarget? = nil
    ) async throws -> DocumentWindow? {
        guard isCurrent(request, at: url) else { return nil }
        let document = request.document

        let target: OpenFileTarget
        if let resolvedTarget { target = resolvedTarget }
        else { target = await OpenFileTarget.resolve(url) }
        let (canonical, identity, isFolder) = (target.canonical, target.identity, target.isDirectory)
        guard isCurrent(request, at: canonical) else { return nil }
        guard matchingText == nil || canonical.path == url.path else { return nil }
        if isFolder {
            guard !filesOnly, matchingText == nil, filePosition == nil, markdownLink == nil else { return nil }
            let folder = URL(filePath: canonical.path, directoryHint: .isDirectory)
            return await openFolder(url, canonical: folder, request: request, focusEditor: focusEditor)
        }
        let isScratch = scratchStore.identifiesScratch(at: canonical)
        if document.hasTextDocument &&
            (document.fileURL == canonical || (identity != nil && identity == document.fileIdentity)) {
            if let matchingText, !document.editor.string.utf8.elementsEqual(matchingText.utf8) { return nil }
            document.setWorktreeFilePath(url, for: document.fileURL ?? canonical)
            if let filePosition, document.hasEditableTextDocument,
               let caret = filePosition.range.nsRange(in: document.editor.sourceString) {
                filePosition.reveal(caret, in: document)
            }
            if let scratch = document.scratchFile { await recordScratchOpen(scratch) }
            else if !isScratch { await recentFiles.record(url, in: document.folderURL) }
            return document
        }

        let scratch: ScratchFile?
        let opened: OpenedFile
        do {
            scratch = isScratch ? try await scratchStore.file(at: canonical) : nil
            opened = try await Self.readForOpening(canonical, allowMissing: allowMissing && !isScratch, allowsPreview: !isScratch)
        } catch {
            guard isCurrent(request, at: canonical) else { return nil }
            throw error
        }
        if let matchingText {
            guard case .text(let file) = opened, file.text.utf8.elementsEqual(matchingText.utf8) else { return nil }
        }
        guard await document.open(opened.destination(focusEditor: focusEditor, scratch: scratch, filePosition: filePosition),
                                  markdownLink: markdownLink, openedFrom: url, while: {
            self.isCurrent(request, at: canonical)
        }) else { return nil }
        let folder = document.folderURL
        if let scratch {
            if let current = await recordScratchOpen(scratch) { document.updateScratch(current) }
        } else if !isScratch, opened.identity != nil {
            await recentFiles.record(url, in: folder)
        } else if case .preview = opened {
            await recentFiles.removeIfMissing(url)
        }
        return document
    }

    private func openFolder(
        _ url: URL, canonical folder: URL, request: OpenRequest, focusEditor: Bool
    ) async -> DocumentWindow? {
        var opened: OpenedFile?
        let last = await recentFiles.lastFileForOpening(in: folder)
        if let last, let candidate = try? await Self.readForOpening(last.target), candidate.identity != nil {
            opened = candidate
        }
        let document = request.document
        let previousFolder = document.folderURL
        let destination = opened?.destination(focusEditor: focusEditor, folder: folder)
            ?? .emptyFolder(focusContent: focusEditor, folder: folder)
        let file = opened?.url ?? folder
        guard await document.open(destination, openedFrom: last?.path, while: {
            self.isCurrent(request, at: folder) && !self.isWorktreeMutationPath(file)
        }) else { return nil }
        if previousFolder != folder {
            controlPanel?.folderDidChange(in: document)
        }
        let recent = previousFolder == folder || controlPanel == nil ? [] : recentFiles.entries(in: folder)
        await recentFiles.recordWorktree(url, opening: opened == nil ? nil : last?.path)
        if previousFolder != folder, document.folderURL == folder, recentFiles.entries(in: folder) != recent {
            controlPanel?.recentFilesDidChange(in: document)
        }
        return document
    }

    @concurrent
    nonisolated static func readForOpening(
        _ url: URL, allowMissing: Bool = false, within folder: URL? = nil, allowsPreview: Bool = true
    ) async throws -> OpenedFile {
        try Task.checkCancellation()
        let target: URL
        if let folder {
            target = FileBuffer.canonicalURL(url)
            let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
            guard target.path.hasPrefix(prefix) else { throw FileBufferError.invalidPath(url) }
        } else {
            target = url
        }

        let identity: FileIdentity?
        let reason: String
        // Media can be much larger than text. Let the system decoders read it on demand.
        if allowsPreview, !target.pathExtension.isEmpty,
           let type = UTType(filenameExtension: target.pathExtension),
           type != .svg, !type.conforms(to: .text),
           type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .video),
           SyntaxLanguage.detected(at: target) == .plainText || !FileBuffer.hasTextPrefix(at: target),
           let mediaIdentity = FileIdentity.at(target) {
            identity = mediaIdentity
            reason = ""
        } else {
            do {
                return try .text(FileBuffer.read(target, allowMissing: allowMissing))
            } catch {
                guard allowsPreview else { throw error }
                identity = FileIdentity.at(target)
                reason = error.localizedDescription
            }
        }
        let details = await FilePreviewDetails.load(target)
        try Task.checkCancellation()
        return .preview(OpenFilePreview(url: target, identity: identity, reason: reason, details: details))
    }

    func manualIconLanguage(for recent: RecentFile) -> String? {
        if let document = activeDocument,
           document.displayedFileURL == recent.canonicalURL || document.fileIdentity == recent.identity {
            return document.manualSyntaxLanguage?.iconIdentifier
        }
        return syntaxOverrides.language(for: recent.canonicalURL)?.iconIdentifier
    }

    private func requestOpen(_ urls: [URL], allowMissing: Bool = false, in document: DocumentWindow? = nil) {
        guard !urls.isEmpty, !isQuitting else { return }
        let document = document ?? activeDocument
        Task { await openFiles(urls, allowMissing: allowMissing, in: document) }
    }

    @discardableResult
    func makeDocument(placement: WindowPlacement? = nil) -> DocumentWindow {
        let document = DocumentWindow(app: self, placement: placement)
        documents.append(document)
        return document
    }

    private func installMenus(in app: NSApplication) {
        let menuBar = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            menu.delegate = self
            menuBar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }

        let appMenu = ApplicationMenu(title: "Edit")
        appMenu.delegate = self
        appMenu.autoenablesItems = false
        appMenu.addCommand("About Edit", #selector(showAbout(_:))).target = self
        appMenu.addItem(.separator())
        let locations = NSMenu(title: "Show Edit Data in Finder")
        let preferencesFolder = isAgentCheck ? storageFolder : URL.libraryDirectory.appending(path: "Preferences")
        let preferences = preferencesFolder.appending(path: "\(Bundle.main.bundleIdentifier!).plist")
        for (id, title, url) in [
            ("support", "Application Support", storageFolder),
            ("preferences", "Preferences", preferences),
            ("zig-tests", "Zig Test Cache", ZigTestCache.location(isolated: isAgentCheck))
        ] {
            let item = locations.addCommand(title, #selector(revealDataLocation(_:)))
            item.identifier = .init("edit-data." + id)
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
        }
        appMenu.addItem(withTitle: locations.title, action: nil, keyEquivalent: "").submenu = locations
        appMenu.addItem(.separator())
        appMenu.addCommand("Hot Swap Edit", #selector(hotSwapEdit(_:))).target = self
        appMenu.addCommand("Restart Edit", #selector(restartEdit(_:))).target = self
        appMenu.addItem(withTitle: "Quit Edit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menuBar.addItem(withTitle: appMenu.title, action: nil, keyEquivalent: "").submenu = appMenu

        let file = addMenu("File")
        file.addCommand("New", #selector(newDocument(_:)), "n").target = self
        file.addCommand("New Window", #selector(newWindow(_:)), "n", [.command, .shift]).target = self
        file.addCommand("Open…", #selector(openDocument(_:)), "o").target = self
        let recent = NSMenu(title: "Open Recent")
        recent.delegate = self
        file.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "").submenu = recent
        recentMenu = recent
        file.addCommand("Go to File…", #selector(showGoToFile(_:)), "p").target = self
        file.addItem(.separator())
        file.addCommand("Save", #selector(saveDocument(_:)), "s").target = self
        file.addCommand("Save Without Format", #selector(saveDocumentWithoutFormat(_:))).target = self
        file.addCommand("Save As…", #selector(saveDocumentAs(_:)), "s", [.command, .shift]).target = self
        file.addCommand("Save as Scratch…", #selector(saveDocumentAsScratch(_:))).target = self
        file.addCommand("Close", #selector(closeDocument(_:)), "w").target = self
        file.addCommand("Close Workspace", #selector(closeWorkspace(_:))).target = self
        file.addCommand("Reopen Closed File", #selector(reopenClosedFile(_:)), "t", [.command, .shift]).target = self

        let edit = addMenu("Edit")
        edit.addCommand("Undo", Selector(("undo:")), "z")
        edit.addCommand("Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.addCommand("Cut", #selector(NSText.cut(_:)), "x")
        edit.addCommand("Copy", #selector(NSText.copy(_:)), "c")
        edit.addCommand("Paste", #selector(NSText.paste(_:)), "v")
        edit.addCommand("Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        edit.addCommand("Focus Selection", #selector(focusSelection(_:))).target = self
        edit.addCommand("Exit Focus", #selector(exitFocus(_:))).target = self
        edit.addItem(.separator())
        edit.addCommand("Complete", #selector(EditorTextView.complete(_:)), " ", [.control])
        edit.addCommand("Show Signature Help", #selector(EditorTextView.showSignatureHelp(_:)), " ", [.control, .shift])
        edit.addCommand("Format Document", #selector(EditorTextView.formatDocument(_:)), "f", [.option, .shift])
        edit.addCommand("Format on Save", #selector(toggleFormatOnSave(_:))).target = self
        edit.addItem(.separator())

        edit.addCommand("Find…", #selector(openFind(_:)), "f").target = self
        edit.addCommand("Find in Sidebar", #selector(openSidebarFind(_:))).target = self
        edit.addCommand("Find in Workspace", #selector(openWorkspaceFind(_:)), "f", [.command, .shift]).target = self
        edit.addCommand("Replace…", #selector(openReplace(_:)), "f", [.command, .option]).target = self
        edit.addCommand("Find Next", #selector(findNext(_:)), "g").target = self
        edit.addCommand("Find Previous", #selector(findPrevious(_:))).target = self
        edit.addItem(.separator())

        let lines = NSMenu(title: "Lines")
        lines.addCommand("Move Line Up", #selector(EditorTextView.moveLinesUp(_:)), "\u{F700}", [.option])
        lines.addCommand("Move Line Down", #selector(EditorTextView.moveLinesDown(_:)), "\u{F701}", [.option])
        insertLineAboveItem = lines.addCommand("Insert Line Above", #selector(EditorTextView.insertLineAbove(_:)), "\r", [.command, .shift])
        lines.addCommand("Insert Line Below", #selector(EditorTextView.insertLineBelow(_:)), "\r")
        lines.addCommand("Indent Lines", #selector(EditorTextView.indentLines(_:)), "]")
        lines.addCommand("Outdent Lines", #selector(EditorTextView.outdentLines(_:)), "[")
        lines.addCommand("Toggle Line Comments", #selector(EditorTextView.toggleLineComments(_:)), "/")
        edit.addItem(withTitle: "Lines", action: nil, keyEquivalent: "").submenu = lines

        let transformations = NSMenu(title: "Transformations")
        transformations.addCommand("Uppercase", #selector(EditorTextView.uppercaseWord(_:)))
        transformations.addCommand("Lowercase", #selector(EditorTextView.lowercaseWord(_:)))
        edit.addItem(withTitle: "Transformations", action: nil, keyEquivalent: "").submenu = transformations

        let selection = NSMenu(title: "Selection")
        selection.addCommand("Add Caret Above", #selector(EditorTextView.addCaretAbove(_:)), "\u{F700}", [.command, .option])
        selection.addCommand("Add Caret Below", #selector(EditorTextView.addCaretBelow(_:)), "\u{F701}", [.command, .option])
        selection.addCommand("Add Carets at Ends of Lines", #selector(EditorTextView.addCaretsAtLineEnds(_:)), "i", [.option, .shift])
        selection.addItem(.separator())
        selection.addCommand("Select Next Occurrence", #selector(EditorTextView.selectNextOccurrence(_:)), "d")
        selection.addCommand("Skip to Next Occurrence", #selector(EditorTextView.skipNextOccurrence(_:)))
        selection.addCommand("Select All Occurrences", #selector(EditorTextView.selectAllOccurrences(_:)), "l", [.command, .shift])
        selection.addItem(.separator())
        selection.addCommand("Go to Bracket", #selector(EditorTextView.goToBracket(_:)))
        selection.addCommand("Select to Bracket", #selector(EditorTextView.selectToBracket(_:)))
        selection.addItem(.separator())
        selection.addCommand("Undo Selection", #selector(EditorTextView.undoSelection(_:)), "u")
        selection.addCommand("Redo Selection", #selector(EditorTextView.redoSelection(_:)), "u", [.command, .shift])
        selection.addCommand("Keep Only Primary Selection", #selector(EditorTextView.keepPrimarySelection(_:)))
        edit.addItem(withTitle: "Selection", action: nil, keyEquivalent: "").submenu = selection

        let view = addMenu("View")
        view.addCommand("Markdown: preview", #selector(toggleMarkdownPreview(_:))).target = self
        view.addCommand("Toggle Sidebar", #selector(toggleSidebar(_:)), "b").target = self
        view.addCommand("Open Worktree", #selector(toggleWorktreeSidebar(_:)), "e", [.command, .shift]).target = self
        let jujutsuItem = view.addCommand("Open Jujutsu", #selector(focusJujutsu(_:)), "", [.command, .shift])
        jujutsuItem.target = self
        focusJujutsuItem = jujutsuItem
        let infoview = view.addCommand("Toggle Lean Infoview", #selector(toggleLeanInfoview(_:)), "", [.command, .shift])
        infoview.target = self
        leanInfoviewItem = infoview
        view.addCommand("Toggle Right Panel", #selector(toggleRightPanel(_:))).target = self
        view.addCommand("Command Mode…", #selector(showCommandMode(_:)), "p", [.command, .shift]).target = self
        view.addCommand("Change Language Mode…", #selector(showLanguageModes(_:))).target = self
        view.addItem(.separator())
        view.addCommand("Toggle Word Wrap", #selector(toggleWordWrap(_:))).target = self
        view.addCommand("Toggle LSP Highlight", #selector(toggleLSPHighlight(_:))).target = self
        view.addCommand("Toggle Tree-sitter Highlight", #selector(toggleTreeSitterHighlight(_:))).target = self
        view.addCommand("Increase Text Size", #selector(EditorTextView.increaseTextSize(_:)), "=")
        view.addCommand("Decrease Text Size", #selector(EditorTextView.decreaseTextSize(_:)), "-")
        view.addCommand("Reset Text Size", #selector(EditorTextView.resetTextSize(_:)), "0")
        view.addItem(.separator())
        view.addCommand("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.control, .command])

        let go = addMenu("Go")
        go.addCommand("Go Back", #selector(goBack(_:)), "-", [.control]).target = self
        go.addCommand("Go Forward", #selector(goForward(_:)), "-", [.control, .shift]).target = self
        go.addItem(.separator())
        let f8 = String(NSEvent.SpecialKey.f8.unicodeScalar)
        go.addCommand("Next Error", #selector(nextDiagnosticError(_:)), f8, []).target = self
        go.addCommand("Previous Error", #selector(previousDiagnosticError(_:)), f8, [.shift]).target = self
        go.addCommand("Go to Line or Symbol…", #selector(showDocumentSymbols(_:))).target = self
        go.addCommand("Go to Workspace Symbol…", #selector(showWorkspaceSymbols(_:))).target = self

        let window = addMenu("Window")
        window.addCommand("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        window.addCommand("Zoom", #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        window.addCommand("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "\t", [.control, .shift])
        window.addCommand("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), "\t", [.control])
        window.addCommand("Move Tab to New Window", #selector(NSWindow.moveTabToNewWindow(_:)))
        window.addCommand("Merge All Windows", #selector(NSWindow.mergeAllWindows(_:)))
        window.addCommand("Open New Windows in Tabs", #selector(toggleOpenNewWindowsInTabs(_:))).target = self
        let help = addMenu("Help")
        app.mainMenu = menuBar
        app.windowsMenu = window
        app.helpMenu = help
        updateLeanShortcut()
        updateJujutsuShortcut()
    }

#if EDIT_AGENT_CHECKS
    private func checkOnly(_ arguments: ArraySlice<String>, in document: DocumentWindow) async throws {
        guard let scope = arguments.first, arguments.count <= 2 else { throw CheckError.unknownScope }
        let screenshot = arguments.dropFirst().first
        switch scope {
        case "tabs":
            try await WindowTabsCheck.run(self, initial: document, path: screenshot)
        case "process-metrics":
            try await ProcessMetricsCheck.run(in: self, document: document) { view in
                if let screenshot { try captureCheckView(view, screenshot: screenshot) }
            }
        case "restart":
            try await RestartCheck.run(in: self, initial: document, store: sessionStore)
        case "full-restart", "full-restart-restore":
            try await FullRestartCheck.run(in: self, initial: document, store: sessionStore,
                                           restoring: scope == "full-restart-restore")
        case "shell-environment":
            try await ShellEnvironmentCheck.run()
        case "editor":
            try EditorCheck.run(in: document)
            if let aboutPanel {
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-about.png" }
                try checkWindow(aboutPanel, screenshot: target)
                try await EditorCheck.checkCoveredHover(in: makeDocument(), about: aboutPanel)
                aboutPanel.close()
            }
            try checkWindow(document.window, screenshot: screenshot)
            try MultiCaretCheck.runComposition(in: document.editor)
            try MultiCaretCheck.checkBlink()
            document.window.close()
            try await BracketCheck.run(in: self)
            try await checkEditorViewport()
            try await WordWrapCheck.run(in: self) { window, suffix in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-\(suffix).png" }
                try checkWindow(window, screenshot: target)
            }
            try await NavigationHistoryCheck.run(in: self)
        case "syntax":
            document.window.close()
            try await SyntaxCheck.run(in: self) { view, phase in
                guard let screenshot else { return }
                let target = phase == "typing" ? screenshot : URL(filePath: screenshot).deletingPathExtension().path + "-\(phase).png"
                try self.captureCheckView(view, screenshot: target)
            }
        case "inline-diff":
            if let screenshot {
                try await JJInlineDiffCheck.run(in: document) { view in
                    try self.captureCheckView(view, screenshot: screenshot)
                }
            } else {
                try await JJInlineDiffCheck.run(in: document)
            }
            try await JJEditorCheck.run(in: makeDocument()) { window in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-wrapped-track.png" }
                try self.checkWindow(window, screenshot: target)
            }
        case "files", "external-open":
            if scope == "files" {
                _ = try await FilesCheck.run(in: self)
                try await FilesCheck.checkFilePreview(in: self)
                try await HeaderCheck.run(in: self) { window in
                    let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-header.png" }
                    try checkWindow(window, screenshot: target)
                }
                try await FolderCheck.checkCloseWorkspace(in: self) { window, suffix in
                    let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-\(suffix).png" }
                    try checkWindow(window, screenshot: target)
                }
                try await StartupRestoreCheck.run(in: self)
            }
            try await ExternalOpenCheck.run(in: self) { window, suffix in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-\(suffix).png" }
                try checkWindow(window, screenshot: target)
            }
        case "side-panels":
            try await SidePanelsCheck.run(in: self)
            try await SidePanelsCheck.checkHeaderLayout(in: self) { window, phase in
                if let screenshot { try checkWindow(window, screenshot: screenshot + "-" + phase + ".png") }
            }
        case "panel-motion":
            try await PanelMotionCheck.run(in: self)
        case "terminal":
            try await SidePanelsCheck.run(in: self)
            try await TerminalCheck.checkFolderSessions(in: self)
            try await TerminalCheck.run(in: self, captureOverview: { overview in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-spaces.png" }
                try checkWindow(overview, screenshot: target)
            }) { panel in
                try checkWindow(panel, screenshot: screenshot)
            }
        case "playdate":
            try await PlaydateCheck.run(in: document) { panel in
                try checkWindow(panel, screenshot: screenshot)
            }
        case "playdate-live":
            try await PlaydateCheck.hardware(in: document) { window in
                try checkWindow(window, screenshot: screenshot)
            }
        case "brewfile":
            try await BrewfileCheck.run(in: self, document: document) { window in
                try checkWindow(window, screenshot: screenshot)
            }
        case "odin-run":
            try await RunCodeLensCheck.runOdin(in: self, document: document) { window in
                try checkWindow(window, screenshot: screenshot)
            }
        case "zig-test":
            try await RunCodeLensCheck.runZig(in: self, document: document) { window in
                try checkWindow(window, screenshot: screenshot)
            }
        case "markdown":
            try await MarkdownCheck.run(in: self, screenshot: screenshot)
        case "results":
            try ReferencesCheck.run(in: document) { window, suffix in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-\(suffix).png" }
                try checkWindow(window, screenshot: target)
            }
            try await FindCheck.run(in: self) { window in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-buffer-find.png" }
                try checkWindow(window, screenshot: target)
            }
        case "workspace-search":
            try await WorkspaceFindCheck.run(in: self) { window, suffix in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-\(suffix).png" }
                try checkWindow(window, screenshot: target)
            }
        case "control":
            try await ControlSearchCheck.run(in: self) { view, suffix in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + suffix + ".png" }
                try self.captureCheckView(view, screenshot: target)
            }
        case "jj":
            try await checkJJ(screenshot: screenshot)
        case "source-control":
            try await checkSourceControl(screenshot: screenshot)
        case "folder-settings":
            try await LanguageServerCheck.checkFolderSettings(in: self, document: document)
        case "lsp":
            try await LanguageServerCheck.run(in: self, document: document, capture: { window in
                try self.checkWindow(window, screenshot: screenshot)
            }, captureHover: { view, suffix in
                guard let screenshot else { return }
                let file = URL(fileURLWithPath: screenshot).deletingPathExtension().path + "-" + suffix + ".png"
                try self.captureCheckView(view, screenshot: file)
            }, captureServers: { view, toggle in
                guard let screenshot else { return }
                let suffix = toggle == .start ? "-servers-stopped.png" : "-servers.png"
                let file = URL(fileURLWithPath: screenshot).deletingPathExtension().path + suffix
                try self.captureCheckView(view, screenshot: file)
            })
        case "lsp-rename":
            try await LanguageServerRenameCheck.run(in: self, document: document) { view, suffix in
                let target = screenshot.map { URL(filePath: $0).deletingPathExtension().path + "-\(suffix).png" }
                try self.captureCheckView(view, screenshot: target)
            }
        case "lsp-zig-analyzer":
            try await LanguageServerCheck.checkZigAnalyzer(in: self, replacing: document) { view, suffix in
                let target = if let suffix, let screenshot {
                    URL(filePath: screenshot).deletingPathExtension().path + "-\(suffix).png"
                } else { screenshot }
                try self.captureCheckView(view, screenshot: target)
            }
        case "lsp-progress":
            try await LanguageServerProgressCheck.run(in: self, document: document) { view, suffix in
                guard let screenshot else { return }
                let file = URL(fileURLWithPath: screenshot).deletingPathExtension().path + "-" + suffix + ".png"
                try self.captureCheckView(view, screenshot: file)
            }
        case "lsp-state":
            try await LanguageServerStateCheck.run(in: self, replacing: document) { window in
                try checkWindow(window, screenshot: screenshot)
            }
        case "lsp-highlight":
            func target(_ suffix: String) -> String? {
                screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-\(suffix).png" }
            }
            try await LSPSemanticHighlightCheck.run(in: self, document: document) { window, suffix in
                try self.checkWindow(window, screenshot: target(suffix))
            } captureControl: { view, suffix in
                try self.captureCheckView(view, screenshot: target(suffix))
            }
        case "lsp-swift":
            try await SourceKitLSPCheck.run(in: self, document: document) { view, suffix in
                guard let screenshot else { return }
                let file = URL(fileURLWithPath: screenshot).deletingPathExtension().path + "-" + suffix + ".png"
                try self.captureCheckView(view, screenshot: file)
            }
        case "lsp-diagnostics":
            try await LSPDiagnosticsCheck.run(in: self, document: document) { window, suffix in
                let target = screenshot.map { file in
                    suffix.map { URL(filePath: file).deletingPathExtension().path + "-\($0).png" } ?? file
                }
                try self.checkWindow(window, screenshot: target)
            }
        case "lsp-lean":
            try PanelSessionCheck.checkLeanFrame(in: self)
            try await LeanLSPCheck.run(in: self, document: document) { window in
                let target = screenshot.map { URL(fileURLWithPath: $0).deletingPathExtension().path + "-definition.png" }
                try checkWindow(window, screenshot: target)
            }
            try await LanguageServerRenameCheck.checkLean(in: self, document: makeDocument())
            try await LeanInfoviewCheck.run(in: self, document: makeDocument()) { window in
                try checkWindow(window, screenshot: screenshot)
            } captureHover: { view in
                let target = screenshot.map { URL(filePath: $0).deletingPathExtension().path + "-hover.png" }
                try self.captureCheckView(view, screenshot: target)
            } captureUnicode: { view in
                let target = screenshot.map { URL(filePath: $0).deletingPathExtension().path + "-unicode.png" }
                try self.captureCheckView(view, screenshot: target)
            }
        case "lsp-odin":
            try await OdinLSPCheck.run(in: self, document: document) { view, suffix in
                let target = screenshot.map {
                    suffix.isEmpty ? $0 : URL(filePath: $0).deletingPathExtension().path + "-\(suffix).png"
                }
                try self.captureCheckView(view, screenshot: target)
            }
        case "lsp-editing":
            try await LanguageServerEditingCheck.run(in: self, document: document)
        case "lsp-solidity":
            try await SolidityLSPCheck.run(in: self, document: document) { view in
                guard let screenshot else { return }
                try self.captureCheckView(view, screenshot: screenshot)
            }
        case "lsp-c-family":
            try await SourceKitLSPCheck.checkCFamily(in: self, document: document) { window, suffix in
                let target = screenshot.flatMap { path in
                    suffix.map { URL(fileURLWithPath: path).deletingPathExtension().path + "-\($0).png" } ?? path
                }
                try checkWindow(window, screenshot: target)
            }
        case "scratches":
            try await ScratchCheck.run(in: self)
            try await ScratchTreeCheck.run(in: self)
        case "worktree":
            try await WorktreeCheck.run(in: self) { window, suffix in
                let target = screenshot.map { suffix.isEmpty ? $0 : URL(filePath: $0).deletingPathExtension().path + suffix + ".png" }
                try checkWindow(window, screenshot: target)
            }
        default:
            throw CheckError.unknownScope
        }
        print("Edit passed its native \(scope) checks without activation.")
    }

    private func checkEditorViewport() async throws {
        try EditorSelectionUnderlayCheck.run(in: makeDocument())
        try await EditorCheck.checkViewportResize(in: makeDocument())
        try await EditorCheck.checkInspectorOverflow(in: makeDocument())
        try await EditorCheck.checkCurrentLinePaint()
        try await EditorCheck.checkScrolledZoom(in: makeDocument())
        try await EditorCheck.checkScrollReversal(in: self)
    }

    private func checkJJ(screenshot: String? = nil) async throws {
        try await JJEditorCheck.run(in: makeDocument())
        try await JJInlineDiffCheck.run(in: makeDocument())
        try await JJIndicatorCheck.run(in: self) { window in
            for name: NSAppearance.Name in [.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: name)
                try checkWindow(window, screenshot: name == .darkAqua ? screenshot : nil)
            }
        }
        try await checkSourceControl()
        print("Edit passed its native Jujutsu indicator checks without activation.")
    }

    private func checkSourceControl(screenshot: String? = nil) async throws {
        try await SourceControlCheck.run(in: self) { window in
            for name: NSAppearance.Name in [.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: name)
                try checkWindow(window, screenshot: name == .aqua ? screenshot : nil)
            }
        }
    }

    private func checkWindow(_ window: NSWindow, screenshot: String?) throws {
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited, !app.isActive, !window.isVisible,
              let frameView = window.contentView?.superview else {
            throw CheckError.unexpectedWindow
        }

        window.layoutIfNeeded()
        try captureCheckView(frameView, screenshot: screenshot)
    }

    private func captureCheckView(_ view: NSView, screenshot: String?) throws {
        let bounds = view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw CheckError.unrenderableWindow
        }
        view.cacheDisplay(in: bounds, to: bitmap)
        if let screenshot {
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw CheckError.unrenderableWindow
            }
            try png.write(to: URL(fileURLWithPath: screenshot), options: .atomic)
        }
    }

    private enum CheckError: LocalizedError {
        case unknownScope
        case unexpectedWindow
        case unrenderableWindow

        var errorDescription: String? {
            switch self {
            case .unknownScope:
                "Expected an editor or inline-diff check scope."
            case .unexpectedWindow:
                "Expected a hidden, non-activating window."
            case .unrenderableWindow:
                "AppKit could not render the window."
            }
        }
    }
#endif
}

// AppKit treats the first menu titled "Edit" as the text-editing menu and
// repeatedly inserts system commands. Keep the application menu fixed once attached.
private final class ApplicationMenu: NSMenu {
    override func insertItem(_ newItem: NSMenuItem, at index: Int) {
        guard supermenu == nil else { return }
        super.insertItem(newItem, at: index)
    }
}

private extension NSMenu {
    @discardableResult
    func addCommand(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
