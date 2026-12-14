import Foundation

/// All open Brewfiles describe the same machine. Share probes and serialize confirmed operations.
@MainActor
final class BrewState {
    typealias Kind = Brewfile.Kind
    private let observers = NSHashTable<EditorBrewfile>.weakObjects()
    private var lastRefresh: ContinuousClock.Instant?
    private(set) var inventories: [Kind: BrewInventory] = [:]
    private(set) var errors: [Kind: String] = [:]
    private(set) var pending: Set<Kind> = []
    private(set) var checking: Set<Kind> = []
    private(set) var progress: String?
    private(set) var failure: String?
    private var revision = 0
    var run: (BrewCommand) async throws -> JJCommand.Output

    init(isolated: Bool) {
        run = { command in
            guard !isolated else { throw BrewCommand.Failure("No package manager fixture.") }
            return try await command.run()
        }
    }

    func observe(_ editor: EditorBrewfile) {
        observers.add(editor)
        refreshIfNeeded()
    }

    func refreshIfNeeded() {
        if let lastRefresh, lastRefresh.duration(to: .now) < .seconds(30) { return }
        refresh()
    }

    func refresh(afterFailure: String? = nil) {
        guard progress == nil, pending.isEmpty else { return }
        failure = afterFailure
        revision += 1
        let current = revision
        lastRefresh = .now
        pending = Set(Kind.allCases)
        checking = []
        errors = [:]
        notify()
        Task {
            do {
                let info = try await run(BrewCommand(arguments: ["brew", "info", "--installed", "--json=v2"]))
                let result = try await Task.detached { try BrewInventory.homebrew(info.stdout) }.value
                inventories.merge(result) { _, new in new }
            } catch {
                for kind in [Kind.brew, .cask] { unavailable(kind, error) }
            }
            pending.subtract([.brew, .cask])
            notify()
        }
        for kind in [Kind.cargo, .npm, .uv] {
            Task {
                do {
                    let dump = try await run(BrewCommand(arguments: ["brew", "bundle", "dump", "--file=-",
                                                                     "--no-describe", "--\(kind.rawValue)"]))
                    let items = try BrewInventory.dump(dump.stdout, kind: kind)
                    inventories[kind] = items
                    if !items.installed.isEmpty {
                        checking.insert(kind)
                        Task { await checkUpdates(kind, items: items, revision: current) }
                    }
                } catch { unavailable(kind, error) }
                pending.remove(kind)
                notify()
            }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard revision == current, !pending.isEmpty else { return }
            for kind in pending { inventories[kind] = nil }
            notify()
        }
    }

    private func unavailable(_ kind: Kind, _ error: Error) {
        inventories[kind] = nil
        errors[kind] = error.localizedDescription
    }

    private func checkUpdates(_ kind: Kind, items: BrewInventory, revision: Int) async {
        var updated = items
        do {
            let output = try await run(BrewCommand(arguments: ["brew", "bundle", "check", "--verbose"],
                                                   packages: items.installed.map(\.package)))
            updated.markOutdated(output)
        } catch { updated.warning = error.localizedDescription }
        guard self.revision == revision else { return }
        inventories[kind] = updated
        checking.remove(kind)
        notify()
    }

    func perform(_ action: BrewCommand.Action, packages: [Brewfile.Package]) {
        guard pending.isEmpty, progress == nil, !packages.isEmpty else { return }
        revision += 1
        failure = nil
        checking = []
        let commands = BrewCommand.commands(action, packages)
        progress = "\(action.rawValue) \(packages.count == 1 ? packages[0].name : "\(packages.count) packages")…"
        notify()
        Task {
            do {
                for command in commands { _ = try await run(command) }
            } catch { failure = error.localizedDescription }
            progress = nil
            refresh(afterFailure: failure)
        }
    }

    private func notify() {
        for editor in observers.allObjects { editor.inventoryChanged(revision: revision) }
    }
}
