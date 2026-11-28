import AppKit
import ApplicationServices
import Carbon
import Darwin

@MainActor
enum PlaydateNavigationCheck {
    static func run() async throws {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            throw Failure("Accessibility access is required to run the live navigation check.")
        }

        let runtime = PlaydateRuntime()
        var runtimeFailure: String?
        runtime.onFailure = { runtimeFailure = $0 }
        defer { runtime.stop(immediately: true) }
        let visibility = PlaydateWindowCheck(runtime: runtime)
        defer { visibility.stop() }

        let sdk = try PlaydateSession.installedSDK()
        let pid = try await runtime.start(using: sdk)
        try visibility.verify()
        guard let app = NSRunningApplication(processIdentifier: pid), let session = runtime.sessionDirectoryForCheck else {
            throw Failure("The SDK session did not start.")
        }
        let system = session.appending(path: "SDK/Disk/System")
        let preferences = system.appending(path: "Data/launcherprefs.json")
        try await wait(for: "The launcher did not initialize its temporary disk.") {
            FileManager.default.fileExists(atPath: preferences.path)
        }
        try await Task.sleep(for: .milliseconds(600))
        try await press(kVK_DownArrow, in: runtime)
        try await press(kVK_ANSI_S, in: runtime)
        try await wait(for: "A did not open the System group. \(description(at: preferences))") {
            let current = selection(at: preferences)
            return current?.selectedGroupName == "System" && current?.selectedGamePath == "/System/GameLibrary.pdx"
        }
        // Highlighting a card reads its artwork. Launching it reads the executable.
        let executable = system.appending(path: "GameLibrary.pdx/main.pdz").resolvingSymlinksInPath()
        guard executable.path.hasPrefix(session.resolvingSymlinksInPath().path + "/") else {
            throw Failure("The Game Library executable must be inside this session's disposable disk.")
        }
        let baseline = timespec(tv_sec: 86_400, tv_nsec: 0)
        let times = [baseline, timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))]
        guard utimensat(AT_FDCWD, executable.path, times, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw Failure("Could not mark the disposable Game Library executable for the read check.")
        }
        try await press(kVK_ANSI_S, in: runtime)
        try await wait(for: "A did not launch the selected Game Library executable. \(description(at: preferences))") {
            var info = stat()
            return lstat(executable.path, &info) == 0 && info.st_atimespec.tv_sec > baseline.tv_sec
        }
        try await Task.sleep(for: .seconds(2))
        guard runtime.processIdentifier == pid, !app.isTerminated, runtimeFailure == nil else {
            throw Failure(runtimeFailure ?? "Game Library did not keep running.")
        }
        try visibility.verify(requireSource: true)
        runtime.stop(immediately: true)
        try await wait(for: "The simulator or its temporary disk survived the check.") {
            app.isTerminated && !FileManager.default.fileExists(atPath: session.path)
        }
    }

    private struct Selection: Decodable {
        let selectedGroupName: String?
        let selectedGamePath: String?
    }

    private static func selection(at url: URL) -> Selection? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Selection.self, from: data)
    }

    private static func description(at url: URL) -> String {
        let current = selection(at: url)
        return "Selected group \(current?.selectedGroupName ?? "unknown"), path \(current?.selectedGamePath ?? "unknown")."
    }

    private static func press(_ key: Int, in runtime: PlaydateRuntime) async throws {
        let code = CGKeyCode(key)
        runtime.key(code, down: true)
        try await Task.sleep(for: .milliseconds(140))
        runtime.key(code, down: false)
        // The launcher saves selection before its transition finishes accepting input.
        try await Task.sleep(for: .milliseconds(1250))
    }

    private static func wait(for message: @autoclosure () -> String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(message()) }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
