import Foundation

enum RunDeclaration: Codable, Equatable, Sendable {
    case zig(ZigTestDeclaration)
    case odin(OdinProcedure)

    var anchors: [Int] {
        switch self {
        case .zig(let test): test.anchors
        case .odin(let procedure): [procedure.range.location]
        }
    }

    var isMain: Bool {
        if case .odin(let procedure) = self { return !procedure.isTest }
        return false
    }

    var tool: String {
        switch self {
        case .zig: "Zig"
        case .odin: "Odin"
        }
    }

    var title: String { isMain ? "Run main" : "Run test" }

    var label: String {
        switch self {
        case .zig(let test): "Run test “\(test.name)”"
        case .odin(let procedure): isMain ? title : "Run test “\(procedure.name)”"
        }
    }
}

struct OdinProcedure: Codable, Equatable, Sendable {
    var range: NSRange
    let package: String
    let name: String
    let isTest: Bool
}

struct RunTarget: Codable, Sendable {
    let declaration: RunDeclaration
    let file: URL
    let folder: URL?
}

final class RunInvocation: Sendable {
    let target: RunTarget
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
    let directory: URL
    private let cache: ZigTestCache?
    private let temporaryOutput: URL?

    init(target: RunTarget, executable: URL, arguments: [String], environment: [String: String], directory: URL,
         cache: ZigTestCache? = nil, temporaryOutput: URL? = nil) {
        self.target = target
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.directory = directory
        self.cache = cache
        self.temporaryOutput = temporaryOutput
    }

    deinit {
        if let temporaryOutput { try? FileManager.default.removeItem(at: temporaryOutput) }
    }

    @concurrent static func prepare(_ target: RunTarget, isolated: Bool) async throws -> RunInvocation {
        let environment = await ShellEnvironment.shared.values
        try Task.checkCancellation()
        let tool = target.declaration.tool
        guard let executable = ShellEnvironment.executable(in: environment["PATH"] ?? "", named: tool.lowercased()) else {
            throw ToolUnavailable(name: tool)
        }
        switch target.declaration {
        case .zig(let test):
            return try await prepareZig(target, test: test, executable: executable, environment: environment,
                                        cacheRoot: ZigTestCache.location(isolated: isolated))
        case .odin(let procedure):
            // Odin removes its executable after running. Never let it replace a user's existing build.
            let output = FileManager.default.temporaryDirectory.appending(path: "edit-odin-\(UUID())")
            var arguments = [procedure.isTest ? "test" : "run", ".", "-out:\(output.path)"]
            if procedure.isTest { arguments += ["--", "-tests:\(procedure.package).\(procedure.name)"] }
            return RunInvocation(target: target, executable: executable, arguments: arguments, environment: environment,
                                 directory: target.file.deletingLastPathComponent(), temporaryOutput: output)
        }
    }

    var displayCommand: String {
        var lines = ["$ cd \(Self.shellArgument(directory.path))"]
        if let cache {
            lines.append("$ export ZIG_LOCAL_CACHE_DIR=\(Self.shellArgument(cache.local.path))")
            lines.append("$ export ZIG_GLOBAL_CACHE_DIR=\(Self.shellArgument(cache.global.path))")
        }
        lines.append("$ " + ([executable.path] + arguments).map(Self.shellArgument).joined(separator: " "))
        return lines.joined(separator: "\r\n")
    }

    private struct ToolUnavailable: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) was not found on PATH." }
    }

    private static func shellArgument(_ argument: String) -> String {
        let unquoted = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-=+:")
        if !argument.isEmpty, argument.unicodeScalars.allSatisfy(unquoted.contains) { return argument }
        if argument.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            return "$'" + argument.utf8.map { String(format: "\\x%02x", $0) }.joined() + "'"
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
