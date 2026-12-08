import AppKit

@MainActor
enum ProcessMetricsCheck {
    private final class UnorderedPopover: NSPopover {
        private var presented = false
        override var isShown: Bool { presented }
        override func show(relativeTo rect: NSRect, of anchor: NSView, preferredEdge: NSRectEdge) { presented = true }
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
        let popover = LanguageServerStatusPopover(popover: native, metricsInterval: .milliseconds(90), perform: { _, _ in })
        let anchor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                              styleMask: .borderless, backing: .buffered, defer: true)
        anchor.isReleasedWhenClosed = false
        anchor.alphaValue = 0
        anchor.ignoresMouseEvents = true
        anchor.contentView = popover.button
        defer {
            popover.close()
            anchor.close()
        }
        popover.update([
            .init(server: .zls, state: .ready, progress: [], enabled: [.stop, .restart], processIdentifier: { serverPID }),
            .init(server: .zigAnalyzer, state: .stopped, progress: [], enabled: [.start, .restart]),
        ])
        guard !popover.isMeasuringForCheck else { throw Failure(message: "Keep sampling off before opening") }
        popover.button.performClick(nil)
        let stack = popover.cardStackForCheck
        guard popover.isMeasuringForCheck, stack.arrangedSubviews.first?.identifier?.rawValue == "Edit.LanguageServer.card.edit",
              let editCard: NSView = LanguageServerCheck.statusView("card.edit", in: stack),
              let serverCard: NSView = LanguageServerCheck.statusView("card.zls", in: stack),
              let stoppedCard: NSView = LanguageServerCheck.statusView("card.zig-analyzer", in: stack),
              let editCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: editCard),
              let serverCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: serverCard),
              let serverMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: serverCard),
              let stoppedMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: stoppedCard) else {
            throw Failure(message: "Show Edit above its language servers with metric labels")
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while !editCPU.stringValue.contains("%") || !serverCPU.stringValue.contains("%") {
            guard clock.now < deadline else { throw Failure(message: "Update CPU for Edit and its running language server") }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard serverMemory.stringValue != "Memory —", stoppedMemory.stringValue == "Memory —",
              !anchor.isVisible, !NSApp.isActive else {
            throw Failure(message: "Show memory only for running processes without presenting a test window")
        }
        try capture(popover.contentForCheck)
        popover.update([.init(server: .zls, state: .stopped, progress: [], enabled: [.start])])
        guard serverCPU.stringValue == "CPU —", serverMemory.stringValue == "Memory —" else {
            throw Failure(message: "Clear measurements immediately when the server stops")
        }
        native.close()
        popover.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: native))
        guard !popover.isMeasuringForCheck, editCPU.stringValue == "CPU —" else {
            throw Failure(message: "Stop sampling when macOS dismisses the popover")
        }
        print("Edit process metrics passed for the full tree, a language server, and a stopped server.")
    }
}
