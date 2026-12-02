import Foundation

enum LanguageServer: Sendable {
    case zls, zigAnalyzer, sourceKit, odin, solidity

    static let defaultServers: [Self] = [.zls, .sourceKit, .odin, .solidity]
    static let zigServers: [Self] = [.zls, .zigAnalyzer]

    var name: String {
        switch self {
        case .zls: "ZLS"
        case .zigAnalyzer: "zig-analyzer"
        case .sourceKit: "SourceKit-LSP"
        case .odin: "OLS"
        case .solidity: "Solar"
        }
    }

    var executable: String {
        switch self {
        case .zls: "zls"
        case .zigAnalyzer: "zig-analyzer"
        case .sourceKit: "sourcekit-lsp"
        case .odin: "ols"
        case .solidity: "forge"
        }
    }

    var arguments: [String] { self == .solidity ? ["lsp", "--stdio"] : [] }

    var usesCanonicalFileURLs: Bool { self != .zls }
    var sendsDidSave: Bool { self == .solidity || self == .zigAnalyzer }

    func handles(_ language: SyntaxLanguage) -> Bool {
        switch self {
        case .zls, .zigAnalyzer: language == .zig
        case .sourceKit: [.swift, .c, .cpp, .objectiveC, .objectiveCPP].contains(language)
        case .odin: language == .odin
        case .solidity: language == .solidity
        }
    }
}
