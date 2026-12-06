import CoreServices
import Foundation

extension LanguageServer {
    private var manifests: [String] {
        switch self {
        case .zls, .zigAnalyzer: ["build.zig", "build.zig.zon"]
        case .sourceKit: ["Package.swift", "buildServer.json", "compile_commands.json", "compile_flags.txt"]
        case .odin: ["ols.json"]
        case .solidity: ["foundry.toml", "remappings.txt"]
        case .lean: ["lean-toolchain", "lakefile.lean", "lakefile.toml"]
        }
    }

    func projectRoot(in directory: URL, activeFile: URL?, previousRoot: URL?, searchesParents: Bool) -> URL? {
        // Keep the project identity stable when switching Zig providers or rechecking the same folder.
        let canonicalRoot = !handles(.zig)
        let folder = if canonicalRoot {
            URL(filePath: FileBuffer.canonicalURL(directory).path, directoryHint: .isDirectory)
        } else {
            directory.resolvingSymlinksInPath().standardizedFileURL
        }
        let active = activeFile.map { file in
            canonicalRoot ? FileBuffer.canonicalURL(file) : file.resolvingSymlinksInPath().standardizedFileURL
        }
        if let file = active,
           contains(file, in: folder), FileManager.default.fileExists(atPath: file.path) {
            if self == .solidity, !searchesParents {
                // A dependency can contain its own foundry.toml. Keep navigation within the owning project's index.
                if hasManifest(in: folder) { return folder }
                if let previousRoot, contains(file, in: previousRoot), hasManifest(in: previousRoot),
                   let component = file.pathComponents.dropFirst(previousRoot.pathComponents.count).first,
                   ["lib", "node_modules"].contains(component.lowercased()) {
                    return previousRoot
                }
            }
            return nearestManifest(from: file.deletingLastPathComponent(), within: searchesParents ? nil : folder) ?? folder
        }
        if searchesParents, let parent = nearestManifest(from: folder, within: nil) { return parent }
        if let previousRoot, contains(previousRoot, in: folder), hasManifest(in: previousRoot) { return previousRoot }
        if hasManifest(in: folder) { return folder }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if searchesParents { options.insert(.skipsSubdirectoryDescendants) }
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                         options: options) else { return nil }
        var hasLooseSources = false
        for case let url as URL in files {
            if Task.isCancelled { return nil }
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                if excludesDirectory(url.lastPathComponent) || (self == .solidity && url.lastPathComponent == "lib") {
                    files.skipDescendants()
                }
            } else if values.isRegularFile == true {
                if manifests.contains(url.lastPathComponent) { return url.deletingLastPathComponent() }
                if isSource(url) { hasLooseSources = true }
            }
        }
        return hasLooseSources ? folder : nil
    }

    func affectsProjectDiscovery(_ event: FileSystemEvents.Event, in folder: URL) -> Bool {
        if event.requiresRescan { return true }
        let structural = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                                                  | kFSEventStreamEventFlagItemRenamed)
        guard event.flags & structural != 0 else { return false }
        let path = URL(filePath: event.path)
        let isDirectory = event.flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0
        let components = (isDirectory ? path : path.deletingLastPathComponent()).pathComponents
        let relative = components.dropFirst(folder.pathComponents.count)
        return !relative.contains(where: excludesDirectory) &&
            (isDirectory || isSource(path) || manifests.contains(path.lastPathComponent))
    }

    func indexChanges(_ events: [FileSystemEvents.Event], in folder: URL) -> [LSPWatchedFileChange] {
        let root = folder.pathComponents
        // File events can use the real path (/private/var) while the server uses /var in its URIs.
        let alternateRoot = FileBuffer.canonicalURL(folder).pathComponents
        let structural = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                                                  | kFSEventStreamEventFlagItemRenamed)
        let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
        return events.compactMap { event in
            let path = URL(filePath: event.path)
            let components = path.pathComponents
            let prefix = components.starts(with: root) ? root : alternateRoot
            guard components.starts(with: prefix), components.count > prefix.count,
                  !components.dropFirst(prefix.count).dropLast().contains(where: excludesDirectory),
                  isSource(path) || (self != .odin && manifests.contains(path.lastPathComponent)) else { return nil }
            let isStructural = event.flags & structural != 0
            guard isStructural || event.flags & modified != 0 else { return nil }
            let url = folder.appending(path: components.dropFirst(prefix.count).joined(separator: "/"), directoryHint: .notDirectory)
            return LSPWatchedFileChange(url: url, structural: isStructural,
                                        removed: event.flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved) != 0)
        }
    }

    private func nearestManifest(from directory: URL, within limit: URL?) -> URL? {
        if self == .lean {
            // A Lake dependency can declare a different standalone toolchain.
            // Opening its source through the parent project's imports keeps that project's Lake environment.
            let parts = directory.pathComponents
            if let packages = parts.indices.dropFirst().first(where: { parts[$0] == "packages" && parts[$0 - 1] == ".lake" }) {
                let path = NSString.path(withComponents: Array(parts.prefix(packages - 1)))
                let owner = URL(filePath: path, directoryHint: .isDirectory)
                if hasManifest(in: owner) { return owner }
            }
        }
        var current = directory
        while !Task.isCancelled {
            if hasManifest(in: current) { return current }
            if current.path == limit?.path { break }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path || parent.path.isEmpty { break }
            current = parent
        }
        return nil
    }

    private func hasManifest(in folder: URL) -> Bool {
        manifests.contains { name in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder.appending(path: name).path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }
    }

    private func isSource(_ file: URL) -> Bool {
        handles(.detected(at: file))
    }

    private func contains(_ url: URL, in folder: URL) -> Bool {
        url.pathComponents.starts(with: folder.pathComponents)
    }

    private func excludesDirectory(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix(".") || ["zig-cache", "zig-out", "node_modules", "deriveddata"].contains(name)
            || (self == .solidity && ["out", "cache", "broadcast"].contains(name))
    }
}
