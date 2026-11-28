import AVFoundation
import ScreenCaptureKit

@MainActor
final class PlaydateCapture: NSObject, @preconcurrency SCStreamOutput, SCStreamDelegate {
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let receiver: AVSampleBufferVideoRenderer.Receiver
    private var stream: SCStream?
    private var generation = 0
    private var receivedFrame = false
    private var captureFailure: (any Error)?
    private var onFailure: (@MainActor (String) -> Void)?
    private var lcd = PlaydateLCD()

    init(layer: AVSampleBufferDisplayLayer) {
        receiver = synchronizer.sampleBufferReceiver(adding: layer.sampleBufferRenderer)
        super.init()
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
    }

    func start(pid: pid_t, onFailure: @escaping @MainActor (String) -> Void) async throws {
        stop()
        let session = generation
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        var window: SCWindow?
        repeat {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            try checkSession(session)
            window = content.windows.first {
                guard $0.owningApplication?.processID == pid, $0.windowLayer == 0, let title = $0.title else {
                    return false
                }
                return title == "Playdate Simulator"
                    || title.localizedCaseInsensitiveContains("Launcher")
            }
            if window == nil { try await Task.sleep(for: .milliseconds(150)) }
        } while window == nil && clock.now < deadline
        guard let window else { throw CaptureError.windowUnavailable }
        try checkSession(session)

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(filter.contentRect.width.rounded()))
        configuration.height = max(1, Int(filter.contentRect.height.rounded()))
        configuration.captureResolution = .nominal
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.showsCursor = false
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)

        let capture = SCStream(filter: filter, configuration: configuration, delegate: self)
        try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        lcd = PlaydateLCD()
        stream = capture
        do {
            try await capture.startCapture()
            try checkSession(session)
            let firstFrameDeadline = clock.now + .seconds(5)
            while !receivedFrame && clock.now < firstFrameDeadline {
                try await Task.sleep(for: .milliseconds(50))
                try checkSession(session)
                if let captureFailure { throw captureFailure }
            }
            if let captureFailure { throw captureFailure }
            guard receivedFrame else { throw CaptureError.noFrames }
            self.onFailure = onFailure
        } catch {
            if stream === capture {
                stop()
            } else {
                // Closing the panel may have raced the startCapture completion.
                try? await capture.stopCapture()
            }
            throw error
        }
    }

    func stop() {
        generation += 1
        onFailure = nil
        receivedFrame = false
        captureFailure = nil
        let old = stream
        stream = nil
        if let old { old.stopCapture { _ in } }
        receiver.flush()
    }

    private func checkSession(_ session: Int) throws {
        try Task.checkCancellation()
        guard generation == session else { throw CancellationError() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard self.stream === stream, type == .screen, sampleBuffer.isValid, sampleBuffer.dataReadiness == .ready,
              sampleBuffer.imageBuffer != nil,
              let frames = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = frames.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        if !receivedFrame { synchronizer.setRate(1, time: sampleBuffer.presentationTimeStamp) }
        let sample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
        if let cropped = lcd.frame(sampleBuffer) {
            sample = cropped
        } else {
            // Preserve the full live window when the installed SDK's layout or palette differs.
            guard let copy = try? CMSampleBuffer(copying: sampleBuffer) else { return }
            nonisolated(unsafe) let rendererBuffer = copy
            sample = CMReadySampleBuffer(unsafeBuffer: rendererBuffer)
        }
        switch receiver.enqueueImmediately(sample) {
        case .enqueued:
            receivedFrame = true
        case .cancelledDueToFlushRequiredToResume:
            receiver.flush()
        case .cancelledDueToError(let error):
            fail(error)
        default:
            break
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let id = ObjectIdentifier(stream)
        Task { @MainActor [weak self] in
            guard let self, self.stream.map(ObjectIdentifier.init) == id else { return }
            self.fail(error)
        }
    }

    private func fail(_ error: any Error) {
        let handler = onFailure
        captureFailure = error
        onFailure = nil
        if let handler {
            stop()
            handler(error.localizedDescription)
        }
    }

    private enum CaptureError: LocalizedError {
        case windowUnavailable, noFrames

        var errorDescription: String? {
            switch self {
            case .windowUnavailable: "Couldn’t find the Playdate Simulator window."
            case .noFrames: "The Playdate Simulator hasn’t delivered a screen image."
            }
        }
    }
}
