import AppKit

@MainActor
enum ProcessMetricsCheck {
    private final class UnorderedPopover: NSPopover {
        private var presented = false
        var onShow: (() -> Void)?
        override var isShown: Bool { presented }
        override func show(relativeTo rect: NSRect, of anchor: NSView, preferredEdge: NSRectEdge) {
            onShow?()
            presented = true
        }
        override func close() { presented = false }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func run(capture: (NSView) throws -> Void = { _ in }) async throws {
        let server = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        server.executableURL = URL(filePath: "/bin/sh")
        server.arguments = ["-c", #"""
            (while :; do :; done) &
            worker=$!
            printf '%s\n' "$worker"
            read -r stop
            kill "$worker"
            wait "$worker" 2>/dev/null || true
            """#]
        server.standardInput = stdin
        server.standardOutput = stdout
        try server.run()
        defer {
            try? stdin.fileHandleForWriting.close()
            server.waitUntilExit()
        }
        let workerPID = try await Task.detached {
            // The shell prints its worker PID before entering the wait for EOF.
            let bytes = stdout.fileHandleForReading.availableData
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let pid = pid_t(text), pid > 0 else { throw Failure(message: "Load the process metrics fixture") }
            return pid
        }.value

        let root = getpid()
        let serverPID = server.processIdentifier
        let previous = await Task.detached { ProcessUsageSnapshot.read(root: root) }.value
        try await Task.sleep(for: .milliseconds(120))
        let current = await Task.detached { ProcessUsageSnapshot.read(root: root) }.value
        guard let edit = current.usage(for: root, since: previous),
              let serverUsage = current.usage(for: serverPID, since: previous),
              let worker = current.usage(for: workerPID, since: previous),
              worker.memoryBytes > 0, let workerCPU = worker.cpuPercent, (30...115).contains(workerCPU),
              serverUsage.memoryBytes > worker.memoryBytes, edit.memoryBytes > serverUsage.memoryBytes,
              (edit.cpuPercent ?? 0) >= (serverUsage.cpuPercent ?? 0),
              (serverUsage.cpuPercent ?? 0) >= (worker.cpuPercent ?? 0),
              previous.usage(for: serverPID, since: nil)?.cpuPercent == nil else {
            throw Failure(message: "Attribute physical footprint and CPU time across the process tree")
        }

        let native = UnorderedPopover()
        let monitor = ProcessUsageMonitor()
        var actions: [LanguageServerStatusPopover.EditorAction] = []
        let popover = LanguageServerStatusPopover(popover: native, monitor: monitor, editorActionsEnabled: { true },
                                                  performEditorAction: { actions.append($0) }, perform: { _, _ in })
        let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                              styleMask: .borderless, backing: .buffered, defer: true)
        anchor.isReleasedWhenClosed = false
        anchor.alphaValue = 0
        anchor.ignoresMouseEvents = true
        anchor.contentView = popover.button
        defer {
            monitor.stop()
            popover.close()
            anchor.close()
        }
        popover.update([
            .init(server: .zls, state: .ready, progress: [], enabled: [.stop, .restart], processIdentifier: { serverPID }),
            .init(server: .zigAnalyzer, state: .stopped, progress: [], enabled: [.start, .restart]),
            .init(server: .odin, state: .stopped, progress: [], enabled: [.start, .restart]),
        ])
        let grid = popover.cardGridForCheck
        guard !popover.isObservingForCheck,
              popover.cardsForCheck.map(\.identifier?.rawValue) == ["edit", "zls", "zig-analyzer", "ols"].map({ "Edit.LanguageServer.card.\($0)" }),
              let editCard: NSView = LanguageServerCheck.statusView("card.edit", in: grid),
              let serverCard: NSView = LanguageServerCheck.statusView("card.zls", in: grid),
              let stoppedCard: NSView = LanguageServerCheck.statusView("card.zig-analyzer", in: grid),
              let editCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: editCard),
              let editIcon: NSImageView = LanguageServerCheck.statusView("logo", in: editCard),
              let swap: NSButton = LanguageServerCheck.statusView("hot-swap", in: editCard),
              let restart: NSButton = LanguageServerCheck.statusView("restart", in: editCard),
              let serverCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: serverCard),
              let serverMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: serverCard),
              let serverName: NSTextField = LanguageServerCheck.statusView("name", in: serverCard),
              let stoppedMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: stoppedCard) else {
            throw Failure(message: "Build the grid with Edit first and show CPU and memory values")
        }
        var shownWithReadings: [Bool] = []
        native.onShow = {
            shownWithReadings.append(editCPU.stringValue.contains("%") && serverCPU.stringValue.contains("%") &&
                                     serverMemory.stringValue != "Memory —")
        }

        popover.button.performClick(nil)
        guard !native.isShown else { throw Failure(message: "Wait for a cold sample before showing any cards") }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !native.isShown {
            guard clock.now < deadline else { throw Failure(message: "Present the popover after warming up its first readings") }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard shownWithReadings == [true], popover.isObservingForCheck, stoppedMemory.stringValue == "Memory —",
              !anchor.isVisible, !NSApp.isActive else {
            throw Failure(message: "Show ready CPU and memory on the first presentation")
        }

        let frames = popover.cardsForCheck.map { $0.convert($0.bounds, to: grid) }
        let cpu = serverCPU.convert(serverCPU.bounds, to: serverCard)
        let memory = serverMemory.convert(serverMemory.bounds, to: serverCard)
        let name = serverName.convert(serverName.bounds, to: serverCard)
        let editDetail: NSTextField? = LanguageServerCheck.statusView("detail", in: editCard)
        guard frames[0].minX == frames[2].minX, frames[1].minX == frames[3].minX, frames[0].minY == frames[1].minY,
              frames[2].minY == frames[3].minY, frames[0].maxX < frames[1].minX,
              cpu.minX > name.maxX, memory.minX == cpu.minX, cpu.midY > memory.midY,
              editIcon.image != nil, editDetail == nil, swap.title == "Hot Swap", restart.title == "Restart",
              swap.frame.maxX < restart.frame.minX else {
            throw Failure(message: "Lay out two columns, stack metrics beside the title, and show two actions on Edit")
        }

        try capture(popover.contentForCheck)
        swap.performClick(nil)
        guard actions == [.hotSwap], !native.isShown, !popover.isObservingForCheck, editCPU.stringValue.contains("%") else {
            throw Failure(message: "Close before Hot Swap and keep the last readings")
        }
        popover.button.performClick(nil)
        guard native.isShown, shownWithReadings == [true, true] else {
            throw Failure(message: "Reopen immediately with the cached values")
        }
        restart.performClick(nil)
        guard actions == [.hotSwap, .restart], !native.isShown else { throw Failure(message: "Dispatch the separate Restart action") }

        popover.button.performClick(nil)
        popover.update([.init(server: .zls, state: .stopped, progress: [], enabled: [.start])])
        guard serverCPU.stringValue == "CPU —", serverMemory.stringValue == "Memory —" else {
            throw Failure(message: "Clear measurements immediately when the server stops")
        }
        native.close()
        popover.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: native))
        guard !popover.isObservingForCheck, editCPU.stringValue.contains("%") else {
            throw Failure(message: "Stop updating the closed popover and keep its readings")
        }
        print("Edit process metrics passed for first presentation, the card grid and both Edit actions.")
    }
}
