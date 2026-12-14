import Foundation

enum DockPanelMode: String, Codable, CaseIterable {
    case terminal = "Terminal"
    case playdate = "Playdate"
}

enum PanelFrameKind: String, Codable, Sendable {
    case empty, terminal, preview, tests, leanInfoview
    case legacyLog = "log"

    static let choices: [Self] = [.terminal, .preview, .tests, .leanInfoview]

    var title: String {
        switch self {
        case .empty: "Empty Frame"
        case .terminal: "Terminal"
        case .preview, .legacyLog: "Playdate Preview"
        case .tests: "Tests"
        case .leanInfoview: "Lean Infoview"
        }
    }
}

struct TerminalPanelState: Codable, Sendable, Equatable {
    let dock: TerminalDock
    var spaces: [TerminalSpaceState]
    let selectedSpace: UUID?
    let nextSpaceNumber: Int
    var mode: DockPanelMode? = nil
    var playdateGame: URL? = nil
    var spaceRecency: [UUID]? = nil
}

struct TerminalSpaceState: Codable, Sendable, Equatable {
    let id: UUID
    let name: String
    var layout: TerminalLayoutState
    let lastPane: UUID
    var lastTerminal: UUID? = nil
    var expansion: FrameExpansion? = nil
}

struct FrameExpansion: Codable, Sendable, Equatable {
    let frame: UUID
    let source: UUID
    let sibling: [UUID]
    let direction: TerminalSplitDirection
    let fraction: CGFloat
    let wasFirst: Bool
    let reusedEmptyFrame: UUID?
    let reusedDirectory: URL?
}

indirect enum TerminalLayoutState: Codable, Sendable, Equatable {
    case pane(TerminalPaneState)
    case frame(id: UUID, content: PanelFrameKind, directory: URL?)
    case split(direction: TerminalSplitDirection, firstFraction: CGFloat,
               first: TerminalLayoutState, second: TerminalLayoutState)

    func firstFrame(of kind: PanelFrameKind) -> UUID? {
        switch self {
        case .pane: nil
        case let .frame(id, content, _): content == kind ? id : nil
        case let .split(_, _, first, second): first.firstFrame(of: kind) ?? second.firstFrame(of: kind)
        }
    }
}

struct TerminalPaneState: Codable, Sendable, Equatable {
    let id: UUID
    let workingDirectory: URL
    let foregroundCommand: String?
    let pointSize: CGFloat
    let wrapsLines: Bool
    let transcript: String
    let transcriptStyles: [TerminalTranscript.Style]?
    let scrollbackOffset: Int
    let fixedColumns: Int?
    let horizontalOffset: CGFloat?
    let isTestOutput: Bool?
    var isShellFrozen: Bool? = nil
    var restartsRunningCommand: Bool? = nil
    var commandToResume: TerminalSavedCommand? = nil
    var directoryWarningDismissed: Bool? = nil
}

struct TerminalSavedCommand: Codable, Sendable, Equatable {
    let line: String
    let directory: URL
    let shell: String
}
