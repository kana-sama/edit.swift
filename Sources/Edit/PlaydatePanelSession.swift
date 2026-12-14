import AppKit

/// Each window's current folder owns one build watch and USB connection for all its frames.
@MainActor
final class PlaydatePanelSession {
    let device: PlaydateDevice
    var onSelectionChange: (() -> Void)?
    private(set) var game: URL?
    private let directory: URL
    private let views = NSHashTable<PlaydatePreviewView>.weakObjects()
    private let presented = NSHashTable<PlaydatePreviewView>.weakObjects()
    private let deviceClients = NSHashTable<PlaydatePreviewView>.weakObjects()
    private let log = NSTextStorage()
    private(set) var latestFrame: CGImage?
    private(set) var previewRevision: UInt64 = 0
    var overviewLogLines: [String] { PanelSpacePreview.recentLines(in: log.string) }
    private var status = PlaydateStatus.waiting
    private var started = false
    private var closed = false
    private var pendingStop: Task<Void, Never>?
    private lazy var deployment: PlaydateGameDeployment = PlaydateGameDeployment(device: device, onLog: { [weak self] line in
        self?.appendLog(line)
    }) { [weak self] message in
        guard let self, !closed else { return }
        status = message
        previewRevision &+= 1
        for preview in views.allObjects { updateStatus(in: preview) }
    }

    init(device: PlaydateDevice, directory: URL) {
        self.device = device
        self.directory = directory
        device.onFrame = { [weak self] bits in
            guard let self, !closed, bits.count == 12_000, let source = CGDataProvider(data: bits as CFData),
                  let image = CGImage(width: 400, height: 240, bitsPerComponent: 1, bitsPerPixel: 1,
                                      bytesPerRow: 50, space: PlaydatePreviewView.framebufferColorSpace, bitmapInfo: [],
                                      provider: source, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent) else { return }
            latestFrame = image
            previewRevision &+= 1
            for preview in presented.allObjects { preview.showFrame(image) }
        }
        device.onLog = { [weak self] in self?.appendLog($0) }
        device.onConnection = { [weak self] connected, status in
            guard let self, started, !closed else { return }
            if !connected {
                let clear = !deployment.isDeploying
                if clear {
                    latestFrame = nil
                    previewRevision &+= 1
                }
                for preview in views.allObjects {
                    preview.releaseButtons()
                    if clear { preview.showFrame(nil) }
                }
            }
            deployment.deviceConnectionChanged(connected, status: status)
        }
    }

    func makeView() -> PlaydatePreviewView {
        let view = PlaydatePreviewView(storage: log)
        view.projectDirectory = directory
        view.onGameChange = { [weak self] in self?.select($0) }
        view.onRestart = { [weak self] in self?.deployment.restart() }
        view.onButton = { [weak device] button, down in device?.setButton(button, pressed: down) }
        view.setGame(game)
        updateStatus(in: view)
        view.showFrame(latestFrame)
        views.add(view)
        return view
    }

    private func appendLog(_ text: String) {
        guard !closed, !text.isEmpty else { return }
        let consoles = presented.allObjects.map(\.log)
        let following = consoles.map(\.followsOutput)
        log.beginEditing()
        log.append(NSAttributedString(string: text.hasSuffix("\n") ? text : text + "\n", attributes: [
            .font: MonospaceFont.regular.at(NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.textColor,
        ]))
        if log.length > 131_072 {
            let source = log.string as NSString
            let cutoff = source.lineRange(for: NSRange(location: log.length - 98_304, length: 0)).location
            let trim = cutoff >= log.length - 131_072 ? cutoff
                : NSMaxRange(source.rangeOfComposedCharacterSequence(at: log.length - 98_304))
            log.deleteCharacters(in: NSRange(location: 0, length: trim))
        }
        log.endEditing()
        previewRevision &+= 1
        for (console, follow) in zip(consoles, following) { console.didAppend(follow: follow) }
    }

    private func updateStatus(in preview: PlaydatePreviewView) {
        preview.setStatus(status, ready: device.ready && !deployment.isDeploying, canRestart: deployment.canRestart)
    }

    func select(_ url: URL?) {
        guard !closed, game != url else { return }
        game = url
        previewRevision &+= 1
        for preview in views.allObjects { preview.setGame(url) }
        updateConnection()
        deployment.select(url)
        onSelectionChange?()
    }

    func prepareForDisplay(_ view: PlaydatePreviewView) {
        view.showFrame(latestFrame)
        if !presented.contains(view) { view.log.didShow() }
    }

    func setPresented(_ view: PlaydatePreviewView, _ visible: Bool, inOverview: Bool = false) {
        guard !closed else { return }
        let live = visible && !inOverview
        if presented.contains(view) != live {
            if live {
                prepareForDisplay(view)
                presented.add(view)
            } else {
                presented.remove(view)
                view.releaseButtons()
                view.log.didHide()
            }
        }
        guard deviceClients.contains(view) != visible else { return }
        if visible { deviceClients.add(view) } else { deviceClients.remove(view) }
        updateConnection()
    }

    private func updateConnection() {
        let visibleViews = deviceClients.allObjects
        device.setPolling(!visibleViews.isEmpty)
        pendingStop?.cancel()
        pendingStop = nil
        if !visibleViews.isEmpty || game != nil {
            if !started {
                started = true
                device.start()
            }
        } else if started {
            // Moving a live frame can detach it and attach it to its destination in one event.
            pendingStop = Task { [weak self] in
                guard !Task.isCancelled, let self, !closed else { return }
                deployment.stopObservingDisk()
                device.stop()
                started = false
                pendingStop = nil
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        pendingStop?.cancel()
        pendingStop = nil
        for preview in views.allObjects { preview.releaseButtons() }
        deployment.stop()
        device.stop()
    }
}
