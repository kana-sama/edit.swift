import Darwin
import Foundation

enum WorktreeFileOperations {
    struct Transfer: Equatable, Sendable {
        let source: URL
        let destination: URL
    }

    struct Rename: Sendable {
        let transfer: Transfer
        fileprivate let missingParents: [URL]
    }

    struct TransferResult: Sendable {
        let completed: [Transfer]
        let failure: String?
    }

    static func path(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        // Foundation can keep the private prefix once the original has been moved away.
        for alias in ["/private/var", "/private/tmp", "/private/etc"] {
            if path == alias || path.hasPrefix(alias + "/") { return String(path.dropFirst("/private".count)) }
        }
        return path
    }

    static func contains(_ item: URL, in directory: URL) -> Bool {
        let parent = path(directory)
        let path = path(item)
        return path == parent || path.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }

    static func create(_ path: String, in directory: URL, root: URL, isDirectory: Bool) throws -> URL {
        let components = try nameComponents(path)
        let folder = try writableDirectory(directory, within: root)
        var parent = folder
        var createdParents: [URL] = []
        do {
            for component in components.dropLast() {
                let child = parent.appending(path: component, directoryHint: .isDirectory)
                if try itemStatus(at: child) == nil {
                    try makeDirectory(at: child)
                    createdParents.append(child)
                }
                parent = try writableDirectory(child, within: root)
            }
            let target = parent.appending(path: components[components.count - 1],
                                          directoryHint: isDirectory ? .isDirectory : .notDirectory)
            guard try itemStatus(at: target) == nil else { throw conflict(at: target) }
            if isDirectory {
                try makeDirectory(at: target)
            } else {
                try Data().write(to: target, options: .withoutOverwriting)
            }
            return target
        } catch {
            removeEmptyDirectories(createdParents)
            throw error
        }
    }

    static func renameDestination(_ name: String, beside item: URL) throws -> URL {
        let components = try nameComponents(name, allowingDirectoryNavigation: true)
        var parent = item.deletingLastPathComponent()
        for component in components.dropLast() {
            switch component {
            case "..":
                if path(parent) != "/" { parent.deleteLastPathComponent() }
            case ".": break
            default: parent.append(path: component, directoryHint: .isDirectory)
            }
        }
        return parent.appending(path: components[components.count - 1], directoryHint: .notDirectory)
    }

    static func prepareRename(_ item: URL, to destination: URL, within root: URL, replaying: Bool) throws -> Rename {
        guard replaying || canTrash(item, within: root) else { throw outside(item) }
        guard path(destination) != path(root) else { throw conflict(at: destination) }
        let sourceParent = try writableDirectory(item.deletingLastPathComponent(),
                                                 within: contains(item, in: root) ? root : nil)
        let source = sourceParent.appending(path: item.lastPathComponent, directoryHint: .notDirectory)

        // A typed ".." can leave the worktree. A directory link within it still has to resolve within it.
        let boundary = contains(destination, in: root) ? root : nil
        let stop = boundary.map(path) ?? "/"
        var parent = destination.deletingLastPathComponent()
        var missingNames: [String] = []
        while path(parent) != stop, try itemStatus(at: parent) == nil {
            missingNames.append(parent.lastPathComponent)
            parent.deleteLastPathComponent()
        }
        var resolvedParent = try writableDirectory(parent, within: boundary)
        var missingParents: [URL] = []
        for name in missingNames.reversed() {
            resolvedParent.append(path: name, directoryHint: .isDirectory)
            missingParents.append(resolvedParent)
        }
        let target = resolvedParent.appending(path: destination.lastPathComponent, directoryHint: .notDirectory)
        // History stores resolved paths. A new directory link at either endpoint can change where they lead.
        if replaying {
            guard path(source) == path(item) else { throw WorktreeError.itemChanged(item) }
            guard path(target) == path(destination) else { throw WorktreeError.itemChanged(destination) }
        }
        return Rename(transfer: Transfer(source: source, destination: target), missingParents: missingParents)
    }

    static func rename(_ rename: Rename, matching prepared: Transfer, expected: FileIdentity?) throws -> FileIdentity? {
        let move = rename.transfer
        guard move == prepared else { throw WorktreeError.itemChanged(move.destination) }
        guard path(move.source) != path(move.destination) else { return nil }
        guard !contains(move.destination, in: move.source) else { throw WorktreeError.recursiveTransfer }
        let identity = try itemIdentity(at: move.source, expected: expected)
        var createdParents: [URL] = []
        do {
            for parent in rename.missingParents {
                try makeDirectory(at: parent)
                createdParents.append(parent)
            }
            try moveExclusively(from: move.source, to: move.destination)
            return identity
        } catch {
            removeEmptyDirectories(createdParents)
            throw error
        }
    }

    static func canTrash(_ item: URL, within root: URL) -> Bool {
        contains(item, in: root) && path(item) != path(root)
    }

    static func trashTargets(_ items: [URL], within root: URL) throws -> [URL] {
        var paths: Set<String> = []
        let targets = try items.compactMap { item -> URL? in
            guard canTrash(item, within: root) else { throw outside(item) }
            let parent = try writableDirectory(item.deletingLastPathComponent(), within: root)
            let target = parent.appending(path: item.lastPathComponent)
            return paths.insert(target.path).inserted ? target : nil
        }
        return targets.filter { !containsSelectedParent(of: $0, in: paths) }
    }

    static func restoreTrashed(_ moves: [(transfer: Transfer, identity: FileIdentity)], within root: URL) -> TransferResult {
        var completed: [Transfer] = []
        var failure: String?
        for (transfer, identity) in moves {
            do {
                guard canTrash(transfer.source, within: root) else { throw outside(transfer.source) }
                let parent = try writableDirectory(transfer.source.deletingLastPathComponent(), within: root)
                let original = parent.appending(path: transfer.source.lastPathComponent)
                _ = try itemIdentity(at: transfer.destination, expected: identity)
                try moveExclusively(from: transfer.destination, to: original)
                completed.append(transfer)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }
        return TransferResult(completed: completed, failure: failure)
    }

    static func itemIdentity(at url: URL, expected: FileIdentity? = nil) throws -> FileIdentity {
        if let status = try itemStatus(at: url) {
            let identity = FileIdentity(status)
            if expected == nil || identity == expected { return identity }
        } else if expected == nil {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        throw WorktreeError.itemChanged(url)
    }

    private static func moveExclusively(from source: URL, to destination: URL) throws {
        // RENAME_EXCL also handles capitalization-only renames on case-insensitive volumes.
        let result = source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return EINVAL }
                return renameatx_np(AT_FDCWD, sourcePath, AT_FDCWD, destinationPath, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
        guard result == 0 else {
            if result == EEXIST { throw conflict(at: destination) }
            throw pathError(result, path: source.path)
        }
    }

    static func transfer(_ sources: [URL], into destination: URL, move: Bool, within root: URL) throws -> TransferResult {
        let folder = try writableDirectory(destination, within: root)
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        var uniqueSources: Set<String> = []
        var candidates: [URL] = []
        for url in sources {
            guard url.isFileURL, url.standardizedFileURL.path != "/" else { throw outside(url) }
            // Resolve ancestors but keep a symlink as the entry being transferred.
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            if move, contains(url, in: root), !contains(parent, in: root) { throw outside(url) }
            let source = parent.appending(path: url.lastPathComponent)
            if uniqueSources.insert(source.path).inserted { candidates.append(source) }
        }
        var transfers: [Transfer] = []
        var targetPaths: Set<String> = []
        for source in candidates {
            if containsSelectedParent(of: source, in: uniqueSources) { continue }
            guard source.path != root.path, !contains(folder, in: source) else { throw WorktreeError.recursiveTransfer }
            let target = folder.appending(path: source.lastPathComponent)
            if move && target.path == source.path { continue }
            guard try itemStatus(at: source) != nil else { throw CocoaError(.fileNoSuchFile) }
            guard targetPaths.insert(target.path).inserted, try itemStatus(at: target) == nil else {
                throw conflict(at: target)
            }
            transfers.append(Transfer(source: source, destination: target))
        }

        let files = FileManager.default
        var completed: [Transfer] = []
        for transfer in transfers {
            do {
                if move {
                    try files.moveItem(at: transfer.source, to: transfer.destination)
                } else {
                    try files.copyItem(at: transfer.source, to: transfer.destination)
                }
                completed.append(transfer)
            } catch {
                return TransferResult(completed: completed, failure: error.localizedDescription)
            }
        }
        return TransferResult(completed: completed, failure: nil)
    }

    static func isUnderSelection(_ item: URL, paths: Set<String>) -> Bool {
        let itemPath = path(item)
        return paths.contains(itemPath) || containsSelectedParent(of: URL(filePath: itemPath), in: paths)
    }

    private static func containsSelectedParent(of source: URL, in paths: Set<String>) -> Bool {
        var parent = source.deletingLastPathComponent()
        while parent.path != "/" && !parent.path.isEmpty {
            if paths.contains(parent.path) { return true }
            parent.deleteLastPathComponent()
        }
        return false
    }

    private static func nameComponents(_ path: String, allowingDirectoryNavigation: Bool = false) throws -> [String] {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let last = components.last, last != ".", last != "..", !path.utf8.contains(0),
              components.allSatisfy({ !$0.isEmpty && (allowingDirectoryNavigation || ($0 != "." && $0 != "..")) }) else {
            throw WorktreeError.invalidName
        }
        return components
    }

    private static func writableDirectory(_ directory: URL, within root: URL?) throws -> URL {
        guard directory.isFileURL else { throw outside(directory) }
        let resolved = directory.resolvingSymlinksInPath().standardizedFileURL
        if let root {
            let boundary = root.resolvingSymlinksInPath().standardizedFileURL
            guard root.isFileURL, contains(directory, in: root), contains(resolved, in: boundary) else {
                throw outside(directory)
            }
        }
        guard let status = try itemStatus(at: resolved), (status.st_mode & S_IFMT) == S_IFDIR else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: resolved.path])
        }
        return resolved
    }

    private static func itemStatus(at url: URL) throws -> stat? {
        var status = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return EINVAL }
            return lstat(path, &status) == 0 ? 0 : errno
        }
        if result == ENOENT { return nil }
        guard result == 0 else { throw pathError(result, path: url.path) }
        return status
    }

    private static func makeDirectory(at url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return EINVAL }
            return mkdir(path, 0o777) == 0 ? 0 : errno
        }
        guard result == 0 else {
            if result == EEXIST { throw conflict(at: url) }
            throw pathError(result, path: url.path)
        }
    }

    private static func removeEmptyDirectories(_ directories: [URL]) {
        for directory in directories.reversed() {
            // Keep a directory if another process added content after it was created.
            _ = directory.withUnsafeFileSystemRepresentation { path in
                path.map { rmdir($0) } ?? -1
            }
        }
    }

    private static func conflict(at url: URL) -> CocoaError {
        CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
    }

    private static func pathError(_ code: Int32, path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }

    private static func outside(_ url: URL) -> WorktreeError { .outside(url.lastPathComponent) }

    private enum WorktreeError: LocalizedError {
        case invalidName
        case outside(String)
        case recursiveTransfer
        case itemChanged(URL)

        var errorDescription: String? {
            switch self {
            case .invalidName: return "Enter a valid name or relative path."
            case .outside(let name): return "“\(name)” is outside the open folder."
            case .recursiveTransfer: return "A folder can’t be placed inside itself."
            case .itemChanged(let url): return "The original item at “\(url.lastPathComponent)” was moved or replaced."
            }
        }
    }
}
