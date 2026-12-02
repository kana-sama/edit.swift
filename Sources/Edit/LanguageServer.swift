import Foundation

enum LanguageServer: Sendable {
    case zls, zigAnalyzer, sourceKit, odin, solidity, lean

    static let defaultServers: [Self] = [.zls, .sourceKit, .odin, .solidity, .lean]
    static let zigServers: [Self] = [.zls, .zigAnalyzer]

    var name: String {
        switch self {
        case .zls: "ZLS"
        case .zigAnalyzer: "zig-analyzer"
        case .sourceKit: "SourceKit-LSP"
        case .odin: "OLS"
        case .solidity: "Solar"
        case .lean: "Lean 4"
        }
    }

    var executable: String {
        switch self {
        case .zls: "zls"
        case .zigAnalyzer: "zig-analyzer"
        case .sourceKit: "sourcekit-lsp"
        case .odin: "ols"
        case .solidity: "forge"
        case .lean: "lean"
        }
    }

    func command(in root: URL) -> (name: String, arguments: [String]) {
        if self == .lean {
            let hasLakefile = ["lakefile.lean", "lakefile.toml"].contains {
                FileManager.default.fileExists(atPath: root.appending(path: $0).path)
            }
            return hasLakefile ? ("lake", ["serve", "--"]) : ("lean", ["--server"])
        }
        return (executable, self == .solidity ? ["lsp", "--stdio"] : [])
    }

    var usesCanonicalFileURLs: Bool { self != .zls }
    var sendsDidSave: Bool { self == .solidity || self == .zigAnalyzer || self == .lean }

    func handles(_ language: SyntaxLanguage) -> Bool {
        switch self {
        case .zls, .zigAnalyzer: language == .zig
        case .sourceKit: [.swift, .c, .cpp, .objectiveC, .objectiveCPP].contains(language)
        case .odin: language == .odin
        case .solidity: language == .solidity
        case .lean: language == .lean
        }
    }
}
