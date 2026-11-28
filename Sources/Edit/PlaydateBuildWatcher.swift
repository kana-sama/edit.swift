import CryptoKit
import Darwin
import Foundation

struct PlaydateBuildError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// An immutable local copy. A build tool may replace any part of the original PDX during USB upload.
final class PlaydateBuild: Sendable {
    let bundle: URL
    let signature: String

    private init(bundle: URL, signature: String) {
        self.bundle = bundle
        self.signature = signature
    }

    deinit {
        let directory = bundle.deletingLastPathComponent()
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: directory) }
    }

    static func capture(_ source: URL) throws -> PlaydateBuild {
        let fm = FileManager.default
        guard source.pathExtension.lowercased() == "pdx",
              source.lastPathComponent.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw PlaydateBuildError("Choose a compiled .pdx game.") }
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &dir), dir.boolValue else {
            throw PlaydateBuildError("Waiting for \(source.lastPathComponent) to be built.")
        }
        let temporary = fm.temporaryDirectory.appendingPathComponent("Edit-Playdate-\(UUID().uuidString)", isDirectory: true)
        let bundle = temporary.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        do {
            let copied = try fingerprint(source, copyingTo: bundle)
            guard ["pdex.bin", "main.pdz"].contains(where: {
                let values = try? bundle.appendingPathComponent($0).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
            }) else { throw PlaydateBuildError("Waiting for a device build containing pdex.bin or main.pdz.") }
            guard try fingerprint(source) == copied else { throw PlaydateBuildError("The game is still being built.") }
            return PlaydateBuild(bundle: bundle, signature: copied)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }

    /// Copy file data only. Resource forks and Finder metadata are not game assets on the FAT volume.
    private static func fingerprint(_ root: URL, copyingTo destination: URL? = nil) throws -> String {
        let fm = FileManager.default
        var tree = SHA256()
        func visit(_ dir: URL, relative: String, output: URL?) throws {
            if let output { try fm.createDirectory(at: output, withIntermediateDirectories: false) }
            let entries = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try Task.checkCancellation()
                let name = entry.lastPathComponent
                if name == ".DS_Store" || name.hasPrefix("._") { continue }
                let path = relative + name
                let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                let target = output?.appendingPathComponent(name)
                guard values.isSymbolicLink != true else { throw PlaydateBuildError("The game contains a symbolic link at \(path).") }
                tree.update(data: Data(path.utf8))
                tree.update(data: [0])
                if values.isDirectory == true {
                    tree.update(data: [1])
                    try visit(entry, relative: path + "/", output: target)
                } else if values.isRegularFile == true {
                    tree.update(data: [2])
                    if let target, copyfile(entry.path, target.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL)) != 0 {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: target.path])
                    }
                    let file = try FileHandle(forReadingFrom: target ?? entry)
                    defer { try? file.close() }
                    var hash = SHA256()
                    while let bytes = try file.read(upToCount: 256 * 1024), !bytes.isEmpty {
                        try Task.checkCancellation()
                        hash.update(data: bytes)
                    }
                    tree.update(data: Data(hash.finalize()))
                } else { throw PlaydateBuildError("Unsupported file in the game at \(path).") }
            }
        }
        try visit(root, relative: "", output: destination)
        return tree.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func bundleID(at url: URL) -> String? {
        guard let text = try? String(contentsOf: url.appendingPathComponent("pdxinfo"), encoding: .utf8) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == "bundleID" {
                let id = pair[1].trimmingCharacters(in: .whitespaces)
                if !id.isEmpty { return id }
            }
        }
        return nil
    }

    func install(in games: URL, checkMount: () throws -> Void = {}) throws {
        try checkMount()
        let fm = FileManager.default
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: games.path, isDirectory: &directory), directory.boolValue else {
            throw PlaydateBuildError("The Playdate volume has no Games folder.")
        }
        let target = games.appendingPathComponent(bundle.lastPathComponent, isDirectory: true)
        let nameKey = SHA256.hash(data: Data(bundle.lastPathComponent.lowercased().utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let work = games.appendingPathComponent(".edit-upload-\(nameKey)", isDirectory: true)
        let staged = work.appendingPathComponent("incoming")
        let previous = work.appendingPathComponent("previous")
        let receipt = work.appendingPathComponent("signature")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        // FAT does not guarantee directory exchange. Recover a swap interrupted by unplugging the cable.
        if fm.fileExists(atPath: previous.path) {
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: previous) }
            else { try fm.moveItem(at: previous, to: target) }
        }
        if fm.fileExists(atPath: staged.path) { try fm.removeItem(at: staged) }
        let exists = fm.fileExists(atPath: target.path)
        if exists {
            let old = try Self.fingerprint(target)
            if old == signature {
                try signature.write(to: receipt, atomically: true, encoding: .utf8)
                return
            }
            let sameID = Self.bundleID(at: bundle).map { $0 == Self.bundleID(at: target) } ?? false
            let previousInstall = try? String(contentsOf: receipt, encoding: .utf8)
            guard sameID || previousInstall == old else {
                throw PlaydateBuildError("Games/\(bundle.lastPathComponent) already belongs to another game.")
            }
        }
        defer { if fm.fileExists(atPath: staged.path) { try? fm.removeItem(at: staged) } }
        guard try Self.fingerprint(bundle, copyingTo: staged) == signature else {
            throw PlaydateBuildError("The copy on Playdate did not match the selected build.")
        }
        try checkMount()
        if exists { try fm.moveItem(at: target, to: previous) }
        do { try fm.moveItem(at: staged, to: target) }
        catch {
            if exists { try fm.moveItem(at: previous, to: target) }
            throw error
        }
        try signature.write(to: receipt, atomically: true, encoding: .utf8)
        if exists { try fm.removeItem(at: previous) }
    }
}

@MainActor
final class PlaydateBuildWatcher {
    private let source: URL
    private let changed: (Result<PlaydateBuild, Error>) -> Void
    private var events: FileSystemEvents?
    private var preparation: Task<Void, Never>?

    init(source: URL, changed: @escaping (Result<PlaydateBuild, Error>) -> Void) {
        self.source = source.standardizedFileURL
        self.changed = changed
        observe()
        schedule()
    }

    private func observe() {
        let fm = FileManager.default
        var directory = source.deletingLastPathComponent()
        while !fm.fileExists(atPath: directory.path), directory.path != "/" {
            directory = directory.deletingLastPathComponent()
        }
        events = FileSystemEvents(directory: directory) { [weak self] batch in
            guard let self else { return }
            if batch.contains(where: \.requiresRescan) {
                self.observe()
                self.schedule()
            } else if batch.contains(where: { event in
                let path = URL(fileURLWithPath: event.path).standardizedFileURL.path
                return path == self.source.path || path.hasPrefix(self.source.path + "/") || self.source.path.hasPrefix(path + "/")
            }) { self.schedule() }
        }
    }

    private func schedule() {
        preparation?.cancel()
        let source = source
        preparation = Task { [weak self] in
            // Recheck a partially written output even when the final write was in the same FSEvents batch.
            for delay in [500, 750, 1_500] {
                do {
                    try await Task.sleep(for: .milliseconds(delay))
                    let work = Task.detached(priority: .utility) { try PlaydateBuild.capture(source) }
                    let build = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    try Task.checkCancellation()
                    self?.changed(.success(build))
                    return
                } catch {
                    if Task.isCancelled { return }
                    self?.changed(.failure(error))
                }
            }
        }
    }

    isolated deinit { preparation?.cancel() }
}
