import AppKit

extension ScratchFile {
    var filenameURL: URL { URL(filePath: "/").appending(path: name, directoryHint: .notDirectory) }
}

@MainActor
final class ScratchWorktreeActions {
    private enum Change {
        case metadata([ScratchFile], name: String)
        case trash([ScratchFile])
        case restore([TrashedScratch])

        var name: String {
            switch self {
            case .metadata(_, let name): name
            case .trash, .restore: "Move to Trash"
            }
        }
    }

    private weak var document: DocumentWindow?
    private unowned let app: Edit
    private let commands: SidebarFileCommands
    private var histories: [String?: SidebarEditHistory<Change>] = [:]
    private var scope: String? { ScratchStore.folderPath(for: document?.folderURL) }
    var lastNewEdit: ContinuousClock.Instant? { histories[scope]?.lastNewEdit }

    init(document: DocumentWindow, app: Edit) {
        self.document = document
        self.app = app
        commands = SidebarFileCommands(document: document, app: app)
    }

    var canWork: Bool {
        guard let document else { return false }
        return !app.isPerformingScratchOperation && !app.isQuitting && document.canReplaceBuffer &&
            app.documents.contains { $0 === document }
    }

    func menu(
        file: ScratchFile?, folderPath: String?, selection: [ScratchFile], categories: [String?],
        rename: @escaping () -> Void, create: @escaping () -> Void,
        remove: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let file {
            let files = selection.isEmpty ? [file] : selection
            commands.addOpenItems(to: menu, for: app.scratchStore.url(for: file), isDirectory: false)
            menu.addItem(.separator())
            commands.addClipboardItems(to: menu, for: files.map(app.scratchStore.url(for:)), relativeTo: document?.folderURL)
            menu.addItem(.separator())
            menu.addItem(commands.action("Rename…", enabled: canWork, body: rename))
            let moveItem = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
            moveItem.submenu = moveMenu(for: files, categories: categories)
            moveItem.isEnabled = canWork
            menu.addItem(moveItem)
            commands.addTrashItem(to: menu, enabled: canWork, perform: remove)
        } else {
            addCreationItems(to: menu, create: create)
            let canPaste = !app.isAgentCheck && !SidebarFileCommands.fileURLs(on: .general).isEmpty
            let paste = commands.action("Paste", enabled: canWork && canPaste) { [weak self] in
                _ = self?.transfer(SidebarFileCommands.fileURLs(on: .general), to: folderPath)
            }
            if let folderPath {
                let directory = URL(filePath: folderPath, directoryHint: .isDirectory)
                commands.addOpenItems(to: menu, for: directory, isDirectory: true)
                menu.addItem(.separator())
                commands.addClipboardItems(to: menu, for: [directory], relativeTo: document?.folderURL, paste: paste)
            } else {
                menu.addItem(.separator())
                menu.addItem(paste)
            }
        }
        return menu
    }

    func addCreationItems(to menu: NSMenu, title: String = "New File…", create: @escaping () -> Void) {
        menu.addItem(commands.action(title, enabled: canWork, body: create))
    }

    private func moveMenu(for files: [ScratchFile], categories: [String?]) -> NSMenu {
        let menu = NSMenu(title: "Move to")
        menu.autoenablesItems = false
        for path in categories {
            let title = path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Global"
            menu.addItem(commands.action(title, enabled: canWork && files.contains { $0.folderPath != path }) { [weak self] in
                _ = self?.move(files, to: path, copying: false)
            })
        }
        menu.addItem(.separator())
        menu.addItem(commands.action("Choose Folder…", enabled: canWork) { [weak self] in
            Task { [weak self] in
                guard let self, let path = await document?.chooseScratchFolder() else { return }
                _ = move(files, to: path, copying: false)
            }
        })
        return menu
    }

    func commitName(_ name: String, file: ScratchFile?, folderPath: String?) async throws -> ScratchFile {
        guard canWork, app.beginScratchOperation() else { throw CocoaError(.fileWriteUnknown) }
        defer { app.endScratchOperation() }
        if let file {
            let before = try await app.scratchStore.file(at: app.scratchStore.url(for: file)) ?? file
            let renamed = try await app.scratchStore.rename(file.id, to: name)
            if before != renamed {
                record(.metadata([before], name: "Rename"))
                app.scratchesDidChange(updated: [renamed])
            }
            return renamed
        }
        let folder = folderPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let (created, _) = try await app.scratchStore.create(name: name, text: "", format: FileFormat(), in: folder)
        app.scratchesDidChange()
        return created
    }

    @discardableResult
    func move(_ files: [ScratchFile], to folderPath: String?, copying: Bool) -> Bool {
        guard !files.isEmpty else { return false }
        if copying { return transfer(files.map(app.scratchStore.url(for:)), to: folderPath) }
        let ids = Set(files.map(\.id))
        return run("Could Not Move Scratches") { [self] in
            let before = try await app.scratchStore.files().filter { ids.contains($0.id) }
            let moved = try await app.scratchStore.move(files.map(\.id), to: folderPath)
            guard !moved.isEmpty else { return }
            let movedIDs = Set(moved.map(\.id))
            record(.metadata(before.filter { movedIDs.contains($0.id) }, name: "Move"))
            app.scratchesDidChange(updated: moved)
        }
    }

    @discardableResult
    func transfer(_ urls: [URL], to folderPath: String?) -> Bool {
        guard !urls.isEmpty else { return false }
        return run("Could Not Copy Files to Scratches") { [self] in
            _ = try await app.scratchStore.importFiles(urls, into: folderPath)
            app.scratchesDidChange()
        }
    }

    func choosePreviousProject(for folder: URL) async {
        guard let document, let destination = ScratchStore.folderPath(for: folder), canWork else { return }
        do {
            let records = try await app.scratchStore.files()
            guard document.folderURL == folder, canWork else { return }
            let paths = Set(records.compactMap(\.folderPath)).subtracting([destination]).sorted()
            guard !paths.isEmpty else {
                await document.showError("No Other Project Scratches", detail: "Every saved project scratch is already in this Worktree.")
                return
            }
            let alert = NSAlert()
            alert.messageText = "Reconnect Project Scratches"
            alert.informativeText = "Choose the previous location of this project. Its scratches will be attached to " + destination + "."
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 390, height: 28), pullsDown: false)
            picker.addItems(withTitles: paths)
            alert.accessoryView = picker
            alert.addButton(withTitle: "Reconnect")
            alert.addButton(withTitle: "Cancel")
            guard await alert.beginSheetModal(for: document.window) == .alertFirstButtonReturn,
                  document.folderURL == folder, let old = picker.selectedItem?.title else { return }
            reconnect(from: old, to: destination)
        } catch {
            await document.showError("Could Not Load Scratches", detail: error.localizedDescription)
        }
    }

    func reconnect(from old: String, to destination: String) {
        guard old != destination else { return }
        run("Could Not Reconnect Scratches") { [self] in
            let (before, updated) = try await app.scratchStore.reconnect(from: old, to: destination)
            guard !updated.isEmpty else { return }
            record(.metadata(before, name: "Reconnect Scratches"))
            app.scratchesDidChange(updated: updated)
        }
    }

    func renameUnlisted(_ file: ScratchFile) async {
        guard let document, canWork else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Scratch"
        let field = NSTextField(string: file.name)
        field.frame.size = NSSize(width: 300, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard await alert.beginSheetModal(for: document.window) == .alertFirstButtonReturn else { return }
        do { _ = try await commitName(field.stringValue, file: file, folderPath: file.folderPath) }
        catch { await document.showError("Could Not Rename Scratch", detail: error.localizedDescription) }
    }

    func trash(_ files: [ScratchFile], didRemove: @escaping () -> Void) {
        guard !files.isEmpty else { return }
        run("Could Not Move Scratches to Trash") { [self] in
            let trashed = try await trash(files)
            if !trashed.isEmpty {
                record(.restore(trashed))
                didRemove()
            }
        }
    }

    private func trash(_ files: [ScratchFile]) async throws -> [TrashedScratch] {
        let urls = files.map(app.scratchStore.url(for:))
        let trashed = try await app.performWorktreeMutation(affecting: urls) {
            let records = try await self.app.scratchStore.trash(files.map(\.id))
            for record in records {
                let url = self.app.scratchStore.url(for: record.file)
                for document in self.app.documents { document.detachTrashedFile(at: url) }
            }
            return records
        }
        app.scratchesDidChange()
        return trashed
    }

    func nextUndo(redo: Bool, after cutoff: ContinuousClock.Instant?) -> (name: String, time: ContinuousClock.Instant)? {
        guard canWork, let history = histories[scope], let entry = redo ? history.redo.last : history.undo.last,
              !redo || cutoff.map({ $0 < entry.time }) != false else { return nil }
        return (entry.change.name, entry.time)
    }

    func undo(redo: Bool, reveal: @escaping ([ScratchFile]) -> Void) {
        let project = scope
        guard var history = histories[project], let change = (redo ? history.redo.last : history.undo.last)?.change else { return }
        run("Could Not \(redo ? "Redo" : "Undo") \(change.name)") { [self] in
            let inverse: Change
            switch change {
            case .metadata(let records, let name):
                let ids = Set(records.map(\.id))
                let before = try await app.scratchStore.files().filter { ids.contains($0.id) }
                let updated = try await app.scratchStore.restoreMetadata(records)
                app.scratchesDidChange(updated: updated)
                reveal(updated)
                inverse = .metadata(before, name: name)
            case .restore(let records):
                let restored = try await app.scratchStore.restore(records)
                app.scratchesDidChange()
                reveal(restored)
                inverse = .trash(restored)
            case .trash(let files):
                inverse = .restore(try await trash(files))
            }
            if redo {
                history.redo.removeLast()
                history.undo.append(.init(inverse))
            } else {
                history.undo.removeLast()
                history.redo.append(.init(inverse))
            }
            histories[project] = history
        }
    }

    private func record(_ change: Change) {
        histories[scope, default: .init()].record(change)
    }

    @discardableResult
    private func run(_ title: String, operation: @escaping @MainActor () async throws -> Void) -> Bool {
        guard canWork, app.beginScratchOperation() else { return false }
        Task {
            defer { app.endScratchOperation() }
            do { try await operation() }
            catch { await document?.showError(title, detail: error.localizedDescription) }
        }
        return true
    }
}
