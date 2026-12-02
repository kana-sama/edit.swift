import DiskArbitration
import Foundation
import IOKit

/// Retain the pending build when deployment needs the device to return to serial mode.
private struct PlaydateReconnectError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

struct PlaydateDisk: Sendable {
    struct USBIdentity: Equatable, Sendable {
        let location: UInt32
        let serial: String
    }

    let mount: URL
    private let identity: USBIdentity
    private let wholeName: String
    let mediaID: UInt64

    /// USB devices get a new registry entry when switching modes, but keep their physical port location.
    private static func usbIdentity(of service: io_object_t) -> USBIdentity? {
        var entry = service
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        while entry != IO_OBJECT_NULL {
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0,
               let value = IORegistryEntryCreateCFProperty(entry, "locationID" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber,
               let serial = IORegistryEntryCreateCFProperty(entry, "USB Serial Number" as CFString, nil, 0)?.takeRetainedValue() as? String {
                return USBIdentity(location: value.uint32Value, serial: serial)
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(entry)
            entry = parent
        }
        return nil
    }

    static func identity(ofPort port: String) throws -> USBIdentity {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == KERN_SUCCESS
        else { throw PlaydateBuildError("Could not locate the connected USB device.") }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(entry) }
            if let path = IORegistryEntryCreateCFProperty(entry, "IOCalloutDevice" as CFString, nil, 0)?.takeRetainedValue() as? String,
               path == port, let identity = usbIdentity(of: entry) { return identity }
        }
        throw PlaydateReconnectError("Playdate disconnected before the build could be uploaded.")
    }

    static func mounted(for identity: USBIdentity) -> PlaydateDisk? {
        guard let session = DASessionCreate(nil) else { return nil }
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        for url in volumes {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsLocal == true,
                  values.volumeName?.uppercased() == "PLAYDATE",
                  let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL),
                  let whole = DADiskCopyWholeDisk(disk),
                  let name = DADiskGetBSDName(whole) else { continue }
            let media = DADiskCopyIOMedia(whole)
            guard media != IO_OBJECT_NULL else { continue }
            defer { IOObjectRelease(media) }
            var id: UInt64 = 0
            if usbIdentity(of: media) == identity, IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS {
                return Self(mount: url, identity: identity, wholeName: String(cString: name), mediaID: id)
            }
        }
        return nil
    }

    static func wait(for identity: USBIdentity, timeout: Duration = .seconds(35)) async throws -> PlaydateDisk {
        let deadline = ContinuousClock.now + timeout
        repeat {
            if let disk = mounted(for: identity) { return disk }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        throw PlaydateReconnectError("Playdate’s USB data disk did not mount.")
    }

    func checkMount() throws {
        guard let current = Self.mounted(for: identity), current.mediaID == mediaID, current.mount == mount else {
            throw PlaydateReconnectError("Playdate was disconnected during the upload.")
        }
    }

    func eject() async throws {
        try await Self.ejectWithRetry {
            try await Task.detached(priority: .utility) {
                // An ejection can unmount the volume before failing. Check the underlying
                // disk so a retry still works and can detect a reused BSD name.
                let media = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, wholeName))
                guard media != IO_OBJECT_NULL else { throw PlaydateReconnectError("Playdate’s data disk disconnected before ejection.") }
                defer { IOObjectRelease(media) }
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS, id == mediaID else {
                    throw PlaydateReconnectError("Playdate’s data disk disconnected before ejection.")
                }
            }.value
            do {
                let output = try await JJCommand.run(URL(fileURLWithPath: "/usr/sbin/diskutil"),
                                                     arguments: ["eject", "/dev/" + wholeName],
                                                     in: FileManager.default.temporaryDirectory, limit: 64 * 1024, timeout: 25)
                guard output.status != 0 else { return nil }
                return String(decoding: output.stderr + output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch JJCommand.Failure.timedOut {
                throw PlaydateReconnectError("macOS timed out while ejecting Playdate’s data disk.")
            } catch {
                throw PlaydateReconnectError("Could not eject Playdate. \(error.localizedDescription)")
            }
        }
    }

    nonisolated(nonsending) static func ejectWithRetry(
        delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)],
        attempt: () async throws -> String?
    ) async throws {
        // Spotlight can temporarily hold the newly mounted volume open.
        var delays = delays.makeIterator()
        while let reason = try await attempt() {
            guard let delay = delays.next() else {
                throw PlaydateReconnectError("Could not eject Playdate. \(reason)")
            }
            try await Task.sleep(for: delay)
        }
    }
}

struct PlaydateStatus: Equatable {
    enum Activity {
        case ready, disconnected, connecting, uploading, downloading, starting, warning
    }
    static let waiting = Self(message: "Waiting for Playdate", activity: .disconnected)
    let message: String
    let activity: Activity
}

@MainActor
final class PlaydateGameDeployment {
    private enum CrashReconnect {
        case none, unresponsive, disconnected
    }

    private struct BuildKey: Equatable {
        let port: String
        let name: String
        let signature: String
    }

    private let device: PlaydateDevice
    private let onStatus: (PlaydateStatus) -> Void
    private let onLog: (String) -> Void
    private var active = true
    private var watcher: PlaydateBuildWatcher?
    private var build: PlaydateBuild?
    private var installed: BuildKey?
    private var running: BuildKey?
    private var failed: BuildKey?
    private var lastLaunch: BuildKey?
    private var crashedSignature: String?
    private var holdNextBuild = false
    private var requestedCrashDisk = false
    private var crashReconnect: CrashReconnect = .none
    private var diskMonitor: Task<Void, Never>?
    private var monitoredDevice: PlaydateDisk.USBIdentity?
    private var observedMedia: UInt64?
    private var crashReports: PlaydateCrashReports?
    private var deploymentError: String?
    private var connectionStatus = PlaydateStatus.waiting
    private var status = PlaydateStatus.waiting
    private var selection = UUID()
    private(set) var isDeploying = false

    var canRestart: Bool {
        guard let installed else { return false }
        return active && !isDeploying && device.ready && device.portPath == installed.port
    }

    func restart() {
        guard canRestart, let installed else { return }
        crashedSignature = nil
        start(installed)
    }

    init(device: PlaydateDevice, onLog: @escaping (String) -> Void, onStatus: @escaping (PlaydateStatus) -> Void) {
        self.device = device
        self.onLog = onLog
        self.onStatus = onStatus
    }

    deinit { diskMonitor?.cancel() }

    private func report(_ message: String, _ activity: PlaydateStatus.Activity) {
        status = PlaydateStatus(message: message, activity: activity)
        onStatus(status)
    }

    private func reportResult() {
        if let deploymentError { report(deploymentError, .warning) }
        else { onStatus(status) }
    }

    func select(_ gameURL: URL?) {
        selection = UUID()
        active = true
        watcher = nil
        build = nil
        installed = nil
        running = nil
        failed = nil
        lastLaunch = nil
        crashedSignature = nil
        holdNextBuild = false
        crashReconnect = .none
        deploymentError = nil
        guard let gameURL else {
            report(connectionStatus.message, connectionStatus.activity)
            return
        }
        let selection = self.selection
        if device.ready { report("Watching \(gameURL.lastPathComponent)…", .starting) }
        else { report(connectionStatus.message, connectionStatus.activity) }
        watcher = PlaydateBuildWatcher(source: gameURL) { [weak self] result in
            guard let self, self.selection == selection else { return }
            switch result {
            case .success(let build):
                if self.build?.signature != build.signature { self.failed = nil }
                self.build = build
                if self.holdNextBuild {
                    self.crashedSignature = build.signature
                    self.holdNextBuild = false
                }
                if self.device.ready { self.startIfReady() }
                else if !self.isDeploying, !self.device.connected, self.observedMedia == nil {
                    if let error = self.deploymentError { self.report(error, .warning) }
                    else { self.report(self.connectionStatus.message, self.connectionStatus.activity) }
                }
            case .failure(let error):
                self.build = nil
                self.report(self.deploymentError ?? error.localizedDescription, .warning)
            }
        }
    }

    func stop() {
        select(nil)
        active = false
        stopObservingDisk()
    }

    func stopObservingDisk() {
        diskMonitor?.cancel()
        diskMonitor = nil
        monitoredDevice = nil
        observedMedia = nil
        crashReports = nil
        requestedCrashDisk = false
        crashReconnect = .none
    }

    func deviceConnectionChanged(_ connected: Bool, status: String) {
        let activity: PlaydateStatus.Activity
        switch device.usbStatus {
        case .ready: activity = .ready
        case .unresponsive, .crashed: activity = .warning
        case nil: activity = connected ? .connecting : .disconnected
        }
        connectionStatus = .init(message: status, activity: activity)
        if let identity = device.identity, let port = device.portPath { observeDisk(for: identity, port: port) }
        if device.ready {
            requestedCrashDisk = false
            if crashReconnect == .unresponsive { crashReconnect = .none }
        }
        guard !isDeploying else { return }
        if device.usbStatus == .unresponsive, lastLaunch != nil { crashReconnect = .unresponsive }
        if !connected {
            if crashReconnect == .unresponsive { crashReconnect = .disconnected }
            running = nil
            if let installed, installed.signature != crashedSignature { self.installed = nil }
            failed = nil
            if observedMedia != nil { return }
        }
        if device.usbStatus == .crashed || (device.ready && crashReconnect == .disconnected) {
            if device.identity == nil { report("Playdate reported a crash. Hold Left + Lock + Menu on the device.", .warning) }
            else { recoverCrashIfReady() }
        } else {
            if device.ready { observedMedia = nil }
            if let deploymentError { report(deploymentError, .warning) }
            else { report(status, activity) }
            startIfReady()
        }
    }

    private func startIfReady() {
        guard active, !isDeploying, device.ready, crashReconnect != .disconnected, let build, let port = device.portPath,
              build.signature != crashedSignature else { return }
        let key = BuildKey(port: port, name: build.bundle.lastPathComponent, signature: build.signature)
        guard running != key, failed != key else { return }
        start(key, uploading: installed == key ? nil : build)
    }

    private func start(_ key: BuildKey, uploading build: PlaydateBuild? = nil) {
        let revision = selection
        let watchedSignature = self.build?.signature
        func stillCurrent() -> Bool { selection == revision && self.build?.signature == watchedSignature }
        deploymentError = nil
        isDeploying = true
        report(build == nil ? "Starting \(key.name)…" : "Uploading \(key.name)…", build == nil ? .starting : .uploading)
        Task {
            do {
                if let build {
                    try await upload(build, port: key.port, revision: revision)
                    if selection == revision { installed = key }
                    if stillCurrent() { report("Starting \(key.name)…", .starting) }
                }
                if stillCurrent() {
                    try await waitForSerial(key.port)
                    if stillCurrent() {
                        try await device.run(gamePath: "/Games/" + key.name)
                        if selection == revision {
                            running = key
                            lastLaunch = key
                            if failed == key { failed = nil }
                            status = PlaydateStatus(message: "Running \(key.name)", activity: .ready)
                        }
                    }
                }
            } catch {
                if stillCurrent() {
                    if !(error is PlaydateReconnectError) { failed = key }
                    deploymentError = error.localizedDescription
                }
            }
            isDeploying = false
            if active { reportResult() }
            recoverCrashIfReady()
            if !stillCurrent() { startIfReady() }
        }
    }

    private func waitForSerial(_ port: String) async throws {
        let deadline = ContinuousClock.now + .seconds(35)
        while !device.ready || device.portPath != port {
            if device.usbStatus == .crashed { throw PlaydateReconnectError("Playdate reported a crash.") }
            guard active else { throw CancellationError() }
            if ContinuousClock.now >= deadline { throw PlaydateReconnectError("Waiting for Playdate to reconnect after upload.") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func upload(_ build: PlaydateBuild, port: String, revision: UUID) async throws {
        let identity = try await Task.detached(priority: .utility) { try PlaydateDisk.identity(ofPort: port) }.value
        guard selection == revision, self.build?.signature == build.signature else { throw CancellationError() }
        // Once disk mode has been requested, finish ejection even if the panel closes or another game is selected.
        defer { if active { device.start(expectedPort: port) } }
        try await device.enterDataDisk()
        if selection == revision { report("Waiting for Playdate’s data disk…", .connecting) }
        let disk = try await Task.detached(priority: .utility) { try await PlaydateDisk.wait(for: identity) }.value
        _ = readReports(await Task.detached(priority: .utility) { PlaydateCrashReports(at: disk.mount) }.value, showFirst: false)
        let installation: Result<Void, Error>
        do {
            guard selection == revision, self.build?.signature == build.signature else { throw CancellationError() }
            report("Copying \(build.bundle.lastPathComponent)…", .uploading)
            try await Task.detached(priority: .utility) {
                try build.install(in: disk.mount.appendingPathComponent("Games", isDirectory: true), checkMount: disk.checkMount)
            }.value
            installation = .success(())
        } catch {
            installation = .failure(error)
        }
        if selection == revision { report("Ejecting Playdate…", .connecting) }
        do { try await disk.eject() }
        catch {
            deploymentError = error.localizedDescription
            throw error
        }
        try installation.get()
    }

    private func markCrashedBuild() {
        crashedSignature = lastLaunch?.signature ?? build?.signature
        holdNextBuild = crashedSignature == nil && watcher != nil
        running = nil
        installed = lastLaunch
    }

    private func readReports(_ reports: PlaydateCrashReports, showFirst: Bool) -> Bool {
        let previous = crashReports
        crashReports = reports
        guard previous != nil || showFirst else { return false }
        let entries = reports.newEntries(since: previous)
        for entry in entries {
            onLog("Playdate · \(entry.file)\n\(entry.text)")
        }
        return !entries.isEmpty
    }

    private func recoverCrashIfReady() {
        let confirmedCrash = device.usbStatus == .crashed
        let restartedAfterHang = device.ready && crashReconnect == .disconnected
        guard active, !isDeploying, confirmedCrash || restartedAfterHang, !requestedCrashDisk,
              let identity = device.identity else { return }
        crashReconnect = .none
        requestedCrashDisk = true
        if confirmedCrash { markCrashedBuild() }
        isDeploying = true
        report("Reading Playdate crash logs…", .downloading)
        Task {
            do {
                try await device.requestCrashDataDisk()
                let disk = try await Task.detached(priority: .utility) {
                    try await PlaydateDisk.wait(for: identity, timeout: .seconds(12))
                }.value
                let reports = await Task.detached(priority: .utility) { PlaydateCrashReports(at: disk.mount) }.value
                let found = active && readReports(reports, showFirst: true)
                if found && restartedAfterHang { markCrashedBuild() }
                observedMedia = disk.mediaID
                if active { report("Ejecting Playdate…", .connecting) }
                try await disk.eject()
                observedMedia = nil
                deploymentError = found ? "Playdate crash log collected" : "No new Playdate crash report was found."
            } catch {
                deploymentError = error.localizedDescription
                if observedMedia == nil {
                    deploymentError = "\(error.localizedDescription) Hold Left + Lock + Menu on Playdate."
                }
            }
            isDeploying = false
            if active { reportResult() }
            startIfReady()
        }
    }

    private func observeDisk(for identity: PlaydateDisk.USBIdentity, port: String) {
        guard monitoredDevice != identity else { return }
        if monitoredDevice != nil {
            lastLaunch = nil
            crashedSignature = nil
            holdNextBuild = false
        }
        stopObservingDisk()
        monitoredDevice = identity
        diskMonitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !Task.isCancelled else { return }
                guard !self.isDeploying else { continue }
                let previousMedia = self.observedMedia
                let snapshot = await Task.detached(priority: .utility) { () -> (UInt64, PlaydateCrashReports)? in
                    guard !FileManager.default.fileExists(atPath: port), let disk = PlaydateDisk.mounted(for: identity),
                          disk.mediaID != previousMedia else { return nil }
                    return (disk.mediaID, PlaydateCrashReports(at: disk.mount))
                }.value
                guard !Task.isCancelled, !self.isDeploying, let (media, reports) = snapshot else { continue }
                self.observedMedia = media
                self.crashReconnect = .none
                if self.readReports(reports, showFirst: true) {
                    self.markCrashedBuild()
                    self.deploymentError = "Playdate crash log collected"
                    self.report("Playdate crash log collected", .warning)
                }
            }
        }
    }
}
