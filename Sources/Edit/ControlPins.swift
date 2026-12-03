import Foundation

enum ControlPin: Codable, Hashable, Sendable {
    case file(URL, canonicalURL: URL, identity: FileIdentity?)
    case scratch(UUID)
    case command(String)

    var isFile: Bool {
        if case .command = self { return false }
        return true
    }

    func matches(_ entry: ControlEntry) -> Bool {
        switch self {
        case let .command(id):
            return entry.fileURL == nil && entry.scratch == nil && entry.id == id
        case let .scratch(id):
            return entry.scratch?.id == id
        case .file:
            guard let url = entry.fileURL else { return false }
            return matchesFile(url, canonicalURL: entry.recent?.canonicalURL ?? url,
                               identity: entry.recent?.identity ?? entry.folderFileIdentity)
        }
    }

    func matches(_ recent: RecentFile) -> Bool {
        matchesFile(recent.url, canonicalURL: recent.canonicalURL, identity: recent.identity)
    }

    private func matchesFile(_ candidate: URL, canonicalURL: URL, identity: FileIdentity?) -> Bool {
        guard case let .file(pinned, pinnedCanonical, pinnedIdentity) = self else { return false }
        if let identity, identity == pinnedIdentity { return true }
        let path = candidate.path
        let canonicalPath = canonicalURL.path
        let pinnedPath = pinned.path
        let pinnedCanonicalPath = pinnedCanonical.path
        return path == pinnedPath || path == pinnedCanonicalPath
            || canonicalPath == pinnedPath || canonicalPath == pinnedCanonicalPath
    }
}

@MainActor
final class ControlPins {
    private struct Entry: Codable {
        let pin: ControlPin
        let projectPath: String?

        init(_ pin: ControlPin, projectPath: String?) {
            self.pin = pin
            if case .file = pin { self.projectPath = projectPath }
            else { self.projectPath = nil }
        }

        func isVisible(in projectPath: String?) -> Bool {
            if case .file = pin { return self.projectPath == projectPath }
            return true
        }
    }

    private static let key = "control-pins"
    private let defaults: UserDefaults?
    private var entries: [Entry] = []
    private(set) var needsProjectMigration = false

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let saved = defaults?.data(forKey: Self.key) else { return }
        let decoder = JSONDecoder()
        if let scoped = try? decoder.decode([Entry].self, from: saved) {
            entries = scoped
        } else if let legacy = try? decoder.decode([ControlPin].self, from: saved) {
            entries = legacy.map { Entry($0, projectPath: nil) }
            needsProjectMigration = true
        }
    }

    func migrateProjects(using worktrees: [URL]) {
        guard needsProjectMigration else { return }
        let roots = worktrees.sorted { $0.path.count > $1.path.count }
        entries = entries.map { entry in
            guard case let .file(url, canonical, _) = entry.pin else { return entry }
            let root = roots.first { WorktreeFileOperations.contains(url, in: $0) }
                ?? roots.first { WorktreeFileOperations.contains(canonical, in: $0) }
            return Entry(entry.pin, projectPath: root.map(WorktreeFileOperations.path))
        }
        needsProjectMigration = false
        persist()
    }

    func entries(in folder: URL?) -> [ControlPin] {
        let projectPath = folder.map(WorktreeFileOperations.path)
        return entries.compactMap { $0.isVisible(in: projectPath) ? $0.pin : nil }
    }

    func pin(matching entry: ControlEntry, in folder: URL?) -> ControlPin? {
        let projectPath = folder.map(WorktreeFileOperations.path)
        return entries.first { $0.isVisible(in: projectPath) && $0.pin.matches(entry) }?.pin
    }

    func toggle(_ pin: ControlPin, for entry: ControlEntry, in folder: URL?) {
        let projectPath = folder.map(WorktreeFileOperations.path)
        if let index = entries.firstIndex(where: { $0.isVisible(in: projectPath) && $0.pin.matches(entry) }) {
            entries.remove(at: index)
        } else {
            let index = pin.isFile ? entries.firstIndex(where: { !$0.pin.isFile }) : nil
            entries.insert(Entry(pin, projectPath: projectPath), at: index ?? entries.endIndex)
        }
        persist()
    }

    @discardableResult
    func reorderCommands(_ pins: [ControlPin]) -> Bool {
        let reordered = Set(pins)
        guard pins.count > 1, reordered.count == pins.count, pins.allSatisfy({ !$0.isFile }) else {
            return false
        }

        // Reordering a filtered list keeps the slots of pins outside that list.
        let slots = entries.indices.filter { reordered.contains(entries[$0].pin) }
        guard slots.count == pins.count,
              zip(slots, pins).contains(where: { entries[$0].pin != $1 }) else { return false }
        for (slot, pin) in zip(slots, pins) { entries[slot] = Entry(pin, projectPath: nil) }
        persist()
        return true
    }

    private func persist() {
        guard let defaults, let saved = try? JSONEncoder().encode(entries) else { return }
        defaults.set(saved, forKey: Self.key)
    }
}
