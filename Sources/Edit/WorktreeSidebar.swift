import AppKit

@MainActor
final class WorktreeSidebar: NSObject {
    let files: SidebarFileTree
    let scratches: SidebarFileTree
    let panes: SidebarPanes
    private let fileToggle = SidebarDisclosure()
    private let scratchToggle = SidebarDisclosure()
    private unowned let document: DocumentWindow
    private var active = false
    private(set) var showsScratches: Bool

    var layout: SessionWorktreeLayout {
        SessionWorktreeLayout(showsScratches: showsScratches, filesExpanded: panes.topExpanded,
                              scratchesExpanded: panes.bottomExpanded, scratchHeight: panes.preferredHeight)
    }

    init(document: DocumentWindow, app: Edit, layout: SessionWorktreeLayout) {
        self.document = document
        files = SidebarFileTree(document: document, app: app, mode: .worktree)
        scratches = SidebarFileTree(document: document, app: app, mode: .scratches)
        showsScratches = layout.showsScratches
        panes = SidebarPanes(topHeader: fileToggle.header(), top: files.view,
                             bottomHeader: scratchToggle.header(), bottom: scratches.view,
                             fixedPane: .bottom, preferredHeight: layout.scratchHeight)
        super.init()
        panes.topExpanded = layout.filesExpanded
        panes.bottomExpanded = layout.scratchesExpanded
        files.otherTree = scratches
        scratches.otherTree = files
        files.revealForEditing = { [weak self] in self?.revealFiles() }
        scratches.revealForEditing = { [weak self] in self?.revealScratches() }
        scratches.onEmptinessChanged = { [weak self] in self?.updateSections() }
        fileToggle.configure("Worktree", target: self, action: #selector(toggleFiles))
        scratchToggle.configure("Scratches", target: self, action: #selector(toggleScratches))
        updateProject()
    }

    func updateProject() {
        scratches.setScratchProject(document.folderURL)
        updateSections()
    }

    var focusOutline: NSOutlineView {
        panes.showsTop ? files.outline : scratches.outline
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        updateActivity()
    }

    private func updateActivity() {
        files.setActive(active && panes.showsTop)
        scratches.setActive(active && panes.showsBottom)
    }

    func setShowsScratches(_ show: Bool, revealingScratch: Bool = false) {
        showsScratches = show
        if show { panes.bottomExpanded = true }
        updateSections(revealingScratch: revealingScratch)
        document.sidebar.updateSidebarMenu()
    }

    func revealFiles() {
        guard !panes.topExpanded else { return }
        panes.topExpanded = true
        updateSections()
    }

    func revealScratches() {
        guard document.folderURL != nil, !panes.showsBottom else { return }
        setShowsScratches(true, revealingScratch: true)
    }

    @objc private func toggleFiles() {
        panes.topExpanded.toggle()
        updateSections()
    }

    @objc private func toggleScratches() {
        panes.bottomExpanded.toggle()
        updateSections()
    }

    private func updateSections(revealingScratch: Bool = false) {
        let split = showsScratches && (revealingScratch || scratches.outline.numberOfRows > 0)
        panes.singlePane = document.folderURL == nil ? .bottom : (split ? nil : .top)
        fileToggle.setExpanded(panes.topExpanded)
        scratchToggle.setExpanded(panes.bottomExpanded)
        updateActivity()
        let responder = document.window.firstResponder
        panes.layoutSubtreeIfNeeded()
        if (responder === files.outline && !panes.showsTop) || (responder === scratches.outline && !panes.showsBottom) {
            if panes.showsTop || panes.showsBottom { document.window.makeFirstResponder(focusOutline) }
            else { document.focusContent() }
        }
    }
}
