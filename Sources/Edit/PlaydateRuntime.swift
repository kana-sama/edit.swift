import AppKit
import Carbon

struct PlaydateSession {
    let directory: URL
    let simulator: URL
    var sdk: URL { directory.appending(path: "SDK") }

    static func installedSDK() throws -> URL {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let configured = try? String(contentsOf: home.appending(path: ".Playdate/config"), encoding: .utf8)
        let sdkRoot = configured?.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            return fields.count == 2 && fields[0] == "SDKRoot" ? String(fields[1]) : nil
        }.first
        let candidates: [String?] = [
            ProcessInfo.processInfo.environment["PLAYDATE_SDK_PATH"], sdkRoot,
            home.appending(path: "Developer/PlaydateSDK").path,
            "/opt/homebrew/libexec/playdate-sdk", "/usr/local/libexec/playdate-sdk",
        ]
        let appName = "bin/Playdate Simulator.app"
        guard let installed = candidates.compactMap({ $0 }).map({ URL(filePath: $0) }).first(where: {
            files.isExecutableFile(atPath: $0.appending(path: appName + "/Contents/MacOS/Playdate Simulator").path)
                && files.fileExists(atPath: $0.appending(path: "Disk/System/Launcher.pdx/main.pdz").path)
        }) else {
            throw NSError(domain: "Playdate", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Playdate SDK was not found. Install the SDK or set PLAYDATE_SDK_PATH.",
            ])
        }

        return installed
    }

    static func prepare(using installed: URL) throws -> Self {
        let files = FileManager.default
        let session = Self(directory: files.temporaryDirectory.appending(path: "Edit-Playdate-\(UUID())"),
                           simulator: installed.appending(path: "bin/Playdate Simulator.app"))
        do {
            for path in ["SDK/Disk/System/Data", "SDK/Disk/Data", "SDK/Disk/Games", "SDK/Disk/Shared", "SDK/Disk/Screenshots",
                         "Library/Preferences", ".Playdate"] {
                try files.createDirectory(at: session.directory.appending(path: path),
                                          withIntermediateDirectories: true)
            }
            // The launcher rebuilds its database in System/Data. The other System entries contain the SDK apps and assets.
            let system = installed.appending(path: "Disk/System")
            for item in try files.contentsOfDirectory(at: system, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            where item.lastPathComponent != "Data" {
                try files.copyItem(at: item.resolvingSymlinksInPath(),
                                   to: session.sdk.appending(path: "Disk/System").appending(path: item.lastPathComponent))
            }
            for item in try files.contentsOfDirectory(at: installed, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            where item.lastPathComponent != "Disk" {
                try files.createSymbolicLink(at: session.sdk.appending(path: item.lastPathComponent), withDestinationURL: item)
            }
            try "SDKRoot\t\(session.sdk.path)\n".write(
                to: session.directory.appending(path: ".Playdate/config"), atomically: true, encoding: .utf8)
            let release = try String(contentsOf: installed.appending(path: "VERSION.txt"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let settings = """
                KeyLayout=0
                PauseInBackground=0
                ShowPerfWarning=0
                ShowElist=0
                ShowDeviceControls=0
                ShowConsole=1
                SimulateDeviceAppearance=1
                Zoom=1
                Rotation=0
                [LastUsed]
                Release=\(release)
                """
            try settings.write(to: session.directory.appending(path: "Library/Preferences/com.panic.Playdate Simulator.ini"),
                               atomically: true, encoding: .utf8)
            return session
        } catch {
            session.remove()
            throw error
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
final class PlaydateRuntime {
    private static let controlCharacters: [CGKeyCode: String] = [CGKeyCode(kVK_ANSI_A): "a", CGKeyCode(kVK_ANSI_S): "s"]
    private var launchID: UUID?
    private var running: (app: NSRunningApplication, session: PlaydateSession)?
    private var screenObserver: NSObjectProtocol?
    private var stateMonitor: Task<Void, Never>?
    var onFailure: ((String) -> Void)?
    var processIdentifier: pid_t? { running?.app.processIdentifier }
#if EDIT_AGENT_CHECKS
    var sessionDirectoryForCheck: URL? { running?.session.directory }
#endif

    func start(using sdk: URL) async throws -> pid_t {
        stop()
        let id = UUID()
        launchID = id
        let session = try await Task.detached { try PlaydateSession.prepare(using: sdk) }.value
        let app: NSRunningApplication
        do {
            guard id == launchID, !Task.isCancelled else { throw CancellationError() }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            config.createsNewApplicationInstance = true
            config.addsToRecentItems = false
            config.promptsUserIfNeeded = false
            config.environment = ["HOME": session.directory.path, "CFFIXED_USER_HOME": session.directory.path,
                                  "PLAYDATE_SDK_PATH": session.sdk.path]
            config.arguments = [session.sdk.appending(path: "Disk/System/Launcher.pdx").path]
            app = try await NSWorkspace.shared.openApplication(at: session.simulator, configuration: config)
        } catch {
            session.remove()
            throw error
        }
        guard id == launchID, !Task.isCancelled else {
            Self.shutDown(app, session: session)
            throw CancellationError()
        }
        running = (app, session)
        do {
            let source = try await PlaydateSourceWindow.prepare(app) { id == self.launchID }
            stateMonitor = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self, self.launchID == id else { return }
                    let exited = app.isTerminated
                    if exited || source.deviceTitle?.hasSuffix(" (Paused)") == true {
                        self.stop(immediately: true)
                        self.onFailure?(exited ? "The Playdate Simulator stopped. Reopen the launcher to continue."
                                       : "The Playdate SDK paused this app. Reopen the launcher to continue.")
                        return
                    }
                }
            }
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.launchID == id, !source.isParked else { return }
                    do {
                        try source.place()
                    } catch {
                        app.hide()
                        self.stop(immediately: true)
                        self.onFailure?(error.localizedDescription)
                    }
                }
            }
        } catch {
            if id == launchID { stop(immediately: true) }
            throw error
        }
        return app.processIdentifier
    }

    func key(_ code: CGKeyCode, down: Bool) {
        guard let app = running?.app, !app.isTerminated,
              let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
        event.flags = []
        // wxWidgets reads the character as well as the physical key. Keep simulator controls
        // working when the active macOS input source uses a different alphabet.
        if var character = Self.controlCharacters[code]?.utf16.first {
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &character)
        }
        event.postToPid(app.processIdentifier)
    }

    func stop(immediately: Bool = false) {
        launchID = nil
        stateMonitor?.cancel()
        stateMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        guard let running else { return }
        self.running = nil
        if immediately {
            Self.signal(running.app, SIGKILL)
            running.session.remove()
        } else {
            Self.shutDown(running.app, session: running.session)
        }
    }

    private static func shutDown(_ app: NSRunningApplication, session: PlaydateSession) {
        guard !app.isTerminated else { session.remove(); return }
        Self.signal(app, SIGTERM)
        Task {
            for _ in 0..<20 where !app.isTerminated {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !app.isTerminated { Self.signal(app, SIGKILL) }
            session.remove()
        }
    }

    // LaunchServices can decline to terminate another app. Signal only the
    // specific application instance created with this disposable SDK disk.
    private static func signal(_ app: NSRunningApplication, _ value: Int32) {
        let pid = app.processIdentifier
        guard pid > 0, !app.isTerminated, NSRunningApplication(processIdentifier: pid) == app else { return }
        _ = Darwin.kill(pid, value)
    }
}
