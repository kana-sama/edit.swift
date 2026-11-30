import Foundation

@MainActor
enum PlaydateDeploymentCheck {
    static func run() async throws {
        try await checkEjection()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Edit-PDX-check-\(UUID())").resolvingSymlinksInPath()
        let source = root.appendingPathComponent("build/An Example.pdx", isDirectory: true)
        let games = root.appendingPathComponent("Games", isDirectory: true)
        try fm.createDirectory(at: games, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try checkCrashReports(at: root)

        func writeGame(_ directory: URL, id: String?, code: String) throws {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try ("name=Example\n" + (id.map { "bundleID=\($0)\n" } ?? "")).write(to: directory.appendingPathComponent("pdxinfo"), atomically: true, encoding: .utf8)
            try Data(code.utf8).write(to: directory.appendingPathComponent("pdex.bin"), options: .atomic)
        }
        let identifier = "dev.edit.deploycheck"
        try writeGame(source, id: identifier, code: "one")
        var builds: [PlaydateBuild] = []
        let watcher = PlaydateBuildWatcher(source: source) { if case .success(let build) = $0 { builds.append(build) } }
        defer { withExtendedLifetime(watcher) {} }
        func waitForBuild(_ code: String) async throws -> PlaydateBuild {
            let deadline = ContinuousClock.now + .seconds(6)
            repeat {
                if let last = builds.last,
                   try Data(contentsOf: last.bundle.appendingPathComponent("pdex.bin")) == Data(code.utf8) { return last }
                try await Task.sleep(for: .milliseconds(40))
            } while ContinuousClock.now < deadline
            throw PlaydateBuildError("Did not observe PDX build \(code).")
        }
        let one = try await waitForBuild("one")
        try one.install(in: games)
        let target = games.appendingPathComponent(source.lastPathComponent)
        let targetCode = target.appendingPathComponent("pdex.bin")
        try Data("two".utf8).write(to: source.appendingPathComponent("pdex.bin"), options: .atomic)
        let two = try await waitForBuild("two")
        try two.install(in: games)
        guard try Data(contentsOf: targetCode) == Data("two".utf8) else { throw PlaydateBuildError("The device copy was not updated.") }

        let replacement = root.appendingPathComponent("replacement")
        try writeGame(replacement, id: identifier, code: "three")
        try fm.moveItem(at: source, to: root.appendingPathComponent("old"))
        try fm.moveItem(at: replacement, to: source)
        let three = try await waitForBuild("three")
        var mountChecks = 0
        do {
            try three.install(in: games) {
                mountChecks += 1
                if mountChecks == 2 { throw PlaydateBuildError("Fixture disconnected") }
            }
            throw CocoaError(.fileWriteUnknown)
        } catch is PlaydateBuildError { }
        guard try Data(contentsOf: targetCode) == Data("two".utf8) else { throw PlaydateBuildError("Incomplete upload replaced the installed game.") }
        try writeGame(target, id: "unrelated.game", code: "keep")
        do {
            try three.install(in: games)
            throw CocoaError(.fileWriteUnknown)
        } catch is PlaydateBuildError { }
        guard try Data(contentsOf: targetCode) == Data("keep".utf8) else { throw PlaydateBuildError("Unrelated installed game changed.") }

        // An identical game that predates Edit can be adopted even if it has no bundle ID.
        try writeGame(target, id: nil, code: "anonymous")
        try writeGame(source, id: nil, code: "anonymous")
        try PlaydateBuild.capture(source).install(in: games)
        try writeGame(source, id: nil, code: "new anonymous")
        try PlaydateBuild.capture(source).install(in: games)
        guard try Data(contentsOf: targetCode) == Data("new anonymous".utf8) else { throw PlaydateBuildError("Could not update the adopted game.") }
    }

    private static func checkCrashReports(at mount: URL) throws {
        let crash = mount.appendingPathComponent("crashlog.txt")
        let errors = mount.appendingPathComponent("errorlog.txt")
        try """
        --- crash at 2026/11/29 11:28:38---
        registers

        --- forced reset at 2026/11/30 14:36:25---
        reset registers
        """.write(to: crash, atomically: true, encoding: .utf8)
        let baseline = PlaydateCrashReports(at: mount)
        guard baseline.entries.first?.text.hasSuffix("registers") == true,
              baseline.entries.first?.text.contains("forced reset") == false else {
            throw PlaydateBuildError("Keep the native crash report separate from a later manual reset.")
        }
        try "2026/11/30 14:37:08\r\n/Games/Probe.pdx\r\nRun loop stalled for more than 10 seconds\r\n"
            .write(to: errors, atomically: true, encoding: .utf8)
        let mounted = PlaydateCrashReports(at: mount)
        let new = mounted.newEntries(since: baseline)
        guard new.count == 1, new.first?.file == "errorlog.txt",
              new.first?.text.contains("Run loop stalled") == true,
              mounted.newEntries(since: nil) == new, mounted.newEntries(since: mounted).isEmpty else {
            throw PlaydateBuildError("Show the fresh watchdog entry once, alongside an older device log.")
        }
    }

    private static func checkEjection() async throws {
        let busy = "The volume is in use."
        var attempts = 0
        try await PlaydateDisk.ejectWithRetry(delays: [.zero, .zero]) {
            attempts += 1
            return attempts < 3 ? busy : nil
        }
        guard attempts == 3 else { throw PlaydateBuildError("Retry ejection until macOS releases the disk.") }

        attempts = 0
        do {
            try await PlaydateDisk.ejectWithRetry(delays: [.zero, .zero]) {
                attempts += 1
                return busy
            }
            throw CocoaError(.fileWriteUnknown)
        } catch {
            guard attempts == 3, error.localizedDescription.contains(busy) else { throw error }
        }

        attempts = 0
        let disconnected = "The original disk is gone."
        do {
            try await PlaydateDisk.ejectWithRetry(delays: [.zero, .zero]) {
                attempts += 1
                if attempts == 1 { return busy }
                throw PlaydateBuildError(disconnected)
            }
            throw CocoaError(.fileWriteUnknown)
        } catch {
            guard attempts == 2, error.localizedDescription == disconnected else { throw error }
        }
    }
}
