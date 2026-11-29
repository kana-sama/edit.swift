import AppKit

/// The active folder owns the build watch and USB connection, including while its shell is visible.
@MainActor
final class PlaydatePanelSession {
    let view = PlaydateDevicePanelView(frame: .zero)
    let device: PlaydateDevice
    private(set) var game: URL?
    private var visible = false
    private var started = false
    private var closed = false
    private lazy var deployment: PlaydateGameDeployment = PlaydateGameDeployment(device: device) { [weak self] message in
        guard let self, !closed else { return }
        view.setStatus(message, ready: device.connected && !deployment.isDeploying, canRestart: deployment.canRestart)
    }

    init(device: PlaydateDevice, directory: URL) {
        self.device = device
        view.projectDirectory = directory
        view.onGameChange = { [weak self] in self?.select($0) }
        view.onRestart = { [weak self] in self?.deployment.restart() }
        view.onButton = { [weak device] button, down in device?.setButton(button, pressed: down) }
        device.onFrame = { [weak view] frame in view?.showFrame(frame) }
        device.onLog = { [weak view] line in view?.appendLog(line) }
        device.onConnection = { [weak self] connected, status in
            guard let self, started, !closed else { return }
            if !connected { view.releaseButtons() }
            if !deployment.isDeploying {
                view.setStatus(status, ready: connected, canRestart: deployment.canRestart)
                if !connected { view.showFrame(nil) }
            }
            if connected { deployment.deviceDidConnect() }
            else { deployment.deviceDidDisconnect() }
        }
    }

    func select(_ url: URL?) {
        guard !closed, game != url else { return }
        game = url
        view.setGame(url)
        updateConnection()
        deployment.select(url)
    }

    func setVisible(_ value: Bool) {
        guard !closed else { return }
        visible = value
        if !visible { view.releaseButtons() }
        updateConnection()
    }

    private func updateConnection() {
        device.setPolling(visible)
        let needed = visible || game != nil
        guard needed != started else { return }
        started = needed
        if needed { device.start() }
        else { device.stop() }
    }

    func close() {
        guard !closed else { return }
        closed = true
        view.releaseButtons()
        deployment.stop()
        device.stop()
    }
}
