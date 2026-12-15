import Foundation

/// Resolve tools from the user's installation. Keep manager settings local to this process tree.
struct LanguageServerLaunch: Sendable {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
    var pinned = false
    var version: String?

    struct Missing: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    static func toolEnvironment(for server: LanguageServer, from environment: [String: String]) -> [String: String] {
        var environment = environment
        environment["MISE_AUTO_INSTALL"] = "false"
        environment["MISE_NOT_FOUND_AUTO_INSTALL"] = "false"
        environment["MISE_OFFLINE"] = "true"
        environment["RUSTUP_AUTO_INSTALL"] = "0"
        if server == .solidity { environment["FOUNDRY_OFFLINE"] = "true" }
        return environment
    }

    @concurrent static func resolve(_ server: LanguageServer, in root: URL, openedFolder: URL?,
                                    environment: [String: String]) async throws -> Self? {
        try Task.checkCancellation()
        let environment = toolEnvironment(for: server, from: environment)
        let command = server.command(in: root)
        let path = environment["PATH"] ?? ""
        let executable = ShellEnvironment.executable(in: path, named: command.name)
        var markers = [".tool-versions", "mise.toml", ".mise.toml"]
        if server.handles(.zig) { markers += [".zigversion", ".zig-version", ".\(server.executable)-version"] }
        if server == .sourceKit { markers.append(".swift-version") }
        if server == .solidity { markers += [".foundry-version", ".forge-version"] }
        if server == .odin { markers += [".odin-version", ".ols-version"] }
        let pinned = [root, openedFolder].compactMap { $0 }.contains { directory in
            markers.contains { FileManager.default.fileExists(atPath: directory.appending(path: $0).path) }
        }
        if server.handles(.zig), let openedFolder,
           let executable = try FolderSettings(folder: openedFolder).zigExecutable(for: server) {
            return Self(executable: executable, arguments: command.arguments, environment: environment, pinned: pinned)
        }
        if server == .lean {
            var launch = try await lean(in: root, executable: executable, command: command, environment: environment)
            if pinned { launch?.pinned = true }
            return launch
        }
        if let executable, server != .sourceKit || executable.path != "/usr/bin/sourcekit-lsp" {
            return Self(executable: executable, arguments: command.arguments, environment: environment, pinned: pinned)
        }
        if server == .sourceKit,
           let result = try? await JJCommand.run(URL(fileURLWithPath: "/usr/bin/xcrun"),
                                                arguments: ["--find", server.executable], in: root,
                                                environment: environment, limit: 8_192, timeout: 3),
           result.status == 0, let output = String(data: result.stdout, encoding: .utf8) {
            let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
                return Self(executable: URL(filePath: path), arguments: command.arguments, environment: environment, pinned: pinned)
            }
        }
        return nil
    }

    private struct Elan: Decodable {
        struct Toolchains: Decodable {
            struct Installed: Decodable {
                let resolvedName: String
                let path: String
            }
            struct Resolution: Decodable { let cached: String? }
            struct Override: Decodable {}
            let installed: [Installed]
            let resolvedActive: Resolution?
            let activeOverride: Override?
        }
        let toolchains: Toolchains
    }

    private static func lean(in root: URL, executable: URL?, command: (name: String, arguments: [String]),
                             environment: [String: String]) async throws -> Self? {
        var environment = environment
        environment["LAKE_NO_CACHE"] = "true"
        let files = FileManager.default
        let manifest = root.appending(path: "lean-toolchain")
        let pin: String?
        if files.fileExists(atPath: manifest.path) {
            let name = try String(contentsOf: manifest, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw Missing("The project's lean-toolchain file is empty.") }
            pin = name
        } else {
            pin = nil
        }
        let path = environment["PATH"] ?? ""
        let elan = ShellEnvironment.executable(in: path, named: "elan")
        // Homebrew proxies are symlinks to elan-init. Elan also installs hard links in ~/.elan/bin.
        let proxy = executable.map { tool in
            let target = tool.resolvingSymlinksInPath()
            if ["elan", "elan-init"].contains(target.lastPathComponent) { return true }
            guard let elan, let id = FileIdentity.at(target) else { return false }
            return id == FileIdentity.at(elan.resolvingSymlinksInPath())
        } ?? false

        if let executable, !proxy, pin == nil || elan == nil {
            if let pin {
                let lean = executable.deletingLastPathComponent().appending(path: "lean")
                let output = try await JJCommand.run(lean, arguments: ["--version"], in: root,
                                                     environment: environment, limit: 8192, timeout: 3)
                let version = String(decoding: output.stdout, as: UTF8.self).split(separator: ",").first?.split(separator: " ").last
                guard output.status == 0, let version, [String(version), "v\(version)", "leanprover/lean4:v\(version)"].contains(pin) else {
                    throw Missing("The project requires \(pin). No matching Lean installation was found.")
                }
            }
            return Self(executable: executable, arguments: command.arguments, environment: environment, pinned: pin != nil)
        }
        guard let elan else {
            if let pin { throw Missing("The project requires \(pin). No matching Lean installation was found.") }
            if proxy { throw Missing("Cannot resolve the Lean proxy without Elan.") }
            return nil
        }
        // A shell override must not silently replace the project's toolchain.
        if let pin { environment["ELAN_TOOLCHAIN"] = pin }
        let result = try await JJCommand.run(elan, arguments: ["dump-state", "--no-net"], in: root,
                                             environment: environment, limit: 512 * 1024, timeout: 4)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard result.status == 0, let tools = try? decoder.decode(Elan.self, from: result.stdout).toolchains else {
            let reason = String(decoding: result.stderr.prefix(240), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Missing(reason.isEmpty ? "Elan could not list installed Lean versions offline." : reason)
        }
        let pinned = pin != nil || tools.activeOverride != nil
        let selected = tools.resolvedActive?.cached
        var local = tools.installed.first { $0.resolvedName == selected }
        if local == nil && !pinned {
            local = tools.installed.filter { $0.resolvedName.hasPrefix("leanprover/lean4:v4.") }
                .max { $0.resolvedName.compare($1.resolvedName, options: .numeric) == .orderedAscending }
        }
        guard let local else {
            if let required = pin ?? selected, pinned { throw Missing("Lean toolchain \(required) is not installed.") }
            throw Missing("No local Lean toolchain is installed.")
        }
        let bin = URL(filePath: local.path, directoryHint: .isDirectory).appending(path: "bin", directoryHint: .isDirectory)
        let tool = bin.appending(path: command.name)
        guard files.isExecutableFile(atPath: tool.path), files.isExecutableFile(atPath: bin.appending(path: "lean").path) else {
            throw Missing("\(local.resolvedName) is missing its \(command.name) executable.")
        }
        environment["PATH"] = bin.path + ":" + path
        environment["ELAN_TOOLCHAIN"] = local.resolvedName
        let version = local.resolvedName.hasPrefix("leanprover/lean4:v") ? String(local.resolvedName.dropFirst("leanprover/lean4:v".count)) : nil
        return Self(executable: tool, arguments: command.arguments, environment: environment, pinned: pinned, version: version)
    }
}
