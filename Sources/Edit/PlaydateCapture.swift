import AVFoundation
import ScreenCaptureKit

@MainActor
final class PlaydateCapture {
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let receiver: AVSampleBufferVideoRenderer.Receiver
    private var snapshots: Task<Void, Never>?
    private var windowPool: CVMutablePixelBuffer.Pool?
    private var windowSize = CVImageSize.zero
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var generation = 0
    private var receivedFrame = false
    private var captureFailure: (any Error)?
    private var onFailure: (@MainActor (String) -> Void)?
    private var lcd = PlaydateLCD()
#if EDIT_AGENT_CHECKS
    var observeFrameForCheck: ((CVPixelBuffer) -> Void)?
#endif

    init(layer: AVSampleBufferDisplayLayer) {
        receiver = synchronizer.sampleBufferReceiver(adding: layer.sampleBufferRenderer)
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
    }

    static func isDeviceWindow(title: String?, frame: CGRect) -> Bool {
        // At startup wxWidgets publishes its windows at 0×0 before sizing them.
        // At the session's fixed zoom and rotation the device contains a landscape LCD.
        title == "Playdate Simulator" && frame.width >= 400 && frame.height >= 240
            && frame.width > frame.height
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
                $0.owningApplication?.processID == pid && $0.windowLayer == 0
                    && Self.isDeviceWindow(title: $0.title, frame: $0.frame)
            }
            if window == nil { try await Task.sleep(for: .milliseconds(150)) }
        } while window == nil && clock.now < deadline
        guard let window else { throw CaptureError.windowUnavailable }
        try checkSession(session)

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width.rounded())
        configuration.height = Int(window.frame.height.rounded())
        configuration.captureResolution = .nominal
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.shouldBeOpaque = false
        configuration.showsCursor = false
        lcd = PlaydateLCD()
        let firstFrameDeadline = clock.now + .seconds(5)
        snapshots = Task { [weak self] in
            do {
                while !Task.isCancelled, self != nil {
                    let next = clock.now + .milliseconds(60)
                    let image: CGImage
                    do {
                        image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                    } catch let error as NSError {
                        // The new window can be sized before WindowServer supplies its first drawable.
                        let warmingUp = error.domain == SCStreamErrorDomain &&
                            [SCStreamError.Code.failedToStart.rawValue, SCStreamError.Code.internalError.rawValue].contains(error.code)
                        guard warmingUp, self?.receivedFrame == false, clock.now < firstFrameDeadline else { throw error }
                        try await clock.sleep(until: next)
                        continue
                    }
                    if let self {
                        try self.checkSession(session)
                        try self.presentLCD(from: image)
                    }
                    try await clock.sleep(until: next)
                }
            } catch {
                guard let self, self.generation == session, !Task.isCancelled else { return }
                self.captureFailure = error
                if let handler = self.onFailure {
                    self.stop()
                    handler(error.localizedDescription)
                }
            }
        }
        do {
            while !receivedFrame && clock.now < firstFrameDeadline {
                try await Task.sleep(for: .milliseconds(50))
                try checkSession(session)
                if let captureFailure { throw captureFailure }
            }
            guard receivedFrame else { throw CaptureError.noFrames }
            self.onFailure = onFailure
        } catch {
            if generation == session { stop() }
            throw error
        }
    }

    func stop() {
        generation += 1
        snapshots?.cancel()
        snapshots = nil
        onFailure = nil
        receivedFrame = false
        captureFailure = nil
        receiver.flush()
    }

    private func checkSession(_ session: Int) throws {
        try Task.checkCancellation()
        guard generation == session else { throw CancellationError() }
    }

    func presentLCD(from image: CGImage) throws {
        let size = CVImageSize(width: image.width, height: image.height)
        if windowSize != size || windowPool == nil {
            let attributes = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: size)
            windowPool = try CVMutablePixelBuffer.Pool(pixelBufferAttributes: attributes)
            windowSize = size
        }
        guard let windowPool else { throw CaptureError.windowImage }
        var buffer = try windowPool.makeMutablePixelBuffer()
        let drawn = buffer.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first, let base = plane.bytes.baseAddress,
                  let context = CGContext(data: base, width: size.width, height: size.height, bitsPerComponent: 8,
                                          bytesPerRow: plane.properties.bytesPerRow, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            return true
        }
        guard drawn else { throw CaptureError.windowImage }
        let timestamp = CMClock.hostTimeClock.time
        let source = CMReadySampleBuffer(pixelBuffer: CVReadOnlyPixelBuffer(buffer), presentationTimeStamp: timestamp)
        let sample = source.withUnsafeSampleBuffer { raw in
#if EDIT_AGENT_CHECKS
            if let buffer = raw.imageBuffer { observeFrameForCheck?(buffer) }
#endif
            return lcd.frame(raw)
        }
        guard let sample else { return }
        if !receivedFrame { synchronizer.setRate(1, time: timestamp) }
        switch receiver.enqueueImmediately(sample) {
        case .enqueued:
            receivedFrame = true
        case .cancelledDueToFlushRequiredToResume:
            receiver.flush()
        case .cancelledDueToError(let error):
            throw error
        default:
            break
        }
    }

    private enum CaptureError: LocalizedError {
        case windowUnavailable, windowImage, noFrames

        var errorDescription: String? {
            switch self {
            case .windowUnavailable: "The hidden Playdate Simulator did not create its device window. Try starting it again."
            case .windowImage: "Could not read the Playdate Simulator window image."
            case .noFrames: "The hidden simulator did not deliver its 400 × 240 launcher display. Try starting it again."
            }
        }
    }
}
