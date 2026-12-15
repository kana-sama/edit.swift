import AppKit
import Darwin
import EditHost
import SwiftTerm

enum TerminalDock: String, Codable, Sendable {
    case below, right
}

enum TerminalSplitDirection: String, Codable, Sendable {
    case right, down
}

enum TerminalZoom {
    case increase, decrease, reset
}

enum TerminalSnapshotContents {
    case layout
    case session
    case leavingFolder
    case liveTransfer
}

@MainActor
final class TerminalPanel: NSObject {
#if EDIT_AGENT_CHECKS
    static var shellForCheck: String?
    static var environmentForCheck: [String: String]?
    var confirmForCheck: ((NSAlert) -> NSApplication.ModalResponse)?
#endif

    let dock: TerminalDock
    let view = NSView()
    let spaceStrip = PanelSpaceStrip()
    var onLayoutChange: (() -> Void)?
    var onLastSpaceClosed: ((_ animated: Bool) -> Void)?
    var onRerun: ((TerminalPane, RunTarget) -> Void)?
    private let content = TerminalSlot()
    private let canvas = PanelSpaceCanvas()
    private let directory: () -> URL
    private let project: URL?
    private let onFileLink: (FileReference) -> Void
    private let playdateSession: () -> PlaydatePanelSession
    private let leanInfoview: LeanInfoviewModel
    private let shell: String?
    private var liveTerminals: [UUID: TerminalSessionView]
    private var spaces: [TerminalSpace] = []
    private var selectedSpace: TerminalSpace?
    private var spaceRecency: [UUID] = []
    private struct ClosedItem {
        let time = ContinuousClock.now
        let state: TerminalSpaceState
        let index: Int
        let position: FrameExpansion?
    }
    private var recentlyClosed: [ClosedItem] = []
    private var nextEmptySpace: TerminalSpace?
    private var frameDrag: FrameDrag?
    // Spring-loading changes the live layout without changing the saved selection or recency.
    private var displayedSpace: TerminalSpace? { frameDrag?.destination ?? selectedSpace }
    private var displayedID: UUID? { displayedSpace.map(diagramID) }
    private var changingFrames = false
    private var foregroundProcessTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var visible = false
    private var closed = false

    init(dock: TerminalDock, directory: @escaping () -> URL, project: URL? = nil, onFileLink: @escaping (FileReference) -> Void,
         shell: String?, restoredState: TerminalPanelState? = nil, liveTerminals: [UUID: TerminalSessionView] = [:],
         leanInfoview: LeanInfoviewModel,
         playdateSession: @escaping () -> PlaydatePanelSession) {
        self.dock = dock
        self.directory = directory
        self.project = project
        self.onFileLink = onFileLink
        self.shell = shell
        self.liveTerminals = liveTerminals
        self.playdateSession = playdateSession
        self.leanInfoview = leanInfoview
        super.init()
        configureView()
        if let restoredState { restore(restoredState) }
        self.liveTerminals.removeAll()
    }

    var liveTerminalViews: [UUID: TerminalSessionView] {
        Dictionary(uniqueKeysWithValues: spaces.flatMap(\.frames).compactMap { frame in
            frame.terminalPane.map { (frame.id, $0.terminal) }
        })
    }

    var terminalProcessIDs: [pid_t] {
        terminalPanes.compactMap { pane in
            let pid = pane.terminal.process.shellPid
            guard pid > 0 else { return nil }
            return pid
        }
    }

    private var terminalPanes: [TerminalPane] { spaces.flatMap(\.frames).compactMap(\.terminalPane) }
    private var stoppableTerminals: [TerminalPane] {
        terminalPanes.filter { pane in
            pane.isTestOutput ? pane.isRunningCommand : !pane.terminal.isShellFrozen && !pane.terminal.isStoppingShell
        }
    }

    var hasStoppableTerminals: Bool { !stoppableTerminals.isEmpty }

    func stopTerminalSessions() {
        let panes = stoppableTerminals
        guard !panes.isEmpty else { return }
        cancelFrameDrag()
        for pane in panes {
            if pane.isTestOutput { pane.onClose?(pane) }
            else { pane.stopShell() }
        }
    }

    static func loginShell(forAgentCheck isAgentCheck: Bool) -> String? {
#if EDIT_AGENT_CHECKS
        if isAgentCheck { return shellForCheck }
#endif
        let shell = ShellEnvironment.systemShell(in: ProcessInfo.processInfo.environment)
        return FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh"
    }

    func startSavedShells() {
        for space in spaces {
            for frame in space.frames { frame.terminalPane?.startShellIfNeeded() }
        }
    }

    func snapshot(_ contents: TerminalSnapshotContents = .session) -> TerminalPanelState {
        TerminalPanelState(dock: dock, spaces: spaces.enumerated().compactMap { index, space in
            guard let layout = space.root.snapshot(contents) else { return nil }
            return TerminalSpaceState(id: space.id, name: "Space \(index + 1)", layout: layout, lastPane: space.last.id,
                                      lastTerminal: space.lastTerminal, expansion: space.expansion)
        }, selectedSpace: selectedSpace?.id, nextSpaceNumber: spaces.count + 1, spaceRecency: spaceRecency)
    }

    private func restore(_ state: TerminalPanelState) {
        for saved in state.spaces {
            // Keep a log-only space useful, but remove redundant log leaves beside a preview.
            let preview = saved.layout.firstFrame(of: .preview) ?? saved.layout.firstFrame(of: .legacyLog)
            guard let view = restoreLayout(saved.layout, preview: preview) else { continue }
            let space = TerminalSpace(id: saved.id, layout: view, selected: saved.lastPane)
            if !space.frames.contains(where: { $0.id == saved.lastPane }),
               let merged = space.frames.first(where: { $0.id == preview }) { space.last = merged }
            space.lastTerminal = saved.lastTerminal
            spaces.append(space)
        }
        // Content can refresh frame actions during restore, before the source space exists.
        for saved in state.spaces where saved.expansion != nil {
            spaces.first { $0.id == saved.id }?.expansion = saved.expansion
        }
        let ids = Set(spaces.map(\.id))
        spaceRecency = state.spaceRecency?.filter { ids.contains($0) } ?? []
        select(spaces.first(where: { $0.id == state.selectedSpace }) ?? spaces.first)
        // The legacy device mode showed a screen and console beside the saved terminal spaces.
        if state.mode == .playdate {
            let preview = makeFrame()
            fill(preview, with: .preview)
            let space = TerminalSpace(preview)
            spaces.append(space)
            select(space)
        }
    }

    private func restoreLayout(_ layout: TerminalLayoutState, preview: UUID?) -> NSView? {
        switch layout {
        case .pane(let state):
            let frame = makeFrame(id: state.id, directory: state.workingDirectory)
            // A shell can exit by itself while the replacement prepares its documents.
            if liveTerminals[state.id]?.isPermanentlyClosed != true {
                installTerminal(in: frame, state: state)
            }
            return frame
        case let .frame(id, kind, directory):
            if kind == .legacyLog && id != preview { return nil }
            let frame = makeFrame(id: id, directory: directory)
            if kind != .empty { fill(frame, with: kind) }
            return frame
        case let .split(direction, fraction, first, second):
            let a = restoreLayout(first, preview: preview)
            let b = restoreLayout(second, preview: preview)
            guard let a, let b else { return a ?? b }
            let split = TerminalSplitView(frame: .zero, direction: direction, firstFraction: fraction)
            split.first.display(a)
            split.second.display(b)
            return split
        }
    }

    func prepareSpace() {
        guard !closed, selectedSpace == nil else { return }
        select(newSpace)
    }

    private func frame(containing responder: NSResponder?) -> PanelFrame? {
        guard let frame = PanelFrameView.containing(responder) as? PanelFrame, frame.panel === self else { return nil }
        return frame
    }

    func containsFrameResponder(_ responder: NSResponder?) -> Bool {
        if let drag = frameDrag, responder === drag.window.firstResponder { return drag.hadPanelFocus }
        if responder === canvas { return true }
        if let gallery = canvas.overview, let view = responder as? NSView,
           view.isDescendant(of: gallery.view) { return true }
        return frame(containing: responder) != nil
    }

    func containsTerminalResponder(_ responder: NSResponder?) -> Bool {
        if responder === canvas { return selectedSpace?.last.terminalPane != nil }
        guard let pane = frame(containing: responder)?.terminalPane, let responder = responder as? NSView else { return false }
        return responder === pane.terminal || responder.isDescendant(of: pane.terminal)
    }

    var hasVisibleTerminal: Bool { canvas.overview == nil && selectedSpace?.interactiveTerminal != nil }

    var hasLeanInfoview: Bool { spaces.contains { $0.leanFrame != nil } }
    var hasVisibleLeanInfoview: Bool { visible && canvas.overview == nil && selectedSpace?.leanFrame != nil }

    func revealLeanInfoview() {
        guard !closed else { return }
        canvas.dismissImmediately()
        if let space = selectedSpace, space.leanFrame != nil {
            updatePresentedFrames()
            return
        }
        if let space = spaces.first(where: { $0.leanFrame != nil }) {
            select(space)
            return
        }
        prepareSpace()
        if let frame = selectedSpace?.frames.first(where: { $0.kind == .empty }) {
            fill(frame, with: .leanInfoview)
        } else {
            let frame = makeFrame()
            fill(frame, with: .leanInfoview)
            let space = TerminalSpace(frame)
            spaces.append(space)
            select(space)
        }
    }

    func focusLastTerminal() {
        canvas.dismissImmediately()
        prepareSpace()
        guard let selectedSpace else { return }
        if let frame = selectedSpace.interactiveTerminal {
            focus(frame)
        } else if let space = spaces.first(where: { $0.interactiveTerminal != nil }), let frame = space.interactiveTerminal {
            select(space)
            focus(frame)
        } else {
            let frame = availableFrame(in: selectedSpace)
            fill(frame, with: .terminal)
            focus(frame)
        }
    }

    private func availableFrame(in space: TerminalSpace) -> PanelFrame {
        if space.last.kind == .empty { return space.last }
        if let empty = space.frames.first(where: { $0.kind == .empty }) { return empty }
        return split(space.last, direction: .right)
    }

    func revealRunningCommand() -> Bool {
        for space in spaces {
            if let frame = space.frames.first(where: { $0.terminalPane?.isRunningCommand == true }) {
                canvas.dismissImmediately()
                select(space)
                space.last = frame
                return true
            }
        }
        return false
    }

    func run(_ invocation: RunInvocation) {
        guard !closed else { return }
        canvas.dismissImmediately()
        let destination = selectedSpace?.testFrame != nil ? selectedSpace : spaces.first { $0.testFrame != nil }
        if let space = destination, let frame = space.testFrame {
            if space !== selectedSpace { select(space) }
            space.last = frame
            frame.terminalPane?.run(invocation)
            return
        }
        let frame = makeFrame(directory: invocation.directory)
        fill(frame, with: .tests)
        let space = TerminalSpace(frame)
        spaces.append(space)
        select(space)
        frame.terminalPane?.run(invocation)
    }

    func split(_ direction: TerminalSplitDirection) {
        guard let space = selectedSpace else { return }
        canvas.dismissImmediately()
        let target = frame(containing: view.window?.firstResponder) ?? space.last
        focus(split(target, direction: direction))
    }

    private func split(_ frame: PanelFrame, direction: TerminalSplitDirection) -> PanelFrame {
        let added = makeFrame(directory: frame.terminalPane?.workingDirectory ?? frame.startDirectory)
        insert(added, beside: frame, edge: direction == .right ? .right : .bottom)
        refreshOverview()
        onLayoutChange?()
        return added
    }

    private func insert(_ added: PanelFrame, beside frame: PanelFrame, edge: PanelDropEdge) {
        cancelFrameDrag()
        guard let slot = frame.superview as? TerminalSlot else { return }
        invalidateThumbnail(containing: frame)
        if edge == .center {
            slot.display(added)
            return
        }
        let horizontal = edge == .left || edge == .right
        let split = TerminalSplitView(frame: slot.bounds, direction: horizontal ? .right : .down)
        let first = edge == .left || (split.isFlipped ? edge == .top : edge == .bottom)
        slot.display(split)
        split.first.display(first ? added : frame)
        split.second.display(first ? frame : added)
        split.adjustSubviews()
    }

    func zoom(_ action: TerminalZoom) { selectedSpace?.last.terminalPane?.zoom(action) }
    func toggleContentWidth() { selectedSpace?.last.terminalPane?.toggleContentWidth() }
    func clear() { selectedSpace?.last.terminalPane?.clear() }
    func stopLearningStartupPrompt() { selectedSpace?.last.terminalPane?.stopLearningStartupPrompt() }
    func focusPanel(from input: PanelSpaceInput = .pointer) {
        if let frame = selectedSpace?.last { focus(frame, from: input) }
    }

    private func remember(_ frame: PanelFrame) {
        guard frameDrag == nil, let space = selectedSpace, frame.panel === self, space.frames.contains(frame) else { return }
        let changed = space.last !== frame
        space.last = frame
        if frame.terminalPane?.isTestOutput == false { space.lastTerminal = frame.id }
        if changed { updateSpaceStrip() }
    }

    private func focus(_ frame: PanelFrame, from input: PanelSpaceInput = .pointer) {
        remember(frame)
        if let pane = frame.terminalPane { pane.focus() }
        else if let device = frame.deviceView { device.focusControls() }
        else if let info = frame.leanView { info.focus() }
        else { frame.focusChooser(from: input) }
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        updatePresentedFrames()
        if visible {
            canvas.prepareOverviewWhenIdle()
            foregroundProcessTask = Task { @MainActor [weak self] in
                while !Task.isCancelled, self != nil {
                    await self?.updateForegroundProcesses()
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
            }
        } else {
            previewTask?.cancel()
            previewTask = nil
            cancelFrameDrag()
            canvas.dismissImmediately()
            if selectedSpace == nil { content.display(nil) }
            foregroundProcessTask?.cancel()
            foregroundProcessTask = nil
        }
    }

    private func updatePresentedFrames() {
        let inGallery = canvas.overview.map { Set($0.visibleSpaceIDs) }
        let slidingIn = canvas.stagedSwipeID
        var infoViews: [LeanInfoviewView] = []
        for space in spaces {
            let presented = visible && (inGallery?.contains(space.id) ?? (space === displayedSpace || space.id == slidingIn))
            for frame in space.frames {
                if let device = frame.deviceView { playdateSession().setPresented(device, presented, inOverview: inGallery != nil) }
                if presented, let info = frame.leanView { infoViews.append(info) }
            }
        }
        leanInfoview.present(infoViews, in: dock)
    }

    func close() {
        guard !closed else { return }
        cancelFrameDrag()
        closed = true
        setVisible(false)
        spaces.forEach { $0.frames.forEach(dispose) }
        spaces.removeAll()
        spaceRecency.removeAll()
        select(nil)
    }

    private func configureView() {
        view.identifier = .init("Edit.Terminal.Panel")
        view.setAccessibilityLabel("Right Panel")
        view.clipsToBounds = true
        content.identifier = .init("Edit.Terminal.Content")
        canvas.identifier = .init("Edit.Panel.Canvas")
        canvas.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(canvas)
        canvas.install(content)
        canvas.spaceStrip = spaceStrip
        spaceStrip.panel = self
        spaceStrip.onSelect = { [weak self] id, input in self?.chooseSpace(id, from: input) }
        canvas.selectedID = { [weak self] in self?.displayedID }
        canvas.makeOverview = { [weak self] reusable, presenting in self?.makeOverview(reusing: reusable, presenting: presenting) }
        canvas.onOverviewPrepared = { [weak self] gallery in self?.prepareThumbnails(in: gallery) }
        canvas.captureLiveThumbnail = { [weak self] gallery in
            guard let self, let space = selectedSpace, space.root.superview === content else { return nil }
            prepareDeviceViews(in: space)
            guard capturePreview(of: space, revision: previewRevision(of: space), in: gallery, displayingImmediately: true)
            else { return nil }
            return gallery.thumbnailPixels(for: space.id)
        }
        canvas.captureZoomPixels = { [weak self] id, gallery, allowCapture in
            self?.zoomPixels(for: id, in: gallery, allowCapture: allowCapture)
        }
        canvas.liveHeader = { [weak self] in self?.displayedSpace?.last.header }
        canvas.zoomHeader = { [weak self] id, gallery in
            guard let self, let space = spaces.first(where: { $0.id == id }) else { return nil }
            let detached = space.root.superview == nil
            if detached { gallery.stage(space.root) }
            defer { if detached { gallery.unstage(space.root) } }
            return space.last.header.focusImages(in: space.root)
        }
        canvas.makeSwipeDestination = { [weak self] direction in self?.swipeDestination(direction) }
        canvas.onSwipePresentationChange = { [weak self] in
            guard let self else { return }
            updateTransitionFocus(view.window?.firstResponder)
            updatePresentedFrames()
        }
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: view.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func makeFrame(id: UUID = UUID(), directory: URL? = nil) -> PanelFrame {
        let frame = PanelFrame(id: id)
        frame.panel = self
        frame.startDirectory = directory
        frame.onChoose = { [weak frame] kind in
            guard let frame, let panel = frame.panel, frame.kind == .empty else { return }
            panel.fill(frame, with: kind)
            panel.focus(frame)
        }
        frame.onFocus = { [weak frame] in
            guard let frame else { return }
            frame.panel?.focus(frame)
        }
        frame.onContentFocus = { [weak frame] in
            guard let frame else { return }
            frame.panel?.remember(frame)
        }
        frame.onAction = { [weak frame] action in
            guard let frame else { return }
            frame.panel?.perform(action, on: frame)
        }
        frame.onMenu = { [weak frame] menu in
            guard let frame else { return }
            frame.panel?.populate(menu, for: frame)
        }
        return frame
    }

    private func fill(_ frame: PanelFrame, with kind: PanelFrameKind) {
        invalidateThumbnail(containing: frame)
        switch kind {
        case .empty: frame.display(nil, kind: .empty, title: kind.title)
        case .leanInfoview: frame.display(LeanInfoviewView(model: leanInfoview), kind: kind, title: kind.title)
        case .terminal, .tests: installTerminal(in: frame, isTestOutput: kind == .tests)
        case .preview, .legacyLog:
            let preview = playdateSession().makeView()
            frame.display(preview, kind: .preview, title: preview.gameTitle)
            preview.onGameTitleChange = { [weak frame, weak preview] in
                guard let frame, let preview, frame.body === preview else { return }
                frame.updateTitle(preview.gameTitle, fullPath: preview.gamePath)
            }
            preview.onGameTitleChange?()
        }
        updatePresentedFrames()
        refreshOverview()
        onLayoutChange?()
    }

    private func installTerminal(in frame: PanelFrame, state: TerminalPaneState? = nil, isTestOutput: Bool = false) {
        let pane = TerminalPane(id: frame.id, directory: state?.workingDirectory ?? frame.startDirectory ?? directory(),
                                shell: shell, restoredState: state, project: project, isTestOutput: isTestOutput,
                                liveTerminal: liveTerminals.removeValue(forKey: frame.id))
        pane.terminal.onFileLink = { [onFileLink, weak pane] point, request in
            guard let pane, let link = pane.fileLink(at: point, request: request) else { return false }
            onFileLink(link)
            return true
        }
        pane.onClose = { [weak frame] pane in
            guard let frame, let panel = frame.panel, pane === frame.terminalPane else { return }
            let hadFocus = panel.frame(containing: panel.view.window?.firstResponder) === frame
            frame.startDirectory = pane.workingDirectory
            pane.close()
            panel.fill(frame, with: .empty)
            if hadFocus { panel.focus(frame) }
        }
        pane.onSplit = { [weak frame] _, direction in
            guard let frame, let panel = frame.panel else { return }
            panel.focus(panel.split(frame, direction: direction))
        }
        pane.onTitleChange = { [weak frame, weak pane] in
            guard let frame, let pane else { return }
            frame.updateTitle(pane.title)
        }
        pane.onShellStateChange = { [weak frame] in
            guard let frame, let panel = frame.panel else { return }
            panel.invalidateThumbnail(containing: frame)
            panel.refreshOverview()
            panel.onLayoutChange?()
        }
        if pane.isTestOutput {
            pane.onRunStateChange = { [weak frame, weak pane] in
                frame?.header.setRerunEnabled(pane?.canRerun == true, main: pane?.rerunsMain == true)
            }
            pane.onRerun = { [weak frame] pane, target in frame?.panel?.onRerun?(pane, target) }
        } else {
            pane.onCommandPinChange = { [weak frame, weak pane] in
                guard let pane else { return }
                frame?.header.setCommandPin(pinned: pane.restartsRunningCommand, available: pane.terminal.shellIntegrationActive)
            }
            pane.onCommandPinChange?()
        }
        frame.header.setRerunEnabled(pane.canRerun, main: pane.rerunsMain)
        frame.display(pane, kind: pane.isTestOutput ? .tests : .terminal, title: pane.title)
    }

    private func dispose(_ frame: PanelFrame) {
        frame.terminalPane?.close()
        if let device = frame.deviceView { playdateSession().setPresented(device, false) }
        frame.panel = nil
    }

    private func select(_ space: TerminalSpace?, insertingAt edge: PanelSpaceDirection = .next) {
        canvas.cancelSwipe()
        canvas.finishPendingMount()
        rememberSelection(space, insertingAt: edge)
        content.display(space?.root)
        refreshOverview()
        updatePresentedFrames()
        if !closed { onLayoutChange?() }
    }

    func updateTransitionFocus(_ responder: NSResponder?) {
        guard canvas.isTransitioning else { return }
        canvas.updateTransitionFocus(panelHasFocus: containsFrameResponder(responder))
    }

    private func swipeDestination(_ direction: PanelSpaceDirection) -> PanelSpaceCanvas.SwipeDestination? {
        guard visible, frameDrag == nil, let source = selectedSpace,
              let index = spaces.firstIndex(where: { $0 === source }) else { return nil }
        let next = index + direction.rawValue
        guard spaces.indices.contains(next) else {
            return swipeDestination(from: source, to: newSpace, edge: direction)
        }
        return swipeDestination(from: source, to: spaces[next])
    }

    func trackSpaceButton(_ button: NSButton, down: NSEvent) {
        guard visible, !closed, frameDrag == nil, view.window?.attachedSheet == nil else { return }
        guard spaces.count > 1, !canvas.isTransitioning else {
            button.trackClickInBounds(with: down)
            return
        }
        let drag = PanelSpaceReorder(strip: spaceStrip.reorderTiles, grid: canvas.overview?.reorderTiles ?? [])
        drag.track(button, down: down) { id, destination in
            guard !closed, let source = spaces.firstIndex(where: { $0.id == id }),
                  let target = spaces.firstIndex(where: { $0.id == destination }), source != target else { return }
            let space = spaces.remove(at: source)
            spaces.insert(space, at: target)
            refreshOverview()
            canvas.overview?.view.layoutSubtreeIfNeeded()
            onLayoutChange?()
        }
    }

    private func chooseSpace(_ id: UUID, from input: PanelSpaceInput) {
        guard visible, view.window?.attachedSheet == nil else { return }
        let creating = id == spaceStrip.newSpaceID
        if let gallery = canvas.overview {
            gallery.openFromHeader(creating ? nil : id, from: input)
            return
        }
        let destinationID = creating && frameDrag == nil ? newSpace.id : id
        if input == .pointer && canvas.redirectSlide(to: destinationID) { return }
        canvas.cancelSwipe()
        canvas.finishPendingMount()
        guard let target = creating ? newSpace : spaces.first(where: { $0.id == id }) else { return }
        guard let source = displayedSpace, source !== target,
              let destination = swipeDestination(from: source, to: target, input: input) else { return }
        if input == .keyboard { destination.select() }
        else {
            let start = spaces.firstIndex { $0 === source } ?? spaces.count
            let end = spaces.firstIndex { $0 === target } ?? spaces.count
            canvas.slide(to: destination, direction: start < end ? .next : .previous)
        }
    }

    private func diagramID(_ space: TerminalSpace) -> UUID {
        frameDrag != nil && space === nextEmptySpace ? spaceStrip.newSpaceID : space.id
    }

    private func swipeDestination(from source: TerminalSpace, to space: TerminalSpace,
                                  input: PanelSpaceInput = .pointer,
                                  edge: PanelSpaceDirection? = nil) -> PanelSpaceCanvas.SwipeDestination? {
        guard space.root.superview == nil else { return nil }
        let count = spaces.count + (space === nextEmptySpace || source === nextEmptySpace ? 1 : 0)
        return .init(id: diagramID(space), layout: space.root, spaceCount: count, focusHeader: space.last.header,
                     insertion: frameDrag == nil && space === nextEmptySpace ? space.diagram : nil,
                     isFrameDrag: frameDrag != nil) { [weak self, weak source, weak space] in
            guard let self, let space, displayedSpace === source,
                  space === nextEmptySpace || spaces.contains(where: { $0 === space }) else { return }
            if frameDrag != nil {
                frameDrag?.clearEmphasis?()
                frameDrag?.destination = space
                if frameDrag?.hadPanelFocus == true { frameDrag?.clearEmphasis = space.last.header.holdFocusAppearance() }
                content.display(space.root)
                updateSpaceStrip()
                updatePresentedFrames()
                return
            }
            let shouldFocus = (space === nextEmptySpace && edge == nil) || containsFrameResponder(view.window?.firstResponder)
            select(space, insertingAt: edge ?? .next)
            if shouldFocus { focus(space.last, from: input) }
        }
    }

    private func rememberSelection(_ space: TerminalSpace?, insertingAt edge: PanelSpaceDirection = .next) {
        if selectedSpace !== space { cancelFrameDrag() }
        // Keep a proposed space out of snapshots and recency until the slide or drop lands.
        if let space, space === nextEmptySpace {
            spaces.insert(space, at: edge == .previous ? 0 : spaces.endIndex)
            nextEmptySpace = nil
        }
        selectedSpace = space
        if let id = space?.id, spaceRecency.last != id {
            spaceRecency.removeAll { $0 == id }
            spaceRecency.append(id)
        }
    }

    fileprivate func invalidateThumbnail(containing frame: PanelFrame) {
        spaces.first { $0.frames.contains(frame) }?.thumbnail = nil
    }

    private func previewRevision(of space: TerminalSpace) -> SpacePreviewRevision {
        let contents = space.frames.map { frame -> SpacePreviewRevision.Content in
            if let pane = frame.terminalPane {
                return .terminal(frame.id, pane.title, pane.terminal.diagnostics.bytesFed,
                                 pane.terminal.font.pointSize, pane.terminal.scrollPosition)
            }
            switch frame.kind {
            case .preview: return .preview(frame.id, playdateSession().previewRevision, PlaydatePreviewView.integerScaling)
            case .leanInfoview: return .lean(frame.id, frame.leanView?.revision ?? 0)
            default: return .empty(frame.id)
            }
        }
        return SpacePreviewRevision(size: canvas.bounds.size, appearance: view.effectiveAppearance.name, contents: contents)
    }

    private func preview(of space: TerminalSpace, snapshot: NSImage? = nil) -> PanelSpacePreview? {
        guard let layout = space.root.previewLayout(for: { frame in
            if let pane = frame.terminalPane {
                return .frame(kind: frame.kind, title: pane.title, lines: pane.previewLines)
            }
            switch frame.kind {
            case .preview:
                let session = playdateSession()
                return .frame(kind: .preview, title: (frame.body as? PlaydatePreviewView)?.gameTitle ?? frame.kind.title,
                              lines: session.overviewLogLines, image: session.latestFrame)
            case .leanInfoview:
                return .frame(kind: frame.kind, title: frame.kind.title, lines: frame.leanView?.previewLines ?? [])
            default:
                return .frame(kind: frame.kind, title: frame.kind.title)
            }
        }) else { return nil }
        return PanelSpacePreview(id: space.id, layout: layout, snapshot: snapshot)
    }

    private var spacePreviews: [PanelSpacePreview] {
        spaces.compactMap { space in
            // Show available content immediately, even before a native capture.
            for frame in space.frames { frame.leanView?.refresh() }
            let revision = previewRevision(of: space)
            if let preview = space.thumbnail, space.thumbnailRevision == revision { return preview }
            if let existing = space.thumbnail, let snapshot = existing.snapshot {
                return preview(of: space, snapshot: snapshot) ?? existing
            }
            space.thumbnail = preview(of: space)
            space.thumbnailRevision = revision
            return space.thumbnail
        }
    }

    fileprivate func updateSpaceStrip(duration: TimeInterval = 0) {
        guard !changingFrames else { return }
        spaceStrip.update(spaces.map(\.diagram), selected: displayedID, duration: duration)
    }

    private func refreshOverview() {
        updateSpaceStrip()
        for space in spaces {
            let frames = space.frames
            if let expansion = space.expansion,
               !spaces.contains(where: { $0.id == expansion.source && $0 !== space }) ||
               !frames.contains(where: { $0.id == expansion.frame }) {
                space.expansion = nil
            }
            for frame in frames {
                frame.header.setExpansion(available: frames.count > 1, expanded: space.expansion?.frame == frame.id)
            }
        }
        guard let gallery = canvas.overview else {
            if visible { canvas.prepareOverviewWhenIdle() }
            return
        }
        gallery.update(spaces: spacePreviews, selected: selectedSpace?.id)
    }

    private func prepareThumbnails(in gallery: PanelSpaceOverviewController) {
        previewTask?.cancel()
        let ids = spaces.filter { space in
            space.thumbnail?.snapshot == nil || space.thumbnailRevision?.size != canvas.bounds.size
        }.map(\.id)
        previewTask = Task { @MainActor [weak self, weak gallery] in
            for id in ids {
                while true {
                    do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
                    guard let self, let gallery, visible, !closed, canvas.overview == nil else { return }
                    guard canvas.readyToPrepareThumbnails, frameDrag == nil else { continue }
                    guard let space = spaces.first(where: { $0.id == id }) else { break }
                    let revision = previewRevision(of: space)
                    if space === selectedSpace {
                        capturePreview(of: space, revision: revision, in: gallery)
                    } else if space.root.superview == nil {
                        gallery.stage(space.root, outsideGallery: canvas)
                        prepareDeviceViews(in: space)
                        capturePreview(of: space, revision: revision, in: gallery)
                        gallery.unstage(space.root)
                    }
                    break
                }
            }
        }
    }

    private func followVisiblePreviews(in gallery: PanelSpaceOverviewController) {
        previewTask?.cancel()
        previewTask = Task { @MainActor [weak self, weak gallery] in
            var presentedIDs = [UUID]()
            var next = 0
            var lastCapture = [UUID: ContinuousClock.Instant]()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                guard let self else { return }
                guard let gallery, canvas.overview === gallery, !closed else {
                    if !closed { updatePresentedFrames() }
                    return
                }
                guard !canvas.isTransitioning, gallery.readyToRefresh else { continue }
                let ids = gallery.visibleSpaceIDs
                if ids != presentedIDs {
                    presentedIDs = ids
                    updatePresentedFrames()
                    guard await nextPreviewFrame(in: gallery), ids == gallery.visibleSpaceIDs else { continue }
                }
                if nextEmptySpace?.root.frame.size != canvas.bounds.size {
                    prepareNewSpaceTile()
                    continue
                }
                for distance in ids.indices {
                    let index = (next + distance) % ids.count
                    guard let space = spaces.first(where: { $0.id == ids[index] }) else { continue }
                    let revision = previewRevision(of: space)
                    guard space.thumbnail?.snapshot == nil || space.thumbnailRevision != revision else { continue }
                    if space.thumbnail != nil, space.thumbnailRevision?.size == revision.size,
                       let last = lastCapture[space.id], ContinuousClock.now - last < .seconds(1) { continue }
                    next = (index + 1) % ids.count
                    lastCapture[space.id] = .now
                    await refreshPreview(of: space, revision: revision, in: gallery)
                    break
                }
            }
        }
    }

    private func nextPreviewFrame(in gallery: PanelSpaceOverviewController) async -> Bool {
        do { try await Task.sleep(for: .milliseconds(17)) } catch { return false }
        return !Task.isCancelled && !closed && visible && canvas.overview === gallery &&
            !canvas.isTransitioning && gallery.readyToRefresh
    }

    private func prepareDeviceViews(in space: TerminalSpace) {
        for frame in space.frames {
            if let device = frame.deviceView { playdateSession().prepareForDisplay(device) }
        }
    }

    private func refreshPreview(of space: TerminalSpace, revision: SpacePreviewRevision,
                                in gallery: PanelSpaceOverviewController) async {
        if space === selectedSpace {
            canvas.withLiveLayoutForCapture {
                prepareDeviceViews(in: space)
                capturePreview(of: space, revision: revision, in: gallery)
            }
            return
        }
        guard space.root.superview == nil else { return }
        gallery.stage(space.root)
        defer { gallery.unstage(space.root) }
        prepareDeviceViews(in: space)
        guard await nextPreviewFrame(in: gallery), space !== selectedSpace,
              canvas.bounds.size == revision.size, gallery.isStaging(space.root),
              gallery.visibleSpaceIDs.contains(space.id), spaces.contains(where: { $0 === space }) else { return }
        capturePreview(of: space, revision: revision, in: gallery)
    }

    @discardableResult
    private func capturePreview(of space: TerminalSpace, revision: SpacePreviewRevision, in gallery: PanelSpaceOverviewController,
                                displayingImmediately: Bool = false) -> Bool {
        guard let window = view.window else { return false }
        let size = canvas.bounds.size
        let backing = window.backingScaleFactor
        let scale = min(1, sqrt(2_000_000 / max(1, size.width * size.height * backing * backing)))
        let maximum = NSSize(width: size.width * scale, height: size.height * scale)
        guard let image = captureSpace(space, maxSize: maximum),
              let preview = preview(of: space, snapshot: image) else { return false }
        space.thumbnail = preview
        space.thumbnailRevision = revision
        gallery.updatePreview(preview, displayingImmediately: displayingImmediately)
        return true
    }

    private func zoomPixels(for id: UUID, in gallery: PanelSpaceOverviewController, allowCapture: Bool) -> CGImage? {
        guard let space = spaces.first(where: { $0.id == id }), let window = view.window else { return nil }
        let size = canvas.bounds.size
        let backing = window.backingScaleFactor
        if let pixels = space.thumbnail?.snapshotPixels, let revision = space.thumbnailRevision,
           revision.size == size, revision.appearance == view.effectiveAppearance.name,
           pixels.width >= Int(size.width * backing), pixels.height >= Int(size.height * backing) {
            return pixels
        }
        // A click can mount and animate the destination directly. During an
        // outward pinch the destination must remain detached until selection.
        guard allowCapture else { return nil }
        let detached = space.root.superview == nil
        guard detached || gallery.isStaging(space.root) else { return nil }
        if detached { gallery.stage(space.root) }
        defer { if detached { gallery.unstage(space.root) } }
        prepareDeviceViews(in: space)
        let image = captureSpace(space, maxSize: size)
        return (image?.representations.first as? NSBitmapImageRep)?.cgImage
    }

    private func captureSpace(_ space: TerminalSpace, maxSize: NSSize) -> NSImage? {
        let frames = space.frames
        let previousFocus = frames.map { $0.header.previewFocus }
        for frame in frames { frame.header.previewFocus = false }
        defer {
            for (frame, previous) in zip(frames, previousFocus) { frame.header.previewFocus = previous }
        }
        return PanelThumbnail.capture(space.root, maxSize: maxSize, terminalViewports: frames.compactMap { $0.terminalPane?.terminal })
    }

    @objc func showAllSpaces() { canvas.open() }
    func showAllSpacesFromKeyboard() { canvas.open(from: .keyboard) }

    func toggleOverview() {
        if canvas.overview == nil { showAllSpaces() }
        else { dismissOverview() }
    }

    private func dismissOverview(from input: PanelSpaceInput = .pointer) {
        canvas.close(to: selectedSpace?.id, from: input, focus: { if self.visible { self.focusPanel(from: input) } }) {
            self.updatePresentedFrames()
        }
    }

    private func makeOverview(reusing reusable: PanelSpaceOverviewController?, presenting: Bool) -> PanelSpaceOverviewController? {
        guard !closed, visible, selectedSpace != nil else { return nil }
        if !presenting { prepareNewSpaceTile() }
        if presenting { cancelFrameDrag() }
        if let reusable {
            reusable.update(spaces: spacePreviews, selected: selectedSpace?.id)
            if presenting { followVisiblePreviews(in: reusable) }
            return reusable
        }
        let gallery = PanelSpaceOverviewController(spaces: spacePreviews, selected: selectedSpace?.id) { [weak self] id, input in
            guard let self, let space = spaces.first(where: { $0.id == id }) else { return }
            canvas.close(to: id, from: input, select: {
                rememberSelection(space)
            }, focus: {
                if self.visible { self.focusPanel(from: input) }
            }) {
                self.select(space)
            }
        } onCreate: { [weak self] input in
            guard let self else { return }
            canvas.close(to: nil, from: input, focus: { if self.visible { self.focusPanel(from: input) } }) {
                self.select(self.newSpace)
            }
        } onDelete: { [weak self] id in
            self?.confirmDeleteSpace(id)
        } onDismiss: { [weak self] input in
            self?.dismissOverview(from: input)
        }
        gallery.panel = self
        if presenting { followVisiblePreviews(in: gallery) }
        return gallery
    }

#if EDIT_AGENT_CHECKS
    var overviewForCheck: PanelSpaceOverviewController? { canvas.overview }
#endif

    private func updateForegroundProcesses() async {
        let panes = terminalPanes
        let requests = panes.compactMap { pane -> (UUID, pid_t, String?)? in
            guard let process = pane.terminal.process, process.running else { return nil }
            let pid = process.shellPid
            guard pid > 0 else { return nil }
            return (pane.id, pid, pane.shellName)
        }
        guard !requests.isEmpty else { return }
        let results = await Task.detached(priority: .utility) {
            requests.compactMap { id, pid, shellName in
                TerminalForegroundProcess.inspect(shellPID: pid, shellName: shellName).map { (id, pid, $0) }
            }
        }.value
        guard !Task.isCancelled else { return }
        for (id, pid, result) in results {
            guard let pane = panes.first(where: { $0.id == id }), let process = pane.terminal.process,
                  process.running, process.shellPid == pid else { continue }
            pane.updateForegroundProcess(result)
        }
    }

    private var newSpace: TerminalSpace {
        if let nextEmptySpace { return nextEmptySpace }
        let space = TerminalSpace(makeFrame())
        nextEmptySpace = space
        return space
    }

    // The plus tile always opens the same native chooser. Construct and lay out its
    // controls while idle so their first measurement doesn't stall the click.
    private func prepareNewSpaceTile() {
        let root = newSpace.root
        guard root.frame.size != canvas.bounds.size else { return }
        root.frame = canvas.bounds
        root.layoutSubtreeIfNeeded()
    }

    private func confirmDeleteSpace(_ id: UUID) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }
        confirmClose(space.frames) { self.delete(space) }
    }

    private func confirmClose(_ frames: [PanelFrame], close: @escaping () -> Void) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let programs = frames.compactMap(\.terminalPane).flatMap { pane -> [String] in
            guard let process = pane.terminal.process, process.running else { return [] }
            return TerminalForegroundProcess.runningPrograms(shellPID: process.shellPid, shellName: pane.shellName)
        }
        guard !programs.isEmpty else { close(); return }
        let title = programs.count == 1 ? "Stop the running process?" : "Stop \(programs.count) running processes?"
        let list = Dictionary(grouping: programs, by: { $0 }).map { name, instances in
            instances.count == 1 ? name : "\(name) × \(instances.count)"
        }.sorted().joined(separator: ", ")
        confirm(title, detail: list, action: "Stop", in: window) { confirmed in
            guard !self.closed else { return }
            if confirmed { close() }
            self.canvas.overview?.focusSelection()
        }
    }

    private func confirm(_ title: String, detail: String, action: String, in window: NSWindow,
                         completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: action).hasDestructiveAction = true
#if EDIT_AGENT_CHECKS
        if (NSApp.delegate as? Edit)?.isAgentCheck == true {
            completion(confirmForCheck?(alert) == .alertSecondButtonReturn)
            return
        }
#endif
        alert.beginSheetModal(for: window) { completion($0 == .alertSecondButtonReturn) }
    }

    var lastClose: (time: ContinuousClock.Instant, title: String)? {
        guard !closed, let item = recentlyClosed.last else { return nil }
        return (item.time, item.position == nil ? "Reopen Closed Space" : "Reopen Closed Frame")
    }

    private func rememberClose(_ space: TerminalSpace, frame: PanelFrame? = nil) {
        // Keep only the removed subtree. Surviving terminals must stay live when we reopen it.
        guard let index = spaces.firstIndex(where: { $0 === space }),
              let layout = frame?.snapshot(.leavingFolder) ?? space.root.snapshot(.leavingFolder) else { return }
        let state = TerminalSpaceState(id: space.id, name: "Space \(index + 1)", layout: layout,
                                       lastPane: frame?.id ?? space.last.id, lastTerminal: space.lastTerminal,
                                       expansion: space.expansion)
        let position = frame.flatMap { splitPosition(of: $0, in: space) }
        recentlyClosed.append(ClosedItem(state: state, index: index, position: position))
        if recentlyClosed.count > 20 { recentlyClosed.removeFirst() }
    }

    func reopenLastClosed() {
        guard !closed, let item = recentlyClosed.last else { return }
        cancelFrameDrag()
        canvas.dismissImmediately()
        let state = item.state
        guard let layout = restoreLayout(state.layout, preview: nil) else { return }
        if let position = item.position, let frame = layout as? PanelFrame,
           let source = spaces.first(where: { $0.id == state.id }) {
            restoreSplit(frame, at: position, in: source)
            if state.expansion?.frame == frame.id { source.expansion = state.expansion }
            select(source)
        } else {
            let space = TerminalSpace(id: state.id, layout: layout, selected: state.lastPane)
            space.lastTerminal = state.lastTerminal
            space.expansion = state.expansion
            spaces.insert(space, at: min(item.index, spaces.count))
            select(space)
        }
        recentlyClosed.removeLast()
    }

    private func delete(_ space: TerminalSpace, closingFrame: Bool = false) {
        cancelFrameDrag()
        guard let index = spaces.firstIndex(where: { $0 === space }) else { return }
        rememberClose(space)
        var closingImage: NSImage?
        if spaces.count == 1 {
            if closingFrame && canAnimateFrameChange {
                closingImage = PanelThumbnail.capture(space.root, maxSize: canvas.bounds.size,
                                                       terminalViewports: space.frames.compactMap { $0.terminalPane?.terminal })
            }
            onLastSpaceClosed?(closingImage != nil)
        }
        space.frames.forEach(dispose)
        spaces.remove(at: index)
        spaceRecency.removeAll { $0 == space.id }
        if space === selectedSpace {
            select(spaces.first { $0.id == spaceRecency.last } ?? spaces.last)
            if let closingImage, visible {
                // Keep the outgoing layout on the native inspector until it has slid offscreen.
                content.display(NSImageView(image: closingImage))
            }
        } else {
            updatePresentedFrames()
            refreshOverview()
            onLayoutChange?()
        }
    }

    private func populate(_ menu: NSMenu, for frame: PanelFrame) {
        func item(_ title: String, _ action: Selector, symbol: String? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = frame.id
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return item
        }
        func frameAction(_ action: PanelFrameAction) -> NSMenuItem {
            let command = action.presentation
            let entry = item(command.title, #selector(performFrameAction(_:)), symbol: command.symbol)
            entry.tag = action.rawValue
            return entry
        }
        menu.addItem(PanelFrameAction.splitRow(right: frameAction(.splitRight), down: frameAction(.splitDown)))
        if let special = frame.header.specialMenuItem {
            menu.addItem(special)
            if frame.deviceView == nil { menu.addItem(.separator()) }
        }
        if let preview = frame.deviceView {
            let scaling = item("Integer Scaling", #selector(togglePlaydateScaling(_:)))
            scaling.state = PlaydatePreviewView.integerScaling ? .on : .off
            menu.addItem(scaling)
            let restart = item("Restart Game", #selector(PlaydatePreviewView.restartGame), symbol: "arrow.clockwise")
            restart.target = preview.canRestart ? preview : nil
            restart.isEnabled = preview.canRestart
            if !preview.canRestart { restart.action = nil }
            menu.addItem(restart)
            if preview.gamePath != nil { menu.addItem(item("Clear Game Selection", #selector(clearPlaydateGame(_:)))) }
            menu.addItem(.separator())
        }
        if let info = frame.leanView {
            let pause = item(info.isPaused ? "Resume Updating" : "Pause Updating",
                             #selector(LeanInfoviewView.togglePause), symbol: info.isPaused ? "play" : "pause")
            if info.canPause { pause.target = info } else { pause.action = nil }
            menu.addItem(pause)
            menu.addItem(.separator())
        }
        let types = NSMenu()
        for kind in PanelFrameKind.choices {
            let choice = item(kind.title, #selector(changeFrameType(_:)), symbol: kind.symbolName)
            choice.identifier = .init(kind.rawValue)
            choice.state = kind == frame.kind ? .on : .off
            types.addItem(choice)
        }
        let type = NSMenuItem(title: "Frame Type", action: nil, keyEquivalent: "")
        type.image = NSImage(systemSymbolName: frame.kind.symbolName, accessibilityDescription: nil)
        type.submenu = types
        menu.addItem(type)
        menu.addItem(.separator())
        menu.addItem(item("Show All Spaces", #selector(showAllSpaces), symbol: "square.grid.2x2"))
        let move = NSMenuItem(title: "Move to Space", action: nil, keyEquivalent: "")
        move.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
        let destinations = NSMenu()
        for (index, space) in spaces.enumerated() where space !== selectedSpace {
            let target = item("Space \(index + 1)", #selector(moveToSpace(_:)))
            target.representedObject = FrameDestination(frameID: frame.id, spaceID: space.id)
            destinations.addItem(target)
        }
        if !destinations.items.isEmpty { destinations.addItem(.separator()) }
        destinations.addItem(item("New Space", #selector(moveToNewSpace(_:)), symbol: "plus"))
        move.submenu = destinations
        menu.addItem(move)
        if frame.header.canExpand {
            let expand = frameAction(.expand)
            if frame.header.expanded {
                expand.title = "Return Frame to Previous Space"
                expand.image = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)
            }
            menu.addItem(expand)
        }
        menu.addItem(.separator())
        menu.addItem(frameAction(.close))
    }

    @objc private func togglePlaydateScaling(_ item: NSMenuItem) {
        guard menuFrame(item)?.body is PlaydatePreviewView else { return }
        PlaydatePreviewView.integerScaling.toggle()
    }

    @objc private func clearPlaydateGame(_ item: NSMenuItem) {
        guard let preview = menuFrame(item)?.body as? PlaydatePreviewView else { return }
        preview.onGameChange?(nil)
    }

    @objc private func changeFrameType(_ item: NSMenuItem) {
        guard let frame = menuFrame(item), let raw = item.identifier?.rawValue, let kind = PanelFrameKind(rawValue: raw),
              kind != frame.kind, let space = selectedSpace, let window = view.window, window.attachedSheet == nil else { return }
        let pane = frame.terminalPane
        func replace() {
            guard !closed, selectedSpace === space, frame.panel === self, frame.terminalPane === pane else { return }
            if let pane {
                frame.startDirectory = pane.workingDirectory
                pane.close()
            }
            if let device = frame.deviceView { playdateSession().setPresented(device, false) }
            if space.lastTerminal == frame.id { space.lastTerminal = nil }
            fill(frame, with: kind)
            focus(frame)
        }
        if let pane {
            let detail = pane.isTestOutput ? "The output will close and any running command will stop."
                                           : "The shell and its scrollback will close."
            confirm("Replace \(frame.kind.title) with \(kind.title)?", detail: detail, action: "Replace", in: window) {
                if $0 { replace() }
            }
        } else {
            replace()
        }
    }

    @objc private func moveToNewSpace(_ item: NSMenuItem) {
        guard let frame = menuFrame(item), let source = selectedSpace else { return }
        moveToNewSpace(frame, from: source)
    }

    func dropFrameInNewSpace() -> Bool {
        guard let drag = frameDrag, let source = selectedSpace else { return false }
        restoreDragLayout(restoreFocus: false)
        moveToNewSpace(drag.frame, from: source)
        return true
    }

    private func moveToNewSpace(_ frame: PanelFrame, from source: TerminalSpace) {
        detach(frame, from: source)
        let space = TerminalSpace(frame)
        spaces.append(space)
        select(space)
        focus(frame)
    }

    private func menuFrame(_ item: NSMenuItem) -> PanelFrame? {
        guard let id = item.representedObject as? UUID else { return nil }
        return selectedSpace?.frames.first(where: { $0.id == id })
    }

    @objc private func performFrameAction(_ item: NSMenuItem) {
        guard let action = PanelFrameAction(rawValue: item.tag), let frame = menuFrame(item) else { return }
        perform(action, on: frame)
    }

    private func perform(_ action: PanelFrameAction, on frame: PanelFrame) {
        guard let space = selectedSpace, space.frames.contains(frame), view.window?.attachedSheet == nil else { return }
        canvas.finishFrameSlide()
        switch action {
        case .splitRight: focus(split(frame, direction: .right))
        case .splitDown: focus(split(frame, direction: .down))
        case .expand:
            withFrameSlide(in: space, moving: frame) { toggleExpansion(frame, in: space) }
        case .close:
            confirmClose([frame]) { [self] in
                guard selectedSpace === space, space.frames.contains(frame) else { return }
                withFrameSlide(in: space, moving: nil) {
                    if space.frames.count == 1 {
                        delete(space, closingFrame: true)
                    } else {
                        rememberClose(space, frame: frame)
                        dispose(frame)
                        detach(frame, from: space)
                        updatePresentedFrames()
                        refreshOverview()
                        onLayoutChange?()
                    }
                    focusPanel()
                }
            }
        }
    }

    func finishClickTransition() { canvas.finishClickTransition() }

    private var canAnimateFrameChange: Bool {
        visible && canvas.window?.isVisible == true && !canvas.isTransitioning && canvas.overview == nil &&
            PanelSpaceInput.current == .pointer && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func withFrameSlide(in source: TerminalSpace, moving frame: PanelFrame?, change: () -> Void) {
        guard canAnimateFrameChange, let window = canvas.window,
              frame != nil || spaces.count > 1 || source.frames.count > 1,
              let outgoing = slideLayout(source) else { change(); return }
        let order = spaces.map(\.id)
        let home = source.expansion.flatMap { origin in
            spaces.first { origin.frame == frame?.id && $0.id == origin.source }
        }
        let incoming = home.flatMap(slideLayout) ?? [:]
        changingFrames = true
        change()
        changingFrames = false
        guard let target = selectedSpace, let destination = slideLayout(target) else {
            updateSpaceStrip()
            return
        }
        let remaining = source !== target && spaces.contains(where: { $0 === source }) ? slideLayout(source) : nil
        let distance: CGFloat
        if source === target { distance = 0 }
        else {
            let next = (order.firstIndex(of: target.id) ?? order.count) > (order.firstIndex(of: source.id) ?? 0)
            distance = canvas.slideDistance(spaceCount: max(spaces.count, order.count)) * (next ? 1 : -1)
        }
        let slide = PanelFrameSlide(bounds: canvas.bounds, scale: window.backingScaleFactor, distance: distance,
                                    actor: frame?.id, returning: home != nil)
        canvas.slideFrames(slide) {
            updateSpaceStrip(duration: slide.duration)
            var live: [UUID: CALayer] = [:]
            if slide.closesInPlace {
                for frame in target.frames { live[frame.id] = frame.layer }
                target.root.showDividers(false)
                slide.restoreDividers = { target.root.showDividers(true) }
            }
            slide.play(outgoing: outgoing, remaining: remaining ?? [:], incoming: incoming, destination: destination, live: live)
        }
    }

    private func slideLayout(_ space: TerminalSpace) -> PanelFrameSlide.Layout? {
        let stage = space.root.superview == nil
        if stage {
            space.root.frame = canvas.bounds
            canvas.addSubview(space.root, positioned: .below, relativeTo: nil)
            prepareDeviceViews(in: space)
        }
        let release = stage ? space.last.header.holdFocusAppearance() : nil
        defer {
            release?()
            if stage { space.root.removeFromSuperview() }
        }
        space.root.layoutSubtreeIfNeeded()
        var layout = PanelFrameSlide.Layout()
        for frame in space.frames {
            let terminals: [NSView] = frame.terminalPane.map { [$0.terminal] } ?? []
            guard let image = PanelThumbnail.capture(frame, maxSize: frame.bounds.size, terminalViewports: terminals),
                  let pixels = (image.representations.first as? NSBitmapImageRep)?.cgImage else { return nil }
            layout[frame.id] = .init(rect: canvas.convert(frame.bounds, from: frame), pixels: pixels)
        }
        return layout
    }

    private func splitPosition(of frame: PanelFrame, in space: TerminalSpace, reusing empty: TerminalSpace? = nil) -> FrameExpansion? {
        guard let slot = frame.superview as? TerminalSlot, let split = slot.superview as? TerminalSplitView else { return nil }
        let first = slot === split.first
        let sibling = first ? split.second : split.first
        return FrameExpansion(frame: frame.id, source: space.id, sibling: sibling.frames.map(\.id),
                              direction: split.direction, fraction: split.firstFraction, wasFirst: first,
                              reusedEmptyFrame: empty?.last.id, reusedDirectory: empty?.last.startDirectory)
    }

    private func restoreSplit(_ frame: PanelFrame, at origin: FrameExpansion, in source: TerminalSpace) {
        let slot = source.root.enclosing(origin.sibling)
        guard let sibling = slot.content else { return }
        let split = TerminalSplitView(frame: slot.bounds, direction: origin.direction, firstFraction: origin.fraction)
        slot.display(split)
        split.first.display(origin.wasFirst ? frame : sibling)
        split.second.display(origin.wasFirst ? sibling : frame)
        split.adjustSubviews()
        source.last = frame
        source.thumbnail = nil
    }

    private func toggleExpansion(_ frame: PanelFrame, in space: TerminalSpace) {
        cancelFrameDrag()
        if let origin = space.expansion, origin.frame == frame.id,
           let source = spaces.first(where: { $0.id == origin.source && $0 !== space }) {
            if space.frames.count > 1 {
                detach(frame, from: space)
            } else if let empty = origin.reusedEmptyFrame {
                space.expansion = nil
                space.lastTerminal = nil
                space.last = makeFrame(id: empty, directory: origin.reusedDirectory)
                space.root.display(space.last)
                space.thumbnail = nil
            } else {
                space.root.display(nil)
                spaces.removeAll { $0 === space }
                spaceRecency.removeAll { $0 == space.id }
            }
            restoreSplit(frame, at: origin, in: source)
            select(source)
        } else {
            let empty = spaces.first { candidate in
                candidate !== space && candidate.root.content === candidate.last && candidate.last.kind == .empty &&
                    candidate.expansion == nil && !spaces.contains { $0.expansion?.source == candidate.id }
            }
            guard let origin = splitPosition(of: frame, in: space, reusing: empty) else { return }
            detach(frame, from: space)
            let destination = empty ?? TerminalSpace(frame)
            if empty == nil, let index = spaces.firstIndex(where: { $0 === space }) {
                spaces.insert(destination, at: index + 1)
            }
            destination.root.display(frame)
            destination.last = frame
            destination.expansion = origin
            destination.thumbnail = nil
            select(destination)
        }
        focus(frame)
    }

    private func detach(_ frame: PanelFrame, from space: TerminalSpace) {
        cancelFrameDrag()
        space.thumbnail = nil
        if space.expansion?.frame == frame.id { space.expansion = nil }
        if space.frames.count == 1 {
            let empty = makeFrame()
            space.root.display(empty)
            space.last = empty
        } else {
            (frame.superview as? TerminalSlot)?.removePane()
            if space.last === frame, let next = space.frames.first { space.last = next }
        }
        if space.lastTerminal == frame.id { space.lastTerminal = nil }
    }

    @objc private func moveToSpace(_ item: NSMenuItem) {
        guard let destination = item.representedObject as? FrameDestination, let source = selectedSpace,
              let frame = source.frames.first(where: { $0.id == destination.frameID }),
              let space = spaces.first(where: { $0.id == destination.spaceID }), source !== space else { return }
        let target = space.last
        detach(frame, from: source)
        insert(frame, beside: target, edge: target.kind == .empty ? .center : .right)
        space.last = frame
        refreshOverview()
        updatePresentedFrames()
        focusPanel()
        onLayoutChange?()
    }

    // The slots keep the original split and its proportions as the saved layout.
    // Only the sibling's live view moves into the freed area during system tracking.
    private struct FrameDrag {
        let frame: PanelFrame
        var destination: TerminalSpace
        var clearEmphasis: (() -> Void)?
        let window: NSWindow
        let parent: TerminalSlot
        let sibling: TerminalSlot?
        let temporary: NSView
        let hadPanelFocus: Bool
        let responder: NSResponder?
        let fieldSelection: NSRange?
    }

    func beginFrameDrag(_ source: PanelFrameView, pointer: @escaping @MainActor () -> NSPoint = { NSEvent.mouseLocation }) -> Bool {
        guard frameDrag == nil, !closed, visible, let space = selectedSpace, let frame = source as? PanelFrame,
              space.frames.contains(frame), let slot = frame.superview as? TerminalSlot,
              let window = view.window, frame.window === window else { return false }
        let parent: TerminalSlot
        let sibling: TerminalSlot?
        let temporary: NSView
        if let split = slot.superview as? TerminalSplitView, let holder = split.superview as? TerminalSlot {
            let other = slot === split.first ? split.second : split.first
            guard let liveSibling = other.content else { return false }
            parent = holder
            sibling = other
            temporary = liveSibling
        } else {
            guard slot === space.root else { return false }
            parent = slot
            sibling = nil
            let vacancy = PanelFrameView(id: UUID())
            vacancy.panel = self
            vacancy.prepareAsVacantDropTarget()
            temporary = vacancy
        }
        let editor = window.firstResponder as? NSTextView
        let field = editor?.isFieldEditor == true ? editor?.delegate as? NSView : nil
        frameDrag = FrameDrag(frame: frame, destination: space, window: window, parent: parent, sibling: sibling, temporary: temporary,
                              hadPanelFocus: self.frame(containing: window.firstResponder) != nil,
                              responder: field ?? window.firstResponder, fieldSelection: field == nil ? nil : editor?.selectedRange())
        parent.temporarilyPresent(temporary)
        parent.layoutSubtreeIfNeeded()
        spaceStrip.trackFrameDrag(pointer: pointer)
        return true
    }

    func isDragging(_ frame: PanelFrameView, in window: NSWindow) -> Bool {
        frameDrag?.frame === frame && frameDrag?.window === window && view.window === window && visible && !closed
    }

    func cancelFrameDrag() { restoreDragLayout(restoreFocus: true) }

    private func restoreDragLayout(restoreFocus: Bool) {
        guard let drag = frameDrag else { return }
        spaceStrip.endFrameDrag()
        canvas.cancelSwipe()
        frameDrag = nil
        drag.clearEmphasis?()
        drag.temporary.removeFromSuperview()
        drag.sibling?.presentContent()
        drag.parent.presentContent()
        if restoreFocus, drag.destination !== selectedSpace {
            content.display(selectedSpace?.root)
            updateSpaceStrip()
            updatePresentedFrames()
        }
        drag.parent.layoutSubtreeIfNeeded()
        guard restoreFocus, let responder = drag.responder, view.window === drag.window else { return }
        if let view = responder as? NSView, view.window !== drag.window { return }
        if drag.window.makeFirstResponder(responder), let range = drag.fieldSelection,
           let editor = drag.window.firstResponder as? NSTextView, editor.isFieldEditor,
           NSMaxRange(range) <= editor.textStorage?.length ?? 0 { editor.setSelectedRange(range) }
    }

    func moveFrame(_ id: UUID, from source: TerminalPanel, beside targetID: UUID, edge: PanelDropEdge) -> Bool {
        guard !closed, self === source, let drag = frameDrag, drag.frame.id == id,
              let sourceSpace = selectedSpace else { return false }
        let frame = drag.frame, space = drag.destination
        if space === sourceSpace, drag.sibling == nil, (drag.temporary as? PanelFrameView)?.id == targetID {
            restoreDragLayout(restoreFocus: false)
            focus(frame)
            return true
        }
        guard let target = space.frames.first(where: { $0.id == targetID }), frame !== target,
              edge != .center || target.kind == .empty else { return false }
        restoreDragLayout(restoreFocus: false)
        detach(frame, from: sourceSpace)
        insert(frame, beside: target, edge: edge)
        rememberSelection(space)
        focus(frame)
        refreshOverview()
        updatePresentedFrames()
        onLayoutChange?()
        return true
    }

    private struct FrameDestination {
        let frameID: UUID
        let spaceID: UUID
    }
}

@MainActor
private final class PanelFrame: PanelFrameView {
    var startDirectory: URL?
    var terminalPane: TerminalPane? { body as? TerminalPane }
    var leanView: LeanInfoviewView? { body as? LeanInfoviewView }
    var deviceView: PlaydatePreviewView? { body as? PlaydatePreviewView }
    func snapshot(_ contents: TerminalSnapshotContents) -> TerminalLayoutState {
        if let terminalPane, contents != .layout || terminalPane.restartsRunningCommand {
            return .pane(terminalPane.snapshot(includingHistory: contents == .session || contents == .leavingFolder,
                                               includingCommand: contents == .session))
        }
        return .frame(id: id, content: kind, directory: startDirectory)
    }
}

private struct SpacePreviewRevision: Equatable {
    enum Content: Equatable {
        case terminal(UUID, String, Int, CGFloat, Double)
        case preview(UUID, UInt64, Bool)
        case lean(UUID, Int)
        case empty(UUID)
    }
    let size: NSSize
    let appearance: NSAppearance.Name
    let contents: [Content]
}

@MainActor
private final class TerminalSpace {
    var thumbnail: PanelSpacePreview?
    var thumbnailRevision: SpacePreviewRevision?
    let id: UUID
    let root = TerminalSlot()
    var last: PanelFrame
    var lastTerminal: UUID?
    var expansion: FrameExpansion?
    var frames: [PanelFrame] { root.frames }

    var diagram: PanelSpaceStrip.Space {
        var rects: [UUID: CGRect] = [:]
        root.mapFrames(in: CGRect(x: 0, y: 0, width: 1, height: 1), into: &rects)
        return .init(id: id, focus: last.id, frames: rects)
    }

    var leanFrame: PanelFrame? { frames.first { $0.kind == .leanInfoview } }

    var testFrame: PanelFrame? {
        last.kind == .tests ? last : frames.first { $0.kind == .tests }
    }

    var interactiveTerminal: PanelFrame? {
        if last.terminalPane?.isTestOutput == false { return last }
        if let saved = frames.first(where: { $0.id == lastTerminal && $0.terminalPane?.isTestOutput == false }) { return saved }
        return frames.first(where: { $0.terminalPane?.isTestOutput == false })
    }

    init(_ frame: PanelFrame) {
        id = UUID()
        last = frame
        root.display(frame)
    }

    init(id: UUID, layout: NSView, selected: UUID) {
        self.id = id
        root.display(layout)
        let frames = root.frames
        // Every decoded leaf creates a frame, including an empty leaf.
        last = frames.first(where: { $0.id == selected }) ?? frames[0]
    }
}

@MainActor
private final class TerminalSlot: NSView {
    private(set) var content: NSView?
    var split: TerminalSplitView? { content as? TerminalSplitView }
    var showsTopBorder = true {
        didSet {
            if showsTopBorder != oldValue, let content { updateTopBorder(of: content) }
        }
    }

    func display(_ view: NSView?) {
        guard content !== view else { return }
        content?.removeFromSuperview()
        content = view
        presentContent()
    }

    func presentContent() {
        if let content { mount(content) }
    }

    func temporarilyPresent(_ view: NSView) {
        content?.removeFromSuperview()
        mount(view)
    }

    private func mount(_ view: NSView) {
        updateTopBorder(of: view)
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    private func updateTopBorder(of view: NSView) {
        (view as? PanelFrameView)?.setShowsTopBorder(showsTopBorder)
        (view as? TerminalSplitView)?.setShowsTopBorder(showsTopBorder)
    }

    var frames: [PanelFrame] {
        if let frame = content as? PanelFrame { return [frame] }
        if let split = content as? TerminalSplitView { return split.first.frames + split.second.frames }
        return []
    }

    func snapshot(_ contents: TerminalSnapshotContents) -> TerminalLayoutState? {
        if let frame = content as? PanelFrame { return frame.snapshot(contents) }
        return split?.snapshot(contents)
    }

    func previewLayout(for leaf: (PanelFrame) -> PanelSpacePreview.Layout) -> PanelSpacePreview.Layout? {
        if let frame = content as? PanelFrame { return leaf(frame) }
        return split?.previewLayout(for: leaf)
    }

    func mapFrames(in rect: CGRect, into frames: inout [UUID: CGRect]) {
        if let frame = content as? PanelFrame {
            frames[frame.id] = rect
        } else if let split {
            let edge: CGRectEdge = split.isVertical ? .minXEdge : (split.isFlipped ? .maxYEdge : .minYEdge)
            let length = split.isVertical ? rect.width : rect.height
            let (a, b) = rect.divided(atDistance: length * split.firstFraction, from: edge)
            split.first.mapFrames(in: a, into: &frames)
            split.second.mapFrames(in: b, into: &frames)
        }
    }

    // Find the surviving sibling subtree even if the owner has rearranged the source.
    func enclosing(_ ids: [UUID]) -> TerminalSlot {
        let surviving = Set(frames.map(\.id)).intersection(ids)
        guard !surviving.isEmpty else { return self }
        var slot = self
        while let split = slot.split {
            let left = surviving.intersection(split.first.frames.map(\.id))
            if !left.isEmpty && left != surviving { break }
            slot = left.isEmpty ? split.second : split.first
        }
        return slot
    }

    func removePane() {
        display(nil)
        guard let split = superview as? TerminalSplitView, let parent = split.superview as? TerminalSlot else { return }
        let sibling = self === split.first ? split.second : split.first
        let remaining = sibling.content
        sibling.display(nil)
        parent.display(remaining)
    }

    func showDividers(_ visible: Bool) {
        guard let split else { return }
        split.drawsDivider = visible
        split.needsDisplay = true
        split.first.showDividers(visible)
        split.second.showDividers(visible)
    }
}

@MainActor
private final class TerminalSplitView: NSSplitView, NSSplitViewDelegate {
    let first = TerminalSlot()
    let second = TerminalSlot()
    let direction: TerminalSplitDirection
    private(set) var firstFraction: CGFloat
    private var minimumLength: CGFloat { isVertical ? 72 : 32 }
    private enum FixedSide {
        case first(CGFloat), second(CGFloat)
    }
    private var fixedSide: FixedSide?
    private var dragRange: ClosedRange<CGFloat>?

    init(frame: NSRect, direction: TerminalSplitDirection, firstFraction: CGFloat = 0.5) {
        self.direction = direction
        self.firstFraction = firstFraction.isFinite ? min(1, max(0, firstFraction)) : 0.5
        super.init(frame: frame)
        identifier = .init("Edit.Terminal.Split")
        isVertical = direction == .right
        dividerStyle = .thin
        delegate = self
        addArrangedSubview(first)
        addArrangedSubview(second)
    }

    required init?(coder: NSCoder) { nil }

    override var dividerThickness: CGFloat { PanelFrameBorder.width }

    func setShowsTopBorder(_ visible: Bool) {
        first.showsTopBorder = visible && (isVertical || isFlipped)
        second.showsTopBorder = visible && (isVertical || !isFlipped)
    }

    var drawsDivider = true
    override func drawDivider(in rect: NSRect) {
        guard drawsDivider else { return }
        PanelFrameBorder.restingDividerColor.setFill()
        rect.fill()
    }

    private var availableLength: CGFloat {
        max(0, (isVertical ? bounds.width : bounds.height) - dividerThickness)
    }

    func snapshot(_ contents: TerminalSnapshotContents) -> TerminalLayoutState? {
        guard let first = first.snapshot(contents),
              let second = second.snapshot(contents) else { return nil }
        return .split(direction: direction, firstFraction: firstFraction, first: first, second: second)
    }

    func previewLayout(for leaf: (PanelFrame) -> PanelSpacePreview.Layout) -> PanelSpacePreview.Layout? {
        guard let a = first.previewLayout(for: leaf), let b = second.previewLayout(for: leaf) else { return nil }
        if direction == .down && !isFlipped {
            return .split(direction: .down, firstFraction: 1 - firstFraction, first: b, second: a)
        }
        return .split(direction: direction, firstFraction: firstFraction, first: a, second: b)
    }

    override func mouseDown(with event: NSEvent) {
        withLocalResize { super.mouseDown(with: event) }
    }

    override func setPosition(_ position: CGFloat, ofDividerAt dividerIndex: Int) {
        withLocalResize {
            let target = dragRange.map { min(max(position, $0.lowerBound), $0.upperBound) } ?? position
            super.setPosition(target, ofDividerAt: dividerIndex)
        }
    }

    private func length(of view: NSView) -> CGFloat {
        isVertical ? view.frame.width : view.frame.height
    }

    private func withLocalResize(_ move: () -> Void) {
        guard dragRange == nil, arrangedSubviews.count == 2, availableLength > 0 else {
            move()
            return
        }
        let original = length(of: first)
        var pinned: [TerminalSplitView] = []
        let before = shrinkableLength(of: first, fromStart: false, pinned: &pinned)
        let after = shrinkableLength(of: second, fromStart: true, pinned: &pinned)
        dragRange = (original - before)...(original + after)
        move()
        layoutSubtreeIfNeeded()
        let moved = original != length(of: first)
        for split in pinned + [self] {
            if moved && split.availableLength > 0 {
                split.firstFraction = split.length(of: split.first) / split.availableLength
            }
            split.fixedSide = nil
        }
        dragRange = nil
        if moved, let frame = first.frames.first, let panel = frame.panel {
            panel.invalidateThumbnail(containing: frame)
            panel.updateSpaceStrip()
            panel.onLayoutChange?()
        }
    }

    // Follow the moving edge down the tree. A parallel divider keeps its far side at
    // its original size. At a perpendicular divider both branches meet the moving edge.
    private func shrinkableLength(of slot: TerminalSlot, fromStart: Bool, pinned: inout [TerminalSplitView]) -> CGFloat {
        guard let child = slot.split else { return max(0, length(of: slot) - minimumLength) }
        if child.isVertical == isVertical {
            child.fixedSide = fromStart ? .second(length(of: child.second)) : .first(length(of: child.first))
            pinned.append(child)
            return shrinkableLength(of: fromStart ? child.first : child.second, fromStart: fromStart, pinned: &pinned)
        }
        let first = shrinkableLength(of: child.first, fromStart: fromStart, pinned: &pinned)
        let second = shrinkableLength(of: child.second, fromStart: fromStart, pinned: &pinned)
        return min(first, second)
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard arrangedSubviews.count == 2 else { return }
        let available = availableLength
        let first: CGFloat
        switch fixedSide {
        case .first(let length): first = min(length, available)
        case .second(let length): first = available - min(length, available)
        case nil:
            let minimum = min(minimumLength, available / 2)
            first = min(max((available * firstFraction).rounded(), minimum), available - minimum)
        }
        let remaining = available - first
        if isVertical {
            let gap = min(bounds.width, dividerThickness)
            arrangedSubviews[0].frame = NSRect(x: 0, y: 0, width: first, height: bounds.height)
            arrangedSubviews[1].frame = NSRect(x: first + gap, y: 0, width: remaining, height: bounds.height)
        } else {
            let gap = min(bounds.height, dividerThickness)
            arrangedSubviews[0].frame = NSRect(x: 0, y: 0, width: bounds.width, height: first)
            arrangedSubviews[1].frame = NSRect(x: 0, y: first + gap, width: bounds.width, height: remaining)
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, dragRange?.lowerBound ?? min(minimumLength, availableLength / 2))
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, dragRange?.upperBound ?? (availableLength - min(minimumLength, availableLength / 2)))
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                   forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        drawnRect.insetBy(dx: isVertical ? -4 : 0, dy: isVertical ? 0 : -4)
    }
}

@MainActor
extension LocalProcessTerminalView {
    func startTerminalProcess(executable: String, args: [String] = [], environment: [String],
                              execName: String? = nil, currentDirectory: String) {
        let launcher = Bundle.main.bundleURL.appending(path: "Contents/MacOS/EditTerminalLauncher")
        startProcess(executable: launcher.path, args: [executable, execName ?? executable] + args,
                     environment: environment, currentDirectory: currentDirectory)
    }
}

@MainActor
final class TerminalScrollView: NSScrollView {
    static func routeWheel(_ event: NSEvent, in window: NSWindow, at location: NSPoint) -> Bool {
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)
        guard dx > dy || (dx == 0 && dy == 0), let content = window.contentView else { return false }
        let point = content.superview?.convert(location, from: nil) ?? location
        var hit = content.hitTest(point)
        while let view = hit {
            if let scrollView = view as? TerminalScrollView, scrollView.hasHorizontalScroller {
                // SwiftTerm handles vertical wheel events inside its own viewport.
                scrollView.scrollWheel(with: event)
                return true
            }
            hit = view.superview
        }
        return false
    }

    func layoutViewport(_ viewport: NSRect, minimumColumns: Int?) {
        if frame != viewport { frame = viewport }
        guard viewport.width > 0, viewport.height > 0, let terminal = documentView as? TerminalView else { return }

        let viewportWidth = contentSize.width
        let gridWidth: CGFloat
        if let minimumColumns, let currentColumns = terminal.terminalInputStateSnapshot()?.dimensions.cols, currentColumns > 0 {
            // SwiftTerm's overlay scroller reserves no width. Its optimal frame is the point width of its grid.
            let columnWidth = terminal.getOptimalFrameSize().width / CGFloat(currentColumns)
            let scale = window?.backingScaleFactor ?? 1
            gridWidth = ceil(CGFloat(minimumColumns) * columnWidth * scale) / scale
        } else {
            gridWidth = 0
        }

        let shouldScroll = gridWidth > viewportWidth
        if hasHorizontalScroller != shouldScroll { hasHorizontalScroller = shouldScroll }
        let size = NSSize(width: max(viewportWidth, gridWidth), height: contentSize.height)
        if terminal.frame.size != size {
            let offset = contentView.bounds.minX
            terminal.setFrameSize(size)
            scrollHorizontally(to: offset)
        }
    }

    func scrollHorizontally(to offset: CGFloat) {
        let clip = contentView
        let end = max(0, (documentView?.frame.width ?? 0) - clip.bounds.width)
        clip.scroll(to: NSPoint(x: offset.isFinite ? min(end, max(0, offset)) : 0, y: 0))
        reflectScrolledClipView(clip)
    }
}

@MainActor
final class TerminalPane: NSView, LocalProcessTerminalViewDelegate {
    private static let defaultFontSize: CGFloat = 12
    private static let maximumSavedScrollbackRows = 2_000
    private static let defaultFixedColumns = 240
    private static let maximumFixedColumns = 1_024
    let id: UUID
    fileprivate let terminal: TerminalSessionView
    var onClose: ((TerminalPane) -> Void)?
    var onSplit: ((TerminalPane, TerminalSplitDirection) -> Void)?
    var onTitleChange: (() -> Void)?
    var onShellStateChange: (() -> Void)?
    var onCommandPinChange: (() -> Void)?
    var onRunStateChange: (() -> Void)?
    var onRerun: ((TerminalPane, RunTarget) -> Void)?
    private(set) var workingDirectory: URL {
        didSet { if workingDirectory != oldValue { onTitleChange?() } }
    }
    var shellName: String? { terminal.shellName }
    private var foregroundCommand: String? {
        didSet { if foregroundCommand != oldValue { onTitleChange?() } }
    }
    var title: String {
        if isTestOutput { return PanelFrameKind.tests.title }
        if let foregroundCommand { return foregroundCommand }
        let folder = workingDirectory.lastPathComponent
        return folder.isEmpty ? workingDirectory.path : folder
    }
    var wrapsLines: Bool { fixedColumns == nil }
    let isTestOutput: Bool
    private var lastRun: RunTarget?
    fileprivate var rerunsMain: Bool { lastRun?.declaration.isMain == true }
    var isRunningCommand: Bool { terminal.runLifetime != nil }
    var canRerun: Bool { !closed && !isRunningCommand && lastRun != nil }

    private let shell: String?
    private let scrollView = TerminalScrollView()
    private let project: URL?
    private let directoryNotice = TerminalDirectoryNotice(frame: .zero)
    private var directoryWarningDismissed: Bool
    private(set) var restartsRunningCommand: Bool
    private var pendingCommand: TerminalSavedCommand?
    private lazy var restartButton: NSButton = {
        let button = NSButton(title: "Restart", target: self, action: #selector(restartShell(_:)))
        button.identifier = .init("Edit.Terminal.RestartShell")
        button.setAccessibilityLabel("Restart Shell")
        button.controlSize = .small
        button.sizeToFit()
        return button
    }()
    private var fixedColumns: Int?
    private var pendingHorizontalOffset: CGFloat?
    private var closed = false
    private var pendingTranscript: TerminalTranscript?
    private var pendingScrollbackOffset: Int?
    init(id: UUID, directory: URL, shell: String?, restoredState: TerminalPaneState?, project: URL? = nil, isTestOutput: Bool = false,
         liveTerminal: TerminalSessionView? = nil) {
        self.id = id
        terminal = liveTerminal ?? TerminalSessionView(frame: .zero)
        workingDirectory = directory
        foregroundCommand = restoredState?.foregroundCommand
        self.shell = shell
        self.project = project?.resolvingSymlinksInPath()
        directoryWarningDismissed = restoredState?.directoryWarningDismissed == true
        restartsRunningCommand = restoredState?.restartsRunningCommand == true
        pendingCommand = liveTerminal == nil && restartsRunningCommand ? restoredState?.commandToResume : nil
        self.isTestOutput = restoredState?.isTestOutput ?? isTestOutput
        if let restoredState, !restoredState.wrapsLines {
            fixedColumns = min(Self.maximumFixedColumns, max(1, restoredState.fixedColumns ?? Self.defaultFixedColumns))
            pendingHorizontalOffset = restoredState.horizontalOffset
        }
        if liveTerminal == nil {
            pendingTranscript = restoredState.map {
                TerminalTranscript(text: $0.transcript, styles: $0.transcriptStyles ?? [])
            }
            pendingScrollbackOffset = restoredState?.scrollbackOffset
        } else if let data = terminal.lastRunTarget {
            lastRun = try? JSONDecoder().decode(RunTarget.self, from: data)
        }
        super.init(frame: .zero)
        identifier = .init("Edit.Terminal.Pane")
        clipsToBounds = true
        terminal.attachPane(delegate: self) { [weak self] in
            guard let self else { return }
            closed = true
            scrollView.documentView = nil
        }
        terminal.makeContextMenu = { [weak self] in self?.makeContextMenu() }
        terminal.onShellEnvironment = { [weak self] shell, values in
            self?.startShell(shell, environment: values)
        }
        terminal.onShellActivity = { [weak self] in
            self?.updateDirectoryNotice()
            self?.onCommandPinChange?()
        }
        if liveTerminal == nil, restoredState?.isShellFrozen == true { terminal.freezeShell() }
        if liveTerminal == nil {
            terminal.scrollerStyle = .overlay
            let pointSize = restoredState?.pointSize ?? Self.defaultFontSize
            setFontSize(pointSize.isFinite ? min(72, max(6, pointSize)) : Self.defaultFontSize)
        }
        scrollView.drawsBackground = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = terminal
        addSubview(scrollView)
        addSubview(restartButton)
        directoryNotice.go.target = self
        directoryNotice.go.action = #selector(goToProject(_:))
        directoryNotice.close.target = self
        directoryNotice.close.action = #selector(dismissDirectoryNotice(_:))
        directoryNotice.isHidden = true
        addSubview(directoryNotice)
        updateDirectoryNotice()
        layoutTerminal()
    }

    required init?(coder: NSCoder) { nil }

    fileprivate func fileLink(at point: NSPoint?, request: TerminalLinkRequest?) -> FileReference? {
        let token = point.flatMap { point -> String? in
            let index = terminal.characterIndex(for: point)
            guard index >= 0, let screen = terminal.terminalContentSnapshot(region: .viewport),
                  screen.dimensions.cols > 0 else { return nil }
            return TerminalFileLink.token(in: screen, row: index / screen.dimensions.cols,
                                          column: index % screen.dimensions.cols)
        }
        guard let request else { return token.flatMap { TerminalFileLink.reference(for: $0) } }
        let path = request.link.trimmingCharacters(in: .whitespaces)
        if !request.isExplicit, let token, let link = TerminalFileLink.reference(for: token), link.hasPosition,
           token.hasSuffix(path) || path.hasPrefix(token + ":") || link.pathWithoutPosition.hasSuffix(path) {
            // SwiftTerm can match only a suffix of the printed path or include diagnostic text after it.
            return link
        }
        return TerminalFileLink.reference(for: request.isExplicit ? request.link : path, isExplicit: request.isExplicit)
    }

    override func mouseDown(with event: NSEvent) {
        focus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        layoutTerminal()
        restoreScrollPositionIfReady()
        startShellIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layoutTerminal()
        restoreScrollPositionIfReady()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutTerminal()
    }

    private func layoutTerminal() {
        let horizontalInset = min(8, floor(bounds.width / 2))
        let font = terminal.font
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let verticalInset = min(5, max(0, floor((bounds.height - lineHeight) / 2)))
        var viewport = bounds.insetBy(dx: horizontalInset, dy: verticalInset)
        if !directoryNotice.isHidden {
            let height = min(bounds.height, TerminalDirectoryNotice.height)
            directoryNotice.frame = NSRect(x: 0, y: bounds.maxY - height, width: bounds.width, height: height)
            viewport.size.height = max(0, viewport.height - height)
        }
        restartButton.isHidden = !terminal.isShellFrozen
        restartButton.isEnabled = !terminal.isStoppingShell && shell != nil
        if terminal.isShellFrozen {
            let buttonSize = restartButton.intrinsicContentSize
            let width = min(viewport.width, buttonSize.width)
            restartButton.frame = NSRect(x: viewport.maxX - width, y: viewport.minY,
                                         width: width, height: buttonSize.height)
            let footerHeight = min(buttonSize.height + 4, viewport.height)
            viewport.origin.y += footerHeight
            viewport.size.height -= footerHeight
        }
        scrollView.layoutViewport(viewport, minimumColumns: fixedColumns)
    }

    func toggleContentWidth(forNewOutput: Bool = false) {
        if fixedColumns != nil {
            fixedColumns = nil
        } else {
            guard let content = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 128)) else { return }
            var length = 0
            var longest = 0
            for row in content.rows {
                if !row.isWrapped { length = 0 }
                if let end = row.cells.lastIndex(where: { !$0.isBlank }) {
                    length += end + max(1, row.cells[end].width)
                }
                longest = max(longest, length)
            }
            let columns = min(Self.maximumFixedColumns, max(forNewOutput ? Self.defaultFixedColumns : 0, longest))
            guard forNewOutput || columns > content.dimensions.cols else { return }
            fixedColumns = min(Self.maximumFixedColumns, max(content.dimensions.cols, columns))
        }
        layoutTerminal()
        scrollView.scrollHorizontally(to: 0)
    }

    var previewLines: [String] {
        if let pendingTranscript { return PanelSpacePreview.recentLines(in: pendingTranscript.text) }
        guard let rows = terminal.terminalInputStateSnapshot()?.dimensions.rows else { return [] }
        return terminal.visibleRowsText(0..<rows).lazy.filter { !$0.isEmpty }.suffix(4).map { String($0.prefix(60)) }
    }

    func snapshot(includingHistory: Bool = true, includingCommand: Bool = true) -> TerminalPaneState {
        let history = includingHistory
            ? pendingTranscript.map { (transcript: $0, scrollbackOffset: 0) } ?? currentHistory()
            : (transcript: TerminalTranscript(text: ""), scrollbackOffset: 0)
        return TerminalPaneState(id: id, workingDirectory: workingDirectory, foregroundCommand: foregroundCommand,
                                 pointSize: terminal.font.pointSize,
                                 wrapsLines: wrapsLines,
                                 transcript: history.transcript.text,
                                 transcriptStyles: history.transcript.styles.isEmpty ? nil : history.transcript.styles,
                                 scrollbackOffset: pendingScrollbackOffset ?? history.scrollbackOffset,
                                 fixedColumns: fixedColumns,
                                 horizontalOffset: fixedColumns.map { _ in
                                     pendingHorizontalOffset ?? scrollView.contentView.bounds.minX
                                 }, isTestOutput: isTestOutput ? true : nil,
                                 isShellFrozen: terminal.isShellFrozen || terminal.isStoppingShell ? true : nil,
                                 restartsRunningCommand: restartsRunningCommand ? true : nil,
                                 commandToResume: includingCommand ? resumableCommand : nil,
                                 directoryWarningDismissed: directoryWarningDismissed ? true : nil)
    }

    private var resumableCommand: TerminalSavedCommand? {
        guard restartsRunningCommand, !isTestOutput, !terminal.isShellFrozen, !terminal.isStoppingShell else { return nil }
        if let pendingCommand { return pendingCommand }
        if let replay = terminal.pendingReplay, let shell {
            return TerminalSavedCommand(line: replay.line, directory: replay.directory, shell: shell)
        }
        guard terminal.process.running, let line = terminal.runningCommand, !line.isEmpty,
              let directory = terminal.commandDirectory, let shell else { return nil }
        return TerminalSavedCommand(line: line, directory: directory, shell: shell)
    }

    func toggleCommandRestoration() {
        guard !isTestOutput, restartsRunningCommand || terminal.shellIntegrationActive else { return }
        restartsRunningCommand.toggle()
        if !restartsRunningCommand { pendingCommand = nil }
        onCommandPinChange?()
        onShellStateChange?()
    }

    private var supportsShellIntegration: Bool {
        shell.map { ["zsh", "bash", "fish"].contains(URL(fileURLWithPath: $0).lastPathComponent) } == true
    }

    private func updateDirectoryNotice() {
        var visible = false
        if !isTestOutput, !terminal.isShellFrozen, !terminal.isStoppingShell, !terminal.hasRemoteDirectory,
           let directory = terminal.promptDirectory {
            workingDirectory = directory
            if let project {
                if WorktreeFileOperations.contains(directory.resolvingSymlinksInPath(), in: project) {
                    directoryWarningDismissed = false
                } else {
                    visible = !directoryWarningDismissed && foregroundCommand == nil
                    directoryNotice.toolTip = directory.path
                    directoryNotice.go.toolTip = "Go to " + project.path
                }
            }
        }
        if directoryNotice.isHidden == visible {
            directoryNotice.isHidden = !visible
            needsLayout = true
        }
    }

    @objc private func dismissDirectoryNotice(_ sender: NSButton) {
        directoryWarningDismissed = true
        updateDirectoryNotice()
    }

    @objc private func goToProject(_ sender: NSButton) {
        guard !directoryNotice.isHidden, terminal.promptDirectory != nil, !terminal.hasRemoteDirectory,
              let info = TerminalForegroundProcess.inspect(shellPID: terminal.process.shellPid, shellName: shellName),
              info.command == nil else { return }
        // A line-editor binding changes directory while keeping any unfinished input.
        terminal.send(txt: "\u{18}\u{1D}")
        focus()
    }

    private func currentHistory() -> (transcript: TerminalTranscript, scrollbackOffset: Int) {
        guard let normal = terminal.terminalContentSnapshot(
            region: .history(maximumScrollbackRows: Self.maximumSavedScrollbackRows), buffer: .normal
        ) else { return (TerminalTranscript(text: ""), 0) }
        var snapshots = [normal]
        var scrollbackOffset = 0
        if normal.inputState.isAlternateBuffer,
           let screen = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0), buffer: .alt) {
            snapshots.append(screen)
        } else {
            let viewport = terminal.terminalContentSnapshot(region: .viewport, buffer: .normal)
            let viewedRow = max(normal.capturedRange.lowerBound, viewport?.capturedRange.lowerBound ?? normal.liveTopRow)
            scrollbackOffset = max(0, normal.liveTopRow - viewedRow)
        }
        let promptRow = terminal.process.running && !terminal.isShellFrozen && !terminal.isStoppingShell
            ? terminal.trailingPromptRow(in: normal, atShellPrompt: foregroundCommand == nil) : nil
        let transcript = TerminalTranscript(snapshots: snapshots, omittingNormalRowsFrom: promptRow,
                                            useBrightColors: terminal.useBrightColors,
                                            collapseBrightColorsToBase: terminal.collapseBrightColorsToBase)
        return (transcript, scrollbackOffset)
    }

    private func restoreTranscript() {
        guard let pendingTranscript else { return }
        self.pendingTranscript = nil
        let transcript = pendingTranscript.replayText
        if !transcript.isEmpty {
            // A narrower restored pane can reflow the saved text into more physical rows.
            terminal.changeScrollback(Self.maximumSavedScrollbackRows)
            terminal.feed(text: "\u{1B}[?7h" + transcript + "\r\n")
        }
        if terminal.isShellFrozen { terminal.feed(text: "\u{1B}[?25l") }
    }

    private func restoreScrollPositionIfReady() {
        guard window != nil, !bounds.isEmpty, !terminal.bounds.isEmpty else { return }
        restoreTranscript()
        if let pendingScrollbackOffset {
            self.pendingScrollbackOffset = nil
            terminal.scrollTo(row: Int.max, notifyAccessibility: false)
            terminal.scrollUp(lines: min(Self.maximumSavedScrollbackRows, max(0, pendingScrollbackOffset)))
        }
        if let pendingHorizontalOffset {
            self.pendingHorizontalOffset = nil
            scrollView.scrollHorizontally(to: pendingHorizontalOffset)
        }
    }

    func focus() {
        window?.makeFirstResponder(terminal)
    }

    func updateForegroundProcess(_ result: TerminalForegroundProcess) {
        guard !closed else { return }
        if let directory = result.workingDirectory { workingDirectory = directory }
        if foregroundCommand != result.command {
            foregroundCommand = result.command
            updateDirectoryNotice()
        }
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu(title: "Terminal")
        menu.autoenablesItems = false
        let copy = NSMenuItem(title: "Copy", action: #selector(TerminalSessionView.copy(_:)), keyEquivalent: "c")
        copy.target = terminal
        copy.isEnabled = terminal.selectionActive
        let paste = NSMenuItem(title: "Paste", action: #selector(TerminalSessionView.paste(_:)), keyEquivalent: "v")
        paste.target = terminal
        paste.isEnabled = !terminal.isShellFrozen && !terminal.isStoppingShell && terminal.process.running &&
            NSPasteboard.general.availableType(from: [.string]) != nil
        let splitRight = NSMenuItem(title: "Split Frame Right", action: #selector(splitFromMenu(_:)), keyEquivalent: "")
        splitRight.target = self
        splitRight.representedObject = TerminalSplitDirection.right
        let splitDown = NSMenuItem(title: "Split Frame Down", action: #selector(splitFromMenu(_:)), keyEquivalent: "")
        splitDown.target = self
        splitDown.representedObject = TerminalSplitDirection.down
        let wrap = NSMenuItem(title: "Wrap Lines", action: #selector(toggleWrapFromMenu(_:)), keyEquivalent: "")
        wrap.target = self
        wrap.state = wrapsLines ? .on : .off
        let clear = NSMenuItem(title: "Clear Terminal", action: #selector(clearFromMenu(_:)), keyEquivalent: "k")
        clear.target = self
        clear.isEnabled = !terminal.isShellFrozen && !terminal.isStoppingShell
        let kill = NSMenuItem(title: "Kill Terminal", action: #selector(killFromMenu(_:)), keyEquivalent: "")
        kill.target = self
        kill.isEnabled = !terminal.isShellFrozen && !terminal.isStoppingShell
        let split = PanelFrameAction.splitRow(right: splitRight, down: splitDown)
        for item in [copy, paste, .separator(), split, .separator(), wrap, clear, .separator(), kill] {
            menu.addItem(item)
        }
        return menu
    }

    @objc private func splitFromMenu(_ sender: NSMenuItem) {
        guard let direction = sender.representedObject as? TerminalSplitDirection else { return }
        onSplit?(self, direction)
    }

    @objc private func toggleWrapFromMenu(_ sender: NSMenuItem) {
        toggleContentWidth(forNewOutput: true)
    }

    @objc private func clearFromMenu(_ sender: NSMenuItem) {
        clear()
    }

    @objc private func killFromMenu(_ sender: NSMenuItem) {
        if isTestOutput {
            terminal.process.killEscalationDelay = 0
            onClose?(self)
        } else {
            stopShell()
        }
    }

    func clear() {
        guard !terminal.isShellFrozen, !terminal.isStoppingShell else { return }
        pendingTranscript = nil
        pendingScrollbackOffset = nil
        pendingHorizontalOffset = nil
        terminal.selectNone()
        let cursor = terminal.terminalContentSnapshot(region: .rows(0..<0))
        if terminal.process.running, let cursor, cursor.bufferKind == .normal {
            // Move the cursor's line to the top without re-encoding its cells or sending input to the shell.
            let row = max(0, min(cursor.dimensions.rows - 1, cursor.cursorRow - cursor.liveTopRow))
            let up = row > 0 ? "\u{1B}[\(row)S" : ""
            let below = cursor.dimensions.rows > 1 ? "\u{1B}[2;1H\u{1B}[J" : ""
            terminal.feed(text: up + below + "\u{1B}[1;\(cursor.cursorColumn + 1)H\u{1B}[3J")
        } else if cursor?.bufferKind == .alt {
            terminal.feed(text: "\u{1B}[2J")
        } else {
            terminal.feed(text: "\u{1B}[2J\u{1B}[3J\u{1B}[H")
        }
        terminal.scrollTo(row: Int.max, notifyAccessibility: false)
        scrollView.scrollHorizontally(to: 0)
    }

    func zoom(_ action: TerminalZoom) {
        let size = terminal.font.pointSize
        switch action {
        case .increase: setFontSize(min(72, size + 1))
        case .decrease: setFontSize(max(6, size - 1))
        case .reset: setFontSize(Self.defaultFontSize)
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        terminal.closeSession()
    }

    private func setFontSize(_ size: CGFloat) {
        terminal.font = MonospaceFont.regular.at(size)
        layoutTerminal()
    }

    func startShellIfNeeded() {
        guard !isTestOutput, let shell, !terminal.startedShell, !terminal.process.running,
              !terminal.isShellFrozen, !terminal.isStoppingShell, !closed else { return }
        terminal.startedShell = true
        // Replay history before the new PTY can emit output, including in detached spaces.
        if pendingTranscript != nil && terminal.bounds.isEmpty {
            scrollView.layoutViewport(terminal.getOptimalFrameSize(), minimumColumns: fixedColumns)
        }
        restoreTranscript()
#if EDIT_AGENT_CHECKS
        if let environment = TerminalPanel.environmentForCheck {
            startShell(shell, environment: environment)
            return
        }
#endif
        let environment = ShellEnvironment.shared
        if let setting = UserDefaults.standard.object(forKey: "terminal.integrated.inheritEnv") as? NSNumber,
           !setting.boolValue {
            let essentials = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PATH"]
            startShell(shell, environment: environment.inherited.filter { essentials.contains($0.key) })
        } else if let resolution = environment.resolution {
            terminal.resolveShellEnvironment(shell) { await resolution.value.values }
        } else {
            startShell(shell, environment: environment.inherited)
        }
    }

    private func startShell(_ shell: String, environment inheritedEnvironment: [String: String]) {
        let fileManager = FileManager.default
        terminal.shellName = URL(fileURLWithPath: shell).lastPathComponent
        if shellName == "zsh" || shellName == "bash" || shellName == "fish" {
            terminal.learnStartupPrompt()
        }
        foregroundCommand = nil
        var isDirectory: ObjCBool = false
        if let command = pendingCommand, command.shell == shell,
           fileManager.fileExists(atPath: command.directory.path, isDirectory: &isDirectory), isDirectory.boolValue {
            workingDirectory = command.directory
        } else {
            pendingCommand = nil
        }
        if !fileManager.fileExists(atPath: workingDirectory.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            workingDirectory = fileManager.homeDirectoryForCurrentUser
        }
        var environment = inheritedEnvironment.merging([
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "Edit",
            "SHELL": shell,
            "PWD": workingDirectory.path,
            "LANG": inheritedEnvironment["LANG"] ?? "en_US.UTF-8",
        ]) { _, value in value }
        var args: [String] = []
        if supportsShellIntegration, let resources = Bundle.main.resourceURL?.appending(path: "shell") {
            let token = UUID().uuidString
            environment["EDIT_SHELL_TOKEN"] = token
            environment["EDIT_SHELL_PROJECT"] = project?.path
            environment["EDIT_SHELL_RESOURCES"] = resources.path
            terminal.prepareIntegration(token: token, resuming: pendingCommand?.line, in: workingDirectory)
            onCommandPinChange?()
            switch shellName {
            case "zsh":
                environment["EDIT_ORIGINAL_ZDOTDIR"] = environment["ZDOTDIR"]
                environment["ZDOTDIR"] = resources.appending(path: "zsh").path
            case "bash":
                let existing = environment["PROMPT_COMMAND"].flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
                environment["PROMPT_COMMAND"] = existing + #"source "$EDIT_SHELL_RESOURCES/bash.sh""#
            case "fish": args = ["-C", #"source "$EDIT_SHELL_RESOURCES/fish.fish""#]
            default: break
            }
        }
        pendingCommand = nil
        terminal.startTerminalProcess(executable: shell, args: args, environment: environment.map { "\($0.key)=\($0.value)" },
                                      execName: shellName.map { "-" + $0 }, currentDirectory: workingDirectory.path)
        terminal.sendPendingInput()
    }

    func stopShell() {
        guard !closed, !terminal.isShellFrozen, !terminal.isStoppingShell else { return }
        terminal.stopShell()
        updateDirectoryNotice()
        if !terminal.isStoppingShell { showFrozenShell() }
    }

    private func showFrozenShell() {
        terminal.freezeShell()
        updateDirectoryNotice()
        foregroundCommand = nil
        // Move a stopped full-screen app's last screen into regular scrollback.
        if let screen = terminal.terminalContentSnapshot(region: .viewport, buffer: .alt),
           screen.inputState.isAlternateBuffer {
            let transcript = TerminalTranscript(snapshots: [screen], useBrightColors: terminal.useBrightColors,
                                                collapseBrightColorsToBase: terminal.collapseBrightColorsToBase)
            terminal.feed(text: "\u{1B}[?1049l")
            terminal.softReset()
            moveBelowOutput()
            terminal.feed(text: transcript.replayText)
        }
        layoutTerminal()
        terminal.feed(text: "\u{1B}[?25l")
        onShellStateChange?()
    }

    private func moveBelowOutput() {
        guard let screen = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: -1)),
              let last = screen.rows.last(where: { $0.cells.contains { !$0.isBlank } }) else { return }
        terminal.feed(text: "\u{1B}[\(last.absoluteRow - screen.liveTopRow + 1);1H\r\n")
    }

    @objc private func restartShell(_ sender: NSButton) {
        guard terminal.isShellFrozen, !terminal.isStoppingShell, !closed else { return }
        restoreTranscript()
        terminal.prepareShellRestart()
        layoutTerminal()
        terminal.softReset()
        terminal.feed(text: "\u{1B}[?1000;1002;1003;1004;1007;2004l\u{1B}[<32u")
        moveBelowOutput()
        startShellIfNeeded()
        focus()
        onShellStateChange?()
    }

    func run(_ invocation: RunInvocation) {
        guard isTestOutput, !closed, !isRunningCommand else { return }
        lastRun = invocation.target
        terminal.lastRunTarget = try? JSONEncoder().encode(invocation.target)
        terminal.runLifetime = invocation
        onRunStateChange?()
        if pendingTranscript != nil && terminal.bounds.isEmpty {
            scrollView.layoutViewport(terminal.getOptimalFrameSize(), minimumColumns: fixedColumns)
        }
        restoreTranscript()
        workingDirectory = invocation.directory
        let environment = invocation.environment.merging(["TERM": "xterm-256color", "PWD": workingDirectory.path]) { _, value in value }
        terminal.feed(text: "\r\n\(invocation.displayCommand)\r\n")
        terminal.startTerminalProcess(executable: invocation.executable.path, args: invocation.arguments,
                                      environment: environment.map { "\($0.key)=\($0.value)" },
                                      currentDirectory: workingDirectory.path)
    }

    func rerunLast() {
        guard canRerun, let lastRun else { return }
        onRerun?(self, lastRun)
    }

    fileprivate func stopLearningStartupPrompt() {
        terminal.stopLearningStartupPrompt()
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        let host = directory.flatMap { URLComponents(string: $0)?.host } ?? ""
        terminal.hasRemoteDirectory = !TerminalFileLink.isLocalHost(host)
        if terminal.hasRemoteDirectory { updateDirectoryNotice() }
        guard let directory else { return }
        if directory.hasPrefix("/") {
            workingDirectory = URL(fileURLWithPath: directory, isDirectory: true)
            return
        }
        guard let url = URL(string: directory), url.isFileURL, url.path.hasPrefix("/") else { return }
        guard !terminal.hasRemoteDirectory else { return }
        workingDirectory = url
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !closed else { return }
        if isTestOutput {
            onRunStateChange?()
            let tool = lastRun?.declaration.tool ?? "Process"
            let status = exitCode.map { "\(tool) exited with status \($0)." } ?? "\(tool) stopped."
            terminal.feed(text: "\r\n\(status)\r\n")
            return
        }
        if terminal.isShellFrozen || exitCode == nil { showFrozenShell() }
        else { onClose?(self) }
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard !closed else { return }
        if isTestOutput {
            onRunStateChange?()
            terminal.feed(text: "\r\nCould not start \(lastRun?.declaration.tool ?? "process"): \(error)\r\n")
            return
        }
        NSLog("Could not start terminal shell: %@", String(describing: error))
        onClose?(self)
    }
}
