import AppKit

@MainActor
final class SidebarFileTree: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    enum Mode { case worktree, sourceControl }

    private enum RowID: Hashable {
        case file(String)
        case scratchRoot
        case scratchCategory(String?)
        case scratch(UUID)
        case draft(UUID)
        case revisionPath(String, directory: Bool)

        static func fileURL(_ url: URL) -> Self { .file(WorktreeFileOperations.path(url)) }

        var filePath: String? {
            if case .file(let path) = self { return path }
            return nil
        }
    }

    private final class Item: NSObject {
        let id: RowID
        let fileURL: URL?
        let isDirectory: Bool
        let outside: Bool
        var scratchFile: ScratchFile?
        var sourceControlFile: JJSourceControlFile?
        var sourceControlStatus = JJStatusCounts()
        var displayName: String?
        weak var worktreeParent: Item?
        var linkedDirectory: WorktreeDirectory.DirectoryLink?
        var enclosingDirectoryLink: WorktreeDirectory.DirectoryLink? { linkedDirectory ?? worktreeParent?.enclosingDirectoryLink }
        var canChangeContents: Bool { !outside && enclosingDirectoryLink?.isInsideWorktree != false }
        var canChangeName: Bool { worktreeParent?.canChangeContents == true }
        var isIgnored = false
        var isSystemHidden = false
        var hasHiddenParent = false
        var children: [Item] = []
        var visibleChildren: [Item] = []
        var isLoaded = false
        var expandWithAnimationWhenLoaded = false

        init(_ id: RowID, directory: Bool, fileURL: URL? = nil, outside: Bool = false) {
            self.id = id
            self.fileURL = fileURL
            self.isDirectory = directory
            self.outside = outside
        }

        convenience init(_ url: URL, directory: Bool, outside: Bool = false) {
            self.init(.fileURL(url), directory: directory, fileURL: url, outside: outside)
        }

        var scratchCategory: String? {
            if case .scratchCategory(let folder) = id { return folder }
            return nil
        }

        var name: String {
            if let scratchFile { return scratchFile.name }
            if let displayName { return displayName }
            guard let fileURL, let path = id.filePath else { return "" }
            if outside && isDirectory { return (path as NSString).abbreviatingWithTildeInPath }
            return fileURL.lastPathComponent.isEmpty ? path : fileURL.lastPathComponent
        }
    }

    private enum NameRequest {
        case worktree(WorktreeActions.NameRequest, root: URL)
        case scratch(file: ScratchFile?, category: String?)
    }

    final class NameField: NSTextField {
        let nameEditor = InputFieldEditor.make()
    }

    private enum OpenTarget: Equatable {
        case file(URL)
        case scratch(UUID)
        case revision(JJSourceControlFile, RevisionSelection)
    }

    private struct RevisionSelection: Equatable {
        let revision: JJSourceControlRevision
        let workspace: JJWorkspace
        let operationID: String
    }

    @MainActor
    private final class NameEdit {
        let request: NameRequest
        let entry: Item
        let draftParent: Item?
        let selection: [RowID]
        let field = NameField()
        var submitting = false
        var error: NSPopover?

        init(request: NameRequest, entry: Item, draftParent: Item?, selection: [RowID]) {
            self.request = request
            self.entry = entry
            self.draftParent = draftParent
            self.selection = selection
        }
    }

    private let container = NSView()
    private let scroll = SidebarFileTreeScrollView()
    private let tree = SidebarFileTreeOutline()
    private unowned let document: DocumentWindow
    private unowned let app: Edit
    private let mode: Mode
    private var root: Item?
    private var scratchGroup: Item?
    private var outside: Item?
    private var currentRow: RowID?
    private var currentDirectories: Set<RowID> = []
    private var rowToReveal: RowID?
    private var pendingRename: RowID?
    private var restoredSelection: [RowID] = []
    private var selectionRevision: UInt64 = 0
    private var restoringSelection = false
    private var expanded: Set<RowID> = []
    private var isActive = false
    private var reloading = false
    private var pendingOpen: (target: OpenTarget, focusSelectionRevision: UInt64?)?
    private var openingFile: Task<Void, Never>?
    private var nameEdit: NameEdit?
    private var currentScratchID: UUID?
    private var pendingScratchFiles: [ScratchFile]?
    private var jjDecorations: JJWorktreeDecorations?
    private var diagnosticPaths: Set<String> = []
    private var diagnosticDirectories: Set<String> = []
    private var revisionSelection: RevisionSelection?
    private var revisionFiles: [JJSourceControlFile] = []
    private var revisionItems: [RowID: Item] = [:]

    private lazy var worktreeSource = mode == .worktree ? SidebarWorktreeSource(
        document: document, app: app,
        refresh: { [weak self] in self?.refresh() },
        visibilityChanged: { [weak self] in self?.reloadTree() },
        directoriesChanged: { [weak self] paths, reload in self?.refreshDirectories(paths, reload: reload) },
        editName: { [weak self] in self?.beginNameEdit($0, in: $1) }
    ) : nil
    private lazy var scratchSource = mode == .worktree ? SidebarScratchSource(document: document, app: app) : nil

    var view: NSView { container }
    var outline: NSOutlineView { tree }
#if EDIT_AGENT_CHECKS
    fileprivate(set) var fullReloadCountForCheck = 0
#endif
    var isObservingWorktree: Bool { mode == .worktree && isActive }
    var showsHidden: Bool { worktreeSource?.showsHidden == true }
    var onDiscardSourceControlFile: ((SourceControlFileRestore) -> Void)?

    init(document: DocumentWindow, app: Edit, mode: Mode) {
        self.document = document
        self.app = app
        self.mode = mode
        super.init()

        let column = NSTableColumn(identifier: .init("Name"))
        column.resizingMask = .autoresizingMask
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.headerView = nil
        // Keep regular-weight selections and start the outline at the top of the clip view.
        tree.style = .fullWidth
        tree.indentationPerLevel = 12
        // Keep the column fitted to the sidebar as new indentation levels appear.
        tree.autoresizesOutlineColumn = false
        column.minWidth = 0
        tree.backgroundColor = .clear
        tree.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tree.intercellSpacing.width = 0
        tree.allowsMultipleSelection = mode != .sourceControl
        tree.allowsEmptySelection = true
        tree.floatsGroupRows = false
        switch mode {
        case .worktree: tree.setAccessibilityLabel("Worktree")
        case .sourceControl: tree.setAccessibilityLabel("Changed Files")
        }
        tree.dataSource = self
        tree.delegate = self
        tree.owner = self
        if mode != .sourceControl {
            tree.registerForDraggedTypes([.fileURL])
            tree.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
            tree.setDraggingSourceOperationMask(.copy, forLocal: false)
        }

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 10, right: 0)
        scroll.contentView.clipsToBounds = true
        scroll.documentView = tree
        scroll.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active {
            pendingRename = nil
            restoredSelection.removeAll()
            selectionRevision &+= 1
            pendingOpen = nil
            if let nameEdit { finishNameEdit(nameEdit) }
        }
        worktreeSource?.setActive(active)
        if mode == .worktree { document.updateJJContext() }
        if active {
            rowToReveal = currentRow
            if currentScratchID != nil, !currentDirectories.isSubset(of: expanded) {
                expanded.formUnion(currentDirectories)
                reloadTree()
            } else {
                revealPendingItem()
            }
            if root?.isLoaded == true { refresh() }
        }
    }

    func update(folder: URL?, currentFile: URL?, revealCurrentFile: Bool = true) {
        let folder = folder?.standardizedFileURL
        let rootID = folder.map(RowID.fileURL) ?? .scratchRoot
        let rootChanged = root?.id != rootID
        if rootChanged {
            pendingRename = nil
            restoredSelection.removeAll()
            pendingOpen = nil
            selectionRevision &+= 1
            if let nameEdit { finishNameEdit(nameEdit) }
            root = Item(rootID, directory: true, fileURL: folder)
            scratchGroup = nil
            currentScratchID = nil
            pendingScratchFiles = nil
            expanded.removeAll()
            worktreeSource?.setFolder(folder)
        }

        let file = currentFile?.standardizedFileURL
        let fileID = file.map(RowID.fileURL)
        if !rootChanged, document.scratchFile != nil {
            if let outside {
                expanded.remove(outside.id)
                self.outside = nil
                reloadTree()
            }
            return
        }
        guard rootChanged || currentRow != fileID else { return }
        currentScratchID = nil
        currentRow = fileID
        currentDirectories = []
        if !rootChanged, let outside { expanded.remove(outside.id) }
        outside = nil
        // Loading a previous selection must not move the highlight back during rapid navigation.
        rowToReveal = revealCurrentFile && openingFile == nil ? fileID : nil
        if let file, let folder, WorktreeFileOperations.contains(file, in: folder) {
            currentDirectories = ancestors(of: file, in: folder)
            expanded.formUnion(currentDirectories.subtracting([rootID]))
        } else if folder != nil, let file {
            let parent = Item(file.deletingLastPathComponent(), directory: true, outside: true)
            parent.visibleChildren = [Item(file, directory: false, outside: true)]
            outside = parent
            expanded.insert(parent.id)
        }
        reloadTree()
    }

    func updateScratches(_ files: [ScratchFile], current: UUID?) {
        guard mode == .worktree else { return }
        if nameEdit != nil {
            pendingScratchFiles = files
            return
        }
        installScratchFiles(files, current: current, preserving: selectedItems.map(\.id))
    }

    func updateSourceControl(
        revision: JJSourceControlRevision, workspace: JJWorkspace, operationID: String, files: [JJSourceControlFile]
    ) {
        guard mode == .sourceControl else { return }
        let previous = revisionSelection
        let sameChange = previous?.workspace == workspace && previous?.revision.changeID == revision.changeID
        revisionSelection = RevisionSelection(revision: revision, workspace: workspace, operationID: operationID)
        guard !sameChange || revisionFiles != files else { return }
        let selection = sameChange ? selectedItems.map(\.id) : []
        let previousDirectories = sameChange ? Set(revisionItems.keys) : []
        if !sameChange { expanded.removeAll() }
        revisionFiles = files
        revisionItems.removeAll(keepingCapacity: true)
        let root = Item(.revisionPath("", directory: true), directory: true, fileURL: workspace.root)
        root.isLoaded = true
        self.root = root
        for file in files {
            let components = file.path.split(separator: "/")
            guard let name = components.last, !components.contains(where: { $0 == "." || $0 == ".." }),
                  components.joined(separator: "/") == file.path else { continue }
            var parent = root
            var path = ""
            for component in components.dropLast() {
                if !path.isEmpty { path += "/" }
                path += component
                let id = RowID.revisionPath(path, directory: true)
                let folder: Item
                if let existing = revisionItems[id] {
                    folder = existing
                } else {
                    let url = workspace.root.appending(path: path, directoryHint: .isDirectory)
                    folder = Item(id, directory: true, fileURL: url)
                    folder.displayName = String(component)
                    folder.isLoaded = true
                    parent.children.append(folder)
                    revisionItems[id] = folder
                    if !previousDirectories.contains(id), files.count <= 100 || parent === root { expanded.insert(id) }
                }
                folder.sourceControlStatus.add(file.status)
                parent = folder
            }
            let id = RowID.revisionPath(file.path, directory: false)
            guard revisionItems[id] == nil else { continue }
            let url = workspace.root.appending(path: file.path, directoryHint: .notDirectory)
            let item = Item(id, directory: false, fileURL: url)
            item.displayName = String(name)
            item.sourceControlFile = file
            parent.children.append(item)
            revisionItems[id] = item
        }
        for folder in [root] + revisionItems.values.filter(\.isDirectory) {
            folder.children.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        expanded.formIntersection(revisionItems.keys)
        reloadTree(keeping: selection)
    }

    func clearSourceControl() {
        guard mode == .sourceControl, root != nil else { return }
        revisionSelection = nil
        revisionFiles = []
        revisionItems = [:]
        expanded.removeAll()
        root = nil
        reloadTree()
    }

    private func installScratchFiles(_ files: [ScratchFile], current: UUID?, preserving selection: [RowID], forceReload: Bool = false) {
        guard let scratchSource, let root else { return }
        let project = ScratchStore.folderPath(for: document.folderURL)
        let changed = scratchSource.replaceContents(files, project: project)
        guard changed || scratchGroup == nil || forceReload else {
            updateScratchCurrent(current, reveal: true)
            return
        }
        let id = RowID.scratchCategory(project)
        let group = scratchGroup.flatMap { $0.id == id ? $0 : nil } ?? Item(id, directory: true)
        let previous = Dictionary(uniqueKeysWithValues: group.children.map { ($0.id, $0) })
        group.displayName = "Scratches"
        group.isLoaded = true
        group.children = scratchSource.files.map { file in
            let id = RowID.scratch(file.id)
            let item = previous[id] ?? Item(id, directory: false)
            item.scratchFile = file
            return item
        }
        group.visibleChildren = group.children
        scratchGroup = group
        if current != nil || currentScratchID != nil { setScratchCurrent(current, reveal: true) }
        // The virtual group is always the last project child when present.
        let visible = visibleScratchGroup != nil
        if forceReload || (root.visibleChildren.last === group) != visible {
            reloadTree(keeping: selection)
        } else if visible && (tree.isItemExpanded(group) || expanded.contains(id)) {
            reloadChildren(of: group, keeping: selection)
        }
    }

    func updateScratchCurrent(_ id: UUID?, reveal: Bool) {
        guard mode == .worktree, currentScratchID != id else { return }
        // Refreshing an unchanged outline resets AppKit's selection anchor during click-to-open.
        setScratchCurrent(id, reveal: reveal)
        if reveal && openingFile == nil {
            revealActiveScratch()
        }
    }

    func revealCurrentScratch() {
        guard currentScratchID != nil, openingFile == nil, let currentRow else { return }
        rowToReveal = currentRow
        expanded.formUnion(currentDirectories)
        revealActiveScratch()
    }

    private func revealActiveScratch() {
        guard nameEdit == nil, let id = currentDirectories.first, let category = item(at: id) else { return }
        if !tree.isItemExpanded(category) { tree.setFolderExpanded(category, expanded: true, animated: false) }
        revealPendingItem()
    }

    private func setScratchCurrent(_ id: UUID?, reveal: Bool) {
        let file = id.flatMap { scratchSource?.file($0) }
        let next = file.map { RowID.scratch($0.id) }
        let directories = Set(file.map { [RowID.scratchCategory($0.folderPath)] } ?? [])
        let changed = currentScratchID != id || currentRow != next || currentDirectories != directories
        currentScratchID = id
        currentRow = next
        currentDirectories = directories
        if changed && reveal && openingFile == nil {
            rowToReveal = next
            expanded.formUnion(currentDirectories)
        }
    }

    private func ancestors(of url: URL, in folder: URL) -> Set<RowID> {
        let rootID = RowID.fileURL(folder)
        var ids: Set<RowID> = []
        var ancestor = url.deletingLastPathComponent()
        while WorktreeFileOperations.contains(ancestor, in: folder) {
            let id = RowID.fileURL(ancestor)
            ids.insert(id)
            if id == rootID { break }
            ancestor.deleteLastPathComponent()
        }
        return ids
    }

    func setShowsHidden(_ enabled: Bool) { worktreeSource?.setShowsHidden(enabled) }

    func refresh() {
        guard mode == .worktree, let root else { return }
        for item in expandedDirectories(from: root) { load(item, force: true) }
    }

    fileprivate func selectFirstRowIfNeeded() {
        guard mode == .worktree, document.displayedFileURL == nil, nameEdit == nil,
              tree.selectedRow == -1, tree.numberOfRows > 0 else { return }
        selectRows(IndexSet(integer: 0))
        tree.scrollRowToVisible(0)
    }

    private func refreshDirectories(_ paths: Set<String>, reload: Bool) {
        guard let root else { return }
        if reload {
            refresh()
        } else {
            for item in expandedDirectories(from: root) where item.id.filePath.map(paths.contains) == true {
                load(item, force: true)
            }
        }
    }

    private func expandedDirectories(from item: Item) -> [Item] {
        var pending = [item]
        var directories: [Item] = []
        while let next = pending.popLast() {
            guard next === root || tree.isItemExpanded(next) else { continue }
            directories.append(next)
            pending.append(contentsOf: next.visibleChildren.filter(\.isDirectory))
        }
        return directories
    }

    private func load(_ item: Item, force: Bool = false) {
        guard let url = item.fileURL, !item.outside, item.isDirectory, item !== provisionalEntry else { return }
        if let link = item.linkedDirectory { worktreeSource?.observeDirectoryLink(url, target: link.target) }
        worktreeSource?.load(url, alreadyLoaded: item.isLoaded, force: force) { [weak self, weak item] entries in
            guard let item else { return }
            self?.apply(entries, to: item)
        }
    }

    private func apply(_ entries: [WorktreeDirectory.Entry], to item: Item) {
        let shouldAnimateExpansion = item.expandWithAnimationWhenLoaded
        let firstLoad = !item.isLoaded && item.visibleChildren.isEmpty
        item.expandWithAnimationWhenLoaded = false
        let changed = !item.isLoaded || entries.count != item.children.count || zip(entries, item.children).contains { entry, child in
            RowID.fileURL(entry.url) != child.id || entry.isDirectory != child.isDirectory ||
                entry.linkedDirectory != child.linkedDirectory || entry.isIgnored != child.isIgnored || entry.isHidden != child.isSystemHidden
        }
        item.isLoaded = true
        // Reloading identical rows would interrupt the outline's expansion animation.
        guard changed || shouldAnimateExpansion else { return }
        var previous = Dictionary(uniqueKeysWithValues: item.children.map { ($0.id, $0) })
        item.children = entries.map { entry in
            let child: Item
            if let existing = previous[.fileURL(entry.url)], existing.isDirectory == entry.isDirectory {
                previous.removeValue(forKey: existing.id)
                if existing.linkedDirectory != nil && existing.linkedDirectory != entry.linkedDirectory {
                    worktreeSource?.stopObservingDirectoryLinks(under: entry.url)
                }
                child = existing
            } else {
                child = Item(entry.url, directory: entry.isDirectory)
            }
            child.worktreeParent = item
            child.linkedDirectory = entry.linkedDirectory
            child.isIgnored = entry.isIgnored
            child.isSystemHidden = entry.isHidden
            return child
        }
        for child in previous.values where child.isDirectory {
            if let url = child.fileURL { worktreeSource?.stopObservingDirectoryLinks(under: url) }
        }
        // Keep the AppKit field editor attached to its row while filesystem updates arrive.
        guard nameEdit == nil else { return }
        if item === root {
            let hadRows = tree.numberOfRows > 0
            reloadTree()
            if !hadRows, isActive, document.window.firstResponder === tree { selectFirstRowIfNeeded() }
            return
        }
        updateVisibleChildren(of: item)
        guard tree.row(forItem: item) >= 0 else { return }
        if shouldAnimateExpansion && isActive && !tree.isItemExpanded(item) {
            reloading = true
            tree.setFolderExpanded(item, expanded: true, animated: true)
            reloading = false
            if tree.isItemExpanded(item) { expanded.insert(item.id) }
            return
        }
        reloadChildren(of: item, keeping: selectedItems.map(\.id), firstLoad: firstLoad)
    }

    private func reloadChildren(of item: Item, keeping selection: [RowID], firstLoad: Bool = false) {
        reloading = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            if firstLoad, tree.isItemExpanded(item) {
                // A keyboard expansion is already open while its first directory read is pending.
                tree.insertItems(at: IndexSet(integersIn: 0..<item.visibleChildren.count),
                                 inParent: item, withAnimation: [])
            } else {
                tree.reloadItem(item, reloadChildren: true)
            }
            restoreExpansion(from: item)
        }
        reloading = false
        restoreSelection(selection)
        revealPendingItem()
        reselectRestoredItems()
    }

    private var visibleScratchGroup: Item? {
        guard let scratchGroup, !scratchGroup.children.isEmpty || nameEdit?.draftParent === scratchGroup || root?.fileURL == nil else { return nil }
        return scratchGroup
    }

    private func updateVisibleChildren(of item: Item) {
        guard let directoryPath = item.id.filePath else {
            item.visibleChildren = item.children
            if item === root, let group = visibleScratchGroup { item.visibleChildren.append(group) }
            return
        }
        let parentHidden = item !== root && (item.hasHiddenParent || isHidden(item))
        item.visibleChildren = item.children.filter { child in
            child.hasHiddenParent = parentHidden
            return showsHidden || (!parentHidden && !isHidden(child))
                || child.id == currentRow || currentDirectories.contains(child.id)
        }
        // The CLI can open a new path before the file exists on disk.
        if let currentPath = currentRow?.filePath, item.isLoaded, currentDirectories.contains(item.id),
           URL(filePath: currentPath).deletingLastPathComponent().path == directoryPath,
           !item.visibleChildren.contains(where: { $0.id == currentRow }) {
            item.visibleChildren.append(Item(URL(filePath: currentPath), directory: false))
        }
        if item === root, let group = visibleScratchGroup { item.visibleChildren.append(group) }
    }

    private func reloadTree(keeping ids: [RowID]? = nil) {
        guard nameEdit == nil else { return }
        let selection = ids ?? selectedItems.map(\.id)
        if let root {
            var pending = [root]
            while let item = pending.popLast() {
                updateVisibleChildren(of: item)
                pending.append(contentsOf: item.children.filter(\.isDirectory))
            }
        }

        reloading = true
        tree.reloadData()
        if let root {
            load(root)
            for item in root.visibleChildren { restoreExpansion(from: item) }
        }
        if let outside { restoreExpansion(from: outside) }
        reloading = false
        restoreSelection(selection)
        revealPendingItem()
        reselectRestoredItems()
    }

    private func restoreExpansion(from item: Item) {
        guard item.isDirectory, expanded.contains(item.id) else { return }
        if !tree.isItemExpanded(item) { tree.setFolderExpanded(item, expanded: true, animated: false) }
        load(item)
        for child in item.visibleChildren where child.isDirectory {
            restoreExpansion(from: child)
        }
    }

    private func restoreSelection(_ ids: [RowID]) {
        selectRows(visibleRows(for: ids))
    }

    private func visibleRows(for ids: [RowID]) -> IndexSet {
        IndexSet(ids.compactMap { id in
            guard let item = item(at: id) else { return nil }
            let row = tree.row(forItem: item)
            return row >= 0 ? row : nil
        })
    }

    private func selectRows(_ rows: IndexSet) {
        restoringSelection = true
        defer { restoringSelection = false }
        tree.selectRowIndexes(rows, byExtendingSelection: false)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !reloading, !restoringSelection else { return }
        selectionRevision &+= 1
        restoredSelection.removeAll()
    }

    private func reselectRestoredItems() {
        guard !restoredSelection.isEmpty else { return }
        guard document.window.firstResponder === tree, nameEdit == nil else {
            restoredSelection.removeAll()
            return
        }
        let rows = visibleRows(for: restoredSelection)
        guard let first = rows.first else { return }
        let firstChanged = tree.selectedRowIndexes.first != first
        selectRows(rows)
        if firstChanged { tree.scrollRowToVisible(first) }
        if rows.count == restoredSelection.count { restoredSelection.removeAll() }
    }

    private func revealPendingItem() {
        if let pendingRename, let item = item(at: pendingRename), tree.row(forItem: item) >= 0 {
            self.pendingRename = nil
            if nameEdit == nil, document.window.firstResponder === tree {
                // Escape restores the selection that existed when inline editing began.
                selectRows(IndexSet(integer: tree.row(forItem: item)))
                rename(item)
                return
            }
        }
        guard nameEdit == nil, let rowToReveal, let item = item(at: rowToReveal) else { return }
        let row = tree.row(forItem: item)
        guard row >= 0 else { return }
        self.rowToReveal = nil
        if rowToReveal.filePath != nil || !tree.selectedRowIndexes.contains(row) {
            tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        tree.scrollRowToVisible(row)
    }

    private func item(at id: RowID) -> Item? {
        switch id {
        case .scratchRoot: return root?.id == id ? root : nil
        case .scratchCategory: return scratchGroup?.id == id ? scratchGroup : nil
        case .scratch: return scratchGroup?.children.first { $0.id == id }
        case .draft: return provisionalEntry?.id == id ? provisionalEntry : nil
        case .file(let path): return fileItem(at: path)
        case .revisionPath: return revisionItems[id]
        }
    }

    private func fileItem(at path: String) -> Item? {
        let id = RowID.file(path)
        if let file = outside?.visibleChildren.first, file.id == id { return file }
        if let outside, outside.id == id { return outside }
        guard var item = root else { return nil }
        while item.id != id {
            guard let parent = item.id.filePath else { return nil }
            let prefix = parent.hasSuffix("/") ? parent : parent + "/"
            guard path.hasPrefix(prefix) else { return nil }
            let next = path.dropFirst(prefix.count).prefix { $0 != "/" }
            guard let child = item.visibleChildren.first(where: { $0.id == .file(prefix + next) }) else { return nil }
            item = child
        }
        return item
    }

    private func isHidden(_ item: Item) -> Bool {
        item.isSystemHidden || item.id.filePath.map { worktreeSource?.isHidden($0) == true } == true
    }

    private var provisionalEntry: Item? { nameEdit?.draftParent == nil ? nil : nameEdit?.entry }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        let parent = (item as? Item) ?? root
        let draftCount = parent != nil && nameEdit?.draftParent === parent ? 1 : 0
        let outsideCount = item == nil && outside != nil ? 1 : 0
        return (parent?.visibleChildren.count ?? 0) + draftCount + outsideCount
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let parent = (item as? Item) ?? root
        let entries = parent?.visibleChildren ?? []
        if index < entries.count { return entries[index] }
        if let nameEdit, let draftParent = nameEdit.draftParent, draftParent === parent, index == entries.count {
            return nameEdit.entry
        }
        if let outside, item == nil { return outside }
        return entries[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Item)?.isDirectory == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let item = item as? Item, item !== provisionalEntry else { return false }
        guard !tree.expandsWithoutAnimation, !reloading, deferFirstExpansion(item) else { return true }
        // Keep AppKit's button in its actual state while loading the children.
        tree.restoreDisclosureState(for: item)
        return false
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] as? Item else { return }
        tree.updateDisclosure(for: item)
        refreshDiagnosticBadge(for: item, row: tree.row(forItem: item))
        guard !reloading else { return }
        expanded.insert(item.id)
        load(item, force: item.isLoaded)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] as? Item else { return }
        tree.updateDisclosure(for: item)
        refreshDiagnosticBadge(for: item, row: tree.row(forItem: item))
        guard !reloading else { return }
        expanded.remove(item.id)
        if let url = item.fileURL { worktreeSource?.stopObservingDirectoryLinks(under: url) }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = outlineView.makeView(withIdentifier: SidebarFileTreeRow.reuseIdentifier, owner: nil) as? SidebarFileTreeRow
            ?? SidebarFileTreeRow()
        row.setDisclosure(outlineView.isItemExpanded(item), animated: false)
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item object: Any) -> NSView? {
        guard let item = object as? Item else { return nil }
        let cell = outlineView.makeView(withIdentifier: SidebarFileTreeCell.identifier, owner: self) as? SidebarFileTreeCell
            ?? SidebarFileTreeCell()
        let muted = item.isIgnored || isHidden(item)
        let backingURL = item.scratchFile.flatMap { scratchSource?.backingURL(for: $0) } ?? item.fileURL
        let icon: NSImage?
        if item.isDirectory {
            icon = nil
        } else {
            let nameURL = item.scratchFile?.filenameURL ?? item.fileURL ?? URL(filePath: item.name)
            icon = FileIcons.image(for: nameURL, appearance: outlineView.effectiveAppearance,
                                  language: backingURL.flatMap { app.syntaxOverrides.language(for: $0)?.iconIdentifier })
        }
        let path = item.id.filePath ?? backingURL?.path ?? (item.isDirectory ? item.scratchCategory ?? "Global" : item.name)
        cell.configure(name: item.name, path: path, icon: icon, muted: muted)
        let detail = item.sourceControlFile.map { file in
            file.sourcePath.map { "\(file.statusName) from \($0)" } ?? file.statusName
        }
        cell.setJJStatus(jjStatus(for: item), detail: detail)
        cell.setDiagnosticBadge(hasDiagnosticBadge(for: item))
        return cell
    }

    func setDiagnosticPaths(_ paths: Set<String>) {
        guard mode == .worktree, paths != diagnosticPaths else { return }
        diagnosticPaths = paths
        diagnosticDirectories.removeAll(keepingCapacity: true)
        for path in paths {
            var directory = (path as NSString).deletingLastPathComponent
            while !directory.isEmpty, directory != "/", diagnosticDirectories.insert(directory).inserted {
                directory = (directory as NSString).deletingLastPathComponent
            }
        }
        let rows = tree.rows(in: tree.visibleRect)
        guard rows.location != NSNotFound, rows.length > 0 else { return }
        for row in rows.location..<NSMaxRange(rows) {
            if let item = tree.item(atRow: row) as? Item { refreshDiagnosticBadge(for: item, row: row) }
        }
    }

    private func refreshDiagnosticBadge(for item: Item, row: Int) {
        guard mode == .worktree, row >= 0,
              let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarFileTreeCell else { return }
        cell.setDiagnosticBadge(hasDiagnosticBadge(for: item))
    }

    private func hasDiagnosticBadge(for item: Item) -> Bool {
        guard mode == .worktree, item !== provisionalEntry, let path = item.id.filePath else { return false }
        if item.isDirectory { return diagnosticDirectories.contains(path) && !tree.isItemExpanded(item) }
        return diagnosticPaths.contains(path)
    }

    func setJJDecorations(_ decorations: JJWorktreeDecorations?) {
        jjDecorations = decorations
        let rows = tree.rows(in: tree.visibleRect)
        guard rows.location != NSNotFound, rows.length > 0 else { return }
        for row in rows.location..<NSMaxRange(rows) {
            guard let item = tree.item(atRow: row) as? Item,
                  let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarFileTreeCell else { continue }
            cell.setJJStatus(jjStatus(for: item))
        }
    }

    private func jjStatus(for item: Item) -> JJPathStatus? {
        if mode == .sourceControl { return item.sourceControlFile?.status ?? item.sourceControlStatus.status }
        guard let url = item.fileURL, !item.outside, item !== provisionalEntry else { return nil }
        return jjDecorations?.status(at: url, directory: item.isDirectory)
    }

    private var selectedItems: [Item] { tree.selectedRowIndexes.compactMap { tree.item(atRow: $0) as? Item } }

    func openFile(at row: Int, focusContent: Bool = false) {
        guard mode != .sourceControl || tree.isEnabled else { return }
        guard let item = tree.item(atRow: row) as? Item, !item.isDirectory, item !== provisionalEntry else { return }
        let target: OpenTarget
        if let file = item.sourceControlFile, let revisionSelection { target = .revision(file, revisionSelection) }
        else if let file = item.scratchFile { target = .scratch(file.id) }
        else if let url = item.fileURL { target = .file(url) }
        else { return }
        if focusContent && openingFile == nil && item.id == currentRow {
            document.focusContent()
            return
        }
        if item.scratchFile != nil && !tree.selectedRowIndexes.contains(row) {
            selectRows(IndexSet(integer: row))
        }
        rowToReveal = nil
        pendingOpen = (target, focusContent ? selectionRevision : nil)
        pendingRename = nil
        guard openingFile == nil else { return }
        openingFile = Task { [weak self, app, document] in
            defer { self?.openingFile = nil }
            while let self, let (target, focusSelectionRevision) = self.pendingOpen {
                self.pendingOpen = nil
                let opened: Bool
                switch target {
                case .scratch(let id):
                    guard let scratch = self.scratchSource?.file(id), let project = self.root else { continue }
                    opened = await document.openScratch(scratch, focusEditor: false) {
                        self.isActive && self.root === project && self.scratchSource?.file(id) != nil &&
                            (self.pendingOpen == nil || self.pendingOpen?.target == target)
                    }
                case .file(let url):
                    let folder = document.folderURL
                    opened = await app.openFiles([url], in: document, focusEditor: false, filesOnly: true) {
                        self.isActive && document.folderURL == folder &&
                            (self.pendingOpen == nil || self.pendingOpen?.target == target)
                    }
                case .revision(let file, let selection):
                    opened = await document.openSourceControlFile(file, in: selection.revision, workspace: selection.workspace,
                                                                   operationID: selection.operationID) {
                        self.isActive && self.tree.isEnabled && self.revisionSelection == selection &&
                            (self.pendingOpen == nil || self.pendingOpen?.target == target)
                    }
                }
                if opened && focusSelectionRevision == self.selectionRevision && self.pendingOpen == nil &&
                    self.isActive && document.window.firstResponder === self.tree {
                    document.focusContent()
                }
            }
        }
    }

    func activateClickedRow(_ row: Int) {
        guard mode != .sourceControl || tree.isEnabled else { return }
        if (tree.item(atRow: row) as? Item)?.isDirectory == true {
            toggleFolder(at: row, animated: true)
        } else {
            // Native tracking can select an adjacent row while a disclosure animation is settling.
            if !tree.selectedRowIndexes.contains(row) {
                tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            openFile(at: row)
        }
    }

    func activateSelection() {
        guard mode != .sourceControl || tree.isEnabled else { return }
        let row = tree.selectedRow
        if row < 0 {
            document.focusContent()
        } else if (tree.item(atRow: row) as? Item)?.isDirectory == true {
            toggleFolder(at: row, animated: false)
        } else {
            openFile(at: row, focusContent: true)
        }
    }

    func toggleFolder(at row: Int, animated: Bool) {
        guard row >= 0, let item = tree.item(atRow: row) as? Item,
              item.isDirectory, item !== provisionalEntry else { return }
        let expand = !tree.isItemExpanded(item)
        if expand && (animated || item.expandWithAnimationWhenLoaded) && deferFirstExpansion(item) { return }
        tree.setFolderExpanded(item, expanded: expand, animated: animated)
    }

    private func deferFirstExpansion(_ item: Item) -> Bool {
        guard !item.isLoaded, !item.outside else { return false }
        // A second press cancels a first expansion that is still waiting for the directory read.
        item.expandWithAnimationWhenLoaded.toggle()
        if item.expandWithAnimationWhenLoaded { load(item) }
        return true
    }

    func navigateFolders(expanding: Bool) -> Bool {
        let selection = selectedItems
        let folders = selection.filter { $0.isDirectory && $0 !== provisionalEntry }
        guard !folders.isEmpty else { return false }

        let cancelledMouseExpansion = folders.contains(where: \.expandWithAnimationWhenLoaded)
        for folder in folders { folder.expandWithAnimationWhenLoaded = false }
        let changed = folders.filter { tree.isItemExpanded($0) != expanding }
        guard !changed.isEmpty else { return cancelledMouseExpansion || selection.count > 1 }

        let closingPaths = Set(expanding ? [] : changed.compactMap(\.id.filePath))
        for folder in changed {
            // Collapsing a parent leaves the expansion state of its hidden children intact.
            if !expanding, let url = folder.fileURL,
               WorktreeFileOperations.isUnderSelection(url.deletingLastPathComponent(), paths: closingPaths) {
                continue
            }
            tree.setFolderExpanded(folder, expanded: expanding, animated: false)
        }
        if selection.count > 1 { restoreSelection(selection.map(\.id)) }
        return true
    }

    func renameSelection() {
        guard tree.selectedRowIndexes.count == 1, let item = selectedItems.first else { return }
        rename(item)
    }

    func renameScratchWhenRevealed(_ id: UUID) {
        pendingRename = .scratch(id)
        expanded.insert(.scratchCategory(ScratchStore.folderPath(for: document.folderURL)))
        reloadTree()
    }

    func renameFileWhenRevealed(_ file: URL, in folder: URL) {
        pendingRename = .fileURL(file)
        expanded.formUnion(ancestors(of: file, in: folder))
        reloadTree()
    }

    private func rename(_ item: Item) {
        if let file = item.scratchFile, scratchSource?.actions.canWork == true {
            beginNameEdit(.scratch(file: file, category: file.folderPath), entry: item)
        } else if let url = item.fileURL, let folder = root?.fileURL {
            beginNameEdit(.rename(url), in: folder)
        }
    }

    private func beginNameEdit(_ request: WorktreeActions.NameRequest, in openedFolder: URL) {
        guard worktreeSource?.actions.canEditName(in: openedFolder) == true, let root else { return }
        let worktree = NameRequest.worktree(request, root: openedFolder)
        switch request {
        case .rename(let url):
            guard let item = item(at: .fileURL(url)), item !== root, item.canChangeName else { return }
            beginNameEdit(worktree, entry: item)
        case .create(let directory, let isDirectory):
            guard let parent = item(at: .fileURL(directory)), parent.canChangeContents else { return }
            beginNameEdit(worktree, entry: makeDraft(in: parent, directory: isDirectory), draftParent: parent)
        }
    }

    private func makeDraft(in parent: Item, directory: Bool) -> Item {
        let base = directory ? "untitled folder" : "untitled"
        let occupied = Set(parent.children.map { $0.name.lowercased() })
        var name = base
        var suffix = 2
        while occupied.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        let entry = Item(.draft(UUID()), directory: directory)
        entry.displayName = name
        return entry
    }

    private func beginNameEdit(_ request: NameRequest, entry: Item, draftParent: Item? = nil) {
        guard isActive, let root, nameEdit?.submitting != true else { return }
        if let nameEdit { finishNameEdit(nameEdit) }
        if let draftParent, draftParent !== root {
            tree.setFolderExpanded(draftParent, expanded: true, animated: false)
        }
        let edit = NameEdit(request: request, entry: entry, draftParent: draftParent, selection: selectedItems.map(\.id))
        nameEdit = edit
        rowToReveal = nil
        if let draftParent {
            tree.insertItems(at: IndexSet(integer: draftParent.visibleChildren.count),
                             inParent: draftParent === root ? nil : draftParent, withAnimation: [])
        }
        let row = tree.row(forItem: entry)
        guard row >= 0 else { finishNameEdit(edit); return }
        tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tree.scrollRowToVisible(row)
        guard let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarFileTreeCell else {
            finishNameEdit(edit)
            return
        }
        let field = edit.field
        field.stringValue = entry.name
        field.cell?.allowsUndo = true
        field.delegate = self
        field.setAccessibilityLabel(entry.isDirectory ? "Folder Name" : "File Name")
        cell.installNameField(field)
        guard document.window.makeFirstResponder(field), let editor = field.currentEditor() else {
            finishNameEdit(edit)
            return
        }
        let name = entry.name as NSString
        let stem = name.deletingPathExtension as NSString
        let length = draftParent == nil && !entry.isDirectory && stem.length > 0 ? stem.length : name.length
        editor.selectedRange = NSRange(location: 0, length: length)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let edit = nameEdit, edit.field === control, !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.deleteToBeginningOfLine(_:)):
            if !edit.submitting { textView.replaceAllTextUndoably(with: "") }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            submitName(edit, from: textView)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !edit.submitting { finishNameEdit(edit) }
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let edit = nameEdit, edit.field === notification.object as? NSTextField else { return }
        // Let AppKit finish the focus change before removing the edited row.
        Task { [weak self, weak edit] in
            guard let self, let edit, !edit.submitting, edit.field.currentEditor() == nil else { return }
            let selection = self.selectedItems.filter { $0 !== self.provisionalEntry }.map(\.id)
            self.finishNameEdit(edit, keeping: selection.isEmpty ? edit.selection : selection)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        nameEdit?.error?.close()
        nameEdit?.error = nil
        nameEdit?.field.toolTip = nil
    }

    private func submitName(_ edit: NameEdit, from editor: NSTextView) {
        guard !edit.submitting else { return }
        let name = editor.string
        if edit.draftParent == nil && name == edit.entry.name {
            finishNameEdit(edit)
            return
        }
        edit.submitting = true
        editor.isEditable = false
        Task { [weak self, document] in
            guard let self else { return }
            do {
                switch edit.request {
                case .scratch(let file, let category):
                    guard let scratchSource else { return }
                    let record = try await scratchSource.actions.commitName(name, file: file, folderPath: category)
                    guard nameEdit === edit else { return }
                    let stillEditing = document.window.firstResponder === editor
                    rowToReveal = .scratch(record.id)
                    expanded.insert(.scratchCategory(record.folderPath))
                    pendingScratchFiles = (pendingScratchFiles ?? scratchSource.files).filter { $0.id != record.id } + [record]
                    finishNameEdit(edit)
                    if edit.draftParent != nil, stillEditing { _ = await document.openScratch(record) }
                case .worktree(let request, let folder):
                    guard let worktreeSource else { return }
                    let url = try await worktreeSource.actions.commitName(name, for: request, in: folder)
                    guard nameEdit === edit else { return }
                    if case .rename(let source) = request { retargetExpansion(from: source, to: url) }
                    expanded.formUnion(ancestors(of: url, in: folder).subtracting([.fileURL(folder)]))
                    rowToReveal = .fileURL(url)
                    let stillEditing = document.window.firstResponder === editor
                    finishNameEdit(edit)
                    if case .create(_, false) = request, stillEditing { await app.openFiles([url], in: document, filesOnly: true) }
                }
            } catch {
                guard nameEdit === edit else { return }
                edit.submitting = false
                guard document.window.firstResponder === editor else { finishNameEdit(edit); return }
                editor.isEditable = true
                showNameError(error, in: edit)
            }
        }
    }

    private func showNameError(_ error: Error, in edit: NameEdit) {
        let message = error.localizedDescription
        edit.field.toolTip = message
        guard document.window.isVisible, !app.isAgentCheck else { return }
        let label = NSTextField(wrappingLabelWithString: message)
        label.preferredMaxLayoutWidth = 240
        let size = label.fittingSize
        let view = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 20, height: size.height + 16))
        label.frame = NSRect(origin: NSPoint(x: 10, y: 8), size: size)
        view.addSubview(label)
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        edit.error?.close()
        edit.error = popover
        popover.show(relativeTo: edit.field.bounds, of: edit.field, preferredEdge: .maxY)
    }

    private func finishNameEdit(_ edit: NameEdit, keeping selection: [RowID]? = nil) {
        guard nameEdit === edit else { return }
        nameEdit = nil
        edit.error?.close()
        edit.field.delegate = nil
        if let editor = edit.field.currentEditor(), document.window.firstResponder === editor {
            editor.isEditable = true
            document.window.makeFirstResponder(tree)
        }
        edit.field.removeFromSuperview()
        let kept = selection ?? edit.selection
        if let pendingScratchFiles {
            self.pendingScratchFiles = nil
            installScratchFiles(pendingScratchFiles, current: document.scratchFile?.id, preserving: kept, forceReload: true)
        } else {
            reloadTree(keeping: kept)
        }
    }

    func addRootCreationItems(to menu: NSMenu) {
        if let folder = document.folderURL {
            worktreeSource?.actions.addCreationItems(to: menu, in: folder, root: folder)
        }
        if let scratchSource {
            scratchSource.actions.addCreationItems(to: menu, title: "New Scratch…") { [weak self] in
                self?.beginScratchCreation(in: ScratchStore.folderPath(for: self?.document.folderURL))
            }
        }
    }

    func menu(at row: Int) -> NSMenu? {
        guard let root else { return nil }
        let item = (row >= 0 ? tree.item(atRow: row) as? Item : nil) ?? root
        guard item !== provisionalEntry else { return nil }
        if row >= 0, !tree.selectedRowIndexes.contains(row) {
            tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        if mode == .sourceControl { return sourceControlMenu(for: item) }
        if let scratchSource, item === scratchGroup || item.scratchFile != nil || (item === root && root.fileURL == nil) {
            return scratchMenu(for: item, selection: selectedItems.compactMap(\.scratchFile), actions: scratchSource.actions)
        }
        guard let url = item.fileURL, let folder = root.fileURL, let actions = worktreeSource?.actions else { return nil }
        let selection = row >= 0 ? selectedItems.filter { $0 !== provisionalEntry } : []
        let urls = selection.compactMap(\.fileURL)
        let access = WorktreeActions.MenuAccess(create: item.canChangeContents, rename: item.canChangeName,
                                                trash: selection.allSatisfy(\.canChangeName))
        var findHere: NSMenuItem?
        if item.isDirectory, !item.outside, item.enclosingDirectoryLink == nil, urls.count <= 1 {
            let find = NSMenuItem(title: "Find Here", action: #selector(findHere(_:)), keyEquivalent: "")
            find.target = self
            find.representedObject = url
            find.isEnabled = document.canPerformFind(.findWorkspace)
            findHere = find
        }
        return actions.menu(for: url, isDirectory: item.isDirectory, selection: urls, root: folder, access: access, findHere: findHere) { [weak self] in
            guard let self, actions.canTrash(urls, in: folder) else { return }
            document.window.makeFirstResponder(tree)
            actions.trash(urls, within: folder, updateSelection: fileSelectionUpdate(in: folder))
        }
    }

    func contextMenu(for file: URL, in folder: URL) -> NSMenu? {
        guard let actions = worktreeSource?.actions else { return nil }
        // Worktree may never have been shown. Apply its directory-link boundary even before its rows load.
        let canRename = item(at: .fileURL(file))?.canChangeName ??
            (WorktreeFileOperations.canTrash(file, within: folder) &&
             WorktreeFileOperations.contains(file.deletingLastPathComponent().resolvingSymlinksInPath(),
                                            in: folder.resolvingSymlinksInPath()))
        let access = WorktreeActions.MenuAccess(create: false, rename: canRename, trash: canRename)
        return actions.menu(for: file, isDirectory: false, selection: [file], root: folder, access: access,
                            findHere: nil, rename: { [weak self] in self?.document.sidebar.revealForRename(file, in: folder) }) { [weak self] in
            guard let self else { return }
            actions.trash([file], within: folder, updateSelection: fileSelectionUpdate(in: folder))
        }
    }

    @objc private func findHere(_ sender: NSMenuItem) {
        guard let directory = sender.representedObject as? URL, document.canPerformFind(.findWorkspace) else { return }
        document.sidebar.findInWorkspace(directory)
    }

    private func sourceControlMenu(for item: Item) -> NSMenu? {
        guard isActive, tree.isEnabled, onDiscardSourceControlFile != nil, let file = item.sourceControlFile,
              let selection = revisionSelection,
              let restore = SourceControlFileRestore(file: file, in: selection.revision, workspace: selection.workspace) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let discard = menu.addItem(withTitle: "Discard File Changes…", action: #selector(discardSourceControlFile(_:)), keyEquivalent: "")
        discard.target = self
        discard.representedObject = restore
        return menu
    }

    @objc private func discardSourceControlFile(_ sender: NSMenuItem) {
        guard isActive, tree.isEnabled, let restore = sender.representedObject as? SourceControlFileRestore,
              let selection = revisionSelection, restore.matchesSelection(selection.revision, in: selection.workspace),
              revisionFiles.contains(restore.file) else { return }
        onDiscardSourceControlFile?(restore)
    }

    func choosePreviousScratchProject(for folder: URL) async {
        await scratchSource?.actions.choosePreviousProject(for: folder)
    }

    func renameUnlistedScratch(_ file: ScratchFile) async {
        await scratchSource?.actions.renameUnlisted(file)
    }

    func contextMenu(for scratch: ScratchFile) -> NSMenu? {
        guard let scratchSource else { return nil }
        let item = item(at: .scratch(scratch.id)) ?? Item(.scratch(scratch.id), directory: false)
        item.scratchFile = scratch
        return scratchMenu(for: item, selection: [scratch], actions: scratchSource.actions)
    }

    private func scratchMenu(for item: Item, selection: [ScratchFile], actions: ScratchWorktreeActions) -> NSMenu {
        let file = item.scratchFile
        let folderPath = file?.folderPath ?? item.scratchCategory
        let categories: [String?] = [nil] + [ScratchStore.folderPath(for: document.folderURL)].compactMap { $0 }
        return actions.menu(
            file: file, folderPath: folderPath, selection: selection, categories: categories,
            rename: { [weak self] in
                guard let self, let file else { return }
                document.sidebar.revealScratchForRename(file)
            },
            create: { [weak self] in self?.beginScratchCreation(in: folderPath) },
            remove: { [weak self] in
                guard let self else { return }
                document.window.makeFirstResponder(tree)
                trashScratches(selection)
            }
        )
    }

    private func beginScratchCreation(in folderPath: String?) {
        guard let scratchSource, scratchSource.actions.canWork, let root else { return }
        if scratchGroup == nil { installScratchFiles([], current: nil, preserving: selectedItems.map(\.id)) }
        guard let parent = scratchGroup, parent.id == .scratchCategory(folderPath) else { return }
        if !root.visibleChildren.contains(parent) {
            root.visibleChildren.append(parent)
            tree.reloadData()
        }
        beginNameEdit(.scratch(file: nil, category: folderPath), entry: makeDraft(in: parent, directory: false), draftParent: parent)
    }

    private func trashScratches(_ files: [ScratchFile]) {
        let removed = Set(files.map { RowID.scratch($0.id) })
        let wasRemoved: (Item) -> Bool = { removed.contains($0.id) }
        let update = selectionAfterRemoval(excluding: wasRemoved)
        scratchSource?.actions.trash(files) { update(wasRemoved) }
    }

    func trashSelection() {
        guard let root, nameEdit == nil else { return }
        let selection = selectedItems
        if !selection.isEmpty, selection.allSatisfy({ $0.scratchFile != nil }) {
            trashScratches(selection.compactMap(\.scratchFile))
            return
        }
        guard selection.allSatisfy(\.canChangeName) else { return }
        let items = selection.compactMap(\.fileURL)
        guard let folder = root.fileURL, let actions = worktreeSource?.actions, actions.canTrash(items, in: folder) else { return }
        actions.trash(items, within: folder, updateSelection: fileSelectionUpdate(in: folder))
    }

    private func nextUndo(redo: Bool) -> (name: String, scratch: Bool)? {
        let folder = root?.fileURL
        let fileActions = worktreeSource?.actions
        let scratchActions = scratchSource?.actions
        let file = folder.flatMap { fileActions?.nextUndo(in: $0, redo: redo, after: scratchActions?.lastNewEdit) }
        let scratch = scratchActions?.nextUndo(redo: redo, after: folder.flatMap { fileActions?.lastNewEdit(in: $0) })
        if let scratch, file.map({ $0.time < scratch.time }) != false { return (scratch.name, true) }
        return file.map { ($0.name, false) }
    }

    func undoActionName(redo: Bool) -> String? { nextUndo(redo: redo)?.name }

    func undoFileChange(redo: Bool) {
        guard let root, nameEdit == nil, let change = nextUndo(redo: redo) else { return }
        if change.scratch, let scratchSource {
            let revision = selectionRevision
            scratchSource.actions.undo(redo: redo) { [weak self] files in
                guard let self, selectionRevision == revision,
                      document.window.firstResponder === tree, nameEdit == nil else { return }
                restoredSelection = files.map { .scratch($0.id) }
                expanded.formUnion(files.map { .scratchCategory($0.folderPath) })
                rowToReveal = nil
                reloadTree()
            }
            return
        }
        guard let folder = root.fileURL else { return }
        worktreeSource?.actions.undo(in: folder, redo: redo, updateSelection: fileSelectionUpdate(in: folder))
    }

    private func fileSelectionUpdate(in folder: URL) -> (WorktreeActions.SelectionChange) -> Void {
        let revision = selectionRevision
        let folderID = RowID.fileURL(folder)
        let selectedPaths = Set(selectedItems.compactMap(\.id.filePath))
        let selectAfterRemoving = selectionAfterRemoval { item in
            item.fileURL.map { WorktreeFileOperations.isUnderSelection($0, paths: selectedPaths) } == true
        }
        return { [weak self] change in
            guard let self, root?.id == folderID else { return }
            if case .renamed(let move) = change {
                retargetExpansion(from: move.source, to: move.destination)
            }
            guard selectionRevision == revision,
                  document.window.firstResponder === tree, nameEdit == nil else { return }
            rowToReveal = nil
            switch change {
            case .removed(let removed):
                let removedPaths = Set(removed.map(WorktreeFileOperations.path))
                selectAfterRemoving { item in
                    item.fileURL.map { WorktreeFileOperations.isUnderSelection($0, paths: removedPaths) } == true
                }
            case .restored(let items):
                revealSelection(items, in: folder)
            case .renamed(let move):
                revealSelection([move.destination], in: folder)
            }
        }
    }

    private func selectionAfterRemoval(excluding excluded: (Item) -> Bool) -> ((Item) -> Bool) -> Void {
        let revision = selectionRevision
        let selection = selectedItems
        var neighbors: [Item] = []
        if let anchor = tree.selectedRowIndexes.first {
            func nearbyItem(in rows: some Sequence<Int>) -> Item? {
                rows.lazy.compactMap { (self.tree.item(atRow: $0) as? Item) }.first { !excluded($0) }
            }
            if let next = nearbyItem(in: (anchor + 1)..<tree.numberOfRows) { neighbors.append(next) }
            if let previous = nearbyItem(in: (0..<anchor).reversed()) { neighbors.append(previous) }
        }
        return { [weak self] wasRemoved in
            guard let self, selectionRevision == revision, document.window.firstResponder === tree,
                  nameEdit == nil, selection.contains(where: wasRemoved) else { return }
            rowToReveal = nil
            var rows = visibleRows(for: selection.filter { !wasRemoved($0) }.map(\.id))
            if rows.isEmpty {
                for neighbor in neighbors where !wasRemoved(neighbor) {
                    rows = visibleRows(for: [neighbor.id])
                    if !rows.isEmpty { break }
                }
            }
            selectRows(rows)
            if let first = rows.first { tree.scrollRowToVisible(first) }
        }
    }

    private func revealSelection(_ items: [URL], in folder: URL) {
        restoredSelection = items.map(RowID.fileURL)
        let rootID = RowID.fileURL(folder)
        for item in items { expanded.formUnion(ancestors(of: item, in: folder).subtracting([rootID])) }
        reloadTree()
    }

    private func retargetExpansion(from source: URL, to destination: URL) {
        let sourcePath = WorktreeFileOperations.path(source)
        let destinationPath = WorktreeFileOperations.path(destination)
        guard sourcePath != destinationPath else { return }
        let prefix = sourcePath + "/"
        expanded = Set(expanded.map { id in
            guard let path = id.filePath else { return id }
            if path == sourcePath { return .file(destinationPath) }
            if path.hasPrefix(prefix) { return .file(destinationPath + path.dropFirst(sourcePath.count)) }
            return id
        })
    }

    func setRecycleForCheck(_ recycle: @escaping ([URL]) async throws -> WorktreeFileOperations.TransferResult) {
        worktreeSource?.actions.recycleForCheck = recycle
    }

    func fileReplaced(_ previous: FileIdentity, with current: FileIdentity) {
        worktreeSource?.actions.fileReplaced(previous, with: current)
    }

    func copySelection() {
        if mode == .sourceControl {
            let paths = selectedItems.compactMap { item in
                if case .revisionPath(let path, _) = item.id { return path }
                return nil as String?
            }
            if !paths.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
            }
            return
        }
        let urls = selectedItems.filter { $0 !== provisionalEntry && (!$0.isDirectory || !$0.outside) }.compactMap { item in
            item.scratchFile.map(app.scratchStore.url(for:)) ?? item.fileURL
        }
        if !urls.isEmpty { SidebarFileCommands.copy(urls) }
    }

    func pasteIntoSelection() {
        if let scratchSource, let category = scratchDestination(for: selectedItems.first) {
            _ = scratchSource.actions.transfer(SidebarFileCommands.fileURLs(on: .general), to: category.scratchCategory)
            return
        }
        guard let folder = root?.fileURL, let directory = destination(for: selectedItems.first) else { return }
        _ = worktreeSource?.actions.paste(into: directory, within: folder)
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        tree.didStartDrag = true
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem object: Any) -> (any NSPasteboardWriting)? {
        guard mode != .sourceControl, let item = object as? Item, item !== provisionalEntry,
              !item.outside || !item.isDirectory else { return nil }
        if let file = item.scratchFile { return app.scratchStore.url(for: file) as NSURL }
        return item.fileURL.map { $0 as NSURL }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let drop = drop(info, onto: item as? Item) else { return [] }
        outlineView.setDropItem(drop.item, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return drop.transfer.operation
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo,
                     item: Any?, childIndex: Int) -> Bool {
        drop(info, onto: item as? Item)?.transfer.accept() ?? false
    }

    private func drop(_ info: any NSDraggingInfo, onto target: Item?) -> (item: Item?, transfer: SidebarTreeTransfer)? {
        let source = (info.draggingSource as? SidebarFileTreeOutline)?.owner
        let urls = SidebarFileCommands.fileURLs(on: info.draggingPasteboard)
        let dragsScratches = !urls.isEmpty && urls.allSatisfy(app.scratchStore.identifiesScratch(at:))
        if let scratchSource, let category = scratchDestination(for: target) {
            guard let transfer = scratchSource.drop(info, into: category.scratchCategory, from: dragsScratches ? source?.scratchSource : nil)
            else { return nil }
            return (category, transfer)
        }
        guard let directory = destination(for: target),
              let transfer = worktreeSource?.drop(info, into: directory, fromWorktree: source?.mode == .worktree && !urls.contains(where: app.scratchStore.identifiesScratch(at:)))
        else { return nil }
        let item = target.flatMap { $0.isDirectory ? $0 : itemAtParent(of: $0) }
        return (item === root ? nil : item, transfer)
    }

    private func scratchDestination(for item: Item?) -> Item? {
        guard let item, item !== root else {
            return root?.fileURL == nil ? scratchGroup : nil
        }
        guard item !== provisionalEntry else { return nil }
        if item === scratchGroup { return item }
        return item.scratchFile.flatMap { self.item(at: .scratchCategory($0.folderPath)) }
    }

    private func destination(for item: Item?) -> URL? {
        guard let item else { return root?.fileURL }
        guard let url = item.fileURL, item !== provisionalEntry else { return nil }
        if item.isDirectory { return item.canChangeContents ? url : nil }
        return item.canChangeName ? url.deletingLastPathComponent() : nil
    }

    private func itemAtParent(of item: Item) -> Item? {
        item.fileURL.flatMap { self.item(at: .fileURL($0.deletingLastPathComponent())) }
    }
}

private final class SidebarFileTreeScrollView: NSScrollView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self || hit === contentView, let documentView else { return hit }
        let clipPoint = contentView.convert(point, from: superview)
        guard contentView.bounds.contains(clipPoint), clipPoint.y >= documentView.frame.maxY else { return hit }
        // Treat the bottom inset as blank outline space for the root context menu.
        return documentView
    }
}

@MainActor
private final class SidebarFileTreeOutline: NSOutlineView, NSMenuItemValidation {
    private static let leadingInset: CGFloat = 10

#if EDIT_AGENT_CHECKS
    override func reloadData() {
        owner?.fullReloadCountForCheck += 1
        super.reloadData()
    }
#endif

    private(set) var expandsWithoutAnimation = false
    private var pointerTrackingArea: NSTrackingArea?
    weak var owner: SidebarFileTree?
    var didStartDrag = false

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        owner?.selectFirstRowIfNeeded()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerTrackingArea == nil else { return }
        // AppKit refreshes tracking-area cursors inside native control tracking as well.
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if let window, (NSApp as? EditApplication)?.updatePointerCursor(in: window) == true { return }
        super.cursorUpdate(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        didStartDrag = false
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        let disclosure = clicked >= 0 && frameOfOutlineCell(atRow: clicked).contains(point)
        let isFolder = clicked >= 0 && item(atRow: clicked).map { isExpandable($0) } == true
        let plainClick = event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
        if isFolder, !disclosure, plainClick, event.clickCount > 1,
           let press = NSEvent.mouseEvent(with: .leftMouseDown, location: event.locationInWindow,
                                          modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                          windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                                          clickCount: 1, pressure: event.pressure) {
            // AppKit tracks a single press through release and reserves multi-clicks for doubleAction.
            super.mouseDown(with: press)
        } else {
            super.mouseDown(with: event)
        }

        // A table's action can skip already selected rows. Use the release from its native tracking.
        guard !didStartDrag, clicked >= 0, !disclosure, plainClick, isFolder || event.clickCount == 1,
              let release = NSApp.currentEvent, release.type == .leftMouseUp,
              release.window === window, release.timestamp >= event.timestamp,
              row(at: convert(release.locationInWindow, from: nil)) == clicked else { return }
        owner?.activateClickedRow(clicked)
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let frame = super.frameOfOutlineCell(atRow: row)
        guard !frame.isEmpty else { return frame }
        return NSRect(x: frame.maxX - SidebarFileTreeCell.iconSize + Self.leadingInset, y: frame.minY,
                      width: SidebarFileTreeCell.iconSize, height: frame.height)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        guard !frame.isEmpty else { return frame }
        frame.origin.x += Self.leadingInset
        frame.size.width = max(0, rect(ofRow: row).maxX - SidebarFileTreeRow.selectionInset - frame.minX)
        guard let outlineTableColumn, column == self.column(withIdentifier: outlineTableColumn.identifier),
              row >= 0, let item = item(atRow: row), !isExpandable(item) else { return frame }
        // Files put their icon in the same gutter AppKit reserves for folder disclosure.
        return NSRect(x: frame.minX - SidebarFileTreeCell.iconSize, y: frame.minY,
                      width: frame.width + SidebarFileTreeCell.iconSize, height: frame.height)
    }

    func updateDisclosure(for item: Any) {
        guard let row = disclosureButton(for: item)?.superview as? SidebarFileTreeRow else { return }
        row.setDisclosure(isItemExpanded(item), animated: !expandsWithoutAnimation)
    }

    func restoreDisclosureState(for item: Any) {
        disclosureButton(for: item)?.state = isItemExpanded(item) ? .on : .off
    }

    private func disclosureButton(for item: Any) -> NSButton? {
        let row = row(forItem: item)
        guard row >= 0 else { return nil }
        return (rowView(atRow: row, makeIfNecessary: false) as? SidebarFileTreeRow)?.disclosureButton
    }

    func setFolderExpanded(_ item: Any, expanded: Bool, animated: Bool) {
        if animated, let button = disclosureButton(for: item),
           let action = button.action, let target = button.target {
            // Let the currently installed AppKit button drive the native row animation.
            button.state = expanded ? .on : .off
            if button.sendAction(action, to: target) { return }
        }
        withoutDisclosureAnimation {
            if expanded { expandItem(item) }
            else { collapseItem(item) }
        }
    }

    private func withoutDisclosureAnimation(_ update: () -> Void) {
        let previous = expandsWithoutAnimation
        expandsWithoutAnimation = true
        defer { expandsWithoutAnimation = previous }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            update()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.menu(at: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if event.keyCode == 51 && modifiers == .command {
            if !event.isARepeat { owner?.trashSelection() }
            return
        }
        let unmodified = modifiers.isEmpty
        if event.keyCode == 123 || event.keyCode == 124 {
            let expanding = (event.keyCode == 124) != (userInterfaceLayoutDirection == .rightToLeft)
            if unmodified && owner?.navigateFolders(expanding: expanding) == true { return }
            // Keep the outline's native parent, child and modified-arrow navigation.
            withoutDisclosureAnimation { super.keyDown(with: event) }
            return
        }
        guard unmodified else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76:
            if !event.isARepeat { owner?.renameSelection() }
        case 49:
            if !event.isARepeat { owner?.activateSelection() }
        case 125, 126:
            let before = selectedRowIndexes
            super.keyDown(with: event)
            if selectedRowIndexes != before && selectedRowIndexes.count == 1 {
                owner?.openFile(at: selectedRow)
            }
        default:
            super.keyDown(with: event)
        }
    }

    @objc func undo(_ sender: Any?) { owner?.undoFileChange(redo: false) }
    @objc func redo(_ sender: Any?) { owner?.undoFileChange(redo: true) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): return owner?.undoActionName(redo: false) != nil
        case #selector(redo(_:)): return owner?.undoActionName(redo: true) != nil
        default: return super.validateUserInterfaceItem(item)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = owner?.undoActionName(redo: false).map { "Undo \($0)" } ?? "Undo"
        case #selector(redo(_:)):
            item.title = owner?.undoActionName(redo: true).map { "Redo \($0)" } ?? "Redo"
        default: break
        }
        return validateUserInterfaceItem(item)
    }

    @objc func copy(_ sender: Any?) { owner?.copySelection() }
    @objc func paste(_ sender: Any?) { owner?.pasteIntoSelection() }
}

@MainActor
private final class SidebarFileTreeRow: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("SidebarFileTreeRow")
    static let selectionInset: CGFloat = 6
    private lazy var glyphSlot = DisclosureSlot()
    private var expanded = false

    private final class DisclosureSlot: NSView {
        private let stroke = CAShapeLayer()
        var color = NSColor.secondaryLabelColor { didSet { updateColor() } }

        init() {
            let side = SidebarFileTreeCell.iconSize
            super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: side), heightAnchor.constraint(equalToConstant: side)])
            setAccessibilityElement(false)
            wantsLayer = true
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -2, y: -3.5))
            path.addLine(to: CGPoint(x: 2, y: 0))
            path.addLine(to: CGPoint(x: -2, y: 3.5))
            stroke.path = path
            stroke.bounds = bounds.offsetBy(dx: -side / 2, dy: -side / 2)
            stroke.position = CGPoint(x: bounds.midX, y: bounds.midY)
            stroke.lineWidth = 1.5
            stroke.lineJoin = .round
            stroke.lineCap = .round
            stroke.fillColor = nil
            stroke.actions = ["transform": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(stroke)
            updateColor()
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColor()
        }

        private func updateColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance { stroke.strokeColor = color.cgColor }
        }

        func rotate(to angle: CGFloat, animated: Bool) {
            let rotation = CGAffineTransform(rotationAngle: angle)
            let key = "transform.rotation.z"
            if !animated {
                stroke.removeAnimation(forKey: key)
            } else if stroke.affineTransform() != rotation {
                let current = (stroke.presentation() ?? stroke).affineTransform()
                let turn = CABasicAnimation(keyPath: key)
                let delta = atan2(current.b, current.a) - angle
                turn.fromValue = angle + atan2(sin(delta), cos(delta))
                turn.toValue = angle
                turn.duration = 0.18
                turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                stroke.add(turn, forKey: key)
            }
            stroke.setAffineTransform(rotation)
        }
    }

    private(set) weak var disclosureButton: NSButton?

    override var isSelected: Bool {
        didSet {
            updateDisclosureColor()
            updateJJTextColor()
        }
    }

    override var isEmphasized: Bool {
        didSet {
            updateDisclosureColor()
            updateJJTextColor()
        }
    }

    // AppKit updates these independently of the row's own selection.
    override var isPreviousRowSelected: Bool {
        didSet { if isSelected && isPreviousRowSelected != oldValue { needsDisplay = true } }
    }

    override var isNextRowSelected: Bool {
        didSet { if isSelected && isNextRowSelected != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseIdentifier
    }

    required init?(coder: NSCoder) { fatalError("Worktree rows are programmatically constructed") }

    override func drawSelection(in dirtyRect: NSRect) {
        let color: NSColor = isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
        color.setFill()
        let highlight = bounds.insetBy(dx: Self.selectionInset, dy: 0)
        let radius: CGFloat = 8
        let joinsMinY = isFlipped ? isPreviousRowSelected : isNextRowSelected
        let joinsMaxY = isFlipped ? isNextRowSelected : isPreviousRowSelected
        var shape = highlight
        if joinsMinY {
            shape.origin.y -= radius
            shape.size.height += radius
        }
        if joinsMaxY { shape.size.height += radius }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: highlight).addClip()
        NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        // AppKit can attach its disclosure button after adding the row to the outline.
        guard let button = subview as? NSButton,
              button.identifier == NSOutlineView.disclosureButtonIdentifier ||
              button.identifier == NSOutlineView.showHideButtonIdentifier else { return }
        disclosureButton = button
        button.ignoresMultiClick = false
        button.imagePosition = .noImage
        button.addSubview(glyphSlot)
        NSLayoutConstraint.activate([
            glyphSlot.centerXAnchor.constraint(equalTo: button.centerXAnchor), glyphSlot.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
        updateDisclosureColor()
        setDisclosure(expanded, animated: false)
    }

    override func willRemoveSubview(_ subview: NSView) {
        if subview === disclosureButton {
            disclosureButton = nil
            glyphSlot.removeFromSuperview()
        }
        super.willRemoveSubview(subview)
    }

    func setDisclosure(_ expanded: Bool, animated: Bool) {
        self.expanded = expanded
        guard disclosureButton != nil else { return }
        let angle: CGFloat = expanded ? -.pi / 2 : (userInterfaceLayoutDirection == .rightToLeft ? -.pi : 0)
        glyphSlot.rotate(to: angle, animated: animated && window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func updateDisclosureColor() {
        guard disclosureButton != nil else { return }
        glyphSlot.color = isSelected && isEmphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    private func updateJJTextColor() {
        for case let cell as SidebarFileTreeCell in subviews { cell.updateJJTextColor() }
    }
}

@MainActor
private final class SidebarFileTreeLabel: NSTextField {
    // AppKit restores vibrant compositing after changing the row's selection. Draw on
    // the sidebar with the window's label colors so a deselected name never dims between those updates.
    override var allowsVibrancy: Bool { false }
}

@MainActor
private final class SidebarFileTreeCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarFileTreeEntry")
    static let iconSize: CGFloat = 15
    private let icon = NSImageView()
    private let label = SidebarFileTreeLabel(labelWithString: "")
    private let diagnosticBadge = NSImageView()
    private var muted = false
    private var jjStatus: JJPathStatus?
    private var jjStatusDetail: String?
    private lazy var labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor)
    private lazy var labelTrailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        imageView = icon
        textField = label
        icon.imageScaling = .scaleProportionallyDown
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        diagnosticBadge.identifier = NSUserInterfaceItemIdentifier("Edit.WorktreeDiagnostic")
        diagnosticBadge.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        diagnosticBadge.contentTintColor = .systemRed
        diagnosticBadge.setAccessibilityElement(false)
        diagnosticBadge.isHidden = true
        for view in [icon, label, diagnosticBadge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            labelLeading,
            labelTrailing,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            diagnosticBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            diagnosticBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            diagnosticBadge.widthAnchor.constraint(equalToConstant: 14),
            diagnosticBadge.heightAnchor.constraint(equalTo: diagnosticBadge.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Worktree cells are programmatically constructed") }

    func installNameField(_ field: NSTextField) {
        field.translatesAutoresizingMaskIntoConstraints = false
        field.controlSize = .small
        field.font = label.font
        field.usesSingleLineMode = true
        label.isHidden = true
        setDiagnosticBadge(false)
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: -4),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.centerYAnchor.constraint(equalTo: label.centerYAnchor),
        ])
    }

    func configure(name: String, path: String, icon image: NSImage?, muted: Bool) {
        self.muted = muted
        label.isHidden = false
        label.stringValue = name
        labelLeading.constant = image == nil ? 6 : Self.iconSize + 6
        icon.isHidden = image == nil
        label.textColor = muted ? .secondaryLabelColor : .labelColor
        if muted, let image, !image.isTemplate, let template = image.copy() as? NSImage {
            template.isTemplate = true
            icon.image = template
        } else {
            icon.image = image
        }
        icon.contentTintColor = muted ? .secondaryLabelColor : .labelColor
        toolTip = path
    }

    func setJJStatus(_ status: JJPathStatus?, detail changeType: String? = nil) {
        jjStatus = status
        let detail: String?
        switch status {
        case .added: detail = "Added"
        case .modified, .removed: detail = "Changed"
        case .conflict: detail = "Unresolved conflict"
        case nil: detail = nil
        }
        jjStatusDetail = changeType ?? detail
        updateAccessibilityLabel()
        updateJJTextColor()
    }

    func setDiagnosticBadge(_ visible: Bool) {
        let shown = visible && !label.isHidden
        diagnosticBadge.isHidden = !shown
        labelTrailing.constant = shown ? -23 : -2
        updateAccessibilityLabel()
    }

    private func updateAccessibilityLabel() {
        let details = [jjStatusDetail, diagnosticBadge.isHidden ? nil : "Contains errors"].compactMap { $0 }
        label.setAccessibilityLabel(details.isEmpty ? nil : ([label.stringValue] + details).joined(separator: ", "))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        label.appearance = window?.effectiveAppearance
        updateJJTextColor()
    }

    func updateJJTextColor() {
        let kind: JJLineMark.Kind
        switch jjStatus {
        case .added: kind = .insertion
        case .modified, .removed: kind = .replacement
        case .conflict: kind = .conflict
        case nil:
            label.textColor = muted ? .secondaryLabelColor : .labelColor
            return
        }
        let row = superview as? SidebarFileTreeRow
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let emphasized = row?.isSelected == true && row?.isEmphasized == true
            let selected: NSColor = emphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
            let background: NSColor = row?.isSelected == true ? selected : .windowBackgroundColor
            let foreground: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
            label.textColor = Self.readable(kind.color, over: background, toward: foreground)
        }
    }

    private static func readable(_ color: NSColor, over background: NSColor, toward foreground: NSColor) -> NSColor {
        func luminance(_ color: NSColor) -> Double? {
            guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        guard let base = luminance(background) else { return foreground }
        for fraction in [0.0, 0.25, 0.5, 0.75] {
            guard let sample = color.blended(withFraction: fraction, of: foreground),
                  let value = luminance(sample) else { continue }
            if (max(value, base) + 0.05) / (min(value, base) + 0.05) >= 4.5 { return sample }
        }
        return foreground
    }
}
