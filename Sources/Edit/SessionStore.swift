import AppKit
import CryptoKit
import Darwin
import Foundation

struct WindowPlacement: Codable, Sendable {
    var frame: CGRect
    var isFullScreen: Bool

    @MainActor
    var openingHeight: CGFloat {
        let screens = NSScreen.screens
        let maximumHeight = screens.map(\.frame.height).max() ?? 480
        if isFullScreen { return maximumHeight }
        return frame.height.isFinite && frame.height > 0 ? min(frame.height, maximumHeight) : 480
    }

    @MainActor
    func restoreFrame(on window: NSWindow) {
        guard frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite,
              frame.size.width > 0, frame.size.height > 0 else {
            window.center()
            return
        }

        let screens = NSScreen.screens
        let titleBarPoint = CGPoint(x: frame.midX, y: frame.maxY.nextDown)
        if screens.contains(where: { $0.visibleFrame.contains(titleBarPoint) }) {
            window.setFrame(frame, display: false)
            return
        }

        let overlappingScreen = screens.max {
            let first = $0.visibleFrame.intersection(frame)
            let second = $1.visibleFrame.intersection(frame)
            return first.width * first.height < second.width * second.height
        }
        let visibleBounds = overlappingScreen?.visibleFrame
        let overlapsDisplay = visibleBounds?.intersects(frame) == true
        guard let bounds = overlapsDisplay
            ? visibleBounds
            : (window.screen ?? NSScreen.main ?? screens.first)?.visibleFrame else {
            window.center()
            return
        }

        let width = min(frame.width, bounds.width)
        let height = min(frame.height, bounds.height)
        let x = overlapsDisplay
            ? min(max(frame.minX, bounds.minX), bounds.maxX - width)
            : bounds.midX - width / 2
        let y = overlapsDisplay
            ? min(max(frame.minY, bounds.minY), bounds.maxY - height)
            : bounds.midY - height / 2
        window.setFrame(CGRect(x: x, y: y, width: width, height: height), display: false)
    }
}

struct DocumentTerminalState: Codable, Sendable, Equatable {
    struct SavedPanel: Codable, Sendable, Equatable {
        var panel: TerminalPanelState
        let isVisible: Bool
        var wasFocused: Bool
    }

    // The original session fields describe the last-used panel. Older sessions have only this panel.
    var panel: TerminalPanelState
    let sizes: TerminalDockSizes
    let isVisible: Bool
    var wasFocused: Bool
    var otherPanel: SavedPanel? = nil
    var playdateGame: URL? = nil

    var panels: [SavedPanel] {
        let lastUsed = SavedPanel(panel: panel, isVisible: isVisible, wasFocused: wasFocused)
        if let otherPanel, otherPanel.panel.dock != panel.dock { return [lastUsed, otherPanel] }
        return [lastUsed]
    }

    /// Collect both docks from older sessions before restoring their frames and live shells.
    var inRightPanel: Self {
        let saved = panels
        guard otherPanel != nil || panel.dock == .below else { return self }
        let active = saved.first(where: { $0.isVisible && $0.wasFocused })
            ?? saved.first(where: { $0.isVisible }) ?? saved[0]
        var spaces: [TerminalSpaceState] = []
        var recency: [UUID] = []
        var selected: UUID?
        for entry in saved.sorted(by: { $0.panel.dock == .right && $1.panel.dock != .right }) {
            spaces.append(contentsOf: entry.panel.spaces)
            recency.append(contentsOf: entry.panel.spaceRecency ?? [])
            var entrySelection = entry.panel.selectedSpace
            if entry.panel.mode == .playdate {
                let preview = UUID()
                let layout = TerminalLayoutState.split(direction: .down, firstFraction: 0.5,
                    first: .frame(id: preview, content: .preview, directory: nil),
                    second: .frame(id: UUID(), content: .log, directory: nil))
                let device = TerminalSpaceState(id: UUID(), name: "", layout: layout, lastPane: preview)
                spaces.append(device)
                entrySelection = device.id
            }
            if entry.panel.dock == active.panel.dock { selected = entrySelection }
        }
        let result = TerminalPanelState(dock: .right, spaces: spaces, selectedSpace: selected ?? spaces.first?.id,
                                       nextSpaceNumber: spaces.count + 1, spaceRecency: recency)
        return Self(panel: result, sizes: sizes, isVisible: saved.contains(where: \.isVisible),
                    wasFocused: active.wasFocused, playdateGame: playdateGame ?? saved.compactMap { $0.panel.playdateGame }.first)
    }

    func restoringHistory(from previous: Self?) -> Self {
        guard let previous else { return inRightPanel }
        if panel.dock == .below || otherPanel != nil || previous.panel.dock == .below || previous.otherPanel != nil {
            return inRightPanel.restoringHistory(from: previous.inRightPanel)
        }
        var panes: [UUID: TerminalPaneState] = [:]
        func collect(_ layout: TerminalLayoutState) {
            switch layout {
            case .pane(let pane): panes[pane.id] = pane
            case .frame: break
            case .split(_, _, let first, let second):
                collect(first)
                collect(second)
            }
        }
        for saved in previous.panels {
            for space in saved.panel.spaces { collect(space.layout) }
        }
        func restore(_ layout: TerminalLayoutState) -> TerminalLayoutState {
            switch layout {
            case .frame(let id, let kind, _):
                if let pane = panes[id], kind == (pane.isTestOutput == true ? .tests : .terminal) { return .pane(pane) }
                return layout
            case .pane: return layout
            case let .split(direction, fraction, first, second):
                return .split(direction: direction, firstFraction: fraction, first: restore(first), second: restore(second))
            }
        }
        func restore(_ panel: TerminalPanelState) -> TerminalPanelState {
            var panel = panel
            for index in panel.spaces.indices {
                panel.spaces[index].layout = restore(panel.spaces[index].layout)
            }
            return panel
        }
        var state = self
        state.panel = restore(panel)
        state.wasFocused = previous.panels.contains { $0.panel.dock == panel.dock && $0.wasFocused }
        return state
    }
}

struct SessionFolderTerminal: Codable, Sendable {
    let folderPath: String?
    let state: DocumentTerminalState
    var layoutRevision: UUID? = nil
}

// Keep the existing session fields while search and sidebar state are managed separately at runtime.
struct SessionFindSettings: Codable, Equatable, Sendable {
    static let defaultWidth: Double = 280
    static let empty = Self(search: FindSettings(), sidebarVisible: false, sidebarWidth: defaultWidth)

    var visible: Bool
    var showsReplacement: Bool
    var query: String
    var replacement: String
    var options: FindOptions
    var width: Double
    var scope: FindScope?

    init(search: FindSettings, sidebarVisible: Bool, sidebarWidth: Double, scope: FindScope = .buffer) {
        visible = sidebarVisible
        showsReplacement = search.showsReplacement
        query = search.query
        replacement = search.replacement
        options = search.options
        width = sidebarWidth
        self.scope = scope == .workspace ? scope : nil
    }

    var search: FindSettings {
        FindSettings(showsReplacement: showsReplacement, query: query, replacement: replacement, options: options)
    }
}

struct SessionWorktreeLayout: Codable, Equatable, Sendable {
    var showsScratches = true
    var filesExpanded = true
    var scratchesExpanded = true
    var scratchHeight: CGFloat = 150
}

struct SessionDocument: Codable, Sendable {
    // Keep membership on the document so removing a discarded draft cannot shift other tabs.
    struct Tab: Codable, Sendable {
        let group: Int
        let order: Int
        let selected: Bool
    }

    var tab: Tab? = nil
    var path: String?
    var draft: String?
    var format: FileFormat?
    var revision: FileRevision?
    var placement: WindowPlacement
    var syntaxLanguage: String? = nil
    var saveCleanupEnabled: Bool? = nil
    var unicodeInputEnabled: Bool? = nil
    var folderPath: String? = nil
    var linkedWorktreePath: String? = nil
    var findSettings: SessionFindSettings? = nil
    var editorPosition: EditorPosition? = nil
    var sidebarMode: SidebarMode? = nil
    var worktreeShowsHidden: Bool? = nil
    var worktreeLayout: SessionWorktreeLayout? = nil
    var searchTreeMode: Bool? = nil
    var referencesTreeMode: Bool? = nil
    var isFilePreview: Bool? = nil
    var showsEmptyFolder: Bool? = nil
    var terminal: DocumentTerminalState? = nil
    var inactiveTerminals: [SessionFolderTerminal]? = nil
    var panelLayoutWindowID: UUID? = nil
    var panelLayoutRevision: UUID? = nil
    var draftRecovery: DraftRecoveryRevision? = nil
    var conflictDrafts: [JJConflictEdit.SavedDraft]? = nil
    var markdownRevision: MarkdownRevisionRecord? = nil
}

struct WorkspacePanelLayouts {
    struct Layout: Codable {
        let windowID: UUID
        let revision: UUID
        let state: DocumentTerminalState
    }

    let directory: URL

    func read(for folder: URL) -> Layout? {
        guard let data = try? Data(contentsOf: file(for: folder)) else { return nil }
        return try? JSONDecoder().decode(Layout.self, from: data)
    }

    func write(_ layout: Layout, for folder: URL) throws {
        try SessionStore.writePrivate(JSONEncoder().encode(layout), to: file(for: folder))
    }

    private func file(for folder: URL) -> URL {
        let key = SHA256.hash(data: Data(folder.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: key + ".json", directoryHint: .notDirectory)
    }
}

struct EditorSession: Codable, Sendable {
    var documents: [SessionDocument]
    var activeIndex: Int?
    var lastWindow: WindowPlacement?
}

struct SessionStore: Sendable {
    let url: URL

    static func application() -> SessionStore {
        let url = URL.applicationSupportDirectory
            .appending(path: "dev.edit-swift.Edit", directoryHint: .isDirectory)
            .appending(path: "session.json", directoryHint: .notDirectory)
        return SessionStore(url: url)
    }

    func read() throws -> EditorSession? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        return try JSONDecoder().decode(EditorSession.self, from: data)
    }

    func write(_ session: EditorSession) throws {
        try Self.writePrivate(JSONEncoder().encode(session), to: url)
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".edit-session-\(UUID().uuidString)")
        // Drafts and terminal output can contain private text.
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
