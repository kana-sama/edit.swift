import Foundation

struct BrewInventory: Sendable {
    typealias Kind = Brewfile.Kind
    typealias Package = Brewfile.Package

    struct Installed: Sendable {
        let package: Package
        var aliases: [String] = []
        var requested = true
        var version: String?
        var latest: String?
        var outdated = false

        var title: String {
            var title = outdated ? "Outdated" : "Installed"
            if let version { title += " \(version)" }
            if outdated, let latest, latest != version { title += " → \(latest)" }
            return title
        }
    }

    private(set) var installed: [Installed]
    private var byName: [String: Int] = [:]
    var warning: String?

    init(_ items: [Installed]) {
        installed = items.sorted { $0.package.name < $1.package.name }
        for (index, item) in installed.enumerated() {
            let package = item.package
            for alias in item.aliases { byName[package.kind.key(alias)] = index }
            byName[package.key] = index
        }
    }

    func lookup(_ package: Package) -> Installed? {
        byName[package.key].map { installed[$0] }
    }

    func extras(for file: Brewfile, kind: Kind) -> [Package] {
        let listed = Set(file.rows.filter { $0.package.kind == kind }.compactMap { byName[$0.package.key] })
        return installed.enumerated().compactMap { index, item in
            item.requested && !listed.contains(index) ? item.package : nil
        }
    }

    private struct Info: Decodable {
        struct Keg: Decodable {
            let version: String
            let installed_on_request: Bool?
            let installed_as_dependency: Bool?
        }
        struct Formula: Decodable {
            struct Versions: Decodable { let stable: String? }
            let name, full_name: String
            let aliases, oldnames: [String]?
            let installed: [Keg]
            let versions: Versions
            let outdated: Bool
        }
        struct Cask: Decodable {
            let token, full_token: String
            let old_tokens: [String]?
            let installed, version: String?
            let outdated: Bool
        }
        let formulae: [Formula]
        let casks: [Cask]
    }

    static func homebrew(_ data: Data) throws -> [Kind: BrewInventory] {
        let info = try JSONDecoder().decode(Info.self, from: data)
        let formulae = info.formulae.compactMap { item -> Installed? in
            guard let package = Package(.brew, item.full_name), let keg = item.installed.last else { return nil }
            let aliases = [item.name] + (item.aliases ?? []) + (item.oldnames ?? [])
            return Installed(package: package, aliases: aliases, requested: keg.installed_on_request ?? (keg.installed_as_dependency != true),
                             version: keg.version, latest: item.versions.stable, outdated: item.outdated)
        }
        let casks = info.casks.compactMap { item -> Installed? in
            guard let package = Package(.cask, item.full_token), let version = item.installed else { return nil }
            return Installed(package: package, aliases: [item.token] + (item.old_tokens ?? []),
                             version: version, latest: item.version, outdated: item.outdated)
        }
        return [.brew: BrewInventory(formulae), .cask: BrewInventory(casks)]
    }

    static func dump(_ data: Data, kind: Kind) throws -> BrewInventory {
        let items = try String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map { line in
            guard let package = Package(declaration: String(line)), package.kind == kind else {
                throw BrewCommand.Failure("Unexpected output from brew bundle dump --\(kind.rawValue).")
            }
            return Installed(package: package)
        }
        return BrewInventory(items)
    }

    mutating func markOutdated(_ output: JJCommand.Output) {
        let message = String(decoding: output.stderr, as: UTF8.self)
        var found = false
        for index in installed.indices {
            let name = installed[index].package.name
            if message.contains(" \(name) needs to be upgraded.") {
                installed[index].outdated = true
                found = true
            }
        }
        if (output.status != 0 && !found) || message.contains("Warning:") {
            warning = "Could not verify updates. " + String(message.suffix(600))
        }
    }
}

struct BrewCommand: Sendable {
    struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { detail }
    }

    enum Action: String, Sendable {
        case install = "Install"
        case upgrade = "Upgrade"
        case uninstall = "Uninstall"
    }

    let arguments: [String]
    var packages: [Brewfile.Package] = []
    var changesSystem = false

    static func commands(_ action: Action, _ packages: [Brewfile.Package]) -> [Self] {
        guard action == .uninstall else {
            return [Self(arguments: ["brew", "bundle", "install", action == .upgrade ? "--upgrade" : "--no-upgrade"],
                         packages: packages, changesSystem: true)]
        }
        return packages.map { package in
            let name = package.name
            let args = switch package.kind {
            case .brew: ["brew", "uninstall", "--formula", name]
            case .cask: ["brew", "uninstall", "--cask", name]
            case .cargo: ["cargo", "uninstall", name]
            case .npm: ["npm", "uninstall", "--global", "--", name]
            case .uv: ["uv", "tool", "uninstall", package.key]
            }
            return Self(arguments: args, changesSystem: true)
        }
    }

    func run() async throws -> JJCommand.Output {
        var environment = await ShellEnvironment.shared.values
        let path = environment["PATH"] ?? ""
        let tool = arguments[0]
        guard let executable = ShellEnvironment.executable(in: path, named: tool) else {
            throw Failure("Could not find \(tool) on PATH.")
        }
        let files = FileManager.default
        // Never run from an opened project or pick up its toolchain configuration.
        let directory = files.temporaryDirectory.appending(path: "Edit-Brew-\(UUID())")
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        var args = Array(arguments.dropFirst())
        if !packages.isEmpty {
            let file = directory.appending(path: "Brewfile")
            try packages.map(\.declaration).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            args.append("--file=\(file.path)")
        }
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_AUTOREMOVE"] = "1"
        environment["HOMEBREW_NO_ANALYTICS"] = "1"
        for key in ["HOMEBREW_BUNDLE_INSTALL_CLEANUP", "HOMEBREW_BUNDLE_FORCE_INSTALL_CLEANUP",
                    "HOMEBREW_BUNDLE_NO_UPGRADE", "HOMEBREW_BUNDLE_FILE", "HOMEBREW_BUNDLE_FILE_GLOBAL"] {
            environment[key] = nil
        }
        do {
            let result = try await JJCommand.run(executable, arguments: args, in: directory, environment: environment,
                                                 limit: 32 * 1024 * 1024, timeout: changesSystem ? nil : 60)
            guard result.status == 0 || arguments.starts(with: ["brew", "bundle", "check"]) else {
                let error = result.stderr.isEmpty ? result.stdout : result.stderr
                throw Failure("\(arguments.joined(separator: " ")) exited with status \(result.status).\n" +
                              String(decoding: error.suffix(1400), as: UTF8.self))
            }
            return result
        } catch JJCommand.Failure.timedOut {
            throw Failure("\(arguments.joined(separator: " ")) timed out.")
        }
    }
}
