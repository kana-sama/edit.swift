import AppKit

@MainActor
enum ProcessMetricsCheck {
    private final class UnorderedPopover: NSPopover {
        private var presented = false
        private let backing = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 200),
                                       styleMask: .borderless, backing: .buffered, defer: true)
        private(set) var lastCloseWasAnimated: Bool?
        var onShow: (() -> Void)?
        override var isShown: Bool { presented }
        override func show(relativeTo rect: NSRect, of anchor: NSView, preferredEdge: NSRectEdge) {
            onShow?()
            backing.alphaValue = 0
            backing.ignoresMouseEvents = false
            backing.contentView = contentViewController?.view
            presented = true
        }
        override func close() {
            delegate?.popoverWillClose?(Notification(name: NSPopover.willCloseNotification, object: self))
            lastCloseWasAnimated = animates
            presented = false
            backing.contentView = nil
            delegate?.popoverDidClose?(Notification(name: NSPopover.didCloseNotification, object: self))
        }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func run(in app: Edit, document: DocumentWindow, capture: (NSView) throws -> Void = { _ in }) async throws {
        let fixture = URL(filePath: NSTemporaryDirectory()).appending(path: "metrics-shell")
        try #"""
            #!/bin/sh
            (while :; do :; done) &
            worker=$!
            trap 'kill "$worker" 2>/dev/null; wait "$worker" 2>/dev/null || true' EXIT
            trap 'exit 0' HUP TERM
            printf '%s\n' "$worker" > "$0.$$.ready"
            printf '%s\nMetricsShellHistory\n' "$worker"
            read -r stop
            """#.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)

        let server = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        server.executableURL = URL(filePath: "/bin/sh")
        server.arguments = [fixture.path]
        server.standardInput = stdin
        server.standardOutput = stdout
        try server.run()
        defer {
            try? stdin.fileHandleForWriting.close()
            server.waitUntilExit()
        }
        var lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
        guard let line = try await lines.next(), let workerPID = pid_t(line), workerPID > 0 else {
            throw Failure(message: "Load the process metrics fixture")
        }
        let peerServer = Process()
        peerServer.executableURL = URL(filePath: "/bin/sleep")
        peerServer.arguments = ["30"]
        try peerServer.run()
        defer {
            if peerServer.isRunning { peerServer.terminate() }
            peerServer.waitUntilExit()
        }

        let peer = app.makeDocument()
        let originalShell = TerminalPanel.shellForCheck
        TerminalPanel.shellForCheck = fixture.path
        defer {
            if app.documents.contains(where: { $0 === peer }) { peer.window.close() }
            document.closeTerminalSessions()
            TerminalPanel.shellForCheck = originalShell
        }
        document.showTerminal()
        peer.showTerminal()
        let clock = ContinuousClock()
        let terminalDeadline = clock.now + .seconds(5)
        func readyWorkers() -> [pid_t] {
            app.processUsageGroups.keys.compactMap { pid in
                let marker = fixture.appendingPathExtension("\(pid).ready")
                guard let content = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
                return pid_t(content.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        var terminalWorkers = readyWorkers()
        while terminalWorkers.count < 2 {
            guard clock.now < terminalDeadline else { throw Failure(message: "Start both terminal commands before measuring their processes") }
            try await Task.sleep(for: .milliseconds(10))
            terminalWorkers = readyWorkers()
        }
        let terminalRoots = app.processUsageGroups
        peer.togglePanel(.right)
        guard !peer.isTerminalVisible, app.processUsageGroups == terminalRoots,
              document.languageFeatures.statusButton.window === document.window,
              document.languageFeatures.statusIndicatorForCheck == nil else {
            throw Failure(message: "Include the hidden terminal in the other window and expose metrics without LSP")
        }

        let root = getpid()
        let serverPID = server.processIdentifier
        let peerServerPID = peerServer.processIdentifier
        let serverGroups: [pid_t: ProcessUsageGroup] = [
            serverPID: .languageServer(serverPID), peerServerPID: .languageServer(peerServerPID),
        ]
        let groups = terminalRoots.merging(serverGroups) { current, _ in current }
        let previous = await Task.detached { ProcessUsageSnapshot.read(root: root) }.value
        try await Task.sleep(for: .milliseconds(120))
        let current = await Task.detached { ProcessUsageSnapshot.read(root: root) }.value
        let split = current.usage(for: root, since: previous, grouping: groups)
        let separateTerminals = terminalRoots.keys.compactMap { current.usage(for: $0, since: previous)[.edit] }
        guard let total = current.usage(for: root, since: previous)[.edit],
              let edit = split[.edit], let terminals = split[.terminals],
              let visibleServer = split[.languageServer(serverPID)], let hiddenServer = split[.languageServer(peerServerPID)],
              let worker = current.usage(for: workerPID, since: previous)[.edit],
              worker.memoryBytes > 0, visibleServer.memoryBytes > worker.memoryBytes, hiddenServer.memoryBytes > 0,
              let totalCPU = total.cpuPercent, let workerCPU = worker.cpuPercent, workerCPU > 5,
              let visibleServerCPU = visibleServer.cpuPercent, visibleServerCPU >= workerCPU,
              let hiddenServerCPU = hiddenServer.cpuPercent, let editCPU = edit.cpuPercent,
              let terminalCPU = terminals.cpuPercent, terminalCPU > 5,
              terminalWorkers.allSatisfy({ (current.usage(for: $0, since: previous)[.edit]?.memoryBytes ?? 0) > 0 }),
              separateTerminals.count == 2, terminals.memoryBytes == separateTerminals.reduce(0, { $0 + $1.memoryBytes }),
              abs(terminalCPU - separateTerminals.reduce(0.0, { $0 + ($1.cpuPercent ?? 0) })) < 0.001,
              edit.memoryBytes + terminals.memoryBytes + visibleServer.memoryBytes == total.memoryBytes - hiddenServer.memoryBytes,
              abs(editCPU + terminalCPU + visibleServerCPU - (totalCPU - hiddenServerCPU)) < 0.001,
              previous.usage(for: serverPID, since: nil)[.edit]?.cpuPercent == nil else {
            throw Failure(message: "Attribute CPU and memory to non-overlapping cards (usage by group: \(split))")
        }

        let native = UnorderedPopover()
        let monitor = ProcessUsageMonitor(interval: .milliseconds(100),
                                          processGroups: { app.processUsageGroups.merging(serverGroups) { current, _ in current } })
        var actions: [LanguageServerStatusPopover.EditorAction] = []
        let popover = LanguageServerStatusPopover(popover: native, monitor: monitor, editorActionsEnabled: { true },
                                                  performEditorAction: { actions.append($0) },
                                                  terminalStopEnabled: { app.canStopTerminalSessions },
                                                  stopTerminals: { app.stopTerminalSessions() }, perform: { _, _ in })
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
        let indexing = LSPWorkDoneActivity(title: "Indexing generated workspace modules and their dependencies")
        popover.update([
            .init(server: .zls, state: .ready, progress: [indexing], enabled: [.stop, .restart], processIdentifier: { serverPID }),
            .init(server: .zigAnalyzer, state: .stopped, progress: [], enabled: [.start, .restart]),
            .init(server: .odin, state: .stopped, progress: [], enabled: [.start, .restart]),
        ])
        let grid = popover.cardGridForCheck
        guard !popover.isObservingForCheck,
              popover.cardsForCheck.map(\.identifier?.rawValue) ==
                ["edit", "terminals", "zls", "zig-analyzer", "ols"].map({ "Edit.LanguageServer.card.\($0)" }),
              let editCard: NSView = LanguageServerCheck.statusView("card.edit", in: grid),
              let terminalCard: NSView = LanguageServerCheck.statusView("card.terminals", in: grid),
              let serverCard: NSView = LanguageServerCheck.statusView("card.zls", in: grid),
              let stoppedCard: NSView = LanguageServerCheck.statusView("card.zig-analyzer", in: grid),
              let editUsage: ProcessUsageView = LanguageServerCheck.statusView("usage", in: editCard),
              let terminalUsage: ProcessUsageView = LanguageServerCheck.statusView("usage", in: terminalCard),
              let serverUsage: ProcessUsageView = LanguageServerCheck.statusView("usage", in: serverCard),
              let editCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: editCard),
              let editMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: editCard),
              let terminalCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: terminalCard),
              let terminalMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: terminalCard),
              let terminalStop: NSButton = LanguageServerCheck.statusView("stop-terminals", in: terminalCard),
              let editIcon: NSImageView = LanguageServerCheck.statusView("logo", in: editCard),
              let swap: NSButton = LanguageServerCheck.statusView("hot-swap", in: editCard),
              let restart: NSButton = LanguageServerCheck.statusView("restart", in: editCard),
              let serverCPU: NSTextField = LanguageServerCheck.statusView("usage.cpu", in: serverCard),
              let serverMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: serverCard),
              let serverName: NSTextField = LanguageServerCheck.statusView("name", in: serverCard),
              let stoppedMemory: NSTextField = LanguageServerCheck.statusView("usage.memory", in: stoppedCard) else {
            throw Failure(message: "Build the grid with Edit first and show CPU and memory values")
        }
        let button = popover.button
        func clickStatusButton() { _ = button.sendAction(button.action, to: button.target) }
        clickStatusButton()
        guard native.isShown, popover.isObservingForCheck, monitor.history.isEmpty,
              editCPU.stringValue == "—", !anchor.isVisible, let window = grid.window else {
            throw Failure(message: "Open immediately while the first sample is pending")
        }
        let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reducedMotion {
            try await Task.sleep(for: .milliseconds(350))
            clickStatusButton()
            guard native.isShown, window.ignoresMouseEvents else {
                throw Failure(message: "Keep the popover present while its closing animation runs")
            }
            clickStatusButton()
            guard native.isShown, !window.ignoresMouseEvents else {
                throw Failure(message: "Reverse dismissal on the first click during the closing animation")
            }
            // Let the interrupted close completion run before trying another close.
            try await Task.sleep(for: .milliseconds(230))
            guard native.isShown, popover.isObservingForCheck else {
                throw Failure(message: "An interrupted close cannot dismiss the reopened popover")
            }
        }
        clickStatusButton()
        if !reducedMotion { try await Task.sleep(for: .milliseconds(230)) }
        guard !native.isShown, native.lastCloseWasAnimated == false, !popover.isObservingForCheck else {
            throw Failure(message: "Finish dismissal and disconnect the readings")
        }
        clickStatusButton()
        guard native.isShown, popover.isObservingForCheck else {
            throw Failure(message: "Reopen immediately after dismissal completes")
        }
        native.close()
        guard !native.isShown, !popover.isObservingForCheck else {
            throw Failure(message: "Clear the readings observer when AppKit closes the popover")
        }
        // Exercise a localized byte count and a multi-core CPU value wider than ordinary readings.
        serverUsage.update([.init(uptimeNanoseconds: 1, usage: .init(memoryBytes: 1023, cpuPercent: 3200))], pid: serverPID)
        grid.layoutSubtreeIfNeeded()
        guard let detail: NSTextField = LanguageServerCheck.statusView("detail", in: serverCard),
              let memoryTrack = serverMemory.superview,
              detail.intrinsicContentSize.width > detail.bounds.width,
              detail.convert(detail.bounds, to: serverCard).maxX < memoryTrack.convert(memoryTrack.bounds, to: serverCard).minX,
              detail.toolTip?.contains(indexing.title) == true else {
            throw Failure(message: "Truncate long LSP progress before the memory bar and keep the full status in its tooltip")
        }
        for card in popover.cardsForCheck {
            for key in ["usage.memory", "usage.cpu"] {
                guard let field: NSTextField = LanguageServerCheck.statusView(key, in: card), let track = field.superview,
                      abs(track.bounds.width - memoryTrack.bounds.width) < 0.5,
                      field.bounds.width >= field.intrinsicContentSize.width - 0.5 else {
                    throw Failure(message: "Fit complete readings in equally wide CPU and memory bars across all cards")
                }
            }
        }

        func waitForHistory(_ failure: String, until condition: () -> Bool) async throws {
            let deadline = clock.now + .seconds(2)
            while !condition() {
                guard clock.now < deadline else { throw Failure(message: failure) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let serverGroup = ProcessUsageGroup.languageServer(serverPID)
        let plots = [(ProcessUsageGroup.edit, editUsage), (.terminals, terminalUsage), (serverGroup, serverUsage)]
        monitor.start()
        try await waitForHistory("Sample all three groups before opening the popover") {
            !native.isShown && !popover.isObservingForCheck && plots.allSatisfy {
                (monitor.history[$0.0]?.compactMap(\.usage.cpuPercent).count ?? 0) >= 2
            } && (monitor.readings[serverGroup]?.cpuPercent ?? 0) > 5
        }
        guard kill(workerPID, SIGSTOP) == 0 else { throw Failure(message: "Pause the fixture's CPU load") }
        defer { _ = kill(workerPID, SIGCONT) }
        try await waitForHistory("Sample the drop in CPU load while the popover is closed") {
            (monitor.readings[serverGroup]?.cpuPercent ?? 100) < 5
        }

        var shownWithReadings: [Bool] = []
        native.onShow = {
            let chartsAreCurrent = plots.allSatisfy { group, view in
                let samples = monitor.history[group] ?? []
                let chart = view.chartSamplesForCheck
                return chart.cpu.count >= 2 && chart.cpu == samples.compactMap(\.usage.cpuPercent) &&
                    chart.memory == samples.map { Double($0.usage.memoryBytes) }
            }
            let serverCPUHistory = serverUsage.chartSamplesForCheck.cpu
            shownWithReadings.append(editCPU.stringValue.contains("%") && serverCPU.stringValue.contains("%") &&
                                     serverMemory.stringValue != "—" && terminalMemory.stringValue != "—" &&
                                     terminalCPU.stringValue.contains("%") && chartsAreCurrent &&
                                     serverCPUHistory.contains(where: { $0 > 5 }) && (serverCPUHistory.last ?? 100) < 5)
        }

        popover.button.performClick(nil)
        guard native.isShown, shownWithReadings == [true], popover.isObservingForCheck, stoppedMemory.stringValue == "—",
              !anchor.isVisible, !NSApp.isActive else {
            throw Failure(message: "Show previous CPU peaks and current values on the first presentation")
        }
        for (group, field) in [(ProcessUsageGroup.edit, editMemory), (.terminals, terminalMemory),
                               (.languageServer(serverPID), serverMemory)] {
            guard let bytes = monitor.readings[group]?.memoryBytes,
                  field.stringValue == ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory) else {
                throw Failure(message: "Show only the footprint attributed to each visible card")
            }
        }

        let frames = popover.cardsForCheck.map { $0.convert($0.bounds, to: grid) }
        let cpu = serverCPU.convert(serverCPU.bounds, to: serverCard)
        let memory = serverMemory.convert(serverMemory.bounds, to: serverCard)
        let name = serverName.convert(serverName.bounds, to: serverCard)
        let editDetail: NSTextField? = LanguageServerCheck.statusView("detail", in: editCard)
        guard frames[0].minX == frames[2].minX, frames[1].minX == frames[3].minX, frames[0].minY == frames[1].minY,
              frames[2].minY == frames[3].minY, frames[0].maxX < frames[1].minX,
              cpu.minX > name.maxX, memory.maxX == cpu.maxX, cpu.midY > memory.midY,
              editIcon.image != nil, editDetail == nil, swap.title == "Hot Swap", restart.title == "Restart",
              swap.frame.maxX < restart.frame.minX, terminalStop.title == "Stop", terminalStop.isEnabled else {
            throw Failure(message: "Lay out two columns with the editor actions and the terminal Stop button")
        }

        let chart = editUsage.convert(NSPoint(x: editUsage.bounds.midX, y: editUsage.bounds.midY), to: nil)
        let action = swap.convert(NSPoint(x: swap.bounds.midX, y: swap.bounds.midY), to: nil)
        guard EditApplication.clickCursor(in: window, at: chart) === NSCursor.arrow,
              EditApplication.clickCursor(in: window, at: action) === NSCursor.pointingHand else {
            throw Failure(message: "Show an arrow over process history and a pointing hand over its enabled action")
        }
        try capture(popover.contentForCheck)
        swap.performClick(nil)
        guard actions == [.hotSwap], !native.isShown, !popover.isObservingForCheck, editCPU.stringValue.contains("%") else {
            throw Failure(message: "Close before Hot Swap and keep the last readings")
        }
        let lastShownSample = monitor.history[.edit]?.last?.uptimeNanoseconds
        try await waitForHistory("Keep sampling without an open popover") {
            monitor.history[.edit]?.last?.uptimeNanoseconds != lastShownSample && !popover.isObservingForCheck
        }
        popover.button.performClick(nil)
        guard native.isShown, shownWithReadings == [true, true] else {
            throw Failure(message: "Reopen immediately with the cached values")
        }
        restart.performClick(nil)
        guard actions == [.hotSwap, .restart], !native.isShown else { throw Failure(message: "Dispatch the separate Restart action") }

        popover.button.performClick(nil)
        popover.update([.init(server: .zls, state: .stopped, progress: [], enabled: [.start])])
        guard serverCPU.stringValue == "—", serverMemory.stringValue == "—",
              serverUsage.chartSamplesForCheck.cpu.isEmpty else {
            throw Failure(message: "Clear measurements immediately when the server stops")
        }
        popover.update([])
        terminalStop.performClick(nil)
        guard native.isShown, !terminalStop.isEnabled, !app.canStopTerminalSessions,
              app.documents.contains(where: { $0 === peer }), app.documents.contains(where: { $0 === document }),
              server.isRunning, peerServer.isRunning else {
            throw Failure(message: "Stop sessions across both windows while keeping the editor and servers available")
        }
        let stopDeadline = clock.now + .seconds(2)
        let stoppedPIDs = Array(terminalRoots.keys) + terminalWorkers
        while stoppedPIDs.contains(where: { kill($0, 0) == 0 }) {
            guard clock.now < stopDeadline else { throw Failure(message: "Reap both terminal shells and their commands") }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await waitForHistory("Update the terminal card after its processes stop") {
            terminalCPU.stringValue == "0.0%"
        }
        guard native.isShown, popover.cardsForCheck.count == 2, terminalCPU.stringValue == "0.0%",
              terminalUsage.chartSamplesForCheck.cpu.contains(where: { $0 > 5 }), app.processUsageGroups.isEmpty else {
            throw Failure(message: "Keep previous terminal CPU peaks after the terminal usage drops to zero")
        }
        native.close()
        guard !popover.isObservingForCheck, editCPU.stringValue.contains("%") else {
            throw Failure(message: "Stop updating the closed popover and keep its readings")
        }
        for stopped in [document, peer] {
            guard case .pane(let pane) = stopped.sessionDocument().terminal?.panel.spaces.first?.layout,
                  pane.isShellFrozen == true, pane.transcript.contains("MetricsShellHistory") else {
                throw Failure(message: "Keep the stopped shell's history in each window, including the hidden terminal")
            }
        }
        document.showTerminal()
        guard let restart = PanelSessionCheck.find("Edit.Terminal.RestartShell", in: document.window.contentView) as? NSButton,
              !restart.isHidden, restart.isEnabled else { throw Failure(message: "Offer Restart for the frozen shell") }
        restart.performClick(nil)
        let reopenDeadline = clock.now + .seconds(2)
        while document.terminalProcessIDs.isEmpty {
            guard clock.now < reopenDeadline else { throw Failure(message: "Restart the shell in the existing panel after Stop") }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard app.canStopTerminalSessions, !document.terminalProcessIDs.contains(where: { stoppedPIDs.contains($0) }) else {
            throw Failure(message: "Make Stop available for the newly opened session")
        }
        print("Edit process metrics passed for background history, first presentation, terminal attribution and Stop, and both Edit actions.")
    }
}
