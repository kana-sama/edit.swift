import AppKit

/// Observes the SDK before its window is created, using WindowServer geometry available without screen recording.
@MainActor
final class PlaydateWindowCheck {
    private let runtime: PlaydateRuntime
    private var activated = Set<pid_t>()
    private var sawSourceCorner = false
    private var problem: String?
    private var monitor: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    init(runtime: PlaydateRuntime) {
        self.runtime = runtime
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "date.play.simulator" else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { _ = self?.activated.insert(pid) }
        }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func stop() {
        monitor?.cancel()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    func verify(requireSource: Bool = false) throws {
        sample()
        if let problem { throw Failure(problem) }
        if requireSource, !sawSourceCorner { throw Failure("No parked simulator corner appeared in the window list.") }
    }

    private func sample() {
        guard problem == nil, let pid = runtime.processIdentifier else { return }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            problem = "The simulator exited during the check."
            return
        }
        guard !activated.contains(pid), !app.isActive else {
            problem = "The simulator took focus."
            return
        }
        let displays = NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) }
        }
        guard !displays.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else {
            problem = "Could not inspect the on-screen window list."
            return
        }
        var overlappingWindows = 0
        for item in windows where item[kCGWindowOwnerPID as String] as? Int32 == pid {
            guard let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else {
                problem = "Could not read an ordered simulator window's bounds."
                return
            }
            let overlap = displays.map { frame.intersection($0) }.filter { !$0.isEmpty }
            if overlap.isEmpty { continue }
            let corner = CGRect(x: frame.maxX - 1, y: frame.maxY - 1, width: 1, height: 1)
            let isParked = item[kCGWindowLayer as String] as? Int == 0 && overlap.allSatisfy { corner.contains($0) }
            // WindowServer can cull the device completely when only its transparent corner is on a display.
            if isParked && frame.width >= 400 && frame.height >= 240 { sawSourceCorner = true }
            guard item[kCGWindowIsOnscreen as String] as? Bool == true else { continue }
            overlappingWindows += 1
            guard overlappingWindows == 1, isParked else {
                problem = "An SDK window overlapped the desktop beyond its parked corner (frame \(frame), overlaps \(overlap))."
                return
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
