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
    private let temporaryDirectory: URL?

    init(target: RunTarget, executable: URL, arguments: [String], environment: [String: String], directory: URL,
         cache: ZigTestCache? = nil, temporaryDirectory: URL? = nil) {
        self.target = target
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.directory = directory
        self.cache = cache
        self.temporaryDirectory = temporaryDirectory
    }

    deinit {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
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
            let directory = target.file.deletingLastPathComponent()
            let folder = target.folder.flatMap { WorktreeFileOperations.contains(target.file, in: $0) ? $0 : nil }
            let root = LanguageServer.odin.projectRoot(in: folder ?? directory, activeFile: target.file,
                                                      previousRoot: nil, searchesParents: folder == nil) ?? directory
            let collections = try odinCollections(in: root, environment: environment)
            let singleFile = isOdinScript(target.file)
            let scripts = singleFile ? [] : try odinScripts(in: directory)
            let files = FileManager.default
            let temporaryDirectory = files.temporaryDirectory.appending(path: "edit-odin-\(UUID())", directoryHint: .isDirectory)
            try files.createDirectory(at: temporaryDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var arguments = [procedure.isTest ? "test" : "run", singleFile ? target.file.path : "."]
            if singleFile { arguments.append("-file") }
            do {
                if !scripts.isEmpty {
                    // An empty replacement hides a file from the compiler while keeping the original package path.
                    let overlay = temporaryDirectory.appending(path: "overlay.json")
                    let replacements = Dictionary(uniqueKeysWithValues: scripts.map { ($0.path, "") })
                    try JSONEncoder().encode(["Replace": replacements]).write(to: overlay)
                    arguments.append("-overlay:\(overlay.path)")
                }
                try Task.checkCancellation()
            } catch {
                try? files.removeItem(at: temporaryDirectory)
                throw error
            }
            // Keep the compiler's output away from the user's existing builds.
            let output = temporaryDirectory.appending(path: "program")
            arguments += collections + ["-out:\(output.path)"]
            if procedure.isTest { arguments += ["--", "-tests:\(procedure.package).\(procedure.name)"] }
            return RunInvocation(target: target, executable: executable, arguments: arguments, environment: environment,
                                 directory: directory, temporaryDirectory: temporaryDirectory)
        }
    }

    private struct OLSSettings: Decodable {
        struct Collection: Decodable {
            let name: String
            let path: String
        }

        let collections: [Collection]?
    }

    private static func odinCollections(in root: URL, environment: [String: String]) throws -> [String] {
        let file = root.appending(path: "ols.json")
        let settings: OLSSettings
        do {
            settings = try JSONDecoder().decode(OLSSettings.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        } catch {
            throw CouldNotReadOLSSettings(file: file, underlying: error)
        }
        var paths: [String: String] = [:]
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        for collection in settings.collections ?? [] {
            var path = collection.path
            if path == "~" || path.hasPrefix("~/") {
                path = home + path.dropFirst()
            } else if path == "$HOME" || path.hasPrefix("$HOME/") {
                path = home + path.dropFirst(5)
            }
            let url = path.hasPrefix("/") ? URL(filePath: path) : root.appending(path: path)
            paths[collection.name] = url.standardizedFileURL.path
        }
        return paths.keys.sorted().compactMap { name in paths[name].map { "-collection:\(name)=\($0)" } }
    }

    private static func odinScripts(in directory: URL) throws -> [URL] {
        let sources = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                  options: .skipsHiddenFiles)
        return try sources.filter { file in
            guard file.pathExtension == "odin", try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else { return false }
            return isOdinScript(file)
        }
    }

    private static func isOdinScript(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 1024), prefix.starts(with: [35, 33]) else { return false }
        let line = String(decoding: prefix.dropFirst(2).prefix { $0 != 10 && $0 != 13 }, as: UTF8.self)
        let words = line.split(whereSeparator: \.isWhitespace)
        guard let odin = words.firstIndex(where: { $0.split(separator: "/").last == "odin" }),
              words.dropFirst(odin + 1).first == "run" else { return false }
        return words.dropFirst(odin + 2).contains("-file")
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

    private struct CouldNotReadOLSSettings: LocalizedError {
        let file: URL
        let underlying: Error
        var errorDescription: String? { "Could not read \(file.path). \(underlying.localizedDescription)" }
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
