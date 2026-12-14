import AppKit
import Carbon
import SwiftTerm

@MainActor
enum PlaydateCheck {
    static var usesHardware: Bool {
        CommandLine.arguments.dropFirst().prefix(3).elementsEqual(["--agent-check", "--only", "playdate-live"])
            && ProcessInfo.processInfo.environment["EDIT_PLAYDATE_HARDWARE_GAME"] != nil
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = "Playdate: " + message }
    }

    private static func find<T: NSView>(_ type: T.Type, in root: NSView?,
                                        where matches: (T) -> Bool = { _ in true }) -> T? {
        guard let root else { return nil }
        if let view = root as? T, matches(view) { return view }
        for child in root.subviews {
            if let found = find(type, in: child, where: matches) { return found }
        }
        return nil
    }

    private static func split(_ action: String, choosing kind: PanelFrameKind, in panel: TerminalPanel) throws {
        try PanelSessionCheck.frameAction(action, in: panel.view)
        guard let empty = find(PanelFrameView.self, in: panel.view, where: { $0.kind == .empty }) else {
            throw Failure("Find the new empty frame.")
        }
        try PanelSessionCheck.choose(kind, in: empty)
    }

    private struct Layout {
        let shell: LocalProcessTerminalView
        let preview: PlaydatePreviewView
        let logs: NSTextView
        let session: PlaydatePanelSession
        let panel: TerminalPanel
    }

    private static func open(in document: DocumentWindow) throws -> Layout {
        document.showTerminal()
        let host = document.window.contentView
        guard let shell = document.window.firstResponder as? LocalProcessTerminalView,
              let frame = find(PanelFrameView.self, in: host, where: { shell.isDescendant(of: $0) }),
              let panel = frame.panel else { throw Failure("Open a terminal in its frame.") }
        try split("Split Down", choosing: .preview, in: panel)
        document.window.makeFirstResponder(shell)
        guard let preview = find(PlaydatePreviewView.self, in: panel.view),
              let logs = find(NSTextView.self, in: preview, where: { $0.accessibilityLabel() == "Playdate device logs" }),
              let session = document.playdateSession, shell.window === document.window else {
            throw Failure("Show a terminal, preview and log together in the same space.")
        }
        return Layout(shell: shell, preview: preview, logs: logs, session: session, panel: panel)
    }

    static func run(in document: DocumentWindow, capture: (NSWindow) throws -> Void = { _ in }) async throws {
        try await PlaydateDevicePanelCheck.run(in: document.window)
        try PlaydateSerialCheck.run()
        try await PlaydateDeploymentCheck.run()
        let root = FileManager.default.temporaryDirectory.appending(path: "Playdate-check-\(UUID())", directoryHint: .isDirectory)
        let folder = root.appending(path: "Orbit", directoryHint: .isDirectory)
        let path = folder.appending(path: "build/Orbit.pdx", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "name=Orbit\nbundleID=dev.edit.orbit\n".write(to: path.appending(path: "pdxinfo"), atomically: true, encoding: .utf8)
        try Data("test build".utf8).write(to: path.appending(path: "pdex.bin"))
        document.setFolder(folder)
        let shell = folder.appending(path: "build-shell")
        try """
        #!/bin/sh
        export PS1='$ '
        printf 'Build shell ready\\n'
        exec /bin/bash --noprofile --norc -i
        """.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        TerminalPanel.shellForCheck = shell.path
        defer {
            TerminalPanel.shellForCheck = nil
            document.closeTerminalSessions()
            document.setFolder(nil)
        }
        document.window.setContentSize(NSSize(width: 1000, height: 850))
        document.window.showPanelControlFocusForCheck = true
        defer { document.window.showPanelControlFocusForCheck = false }
        let layout = try open(in: document)
        try PanelSessionCheck.resizeInspector(in: document.window, to: 418)
        layout.shell.suspendsRenderingWhenNotVisible = false
        try PanelFramePresentationCheck.run(in: document, responder: layout.preview)
        try PanelFramePresentationCheck.run(in: document, responder: layout.logs)
        try await wait("Start the shell beside the combined preview.", timeout: .seconds(8)) { layout.shell.process.running }
        let pid = layout.shell.process.shellPid
        layout.session.select(path)
        guard layout.preview.gameTitle == "build/Orbit.pdx" else { throw Failure("Show the selected project-relative path.") }
        layout.session.device.onLog?("Game started: Orbit")
        document.togglePanel(layout.panel.dock)
        let editor = document.editorContentView
        let exposed = editor.convert(editor.safeAreaRect, to: nil)
        guard !document.isPanelVisible(.right), exposed.maxX >= document.window.contentLayoutRect.maxX - 2,
              layout.shell.process.running, layout.shell.process.shellPid == pid else {
            throw Failure("Hide both frames while keeping the shell alive.")
        }
        layout.session.device.onLog?("Display ready")
        document.togglePanel(layout.panel.dock)
        guard layout.preview.window === document.window, layout.logs.window === document.window,
              layout.shell.process.shellPid == pid, layout.session.game == path,
              layout.logs.string.contains("Game started: Orbit\nDisplay ready") else {
            throw Failure("Restore the same shell, chosen build, and device log after revealing the panel.")
        }
        guard document.sessionDocument().terminal?.playdateGame == path else {
            throw Failure("Remember the chosen build with this folder's panels.")
        }
        var pixels = Data(count: 12_000)
        for y in 0..<240 {
            for byte in 0..<50 {
                pixels[y * 50 + byte] = ((byte / 3) + (y / 24)).isMultiple(of: 2) ? 0 : 255
            }
        }
        layout.shell.send(txt: "printf '\\033[2J\\033[HBuilt build/Orbit.pdx\\n'\r")
        try await wait("Draw the shell's check output.", timeout: .seconds(5)) {
            layout.shell.terminalStateSnapshot().visibleRows.contains { $0.text.hasPrefix("Built build/Orbit.pdx") }
        }
        layout.session.device.onFrame?(pixels)
        layout.preview.setStatus(.init(message: "Running Orbit.pdx", activity: .ready), ready: true, canRestart: true)
        document.window.layoutIfNeeded()
        guard let frame = PanelFrameView.containing(layout.preview),
              let light = PanelSessionCheck.find("Edit.Panel.FrameExpand", in: frame.header),
              let folder = PanelSessionCheck.find("Edit.Playdate.ChooseGame", in: frame.header),
              let hover = NSEvent.enterExitEvent(with: .mouseEntered,
                  location: light.convert(NSPoint(x: light.bounds.midX, y: light.bounds.midY), to: nil),
                  modifierFlags: [], timestamp: 0, windowNumber: document.window.windowNumber, context: nil,
                  eventNumber: 0, trackingNumber: 0, userData: nil) else {
            throw Failure("Find the Playdate frame controls.")
        }
        let before = folder.frame
        frame.header.mouseEntered(with: hover)
        guard let split = PanelSessionCheck.find("Edit.Panel.FrameSplitDown", in: frame.header),
              !split.isHidden, split.frame.maxX <= folder.frame.minX, folder.frame == before,
              document.window.focusedPanelFrame === frame else {
            throw Failure("Keep the folder button and focus in place while revealing the split controls.")
        }
        layout.shell.needsDisplay = true
        document.window.contentView?.displayIfNeeded()
        CATransaction.flush()
        try capture(document.window)
    }

    private static func wait(_ message: String, timeout: Duration = .seconds(80),
                             details: () -> String = { "" }, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure(message + " " + details()) }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Two versions of the same C fixture print distinct startup messages. Replace its build
    /// output from a real terminal, with the Playdate panel in front, as a build watcher would.
    static func hardware(in document: DocumentWindow, capture: (NSWindow) throws -> Void) async throws {
        let env = ProcessInfo.processInfo.environment
        guard usesHardware, let initial = env["EDIT_PLAYDATE_HARDWARE_GAME"], let rebuilt = env["EDIT_PLAYDATE_HARDWARE_REBUILD"] else {
            throw Failure("Set EDIT_PLAYDATE_HARDWARE_GAME and EDIT_PLAYDATE_HARDWARE_REBUILD to the two C probe packages.")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "Playdate Build Check-\(UUID())", directoryHint: .isDirectory)
        let first = URL(filePath: initial, directoryHint: .isDirectory)
        let second = URL(filePath: rebuilt, directoryHint: .isDirectory)
        let game = root.appending(path: first.lastPathComponent, directoryHint: .isDirectory)
        let replacement = root.appending(path: "next", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.copyItem(at: first, to: game)
        try fm.copyItem(at: second, to: replacement)
        TerminalPanel.shellForCheck = "/bin/sh"
        defer { TerminalPanel.shellForCheck = nil }
        let layout = try open(in: document)
        let session = layout.session
        let preview = layout.preview
        let logs = layout.logs
        func status() -> String {
            let label = find(NSTextField.self, in: preview) { !$0.isEditable && $0.identifier?.rawValue == "Edit.Playdate.Status" }
            return [label?.stringValue ?? "", String(logs.string.suffix(300))].joined(separator: " ")
        }
        func showsMarker(_ sequence: Int) -> Bool {
            guard let lcd = find(NSView.self, in: preview, where: { $0.identifier?.rawValue == "Edit.Playdate.LCD" }),
                  let contents = lcd.layer?.sublayers?.first?.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID,
                  let bytes = (contents as! CGImage).dataProvider?.data as Data?, bytes.count == 12_000 else { return false }
            return (0..<8).allSatisfy { bit in
                let x = 151 + 25 * bit
                let white = (bytes[197 * 50 + x / 8] >> (7 - x % 8)) & 1
                return white == 1 - UInt8((sequence >> bit) & 1)
            }
        }
        func press(_ code: Int, _ character: String) async {
            func send(_ type: NSEvent.EventType) {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: document.window.windowNumber, context: nil, characters: character,
                                             charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(code))!
                document.window.sendEvent(event)
            }
            send(.keyDown)
            try? await Task.sleep(for: .milliseconds(70))
            send(.keyUp)
        }
        session.select(game)
        preview.focusControls()
        try await wait("Start the selected C build on Playdate.", details: status) { logs.string.contains("EDIT_USB_C start hz=50") && preview.canRestart && showsMarker(0) }
        await press(kVK_ANSI_S, "s")
        try await wait("Receive the log and updated marker for S on the keyboard.", details: status) { logs.string.contains("EDIT_USB_C A seq=1") && showsMarker(1) }
        await press(kVK_ANSI_A, "a")
        try await wait("Receive B from A on the keyboard.", details: status) { logs.string.contains("EDIT_USB_C B") && showsMarker(1) }
        guard let port = session.device.portPath else { throw Failure("Find the live USB port") }
        func portNumber() throws -> NSNumber? { try fm.attributesOfItem(atPath: port)[.systemFileNumber] as? NSNumber }
        guard let originalPort = try portNumber() else { throw Failure("Identify the current USB connection") }
        let start = ContinuousClock.now
        preview.restartGame()
        try await wait("Restart the installed game and reset its framebuffer.", details: status) {
            logs.string.components(separatedBy: "EDIT_USB_C start hz=50").count == 3 && preview.canRestart && showsMarker(0)
        }
        guard try portNumber() == originalPort else { throw Failure("Restart must keep the same USB serial connection") }
        print("Restart to startup log and reset framebuffer: \(start.duration(to: .now))")
        let terminal = layout.shell
        document.window.makeFirstResponder(terminal)
        try await wait("Start the build shell.") { terminal.process.running }
        func quote(_ url: URL) -> String { "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        terminal.send(txt: "sleep 0.4 && mv \(quote(game)) \(quote(root.appending(path: "previous"))) && mv \(quote(replacement)) \(quote(game))\r")
        preview.focusControls()
        try await wait("Launch the replacement build from a terminal-only change.", details: status) { logs.string.contains("EDIT_USB_C rebuilt hz=50") && preview.canRestart && showsMarker(0) }
        await press(kVK_ANSI_S, "s")
        try await wait("Accept input after the automatic relaunch.", details: status) { logs.string.components(separatedBy: "EDIT_USB_C A seq=1").count >= 3 && showsMarker(1) }
        guard document.window.firstResponder === preview else { throw Failure("Keep focus on the device after a rebuild.") }
        let crashFixtures = [
            (env["EDIT_PLAYDATE_HARDWARE_WATCHDOG"], "Run loop stalled", true),
            (env["EDIT_PLAYDATE_HARDWARE_CRASH"], "EDIT_USB_C crash fixture", false),
        ]
        for (path, message, watchdog) in crashFixtures {
            guard let path else { continue }
            let manualDisk = watchdog && env["EDIT_PLAYDATE_HARDWARE_MANUAL_DISK"] == "1"
            let source = URL(filePath: path, directoryHint: .isDirectory)
            let fixture = root.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
            try fm.copyItem(at: source, to: fixture)
            session.select(fixture)
            preview.focusControls()
            try await wait("Launch the crash fixture.", details: status) {
                status().contains("Running " + fixture.lastPathComponent) && preview.canRestart && showsMarker(0)
            }
            guard let identity = session.device.identity else { throw Failure("Identify the device before reboot.") }
            let reports = logs.string.components(separatedBy: "Playdate · errorlog.txt").count
            await press(kVK_ANSI_A, "a")
            if watchdog {
                try await wait("Report that the serial port is unresponsive.", details: status) { status().contains("isn’t responding") }
                print(manualDisk
                    ? "Playdate watchdog confirmed. Hold Left + Lock + Menu on the device to mount Data Disk."
                    : "Playdate watchdog confirmed. Press A on the device to restart it.")
                fflush(nil)
            }
            try await wait("Show the fresh crash report in the panel.", timeout: .seconds(watchdog ? 180 : 80), details: status) {
                let sections = logs.string.components(separatedBy: "Playdate · errorlog.txt")
                return sections.count == reports + 1 && sections.last?.contains(message) == true
            }
            if manualDisk {
                guard let disk = await Task.detached(operation: { PlaydateDisk.mounted(for: identity) }).value else {
                    throw Failure("Leave a manually mounted Playdate disk available after reading it.")
                }
                try await disk.eject()
            }
            try await wait("Return to serial with the crashed build stopped.", details: status) { preview.canRestart }
            guard await Task.detached(operation: { PlaydateDisk.mounted(for: identity) }).value == nil,
                  status().contains("crash log collected") else { throw Failure("Finish recovery without launching the crashed build.") }
        }
        try capture(document.window)
        print(logs.string)
        document.closeTerminalSessions()
    }
}
