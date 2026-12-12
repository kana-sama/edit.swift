import Foundation

enum DockPanelMode: String, Codable, CaseIterable {
    case terminal = "Terminal"
    case playdate = "Playdate"
}

enum PanelFrameKind: String, Codable, Sendable, CaseIterable {
    case empty, terminal, preview, log, tests, leanInfoview

    var title: String {
        switch self {
        case .empty: "Empty Frame"
        case .terminal: "Terminal"
        case .preview: "Playdate Preview"
        case .log: "Playdate Log"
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
}

indirect enum TerminalLayoutState: Codable, Sendable, Equatable {
    case pane(TerminalPaneState)
    case frame(id: UUID, content: PanelFrameKind, directory: URL?)
    case split(direction: TerminalSplitDirection, firstFraction: CGFloat,
               first: TerminalLayoutState, second: TerminalLayoutState)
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
