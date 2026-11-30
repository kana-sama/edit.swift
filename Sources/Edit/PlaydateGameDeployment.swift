import DiskArbitration
import Foundation
import IOKit

/// Retain the pending build when deployment needs the device to return to serial mode.
private struct PlaydateReconnectError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

struct PlaydateDisk: Sendable {
    let mount: URL
    private let location: UInt32
    private let wholeName: String
    private let mediaID: UInt64

    /// USB devices get a new registry entry when switching modes, but keep their physical port location.
    private static func usbLocation(of service: io_object_t) -> UInt32? {
        var entry = service
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        while entry != IO_OBJECT_NULL {
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0,
               let value = IORegistryEntryCreateCFProperty(entry, "locationID" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber {
                return value.uint32Value
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(entry)
            entry = parent
        }
        return nil
    }

    static func location(ofPort port: String) throws -> UInt32 {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == KERN_SUCCESS
        else { throw PlaydateBuildError("Could not locate the connected USB device.") }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(entry) }
            if let path = IORegistryEntryCreateCFProperty(entry, "IOCalloutDevice" as CFString, nil, 0)?.takeRetainedValue() as? String,
               path == port, let location = usbLocation(of: entry) { return location }
        }
        throw PlaydateReconnectError("Playdate disconnected before the build could be uploaded.")
    }

    static func mounted(at location: UInt32) -> PlaydateDisk? {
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
            if usbLocation(of: media) == location, IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS {
                return Self(mount: url, location: location, wholeName: String(cString: name), mediaID: id)
            }
        }
        return nil
    }

    static func wait(at location: UInt32) async throws -> PlaydateDisk {
        let deadline = ContinuousClock.now + .seconds(35)
        repeat {
            if let disk = mounted(at: location) { return disk }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        throw PlaydateReconnectError("Playdate’s USB data disk did not mount.")
    }

    func checkMount() throws {
        guard let current = Self.mounted(at: location), current.mediaID == mediaID, current.mount == mount else {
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

@MainActor
final class PlaydateGameDeployment {
    private struct BuildKey: Equatable {
        let port: String
        let name: String
        let signature: String
    }

    private let device: PlaydateDevice
    private let onStatus: (String) -> Void
    private var active = true
    private var watcher: PlaydateBuildWatcher?
    private var build: PlaydateBuild?
    private var installed: BuildKey?
    private var running: BuildKey?
    private var failed: BuildKey?
    private var deploymentError: String?
    private var status = ""
    private var selection = UUID()
    private(set) var isDeploying = false

    var canRestart: Bool {
        guard let installed else { return false }
        return active && !isDeploying && device.connected && device.portPath == installed.port
    }

    func restart() {
        guard canRestart, let installed else { return }
        start(installed)
    }

    init(device: PlaydateDevice, onStatus: @escaping (String) -> Void) {
        self.device = device
        self.onStatus = onStatus
    }

    private func report(_ message: String) {
        status = message
        onStatus(message)
    }

    func select(_ gameURL: URL?) {
        selection = UUID()
        active = true
        watcher = nil
        build = nil
        installed = nil
        running = nil
        failed = nil
        deploymentError = nil
        guard let gameURL else {
            report(device.connected ? "Connected" : "Waiting for Playdate…")
            return
        }
        let selection = self.selection
        report("Watching \(gameURL.lastPathComponent)…")
        watcher = PlaydateBuildWatcher(source: gameURL) { [weak self] result in
            guard let self, self.selection == selection else { return }
            switch result {
            case .success(let build):
                if self.build?.signature != build.signature { self.failed = nil }
                self.build = build
                if self.device.connected { self.startIfReady() }
                else if !self.isDeploying { self.report(self.deploymentError ?? "Waiting for Playdate…") }
            case .failure(let error):
                self.build = nil
                self.report(self.deploymentError ?? error.localizedDescription)
            }
        }
    }

    func stop() {
        select(nil)
        active = false
    }

    func deviceConnectionChanged(_ connected: Bool, status: String) {
        guard !isDeploying else { return }
        if !connected {
            running = nil
            installed = nil
            failed = nil
        }
        report(deploymentError ?? status)
        if connected { startIfReady() }
    }

    private func startIfReady() {
        guard active, !isDeploying, device.connected, let build, let port = device.portPath else { return }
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
        report(build == nil ? "Starting \(key.name)…" : "Uploading \(key.name)…")
        Task {
            do {
                if let build {
                    try await upload(build, port: key.port, revision: revision)
                    if selection == revision { installed = key }
                    if stillCurrent() { report("Starting \(key.name)…") }
                }
                if stillCurrent() {
                    try await waitForSerial(key.port)
                    if stillCurrent() {
                        try await device.run(gamePath: "/Games/" + key.name)
                        if selection == revision {
                            running = key
                            if failed == key { failed = nil }
                        }
                        status = "Running \(key.name)"
                    }
                }
            } catch {
                if stillCurrent() {
                    if !(error is PlaydateReconnectError) { failed = key }
                    deploymentError = error.localizedDescription
                }
            }
            isDeploying = false
            if active { report(deploymentError ?? status) }
            if !stillCurrent() { startIfReady() }
        }
    }

    private func waitForSerial(_ port: String) async throws {
        let deadline = ContinuousClock.now + .seconds(35)
        while !device.connected || device.portPath != port {
            guard active else { throw CancellationError() }
            if ContinuousClock.now >= deadline { throw PlaydateReconnectError("Waiting for Playdate to reconnect after upload.") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func upload(_ build: PlaydateBuild, port: String, revision: UUID) async throws {
        let location = try await Task.detached(priority: .utility) { try PlaydateDisk.location(ofPort: port) }.value
        guard selection == revision, self.build?.signature == build.signature else { throw CancellationError() }
        // Once disk mode has been requested, finish ejection even if the panel closes or another game is selected.
        defer { if active { device.start(expectedPort: port) } }
        try await device.enterDataDisk()
        if selection == revision { report("Waiting for Playdate’s data disk…") }
        let disk = try await Task.detached(priority: .utility) { try await PlaydateDisk.wait(at: location) }.value
        let installation: Result<Void, Error>
        do {
            guard selection == revision, self.build?.signature == build.signature else { throw CancellationError() }
            report("Copying \(build.bundle.lastPathComponent)…")
            try await Task.detached(priority: .utility) {
                try build.install(in: disk.mount.appendingPathComponent("Games", isDirectory: true), checkMount: disk.checkMount)
            }.value
            installation = .success(())
        } catch {
            installation = .failure(error)
        }
        if selection == revision { report("Ejecting Playdate…") }
        do { try await disk.eject() }
        catch {
            deploymentError = error.localizedDescription
            throw error
        }
        try installation.get()
    }
}
