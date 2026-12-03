import AppKit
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

struct DocumentTerminalState: Codable, Sendable {
    struct SavedPanel: Codable, Sendable {
        let panel: TerminalPanelState
        let isVisible: Bool
        let wasFocused: Bool
    }

    // The original session fields describe the last-used panel. Older sessions have only this panel.
    let panel: TerminalPanelState
    let sizes: TerminalDockSizes
    let isVisible: Bool
    let wasFocused: Bool
    var otherPanel: SavedPanel? = nil
    var playdateGame: URL? = nil

    var panels: [SavedPanel] {
        let lastUsed = SavedPanel(panel: panel, isVisible: isVisible, wasFocused: wasFocused)
        if let otherPanel, otherPanel.panel.dock != panel.dock { return [lastUsed, otherPanel] }
        return [lastUsed]
    }
}

struct SessionFolderTerminal: Codable, Sendable {
    let folderPath: String?
    let state: DocumentTerminalState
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

struct SessionDocument: Codable, Sendable {
    var path: String?
    var draft: String?
    var format: FileFormat?
    var revision: FileRevision?
    var placement: WindowPlacement
    var syntaxLanguage: String? = nil
    var saveCleanupEnabled: Bool? = nil
    var folderPath: String? = nil
    var linkedWorktreePath: String? = nil
    var findSettings: SessionFindSettings? = nil
    var editorPosition: EditorPosition? = nil
    var sidebarMode: SidebarMode? = nil
    var worktreeShowsHidden: Bool? = nil
    var searchTreeMode: Bool? = nil
    var referencesTreeMode: Bool? = nil
    var isFilePreview: Bool? = nil
    var showsEmptyFolder: Bool? = nil
    var terminal: DocumentTerminalState? = nil
    var inactiveTerminals: [SessionFolderTerminal]? = nil
    var draftRecovery: DraftRecoveryRevision? = nil
    var conflictDrafts: [JJConflictEdit.SavedDraft]? = nil
    var markdownRevision: MarkdownRevisionRecord? = nil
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
