import AppKit
import Darwin
import SwiftTerm

/// Keeps SwiftTerm's renderer, PTY and subprocess alive while a document rebuilds its panels.
@MainActor
public final class TerminalSessionView: LocalProcessTerminalView {
    // SwiftTerm invokes output observers off the main actor. ARC guards weak loads,
    // and this reference is assigned only when it is created.
    private final class WeakReference: @unchecked Sendable {
        weak var view: TerminalSessionView?
        init(_ view: TerminalSessionView) { self.view = view }
    }

    public var onFileLink: ((NSPoint?, TerminalLinkRequest?) -> Bool)?
    public var makeContextMenu: (() -> NSMenu?)?
    public var onShellEnvironment: ((String, [String: String]) -> Void)?
    public var onShellActivity: (() -> Void)?
    public private(set) var shellIntegrationActive = false
    public private(set) var promptDirectory: URL?
    public private(set) var runningCommand: String?
    public private(set) var commandDirectory: URL?
    private var integrationToken: String?
    private var commandToResume: (line: String, directory: URL)?
    private var replay: (invocation: String, original: String, directory: URL)?
    public var pendingReplay: (line: String, directory: URL)? {
        commandToResume ?? replay.map { ($0.original, $0.directory) }
    }
    public var hasRemoteDirectory = false
    public var startedShell = false
    public var shellName: String?
    public var runLifetime: AnyObject?
    public var lastRunTarget: Data?
    public private(set) var isPermanentlyClosed = false
    public private(set) var isShellFrozen = false
    public private(set) var isStoppingShell = false
    private var detachOwner: (() -> Void)?
    private var shellEnvironment: Task<Void, Never>?
    private var shellStopEscalation: Task<Void, Never>?
    private var inputAwaitingShell: [UInt8]?
    private var commandClick: NSPoint?
    private var linkClick: NSPoint?
    private var activatedLink = false
    private var promptObservation: TerminalOscObservation?
    private var prompt = TerminalPrompt()
    private var startupPrompt: TerminalPrompt.Line?
    private var learningStartupPrompt = false
    private var appearanceColors: (foreground: NSColor, background: NSColor, scheme: TerminalColorScheme)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        effectiveAppearance.performAsCurrentDrawingAppearance { applyAppearanceColors() }
        minimumContrastRatio = 4.5
        let reference = WeakReference(self)
        promptObservation = observeOscEvents { event in
            guard event.code == 133 else { return }
            DispatchQueue.main.async {
                if event.payload.starts(with: "Edit;".utf8) { reference.view?.observeShellActivity(event) }
                else { reference.view?.prompt.observe(event) }
            }
        }
    }

    public required init?(coder: NSCoder) { nil }

    public override func viewDidChangeEffectiveAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if appearanceColors != nil, !isPermanentlyClosed { applyAppearanceColors() }
            super.viewDidChangeEffectiveAppearance()
        }
    }

    private func applyAppearanceColors() {
        guard let foreground = NSColor.textColor.usingColorSpace(.sRGB),
              let background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) else { return }
        let previous = appearanceColors
        // SwiftTerm stores the defaults as RGB and can echo them back as concrete colors.
        if previous.map({ matchesDefault(nativeForegroundColor, $0.foreground) }) ?? true {
            nativeForegroundColor = foreground
        }
        if previous.map({ matchesDefault(nativeBackgroundColor, $0.background) }) ?? true {
            nativeBackgroundColor = background.withAlphaComponent(0)
        }
        let scheme: TerminalColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .dark : .light
        appearanceColors = (foreground, background, scheme)
        if previous?.scheme != scheme { updateColorScheme(scheme, notify: previous != nil) }
    }

    private func matchesDefault(_ color: NSColor, _ previousDefault: NSColor) -> Bool {
        guard let color = color.usingColorSpace(.sRGB) else { return false }
        // A terminal color round trip quantizes each RGB component to 16 bits.
        let tolerance = 1.0 / 65_535
        return abs(color.redComponent - previousDefault.redComponent) <= tolerance
            && abs(color.greenComponent - previousDefault.greenComponent) <= tolerance
            && abs(color.blueComponent - previousDefault.blueComponent) <= tolerance
    }

    public func attachPane(delegate: any LocalProcessTerminalViewDelegate, detach: @escaping () -> Void) {
        detachPane()
        processDelegate = delegate
        detachOwner = detach
    }

    private func detachPane() {
        let detach = detachOwner
        detachOwner = nil
        processDelegate = nil
        onFileLink = nil
        makeContextMenu = nil
        onShellEnvironment = nil
        onShellActivity = nil
        detach?()
    }

    public func closeSession() {
        isPermanentlyClosed = true
        cancelShellLaunch()
        shellStopEscalation?.cancel()
        stopLearningStartupPrompt()
        promptObservation?.cancel()
        detachPane()
        terminate()
        updateUiClosed()
    }

    private func cancelShellLaunch() {
        shellEnvironment?.cancel()
        shellEnvironment = nil
        inputAwaitingShell = nil
    }

    public func stopShell() {
        guard !isShellFrozen, !isStoppingShell else { return }
        cancelShellLaunch()
        guard process.running || process.windingDown else { return }
        isStoppingShell = true
        process.terminate()
        // Interactive shells can ignore TERM. Give their signal handlers time to clean up.
        let pid = process.shellPid
        guard pid > 0 else { return }
        shellStopEscalation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, isStoppingShell, process.shellPid == pid else { return }
            _ = kill(pid, SIGKILL)
        }
    }

    public func freezeShell() {
        isShellFrozen = true
        cancelShellLaunch()
        stopLearningStartupPrompt()
        unmarkText()
        allowMouseReporting = false
    }

    public func prepareShellRestart() {
        isShellFrozen = false
        startedShell = false
        allowMouseReporting = true
        hasRemoteDirectory = false
        prompt = TerminalPrompt()
        startupPrompt = nil
    }

    public func prepareIntegration(token: String, resuming: String?, in directory: URL) {
        integrationToken = token
        shellIntegrationActive = false
        promptDirectory = nil
        runningCommand = nil
        commandDirectory = nil
        commandToResume = inputAwaitingShell?.isEmpty == false ? nil : resuming.map { ($0, directory) }
        replay = nil
    }

    private func observeShellActivity(_ event: TerminalOscEvent) {
        guard !isPermanentlyClosed, !isShellFrozen, !isStoppingShell, let integrationToken,
              let payload = String(bytes: event.payload, encoding: .utf8) else { return }
        let fields = payload.split(separator: ";", maxSplits: 4, omittingEmptySubsequences: false)
        guard fields.count >= 4, fields[0] == "Edit", fields[1] == integrationToken,
              let path = String(fields[3]).removingPercentEncoding, path.hasPrefix("/") else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        switch fields[2] {
        case "P":
            shellIntegrationActive = true
            promptDirectory = directory
            runningCommand = nil
            commandDirectory = nil
            replay = nil
            hasRemoteDirectory = false
            if let command = commandToResume {
                commandToResume = nil
                // Replay ordinary lines as entered so the prompt and shell history show the command.
                // Encode multiline input and terminal control characters as one inert argument.
                let inOriginalDirectory = command.directory.resolvingSymlinksInPath().standardizedFileURL.path ==
                    directory.resolvingSymlinksInPath().standardizedFileURL.path
                let invocation = inOriginalDirectory && command.line.rangeOfCharacter(from: .controlCharacters) == nil
                    ? command.line : "__edit_replay " + Data(command.directory.path.utf8).base64EncodedString() +
                        " " + Data(command.line.utf8).base64EncodedString()
                replay = (invocation, command.line, command.directory)
                send(txt: invocation + "\r")
            }
        case "C":
            guard fields.count == 5 else { return }
            promptDirectory = nil
            let line = String(fields[4]).removingPercentEncoding
            runningCommand = line == replay?.invocation ? replay?.original : line
            commandDirectory = line == replay?.invocation ? replay?.directory : directory
        default: return
        }
        onShellActivity?()
    }

    public func resolveShellEnvironment(_ shell: String,
                                        resolve: @escaping @Sendable () async -> [String: String]) {
        inputAwaitingShell = []
        shellEnvironment = Task { [weak self] in
            let values = await resolve()
            guard !Task.isCancelled, let self else { return }
            shellEnvironment = nil
            onShellEnvironment?(shell, values)
        }
    }

    public func sendPendingInput() {
        guard let input = inputAwaitingShell else { return }
        inputAwaitingShell = nil
        if !input.isEmpty { send(source: self, data: input[...]) }
    }

    public override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !isShellFrozen, !isStoppingShell else { return }
        // Input typed during startup takes precedence over inserting a replay into that line.
        if commandToResume != nil, let first = data.first, first != 0x1B { commandToResume = nil }
        if promptDirectory != nil, data.contains(13) || data.contains(10) {
            promptDirectory = nil
            onShellActivity?()
        }
        if inputAwaitingShell != nil {
            inputAwaitingShell?.append(contentsOf: data)
        } else {
            super.send(source: source, data: data)
        }
    }

    public func learnStartupPrompt() {
        learningStartupPrompt = true
        let reference = WeakReference(self)
        setProcessOutputHandler {
            guard reference.view?.terminalInputStateSnapshot()?.bracketedPasteMode == true else { return }
            DispatchQueue.main.async {
                guard let view = reference.view, view.learningStartupPrompt,
                      let snapshot = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: -1)),
                      snapshot.inputState.bracketedPasteMode, let line = TerminalPrompt.Line(snapshot) else { return }
                view.startupPrompt = line
                view.stopLearningStartupPrompt()
            }
        }
    }

    public func stopLearningStartupPrompt() {
        guard learningStartupPrompt else { return }
        learningStartupPrompt = false
        setProcessOutputHandler(nil)
    }

    public func trailingPromptRow(in snapshot: TerminalContentSnapshot, atShellPrompt: Bool) -> Int? {
        prompt.trailingRow(in: snapshot, startupLine: atShellPrompt ? startupPrompt : nil)
    }

    public override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        // A running test can own a temporary executable that must survive until it exits.
        let lifetime = runLifetime
        runLifetime = nil
        defer { withExtendedLifetime(lifetime) {} }
        shellStopEscalation?.cancel()
        shellStopEscalation = nil
        if isStoppingShell {
            isStoppingShell = false
            freezeShell()
        }
        super.processTerminated(source, exitCode: exitCode)
    }

    public override func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        runLifetime = nil
        super.processFailedToStart(source, error: error)
    }

    public override func paste(_ sender: Any) {
        guard !isShellFrozen, !isStoppingShell else { return }
        stopLearningStartupPrompt()
        super.paste(sender)
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        guard !isShellFrozen, !isStoppingShell else { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !isShellFrozen, !isStoppingShell else { return }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    public override func mouseDown(with event: NSEvent) {
        commandClick = event.clickCount == 1 && event.modifierFlags.contains(.command) ? event.locationInWindow : nil
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        commandClick = nil
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        activatedLink = false
        let point = event.locationInWindow
        if !hasRemoteDirectory, let down = commandClick, event.modifierFlags.contains(.command),
           hypot(down.x - point.x, down.y - point.y) < 3, currentMouseMode == .off,
           visibleRect.contains(convert(point, from: nil)) {
            linkClick = point
        }
        defer {
            commandClick = nil
            linkClick = nil
        }
        super.mouseUp(with: event)
        if !activatedLink, let linkClick { _ = onFileLink?(linkClick, nil) }
    }

    public override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        activatedLink = true
        if !hasRemoteDirectory, onFileLink?(linkClick, request) == true { return }
        super.requestOpenLink(source: source, request: request)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        guard let makeContextMenu else { return super.menu(for: event) }
        window?.makeFirstResponder(self)
        return makeContextMenu()
    }
}

private struct TerminalPrompt {
    struct Line: Equatable {
        let cells: ArraySlice<TerminalCellSnapshot>
        let cursorColumn: Int

        init?(_ snapshot: TerminalContentSnapshot) {
            guard !snapshot.inputState.isAlternateBuffer, snapshot.cursorColumn > 0,
                  let row = snapshot.rows.last(where: { $0.cells.contains { !$0.isBlank } }),
                  row.absoluteRow == snapshot.cursorRow, !row.isWrapped,
                  row.cells.dropFirst(snapshot.cursorColumn).allSatisfy(\.isBlank) else { return nil }
            guard !row.text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            cells = row.cells.prefix(snapshot.cursorColumn)
            cursorColumn = snapshot.cursorColumn
        }
    }

    private var start: Position?
    private var end: Position?
    private var shellMarksPrompts = false

    mutating func observe(_ event: TerminalOscEvent) {
        let fields = String(decoding: event.payload, as: UTF8.self).split(separator: ";")
        switch fields.first {
        case "A", "N", "P":
            if let kind = fields.dropFirst().first(where: { $0.hasPrefix("k=") }), kind != "k=i" { return }
            shellMarksPrompts = true
            start = event.cursor.col == 0 ? event.cursor : nil
            end = nil
        case "B", "I":
            end = event.cursor
        case "C", "D":
            start = nil
            end = nil
        default:
            break
        }
    }

    func trailingRow(in snapshot: TerminalContentSnapshot, startupLine: Line?) -> Int? {
        guard let line = Line(snapshot) else { return nil }
        if shellMarksPrompts {
            // OSC reports live-screen coordinates. Limit detection to a complete single row.
            guard let start, let end, start.row == end.row, end.col == line.cursorColumn,
                  snapshot.liveTopRow + end.row == snapshot.cursorRow else { return nil }
        } else {
            guard snapshot.inputState.bracketedPasteMode, line == startupLine else { return nil }
        }
        return snapshot.cursorRow
    }
}

