import AppKit
import Darwin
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

@MainActor
final class TerminalPanel: NSObject {
#if EDIT_AGENT_CHECKS
    static var shellForCheck: String?
#endif

    let dock: TerminalDock
    let view = NSView()
    weak var peer: TerminalPanel?
    var onFrameFocus: (() -> Void)?
    private let content = TerminalSlot()
    private let header = NSView()
    private var headerConstraints: [NSLayoutConstraint] = []
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var dockedPickerWidth = picker.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
    private let directory: () -> URL
    private let onFileLink: (RelativeFileReference) -> Void
    private let playdateSession: () -> PlaydatePanelSession
    private let shell: String?
    private var spaces: [TerminalSpace] = []
    private var selectedSpace: TerminalSpace?
    private var refreshSpaceNames: Task<Void, Never>?
    private var visible = false
    private var closed = false

    init(dock: TerminalDock, directory: @escaping () -> URL, onFileLink: @escaping (RelativeFileReference) -> Void,
         shell: String?, restoredState: TerminalPanelState? = nil, playdateSession: @escaping () -> PlaydatePanelSession) {
        self.dock = dock
        self.directory = directory
        self.onFileLink = onFileLink
        self.shell = shell
        self.playdateSession = playdateSession
        super.init()
        configureView()
        if let restoredState { restore(restoredState) }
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

    func snapshot() -> TerminalPanelState {
        TerminalPanelState(dock: dock, spaces: spaces.compactMap { space in
            guard let layout = space.root.snapshot() else { return nil }
            return TerminalSpaceState(id: space.id, name: space.name, layout: layout, lastPane: space.last.id,
                                      lastTerminal: space.lastTerminal)
        }, selectedSpace: selectedSpace?.id, nextSpaceNumber: spaces.count + 1)
    }

    private func restore(_ state: TerminalPanelState) {
        for saved in state.spaces {
            let view = restoreLayout(saved.layout)
            let space = TerminalSpace(id: saved.id, layout: view, selected: saved.lastPane)
            space.lastTerminal = saved.lastTerminal
            spaces.append(space)
        }
        select(spaces.first(where: { $0.id == state.selectedSpace }) ?? spaces.first)
        // The legacy device mode showed a screen and console beside the saved terminal spaces.
        if state.mode == .playdate {
            let preview = makeFrame()
            fill(preview, with: .preview)
            let logs = makeFrame()
            fill(logs, with: .log)
            let split = TerminalSplitView(frame: .zero, direction: dock == .below ? .right : .down)
            split.first.display(preview)
            split.second.display(logs)
            let space = TerminalSpace(id: UUID(), layout: split, selected: preview.id)
            spaces.append(space)
            select(space)
        }
    }

    private func restoreLayout(_ layout: TerminalLayoutState) -> NSView {
        switch layout {
        case .pane(let state):
            let frame = makeFrame(id: state.id, directory: state.workingDirectory)
            installTerminal(in: frame, state: state)
            return frame
        case let .frame(id, kind, directory):
            let frame = makeFrame(id: id, directory: directory)
            if kind != .empty { fill(frame, with: kind) }
            return frame
        case let .split(direction, fraction, first, second):
            let split = TerminalSplitView(frame: .zero, direction: direction, firstFraction: fraction)
            split.first.display(restoreLayout(first))
            split.second.display(restoreLayout(second))
            return split
        }
    }

    func prepareSpace() {
        guard !closed, selectedSpace == nil else { return }
        addSpace()
    }

    private func frame(containing responder: NSResponder?) -> PanelFrame? {
        guard let frame = PanelFrameView.containing(responder) as? PanelFrame, frame.panel === self else { return nil }
        return frame
    }

    func containsFrameResponder(_ responder: NSResponder?) -> Bool { frame(containing: responder) != nil }

    func containsTerminalResponder(_ responder: NSResponder?) -> Bool {
        guard let pane = frame(containing: responder)?.terminalPane, let responder = responder as? NSView else { return false }
        return responder === pane.terminal || responder.isDescendant(of: pane.terminal)
    }

    var hasTerminal: Bool { spaces.contains { $0.interactiveTerminal != nil } }
    var hasTestOutput: Bool { spaces.contains { $0.frames.contains { $0.terminalPane?.isTestOutput == true } } }
    var hasVisibleTerminal: Bool { selectedSpace?.interactiveTerminal != nil }

    func focusLastTerminal() {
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

    func revealRunningTest() -> Bool {
        for space in spaces {
            if let frame = space.frames.first(where: { $0.terminalPane?.isRunningTest == true }) {
                select(space)
                space.last = frame
                return true
            }
        }
        return false
    }

    func runTest(_ invocation: ZigTestInvocation) {
        guard !closed else { return }
        for space in spaces {
            if let frame = space.frames.first(where: { $0.terminalPane?.isTestOutput == true }) {
                select(space)
                space.last = frame
                frame.terminalPane?.runTest(invocation)
                return
            }
        }
        let frame = makeFrame(directory: invocation.directory)
        installTerminal(in: frame, isTestOutput: true)
        let space = TerminalSpace(frame)
        spaces.append(space)
        select(space)
        frame.terminalPane?.runTest(invocation)
    }

    func split(_ direction: TerminalSplitDirection) {
        guard let space = selectedSpace else { return }
        let target = frame(containing: view.window?.firstResponder) ?? space.last
        focus(split(target, direction: direction))
    }

    private func split(_ frame: PanelFrame, direction: TerminalSplitDirection) -> PanelFrame {
        let added = makeFrame(directory: frame.terminalPane?.workingDirectory ?? frame.startDirectory)
        insert(added, beside: frame, edge: direction == .right ? .right : .bottom)
        return added
    }

    private func insert(_ added: PanelFrame, beside frame: PanelFrame, edge: PanelDropEdge) {
        guard let slot = frame.superview as? TerminalSlot else { return }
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
    func focusPanel() { if let frame = selectedSpace?.last { focus(frame) } }

    private func remember(_ frame: PanelFrame) {
        guard let space = selectedSpace, frame.panel === self, space.frames.contains(frame) else { return }
        space.last = frame
        if frame.terminalPane?.isTestOutput == false { space.lastTerminal = frame.id }
        onFrameFocus?()
    }

    private func focus(_ frame: PanelFrame) {
        remember(frame)
        if let pane = frame.terminalPane { pane.focus() }
        else if let device = frame.deviceView { device.focusControls() }
        else { frame.focusChooser() }
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        updatePresentedDevices()
        if visible {
            refreshSpaceNames = Task { @MainActor [weak self] in
                while !Task.isCancelled, self != nil {
                    await self?.updateForegroundProcesses()
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
            }
        } else {
            refreshSpaceNames?.cancel()
            refreshSpaceNames = nil
        }
    }

    private func updatePresentedDevices() {
        for space in spaces {
            for frame in space.frames {
                if let device = frame.deviceView { playdateSession().setPresented(device, visible && space === selectedSpace) }
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        setVisible(false)
        spaces.forEach { $0.frames.forEach(dispose) }
        spaces.removeAll()
        select(nil)
    }

    private func configureView() {
        view.identifier = .init("Edit.Terminal.Panel")
        view.setAccessibilityLabel(dock == .below ? "Bottom Panel" : "Right Panel")
        view.clipsToBounds = true
        picker.identifier = .init("Edit.Terminal.Spaces")
        picker.setAccessibilityLabel("Panel Space")
        picker.menu?.autoenablesItems = false
        picker.target = self
        picker.action = #selector(selectSpace(_:))
        picker.isBordered = false
        picker.controlSize = .small
        picker.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        picker.cell?.lineBreakMode = .byTruncatingTail
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let add = headerButton(symbol: "plus", label: "New Space", action: #selector(newSpace(_:)))
        add.identifier = .init("Edit.Terminal.NewSpace")
        let delete = headerButton(symbol: "minus", label: "Delete Space", action: #selector(confirmDeleteSpace(_:)))
        delete.identifier = .init("Edit.Terminal.DeleteSpace")
        let splitRight = headerButton(symbol: "rectangle.split.2x1", label: "Split Frame Right",
                                      action: #selector(Self.splitRight(_:)))
        splitRight.identifier = .init("Edit.Terminal.SplitRight")
        let splitDown = headerButton(symbol: "rectangle.split.1x2", label: "Split Frame Down",
                                     action: #selector(Self.splitDown(_:)))
        splitDown.identifier = .init("Edit.Terminal.SplitDown")
        header.identifier = .init("Edit.Terminal.Header")
        header.translatesAutoresizingMaskIntoConstraints = false
        content.identifier = .init("Edit.Terminal.Content")
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        for subview in [picker, add, delete, splitRight, splitDown] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 8),
            picker.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            add.leadingAnchor.constraint(equalTo: picker.trailingAnchor, constant: 4),
            add.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            delete.leadingAnchor.constraint(equalTo: add.trailingAnchor, constant: 2),
            delete.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            splitRight.leadingAnchor.constraint(equalTo: delete.trailingAnchor, constant: 4),
            splitRight.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            splitDown.leadingAnchor.constraint(equalTo: splitRight.trailingAnchor, constant: 2),
            splitDown.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            splitDown.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -6),
            content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        placeHeader(in: nil)
        updatePicker()
    }

    func fitDockedHeader(to sidebarWidth: CGFloat) {
        dockedPickerWidth.constant = max(32, sidebarWidth - 142)
    }

    func placeHeader(in titlebar: NSView?, contentTop: NSLayoutYAxisAnchor? = nil) {
        let host = titlebar ?? view
        guard header.superview !== host else { return }
        NSLayoutConstraint.deactivate(headerConstraints)
        header.removeFromSuperview()
        host.addSubview(header)
        let safeArea = view.safeAreaLayoutGuide
        if let titlebar {
            headerConstraints = [
                header.leadingAnchor.constraint(equalTo: titlebar.leadingAnchor),
                header.trailingAnchor.constraint(equalTo: titlebar.trailingAnchor),
                header.topAnchor.constraint(equalTo: titlebar.topAnchor),
                header.bottomAnchor.constraint(equalTo: titlebar.bottomAnchor),
                dockedPickerWidth,
                content.topAnchor.constraint(equalTo: contentTop ?? safeArea.topAnchor),
            ]
        } else {
            headerConstraints = [
                header.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
                header.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
                header.topAnchor.constraint(equalTo: safeArea.topAnchor),
                header.heightAnchor.constraint(equalToConstant: 34),
                content.topAnchor.constraint(equalTo: header.bottomAnchor),
            ]
        }
        NSLayoutConstraint.activate(headerConstraints)
    }

    private func headerButton(symbol: String, label: String, action: Selector) -> NSButton {
        let button = NSButton(title: "", target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .labelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 24), button.heightAnchor.constraint(equalToConstant: 24)])
        return button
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
        frame.onMenu = { [weak frame] menu in
            guard let frame else { return }
            frame.panel?.populate(menu, for: frame)
        }
        return frame
    }

    private func fill(_ frame: PanelFrame, with kind: PanelFrameKind) {
        switch kind {
        case .empty: frame.display(nil, kind: .empty, title: kind.title)
        case .terminal: installTerminal(in: frame)
        case .preview, .log:
            let body = playdateSession().makeView(for: kind == .preview ? .preview : .log)
            frame.display(body, kind: kind, title: kind.title)
            updatePresentedDevices()
        }
        updatePickerNames()
    }

    private func installTerminal(in frame: PanelFrame, state: TerminalPaneState? = nil, isTestOutput: Bool = false) {
        let pane = TerminalPane(id: frame.id, directory: state?.workingDirectory ?? frame.startDirectory ?? directory(),
                                shell: shell, restoredState: state, isTestOutput: isTestOutput)
        pane.outerEdges = frame.outerEdges
        pane.terminal.onFileLink = onFileLink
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
            frame.panel?.updatePickerNames()
        }
        pane.terminal.onFocusChange = { [weak frame, weak pane] focused in
            pane?.showsFocusOutline = focused
            if focused, let frame { frame.panel?.remember(frame) }
        }
        frame.display(pane, kind: .terminal, title: pane.title)
    }

    private func dispose(_ frame: PanelFrame) {
        frame.terminalPane?.close()
        if let device = frame.deviceView { playdateSession().setPresented(device, false) }
        frame.panel = nil
    }

    private func select(_ space: TerminalSpace?) {
        selectedSpace = space
        content.display(space?.root)
        updatePicker()
        updatePresentedDevices()
    }

    private func updatePicker() {
        picker.removeAllItems()
        picker.isEnabled = !spaces.isEmpty
        if spaces.isEmpty { picker.addItem(withTitle: "Spaces") }
        for space in spaces {
            picker.menu?.addItem(NSMenuItem(title: space.name, action: nil, keyEquivalent: ""))
        }
        if let index = spaces.firstIndex(where: { $0 === selectedSpace }) { picker.selectItem(at: index) }
    }

    private func updatePickerNames() {
        for (space, item) in zip(spaces, picker.itemArray) where item.title != space.name { item.title = space.name }
    }

    private func updateForegroundProcesses() async {
        let panes = spaces.flatMap(\.frames).compactMap(\.terminalPane)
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

    private func addSpace() {
        let space = TerminalSpace(makeFrame())
        spaces.append(space)
        select(space)
    }

    @objc private func newSpace(_ sender: NSButton) {
        addSpace()
        focusPanel()
    }

    @objc private func splitRight(_ sender: NSButton) { split(.right) }
    @objc private func splitDown(_ sender: NSButton) { split(.down) }

    @objc private func selectSpace(_ sender: NSPopUpButton) {
        guard spaces.indices.contains(sender.indexOfSelectedItem) else { return }
        select(spaces[sender.indexOfSelectedItem])
        focusPanel()
    }

    @objc private func confirmDeleteSpace(_ sender: NSButton) {
        guard let space = selectedSpace, let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(space.name)”?"
        alert.informativeText = "All frames and their terminal sessions in this space will close."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self, weak space] response in
            guard let self, let space, !self.closed else { return }
            if response == .alertSecondButtonReturn { self.delete(space) }
            self.focusPanel()
        }
    }

    private func delete(_ space: TerminalSpace) {
        guard let index = spaces.firstIndex(where: { $0 === space }) else { return }
        space.frames.forEach(dispose)
        spaces.remove(at: index)
        if spaces.isEmpty { addSpace() }
        else { select(spaces[min(index, spaces.count - 1)]) }
    }

    private func populate(_ menu: NSMenu, for frame: PanelFrame) {
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = frame.id
            return item
        }
        menu.addItem(item("Split Right", #selector(splitFrameRight(_:))))
        menu.addItem(item("Split Down", #selector(splitFrameDown(_:))))
        let move = NSMenuItem(title: "Move to Space", action: nil, keyEquivalent: "")
        let destinations = NSMenu()
        for space in spaces where space !== selectedSpace {
            let target = item(space.name, #selector(moveToSpace(_:)))
            target.representedObject = FrameDestination(frameID: frame.id, spaceID: space.id)
            destinations.addItem(target)
        }
        menu.addItem(move)
        menu.setSubmenu(destinations, for: move)
        move.isEnabled = !destinations.items.isEmpty
        menu.addItem(.separator())
        menu.addItem(item("Close Frame", #selector(closeFrame(_:))))
    }

    private func menuFrame(_ item: NSMenuItem) -> PanelFrame? {
        guard let id = item.representedObject as? UUID else { return nil }
        return selectedSpace?.frames.first(where: { $0.id == id })
    }

    @objc private func splitFrameRight(_ item: NSMenuItem) {
        if let frame = menuFrame(item) { focus(split(frame, direction: .right)) }
    }

    @objc private func splitFrameDown(_ item: NSMenuItem) {
        if let frame = menuFrame(item) { focus(split(frame, direction: .down)) }
    }

    private func detach(_ frame: PanelFrame, from space: TerminalSpace) {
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

    @objc private func closeFrame(_ item: NSMenuItem) {
        guard let frame = menuFrame(item), let space = selectedSpace,
              space.frames.contains(frame) else { return }
        dispose(frame)
        detach(frame, from: space)
        updatePickerNames()
        focusPanel()
    }

    @objc private func moveToSpace(_ item: NSMenuItem) {
        guard let destination = item.representedObject as? FrameDestination, let source = selectedSpace,
              let frame = source.frames.first(where: { $0.id == destination.frameID }),
              let space = spaces.first(where: { $0.id == destination.spaceID }), source !== space else { return }
        let target = space.last
        detach(frame, from: source)
        insert(frame, beside: target, edge: target.kind == .empty ? .center : .right)
        space.last = frame
        updatePickerNames()
        updatePresentedDevices()
        focusPanel()
    }

    func moveFrame(_ id: UUID, from source: TerminalPanel, beside targetID: UUID, edge: PanelDropEdge) -> Bool {
        guard !closed, self === source || peer === source, let space = selectedSpace, let sourceSpace = source.selectedSpace,
              let frame = sourceSpace.frames.first(where: { $0.id == id }), let target = space.frames.first(where: { $0.id == targetID }),
              frame !== target, edge != .center || target.kind == .empty else { return false }
        source.detach(frame, from: sourceSpace)
        frame.panel = self
        insert(frame, beside: target, edge: edge)
        source.updatePickerNames()
        updatePickerNames()
        updatePresentedDevices()
        focus(frame)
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
    var deviceView: PlaydateDevicePanelView? { body as? PlaydateDevicePanelView }
    var outerEdges: TerminalPaneEdges = .all {
        didSet { terminalPane?.outerEdges = outerEdges }
    }

    func snapshot() -> TerminalLayoutState {
        if let terminalPane { return .pane(terminalPane.snapshot()) }
        return .frame(id: id, content: kind, directory: startDirectory)
    }
}

@MainActor
private final class TerminalSpace {
    let id: UUID
    let root = TerminalSlot()
    var last: PanelFrame
    var lastTerminal: UUID?
    var frames: [PanelFrame] { root.frames }

    var interactiveTerminal: PanelFrame? {
        if last.terminalPane?.isTestOutput == false { return last }
        if let saved = frames.first(where: { $0.id == lastTerminal && $0.terminalPane?.isTestOutput == false }) { return saved }
        return frames.first(where: { $0.terminalPane?.isTestOutput == false })
    }

    var name: String {
        var seen: Set<String> = []
        return frames.map { $0.terminalPane?.title ?? $0.kind.title }.filter { seen.insert($0).inserted }.joined(separator: " · ")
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

private struct TerminalPaneEdges: OptionSet {
    let rawValue: UInt8

    static let left = Self(rawValue: 1 << 0)
    static let right = Self(rawValue: 1 << 1)
    static let bottom = Self(rawValue: 1 << 2)
    static let top = Self(rawValue: 1 << 3)
    static let all: Self = [.left, .right, .bottom, .top]
    static let borderWidth: CGFloat = 1
}

@MainActor
private final class TerminalSlot: NSView {
    private var content: NSView?
    var outerEdges: TerminalPaneEdges = .all {
        didSet { if outerEdges != oldValue { applyOuterEdges() } }
    }

    func display(_ view: NSView?) {
        guard content !== view else { return }
        content?.removeFromSuperview()
        content = view
        guard let view else { return }
        applyOuterEdges()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    private func applyOuterEdges() {
        (content as? PanelFrame)?.outerEdges = outerEdges
        (content as? TerminalSplitView)?.setOuterEdges(outerEdges)
    }

    var frames: [PanelFrame] {
        if let frame = content as? PanelFrame { return [frame] }
        if let split = content as? TerminalSplitView { return split.first.frames + split.second.frames }
        return []
    }

    func snapshot() -> TerminalLayoutState? {
        if let frame = content as? PanelFrame { return frame.snapshot() }
        return (content as? TerminalSplitView)?.snapshot()
    }

    func removePane() {
        display(nil)
        guard let split = superview as? TerminalSplitView, let parent = split.superview as? TerminalSlot else { return }
        let sibling = self === split.first ? split.second : split.first
        let remaining = sibling.content
        sibling.display(nil)
        parent.display(remaining)
    }
}

@MainActor
private final class TerminalSplitView: NSSplitView, NSSplitViewDelegate {
    let first = TerminalSlot()
    let second = TerminalSlot()
    private let direction: TerminalSplitDirection
    private var firstFraction: CGFloat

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

    override var dividerThickness: CGFloat { TerminalPaneEdges.borderWidth }

    func setOuterEdges(_ edges: TerminalPaneEdges) {
        let firstSharedEdge: TerminalPaneEdges = isVertical ? .right : (isFlipped ? .bottom : .top)
        let secondSharedEdge: TerminalPaneEdges = isVertical ? .left : (isFlipped ? .top : .bottom)
        first.outerEdges = edges.subtracting(firstSharedEdge)
        second.outerEdges = edges.subtracting(secondSharedEdge)
    }

    override func drawDivider(in rect: NSRect) {
        NSColor.separatorColor.setFill()
        NSBezierPath.fill(rect)

        guard let terminal = window?.firstResponder as? TerminalSessionView,
              let pane = terminal.enclosingScrollView?.superview as? TerminalPane,
              pane.isDescendant(of: self) else { return }
        let paneBounds = convert(pane.bounds, from: pane)
        let adjacent: Bool
        let strip: NSRect
        if isVertical {
            adjacent = abs(paneBounds.maxX - rect.minX) < 0.5 || abs(paneBounds.minX - rect.maxX) < 0.5
            strip = NSRect(x: rect.minX, y: paneBounds.minY, width: rect.width, height: paneBounds.height)
        } else {
            adjacent = abs(paneBounds.maxY - rect.minY) < 0.5 || abs(paneBounds.minY - rect.maxY) < 0.5
            strip = NSRect(x: paneBounds.minX, y: rect.minY, width: paneBounds.width, height: rect.height)
        }
        guard adjacent else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath.fill(rect.intersection(strip))
    }

    private var availableLength: CGFloat {
        max(0, (isVertical ? bounds.width : bounds.height) - dividerThickness)
    }

    func snapshot() -> TerminalLayoutState? {
        guard let first = first.snapshot(), let second = second.snapshot() else { return nil }
        return .split(direction: direction, firstFraction: firstFraction, first: first, second: second)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard availableLength > 0, let first = arrangedSubviews.first else { return }
        let length = isVertical ? first.frame.width : first.frame.height
        firstFraction = length / availableLength
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard arrangedSubviews.count == 2 else { return }
        let available = availableLength
        let minimum = min(72, available / 2)
        let first = min(max((available * firstFraction).rounded(), minimum), available - minimum)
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
        max(proposedMinimumPosition, min(72, availableLength / 2))
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, availableLength - min(72, availableLength / 2))
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                   forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        drawnRect.insetBy(dx: isVertical ? -4 : 0, dy: isVertical ? 0 : -4)
    }
}

@MainActor
private final class TerminalSessionView: LocalProcessTerminalView {
    var onFocusChange: ((Bool) -> Void)?
    var onFileLink: ((RelativeFileReference) -> Void)?
    var hasRemoteDirectory = false
    private var commandClick: NSPoint?
    private var linkClick: NSPoint?
    private var activatedLink = false
    weak var pane: TerminalPane?
    var inputAwaitingShell: [UInt8]?

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        if inputAwaitingShell != nil {
            inputAwaitingShell?.append(contentsOf: data)
        } else {
            super.send(source: source, data: data)
        }
    }

    override var hasFocus: Bool {
        get { super.hasFocus }
        set {
            super.hasFocus = newValue
            onFocusChange?(newValue)
        }
    }

    override func paste(_ sender: Any) {
        pane?.stopLearningStartupPrompt()
        super.paste(sender)
    }

    override func mouseDown(with event: NSEvent) {
        commandClick = event.clickCount == 1 && event.modifierFlags.contains(.command) ? event.locationInWindow : nil
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        commandClick = nil
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        activatedLink = false
        let point = event.locationInWindow
        if !hasRemoteDirectory, let down = commandClick, event.modifierFlags.contains(.command),
           hypot(down.x - point.x, down.y - point.y) < 3, currentMouseMode == .off,
           visibleRect.contains(convert(point, from: nil)) {
            linkClick = point
        }
        defer {
            commandClick = nil
            linkClick = nil
        }
        super.mouseUp(with: event)
        if !activatedLink, let link = clickedFileReference() { onFileLink?(link) }
    }

    private func clickedFileReference() -> RelativeFileReference? {
        guard let linkClick else { return nil }
        let index = characterIndex(for: linkClick)
        guard index >= 0, let screen = terminalContentSnapshot(region: .viewport), screen.dimensions.cols > 0 else { return nil }
        return TerminalFileLink.token(in: screen, row: index / screen.dimensions.cols, column: index % screen.dimensions.cols)
    }

    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        activatedLink = true
        let path = request.link.trimmingCharacters(in: .whitespaces)
        if !request.isExplicit, let token = clickedFileReference(), token.hasPosition,
           token.path.hasSuffix(path) || path.hasPrefix(token.path + ":") {
            // SwiftTerm can match only a suffix of the printed path or include diagnostic text after it.
            onFileLink?(token)
        } else if !hasRemoteDirectory,
                  let path = request.isExplicit ? request.link.removingPercentEncoding : path,
                  let link = RelativeFileReference(path) {
            onFileLink?(link)
        } else {
            super.requestOpenLink(source: source, request: request)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let pane else { return super.menu(for: event) }
        window?.makeFirstResponder(self)
        return pane.makeContextMenu()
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
private final class TerminalPaneBorder: NSView {
    weak var pane: TerminalPane?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        pane?.drawOutline(in: bounds)
    }
}

@MainActor
private final class TerminalPane: NSView, LocalProcessTerminalViewDelegate {
    private static let defaultFontSize: CGFloat = 12
    private static let maximumSavedScrollbackRows = 2_000
    private static let defaultFixedColumns = 240
    private static let maximumFixedColumns = 1_024
    let id: UUID
    let terminal = TerminalSessionView(frame: .zero)
    var onClose: ((TerminalPane) -> Void)?
    var onSplit: ((TerminalPane, TerminalSplitDirection) -> Void)?
    var onTitleChange: (() -> Void)?
    var outerEdges: TerminalPaneEdges = .all {
        didSet { if outerEdges != oldValue { border.needsDisplay = true } }
    }
    var showsFocusOutline = false {
        didSet {
            guard showsFocusOutline != oldValue else { return }
            border.needsDisplay = true
            var container = superview
            while let view = container {
                (view as? TerminalSplitView)?.needsDisplay = true
                container = view.superview
            }
        }
    }
    private(set) var workingDirectory: URL {
        didSet { if workingDirectory != oldValue { onTitleChange?() } }
    }
    private(set) var shellName: String?
    private var foregroundCommand: String? {
        didSet { if foregroundCommand != oldValue { onTitleChange?() } }
    }
    var title: String {
        if isTestOutput { return "Tests" }
        if let foregroundCommand { return foregroundCommand }
        let folder = workingDirectory.lastPathComponent
        return folder.isEmpty ? workingDirectory.path : folder
    }
    var wrapsLines: Bool { fixedColumns == nil }
    let isTestOutput: Bool
    private var testInvocation: ZigTestInvocation?
    var isRunningTest: Bool { testInvocation != nil }

    private let shell: String?
    private let scrollView = TerminalScrollView()
    private let border = TerminalPaneBorder()
    private var fixedColumns: Int?
    private var pendingHorizontalOffset: CGFloat?
    private var startedShell = false
    private var closed = false
    private var pendingTranscript: TerminalTranscript?
    private var pendingScrollbackOffset: Int?
    private var promptObservation: TerminalOscObservation?
    private var prompt = TerminalPrompt()
    private var startupPrompt: TerminalPrompt.Line?
    private var learningStartupPrompt = false

    init(id: UUID, directory: URL, shell: String?, restoredState: TerminalPaneState?, isTestOutput: Bool = false) {
        self.id = id
        workingDirectory = directory
        foregroundCommand = restoredState?.foregroundCommand
        self.shell = shell
        self.isTestOutput = restoredState?.isTestOutput ?? isTestOutput
        if let restoredState, !restoredState.wrapsLines {
            fixedColumns = min(Self.maximumFixedColumns, max(1, restoredState.fixedColumns ?? Self.defaultFixedColumns))
            pendingHorizontalOffset = restoredState.horizontalOffset
        }
        pendingTranscript = restoredState.map {
            TerminalTranscript(text: $0.transcript, styles: $0.transcriptStyles ?? [])
        }
        pendingScrollbackOffset = restoredState?.scrollbackOffset
        super.init(frame: .zero)
        identifier = .init("Edit.Terminal.Pane")
        clipsToBounds = true
        terminal.pane = self
        terminal.processDelegate = self
        promptObservation = terminal.observeOscEvents { [weak self] event in
            guard event.code == 133 else { return }
            DispatchQueue.main.async { [weak self] in self?.prompt.observe(event) }
        }
        terminal.configureNativeColors()
        terminal.backgroundOpacity = 0
        terminal.scrollerStyle = .overlay
        let pointSize = restoredState?.pointSize ?? Self.defaultFontSize
        setFontSize(pointSize.isFinite ? min(72, max(6, pointSize)) : Self.defaultFontSize)
        scrollView.drawsBackground = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = terminal
        addSubview(scrollView)

        // SwiftTerm clears its viewport while drawing. Keep the inward curves above it.
        border.pane = self
        border.frame = bounds
        border.autoresizingMask = [.width, .height]
        addSubview(border)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        border.needsDisplay = true
    }

    override var cornerConfiguration: NSViewCornerConfiguration? {
        .corners(topLeftRadius: .fixed(0), topRightRadius: .fixed(0),
                 bottomLeftRadius: .containerConcentric, bottomRightRadius: .containerConcentric)
    }

    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        border.needsDisplay = true
    }

    fileprivate func drawOutline(in bounds: NSRect) {
        let width = TerminalPaneEdges.borderWidth
        let corners = bottomCornerRadii()
        let outline = NSBezierPath()
        if outerEdges.contains(.left) {
            outline.appendRect(NSRect(x: bounds.minX, y: bounds.minY + corners.left,
                                      width: width, height: bounds.height - corners.left))
        }
        if outerEdges.contains(.right) {
            outline.appendRect(NSRect(x: bounds.maxX - width, y: bounds.minY + corners.right,
                                      width: width, height: bounds.height - corners.right))
        }
        if outerEdges.contains(.bottom) {
            outline.appendRect(NSRect(x: bounds.minX + corners.left, y: bounds.minY,
                                      width: bounds.width - corners.left - corners.right, height: width))
        }
        if outerEdges.contains(.top) {
            outline.appendRect(NSRect(x: bounds.minX, y: bounds.maxY - width, width: bounds.width, height: width))
        }
        let color = showsFocusOutline ? NSColor.controlAccentColor : NSColor.separatorColor
        color.setFill()
        outline.fill()

        let arcs = NSBezierPath()
        if corners.left > 0 {
            let center = NSPoint(x: bounds.minX + corners.left, y: bounds.minY + corners.left)
            arcs.move(to: NSPoint(x: bounds.minX + width / 2, y: center.y))
            arcs.appendArc(withCenter: center, radius: corners.left - width / 2,
                           startAngle: 180, endAngle: 270)
        }
        if corners.right > 0 {
            let center = NSPoint(x: bounds.maxX - corners.right, y: bounds.minY + corners.right)
            arcs.move(to: NSPoint(x: center.x, y: bounds.minY + width / 2))
            arcs.appendArc(withCenter: center, radius: corners.right - width / 2,
                           startAngle: 270, endAngle: 360)
        }
        arcs.lineWidth = width
        color.setStroke()
        arcs.stroke()
    }

    private func bottomCornerRadii() -> (left: CGFloat, right: CGFloat) {
        guard outerEdges.contains(.bottom), let window, !window.styleMask.contains(.fullScreen),
              let content = window.contentView, let radii = effectiveCornerRadii else { return (0, 0) }

        let paneFrame = convert(bounds, to: nil)
        let contentFrame = content.convert(content.bounds, to: nil)
        guard abs(paneFrame.minY - contentFrame.minY) < 0.5 else { return (0, 0) }

        let limit = min(bounds.width / 2, bounds.height)
        let minimum = TerminalPaneEdges.borderWidth
        let left = outerEdges.contains(.left) && abs(paneFrame.minX - contentFrame.minX) < 0.5
            ? min(radii.bottomLeft, limit) : 0
        let right = outerEdges.contains(.right) && abs(paneFrame.maxX - contentFrame.maxX) < 0.5
            ? min(radii.bottomRight, limit) : 0
        return (left >= minimum ? left : 0, right >= minimum ? right : 0)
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
        let inset = TerminalPaneEdges.borderWidth
        let viewport = NSRect(x: bounds.minX + inset, y: bounds.minY + inset,
                              width: max(0, bounds.width - 2 * inset), height: max(0, bounds.height - 2 * inset))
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

    func snapshot() -> TerminalPaneState {
        let history = pendingTranscript.map { (transcript: $0, scrollbackOffset: 0) } ?? currentHistory()
        return TerminalPaneState(id: id, workingDirectory: workingDirectory, foregroundCommand: foregroundCommand,
                                 pointSize: terminal.font.pointSize,
                                 wrapsLines: wrapsLines,
                                 transcript: history.transcript.text,
                                 transcriptStyles: history.transcript.styles.isEmpty ? nil : history.transcript.styles,
                                 scrollbackOffset: pendingScrollbackOffset ?? history.scrollbackOffset,
                                 fixedColumns: fixedColumns,
                                 horizontalOffset: fixedColumns.map { _ in
                                     pendingHorizontalOffset ?? scrollView.contentView.bounds.minX
                                 }, isTestOutput: isTestOutput ? true : nil)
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
        let unmarkedPrompt = foregroundCommand == nil ? startupPrompt : nil
        let promptRow = terminal.process.running ? prompt.trailingRow(in: normal, startupLine: unmarkedPrompt) : nil
        let transcript = TerminalTranscript(snapshots: snapshots, omittingNormalRowsFrom: promptRow,
                                            useBrightColors: terminal.useBrightColors,
                                            collapseBrightColorsToBase: terminal.collapseBrightColorsToBase)
        return (transcript, scrollbackOffset)
    }

    private func restoreTranscript() {
        guard let pendingTranscript else { return }
        self.pendingTranscript = nil
        let transcript = pendingTranscript.replayText
        guard !transcript.isEmpty else { return }
        // A narrower restored pane can reflow the saved text into more physical rows.
        terminal.changeScrollback(Self.maximumSavedScrollbackRows)
        terminal.feed(text: "\u{1B}[?7h" + transcript + "\r\n")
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
        foregroundCommand = result.command
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu(title: "Terminal")
        menu.autoenablesItems = false
        let copy = NSMenuItem(title: "Copy", action: #selector(TerminalSessionView.copy(_:)), keyEquivalent: "c")
        copy.target = terminal
        copy.isEnabled = terminal.selectionActive
        let paste = NSMenuItem(title: "Paste", action: #selector(TerminalSessionView.paste(_:)), keyEquivalent: "v")
        paste.target = terminal
        paste.isEnabled = terminal.process.running && NSPasteboard.general.availableType(from: [.string]) != nil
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
        let kill = NSMenuItem(title: "Kill Terminal", action: #selector(killFromMenu(_:)), keyEquivalent: "")
        kill.target = self
        for item in [copy, paste, .separator(), splitRight, splitDown, .separator(), wrap, clear, .separator(), kill] {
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
        // SwiftTerm's reaper escalates securely when releasing the closed pane's process.
        terminal.process?.killEscalationDelay = 0
        onClose?(self)
    }

    func clear() {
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
        stopLearningStartupPrompt()
        promptObservation?.cancel()
        terminal.processDelegate = nil
        terminal.terminate()
        testInvocation = nil
        terminal.updateUiClosed()
    }

    private func setFontSize(_ size: CGFloat) {
        terminal.font = NSFont(name: "Menlo-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        layoutTerminal()
    }

    func startShellIfNeeded() {
        guard !isTestOutput, let shell, !startedShell, !closed else { return }
        startedShell = true
        // Replay history before the new PTY can emit output, including in detached spaces.
        if pendingTranscript != nil && terminal.bounds.isEmpty {
            scrollView.layoutViewport(terminal.getOptimalFrameSize(), minimumColumns: fixedColumns)
        }
        restoreTranscript()
        let environment = ShellEnvironment.shared
        if let setting = UserDefaults.standard.object(forKey: "terminal.integrated.inheritEnv") as? NSNumber,
           !setting.boolValue {
            let essentials = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PATH"]
            startShell(shell, environment: environment.inherited.filter { essentials.contains($0.key) })
        } else if let resolution = environment.resolution {
            terminal.inputAwaitingShell = []
            Task { [weak self] in
                let values = await resolution.value.values
                guard let self, !closed else { return }
                startShell(shell, environment: values)
            }
        } else {
            startShell(shell, environment: environment.inherited)
        }
    }

    private func startShell(_ shell: String, environment inheritedEnvironment: [String: String]) {
        let fileManager = FileManager.default
        shellName = URL(fileURLWithPath: shell).lastPathComponent
        if shellName == "zsh" || shellName == "bash" || shellName == "fish" {
            learnStartupPrompt()
        }
        foregroundCommand = nil
        var isDirectory: ObjCBool = false
        if !fileManager.fileExists(atPath: workingDirectory.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            workingDirectory = fileManager.homeDirectoryForCurrentUser
        }
        let environment = inheritedEnvironment.merging([
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "TERM_PROGRAM": "Edit",
            "SHELL": shell,
            "PWD": workingDirectory.path,
            "LANG": inheritedEnvironment["LANG"] ?? "en_US.UTF-8",
        ]) { _, value in value }
        terminal.startProcess(executable: shell, environment: environment.map { "\($0.key)=\($0.value)" },
                              execName: shellName.map { "-" + $0 },
                              currentDirectory: workingDirectory.path)
        if let input = terminal.inputAwaitingShell {
            terminal.inputAwaitingShell = nil
            if !input.isEmpty { terminal.send(source: terminal, data: input[...]) }
        }
    }

    func runTest(_ invocation: ZigTestInvocation) {
        guard isTestOutput, !closed, testInvocation == nil else { return }
        testInvocation = invocation
        if pendingTranscript != nil && terminal.bounds.isEmpty {
            scrollView.layoutViewport(terminal.getOptimalFrameSize(), minimumColumns: fixedColumns)
        }
        restoreTranscript()
        workingDirectory = invocation.directory
        let environment = invocation.environment.merging(["TERM": "xterm-256color", "PWD": workingDirectory.path]) { _, value in value }
        terminal.feed(text: "\r\n\(invocation.displayCommand)\r\n")
        terminal.startProcess(executable: invocation.executable.path, args: invocation.arguments,
                              environment: environment.map { "\($0.key)=\($0.value)" }, currentDirectory: workingDirectory.path)
    }

    private func learnStartupPrompt() {
        learningStartupPrompt = true
        terminal.setProcessOutputHandler { [weak self, weak terminal] in
            guard terminal?.terminalInputStateSnapshot()?.bracketedPasteMode == true else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, learningStartupPrompt,
                      let snapshot = self.terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: -1)),
                      snapshot.inputState.bracketedPasteMode, let line = TerminalPrompt.Line(snapshot) else { return }
                startupPrompt = line
                stopLearningStartupPrompt()
            }
        }
    }

    fileprivate func stopLearningStartupPrompt() {
        guard learningStartupPrompt else { return }
        learningStartupPrompt = false
        terminal.setProcessOutputHandler(nil)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        func hostName(_ value: String) -> String {
            let name = value.lowercased()
            return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
        }
        let host = directory.flatMap { URLComponents(string: $0)?.host }.map(hostName) ?? ""
        terminal.hasRemoteDirectory = !host.isEmpty && host != "localhost" && host != hostName(ProcessInfo.processInfo.hostName)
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
            testInvocation = nil
            let status = exitCode.map { "Zig exited with status \($0)." } ?? "Zig test stopped."
            terminal.feed(text: "\r\n\(status)\r\n")
            return
        }
        onClose?(self)
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard !closed else { return }
        if isTestOutput {
            testInvocation = nil
            terminal.feed(text: "\r\nCould not start Zig: \(error)\r\n")
            return
        }
        NSLog("Could not start terminal shell: %@", String(describing: error))
        onClose?(self)
    }
}
