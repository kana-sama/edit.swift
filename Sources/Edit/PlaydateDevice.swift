import Darwin
import Foundation
import os

enum PlaydateDeviceButton: String, CaseIterable, Sendable {
    case up, down, left, right, a, b, menu

    fileprivate var commandKey: String {
        String(rawValue.prefix(1))
    }
}

enum PlaydateUSBStatus: Sendable {
    case ready, unresponsive, crashed
}

/// A USB serial session with a physical Playdate. UI callbacks are delivered on the main actor.
@MainActor
final class PlaydateDevice {
    var onFrame: ((Data) -> Void)?
    var onLog: ((String) -> Void)?
    var onConnection: ((Bool, String) -> Void)?
    private(set) var connected = false
    private(set) var portPath: String?
    private(set) var identity: PlaydateDisk.USBIdentity?
    private(set) var usbStatus: PlaydateUSBStatus?
    var ready: Bool { usbStatus == .ready }
    private var polling = true
    private var session: PlaydateSerial?
    private let owner = UUID()
    private var generation = 0
    private let availablePorts: @Sendable () -> [String]

    nonisolated static func systemPorts() -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return entries.filter { $0.hasPrefix("cu.usbmodemPD") }.sorted().map { "/dev/" + $0 }
    }

    init(availablePorts: @escaping @Sendable () -> [String] = PlaydateDevice.systemPorts) {
        self.availablePorts = availablePorts
    }

    deinit {
        session?.stop()
        PlaydateSerial.release(owner: owner)
    }

    func start(expectedPort: String? = nil) {
        guard session == nil else { return }
        generation += 1
        let id = generation
        let pendingFrame = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let serial = PlaydateSerial(owner: owner, availablePorts: availablePorts, expectedPort: expectedPort) { [weak self] event in
            if case let .frame(pixels) = event {
                // A busy UI only needs the newest complete frame. Keep logs and connection events ordered.
                let schedule = pendingFrame.withLock { pending in
                    let wasEmpty = pending == nil
                    pending = pixels
                    return wasEmpty
                }
                if schedule {
                    DispatchQueue.main.async { [weak self] in
                        let latest = pendingFrame.withLock { pending in
                            let value = pending
                            pending = nil
                            return value
                        }
                        guard let self, self.generation == id, self.polling, let latest else { return }
                        self.onFrame?(latest)
                    }
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id else { return }
                switch event {
                case let .connection(path, identity, usbStatus, message):
                    self.portPath = path
                    self.identity = identity
                    self.usbStatus = usbStatus
                    self.connected = path != nil
                    self.onConnection?(self.connected, message)
                case let .log(line):
                    self.onLog?(line)
                case .frame: break
                }
            }
        }
        session = serial
        serial.start(polling: polling)
    }

    func stop() {
        session?.stop()
        PlaydateSerial.release(owner: owner)
        clearSession(status: "Disconnected")
    }

    private func clearSession(status: String) {
        generation += 1
        session = nil
        portPath = nil
        identity = nil
        usbStatus = nil
        connected = false
        onConnection?(false, status)
    }

    func setPolling(_ enabled: Bool) {
        polling = enabled
        session?.setPolling(enabled)
    }

    func setButton(_ button: PlaydateDeviceButton, pressed: Bool) {
        session?.setButton(button, pressed: pressed)
    }

    func releaseButtons() { session?.releaseButtons() }

    func run(gamePath: String) async throws {
        guard gamePath.hasPrefix("/Games/"), gamePath.lowercased().hasSuffix(".pdx"),
              !gamePath.components(separatedBy: "/").contains(".."),
              gamePath.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PlaydateSerialError("Invalid Playdate game path.")
        }
        guard let session else { throw PlaydateSerialError.disconnected }
        try await session.command("run " + gamePath)
    }

    func enterDataDisk() async throws {
        guard let session else { throw PlaydateSerialError.disconnected }
        try await session.command("datadisk", disconnect: true)
        guard self.session === session else { throw CancellationError() }
        // The volume will temporarily replace the serial device. Keep its port reserved for this
        // editor window until it can reopen the port after ejecting the volume.
        clearSession(status: "Playdate is in Data Disk mode")
    }

    func requestCrashDataDisk() async throws {
        guard usbStatus == .crashed || ready, let session else { throw PlaydateSerialError.disconnected }
        // The disk mount acknowledges the command. Keep the reader open until USB
        // changes modes, without draining a serial driver that may stop responding.
        try await session.command("datadisk")
    }
}

private struct PlaydateSerialError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    static let disconnected = Self("Playdate is disconnected.")
}

private enum PlaydateSerialEvent: Sendable {
    case connection(String?, PlaydateDisk.USBIdentity?, PlaydateUSBStatus?, String)
    case frame(Data)
    case log(String)
}

struct PlaydateVersionReply {
    private var sawHeader = false
    private(set) var answered = false
    private(set) var crashed = false
    private(set) var finished = false

    mutating func consume(_ line: String) -> Bool {
        if line == "~version:" {
            sawHeader = true
            return true
        }
        guard sawHeader, !finished else { return false }
        let key = line.prefix { $0 != "=" }
        switch key {
        case "build": answered = true
        case "crashed":
            crashed = answered && line == "crashed=1"
        case "pcbver": finished = answered
        case "target", "boot_build", "SDK", "pdxversion", "serial#", "cc": break
        default:
            if line.hasPrefix("~") { finished = true }
            return false
        }
        return true
    }
}

/// The payload can contain any byte, including newlines and command prefixes.
struct PlaydateSerialDecoder {
    private static let header = Data("~screen:\n".utf8)
    private static let versionHeader = Data("~version:".utf8)
    private var buffer = Data()
    private var readingFrame = false
    private var recovering = false
    var expectsVersion = false

    mutating func discardIncompleteResponse(waitForHeader: Bool = true) {
        buffer.removeAll(keepingCapacity: true)
        readingFrame = false
        recovering = waitForHeader
    }

    mutating func receive(_ chunk: Data, frame: (Data) -> Void, line: (String) -> Void) {
        buffer.append(chunk)
        while !buffer.isEmpty {
            if recovering {
                let screen = buffer.range(of: Self.header)
                if expectsVersion, let version = buffer.range(of: Self.versionHeader),
                   screen.map({ version.lowerBound < $0.lowerBound }) ?? true {
                    buffer.removeSubrange(buffer.startIndex..<version.lowerBound)
                    recovering = false
                    continue
                }
                guard let match = screen else {
                    buffer = Data(buffer.suffix(max(Self.header.count, Self.versionHeader.count) - 1))
                    return
                }
                buffer.removeSubrange(buffer.startIndex..<match.upperBound)
                readingFrame = true
                recovering = false
            }
            if readingFrame {
                let bytes = 400 * 240 / 8
                guard buffer.count >= bytes + 2 else { return }
                let end = buffer.startIndex + bytes
                // A busy game can truncate a reply while launching. Never display a partial frame.
                guard buffer[end] == 13, buffer[end + 1] == 10 else {
                    recovering = true
                    readingFrame = false
                    continue
                }
                let pixels = Data(buffer.prefix(bytes))
                buffer.removeFirst(bytes + 2)
                readingFrame = false
                frame(pixels)
            } else {
                guard let end = buffer.firstIndex(of: 10) else {
                    if buffer.count > 65536 { buffer = Data(buffer.suffix(4096)) }
                    return
                }
                let bytes = buffer[buffer.startIndex..<end]
                let content = bytes.last == 13 ? bytes.dropLast() : bytes
                let text = String(decoding: content, as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...end)
                if text == "~screen:" {
                    readingFrame = true
                } else if !text.isEmpty {
                    line(text)
                }
            }
        }
    }
}

/// All mutable serial state lives on `io`. Sharing this queue also makes open + TIOCEXCL
/// atomic between editor windows trying to claim the same device.
private final class PlaydateSerial: @unchecked Sendable {
    private static let io = DispatchQueue(label: "Edit.Playdate.USB", qos: .userInitiated)
    private let availablePorts: @Sendable () -> [String]
    // Accessed only on io. A reservation survives the serial device disappearing in Data Disk mode.
    nonisolated(unsafe) private static var owners: [String: UUID] = [:]
    private let owner: UUID
    private let emit: @Sendable (PlaydateSerialEvent) -> Void
    private var selectedPort: String?
    private var status = ""
    private var identity: PlaydateDisk.USBIdentity?
    private var usbStatus: PlaydateUSBStatus?
    private var fd: Int32 = -1
    private var savedAttributes = termios()
    private var timer: DispatchSourceTimer?
    private var input: DispatchSourceRead?
    private var polling = true
    private var awaitingFrame = false
    private var nextFrame = DispatchTime.now()
    private var nextVersion = DispatchTime.now()
    private var lastReply = DispatchTime.now()
    private var versionReply: PlaydateVersionReply?
    private var decoder = PlaydateSerialDecoder()
    private var buttons = Set<PlaydateDeviceButton>()
    private var pendingEchoes: [String] = []
    private struct Command {
        let text: String
        let disconnect: Bool
        let completion: CheckedContinuation<Void, Error>
    }
    private var commands: [Command] = []

    init(owner: UUID, availablePorts: @escaping @Sendable () -> [String], expectedPort: String?,
         emit: @escaping @Sendable (PlaydateSerialEvent) -> Void) {
        self.availablePorts = availablePorts
        self.owner = owner
        self.selectedPort = expectedPort
        self.emit = emit
    }

    func start(polling: Bool) {
        Self.io.async { [self] in
            self.polling = polling
            let timer = DispatchSource.makeTimerSource(queue: Self.io)
            timer.schedule(deadline: .now())
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() { Self.io.async { self.finish() } }

    static func release(owner: UUID) {
        io.async { owners = owners.filter { $0.value != owner } }
    }

    func setPolling(_ enabled: Bool) {
        Self.io.async {
            self.polling = enabled
            if self.fd >= 0 && !self.awaitingFrame && self.versionReply == nil { self.scheduleNextFrame() }
        }
    }

    func setButton(_ button: PlaydateDeviceButton, pressed: Bool) {
        Self.io.async {
            guard self.fd >= 0, self.buttons.contains(button) != pressed else { return }
            do {
                try self.writeCommand("btn " + (pressed ? "+" : "-") + button.commandKey)
                if pressed { self.buttons.insert(button) } else { self.buttons.remove(button) }
            } catch {
                self.disconnected()
            }
        }
    }

    func releaseButtons() { Self.io.async { self.releaseHeldButtons() } }

    private func releaseHeldButtons() {
        for button in buttons { try? writeCommand("btn -" + button.commandKey) }
        buttons.removeAll()
    }

    func command(_ command: String, disconnect: Bool = false) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            Self.io.async {
                guard self.fd >= 0 else {
                    done.resume(throwing: PlaydateSerialError.disconnected)
                    return
                }
                self.commands.append(Command(text: command, disconnect: disconnect, completion: done))
                if !self.awaitingFrame && self.versionReply == nil { self.sendPendingCommands() }
            }
        }
    }

    private func sendPendingCommands() {
        while !commands.isEmpty {
            let command = commands.removeFirst()
            do {
                releaseHeldButtons()
                try writeCommand(command.text)
                if command.disconnect {
                    _ = tcdrain(fd)
                    finish()
                } else {
                    // Launching can interrupt a screen reply. Let the game's startup messages
                    // arrive as plain text before asking the new process for its first frame.
                    nextFrame = .now() + .milliseconds(150)
                    scheduleNextFrame()
                }
                command.completion.resume()
            } catch {
                command.completion.resume(throwing: error)
                disconnected()
                return
            }
        }
    }

    private func finish() {
        timer?.cancel()
        timer = nil
        releaseHeldButtons()
        closePort()
    }

    private func tick() {
        if fd < 0 {
            timer?.schedule(deadline: .now() + .milliseconds(750))
            let ports = availablePorts()
            let path = selectedPort ?? (ports.count == 1 ? ports.first : nil)
            guard let path, ports.contains(path) else {
                report(nil, ports.count > 1 && selectedPort == nil ? "Connect one Playdate" : "Waiting for Playdate")
                return
            }
            if let existing = Self.owners[path], existing != owner {
                report(nil, "Playdate is in use by another Edit window")
                return
            }
            do { try openPort(path) } catch {
                report(nil, error.localizedDescription)
                return
            }
            Self.owners[path] = owner
            selectedPort = path
            identity = try? PlaydateDisk.identity(ofPort: path)
            report(path, "Connecting to Playdate…")
            lastReply = .now()
            nextVersion = .now()
        }
        if versionReply != nil {
            finishVersionProbe()
            return
        }
        if awaitingFrame {
            decoder.discardIncompleteResponse(waitForHeader: polling && commands.isEmpty)
            awaitingFrame = false
        }
        if !commands.isEmpty {
            sendPendingCommands()
            return
        }
        if usbStatus != .crashed && DispatchTime.now() >= nextVersion {
            do {
                try writeCommand("version")
                versionReply = PlaydateVersionReply()
                decoder.expectsVersion = true
                timer?.schedule(deadline: .now() + .milliseconds(250))
            } catch { disconnected() }
            return
        }
        guard polling, usbStatus != .crashed else {
            scheduleNextFrame()
            return
        }
        do {
            try writeCommand("screen")
            awaitingFrame = true
            nextFrame = .now() + .milliseconds(20)
            timer?.schedule(deadline: .now() + .milliseconds(350))
        } catch { disconnected() }
    }

    private func scheduleNextFrame() {
        let deadline = usbStatus == .crashed ? .distantFuture : (polling ? min(nextFrame, nextVersion) : nextVersion)
        timer?.schedule(deadline: deadline, leeway: .milliseconds(1))
    }

    private func finishVersionProbe() {
        guard let reply = versionReply, let selectedPort else { return }
        versionReply = nil
        decoder.expectsVersion = false
        nextVersion = .now() + .seconds(2)
        if reply.answered { lastReply = .now() }
        if reply.crashed {
            releaseHeldButtons()
            report(selectedPort, "Playdate reported a crash", usbStatus: .crashed)
        } else if DispatchTime.now() >= lastReply + .seconds(3) {
            report(selectedPort, "Playdate isn’t responding. Restart it if the crash screen appears.", usbStatus: .unresponsive)
        } else {
            report(selectedPort, "Connected via USB", usbStatus: .ready)
        }
        if commands.isEmpty { scheduleNextFrame() }
        else { sendPendingCommands() }
    }

    private func openPort(_ path: String) throws {
        let descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == EBUSY { throw PlaydateSerialError("Playdate USB port is in use") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            guard ioctl(descriptor, TIOCEXCL) == 0,
                  tcgetattr(descriptor, &savedAttributes) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var attributes = savedAttributes
            cfmakeraw(&attributes)
            guard cfsetspeed(&attributes, speed_t(B115200)) == 0,
                  tcsetattr(descriptor, TCSANOW, &attributes) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        fd = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.io)
        source.setEventHandler { [weak self] in self?.readAvailable(from: descriptor) }
        source.setCancelHandler { Darwin.close(descriptor) }
        input = source
        source.resume()
    }

    private func closePort() {
        guard fd >= 0 else { return }
        _ = tcsetattr(fd, TCSANOW, &savedAttributes)
        input?.cancel()
        input = nil
        fd = -1
        decoder = PlaydateSerialDecoder()
        for command in commands { command.completion.resume(throwing: PlaydateSerialError.disconnected) }
        commands.removeAll()
        pendingEchoes.removeAll()
        versionReply = nil
        usbStatus = nil
        identity = nil
        awaitingFrame = false
        buttons.removeAll()
    }

    private func disconnected() {
        closePort()
        timer?.schedule(deadline: .now() + .milliseconds(750))
        report(nil, "Waiting for Playdate")
    }

    private func report(_ path: String?, _ message: String, usbStatus: PlaydateUSBStatus? = nil) {
        self.usbStatus = usbStatus
        guard status != message else { return }
        status = message
        emit(.connection(path, identity, usbStatus, message))
    }

    private func writeCommand(_ command: String) throws {
        guard fd >= 0 else { throw PlaydateSerialError.disconnected }
        let bytes = Array((command + "\n").utf8)
        try bytes.withUnsafeBytes { raw in
            var written = 0
            while written < raw.count {
                let result = Darwin.write(fd, raw.baseAddress!.advanced(by: written), raw.count - written)
                if result > 0 { written += result; continue }
                if result < 0, errno == EINTR { continue }
                throw PlaydateSerialError("Could not write to the Playdate USB port.")
            }
        }
        // USB echo can be enabled or disabled by the console. Suppress only commands we sent,
        // leaving similarly named application logs alone. Bound this list when echo is disabled.
        if pendingEchoes.count >= 32 { pendingEchoes.removeFirst() }
        pendingEchoes.append(command)
    }

    private func readAvailable(from descriptor: Int32) {
        guard descriptor == fd else { return }
        var scratch = [UInt8](repeating: 0, count: 16384)
        for _ in 0..<16 {
            let count = Darwin.read(fd, &scratch, scratch.count)
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { return }
            guard count > 0 else { disconnected(); return }
            var receivedFrame = false
            decoder.receive(Data(scratch.prefix(count))) { pixels in
                receivedFrame = true
                emit(.frame(pixels))
            } line: { line in
                if let index = pendingEchoes.firstIndex(of: line) {
                    pendingEchoes.remove(at: index)
                } else if versionReply?.consume(line) != true {
                    emit(.log(line))
                }
            }
            if receivedFrame {
                lastReply = .now()
                awaitingFrame = false
                if versionReply == nil {
                    if let selectedPort, usbStatus == .unresponsive {
                        report(selectedPort, "Connected via USB", usbStatus: .ready)
                    }
                    if commands.isEmpty { scheduleNextFrame() }
                    else { sendPendingCommands() }
                }
                if fd != descriptor { return }
            }
            if versionReply?.finished == true { finishVersionProbe() }
        }
    }
}
