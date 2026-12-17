import AppKit
import AVFoundation
@preconcurrency import ScreenCaptureKit

/// A pin follows one window, never whatever happens to occupy the same desktop coordinates.
struct LiveRegion: Sendable {
    let target: TargetWindow
    let local: CGRect

    init?(area: CGRect, candidates: [TargetWindow]) {
        // A partially overlapping foreground window makes the selection ambiguous.
        guard !area.isEmpty, let window = candidates.first(where: { $0.frame.intersects(area) }),
              !window.isDock, window.frame.contains(area) else { return nil }
        target = window
        local = area.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
    }

    @MainActor
    fileprivate func currentWindow() async throws -> TargetWindow {
        // A window on another Space can temporarily have the dimensions of
        // its Mission Control thumbnail, even while a pin is being restored.
        var retries = 0
        while !Task.isCancelled {
            guard let height = NSScreen.screens.first?.frame.height else { break }
            let current = TargetWindow.list(height: height, only: target.id, acrossSpaces: true).first
            if let current {
                guard current.pid == target.pid else { break }
                if current.frame.size == target.frame.size { return current }
            }
            if retries >= 2 {
                guard current != nil, TargetWindow.list(height: height, only: target.id).isEmpty else { break }
            }
            try await Task.sleep(for: .milliseconds(retries == 0 ? 350 : 750))
            retries += 1
        }
        throw WindowSource.Failure.changed
    }

    @MainActor
    func watch(_ display: (LiveFrame) -> Void) async throws {
        let current = try await currentWindow()
        let source = try await WindowSource(current, area: current.frame, acrossSpaces: true)
        try Task.checkCancellation()
        let config = source.config
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3
        config.ignoreGlobalClipSingleWindow = true
        config.includeChildWindows = false
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let output = LiveFrames(region: self)
        let stream = SCStream(filter: source.filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "CropTack.LivePin"))
        try await stream.startCapture()
        // Cancelling the task also wakes an idle stream's suspended iterator.
        for await frame in output.frames.stream {
            if Task.isCancelled { break }
            display(frame)
        }
        try? await stream.stopCapture()
    }
}

// The output queue publishes a completed sample once and never mutates it afterwards.
struct LiveFrame: @unchecked Sendable {
    let sample: CMSampleBuffer
    let crop: CGRect       // Native pixels, bottom-left origin
    let size: CGSize
}

@MainActor
final class LiveDisplay {
    private let video = AVSampleBufferDisplayLayer()
    private var latest: LiveFrame?
    private var cachedImage: CGImage?
    private static let context = CIContext(options: [.cacheIntermediates: false])

    func show(_ frame: LiveFrame, on host: CALayer) {
        let renderer = video.sampleBufferRenderer
        if renderer.requiresFlushToResumeDecoding { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return }
        if latest?.crop != frame.crop || latest?.size != frame.size {
            // ScreenCaptureKit delivers the entire window. Clip it in the same
            // source coordinate system as the still image, before scroll and zoom.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let sx = host.bounds.width / frame.crop.width
            let sy = host.bounds.height / frame.crop.height
            video.videoGravity = .resize
            video.frame = CGRect(x: -frame.crop.minX * sx, y: -frame.crop.minY * sy,
                                 width: frame.size.width * sx, height: frame.size.height * sy)
            if latest == nil {
                host.masksToBounds = true
                host.contents = nil
                host.addSublayer(video)
            }
            CATransaction.commit()
        }
        renderer.enqueue(frame.sample)
        latest = frame
        cachedImage = nil
    }

    // Materialize only the selected pixels for export, editing, or a frozen pin.
    func snapshot() -> CGImage? {
        if let cachedImage { return cachedImage }
        guard let latest, let buffer = latest.sample.imageBuffer else { return nil }
        cachedImage = Self.context.createCGImage(CIImage(cvPixelBuffer: buffer), from: latest.crop)
        return cachedImage
    }

    func detach() {
        video.removeFromSuperlayer()
        video.sampleBufferRenderer.flush()
        latest = nil
        cachedImage = nil
    }
}

private final class LiveFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    let frames = AsyncStream<LiveFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let region: LiveRegion
    // Accessed only on the serial sample handler queue.
    private var resizeTimeout: Task<Void, Never>?

    init(region: LiveRegion) { self.region = region }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        frames.continuation.finish()
    }

    func streamDidBecomeInactive(_ stream: SCStream) {
        // A Space change can send "inactive" even as the same stream keeps
        // delivering frames. Give WindowServer time to finish the transition.
        let target = region.target
        Task { @MainActor [continuation = frames.continuation] in
            for delay in [350, 750] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let height = NSScreen.screens.first?.frame.height else { continue }
                let current = TargetWindow.list(height: height, only: target.id, acrossSpaces: true).first
                if current?.pid == target.pid { return }
            }
            continuation.finish()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first,
              let value = info[.status] as? Int, let status = SCFrameStatus(rawValue: value) else { return }
        if status == .stopped { frames.continuation.finish(); return }
        guard status == .complete, let buffer = sample.imageBuffer else { return }
        // Never stretch a resized source into the old selection.
        let size = region.target.frame.size
        guard let bounds = info[.screenRect] as? NSDictionary,
              let screenRect = CGRect(dictionaryRepresentation: bounds), !screenRect.isEmpty else { return }
        guard screenRect.size == size else {
            // WindowServer may briefly report a scaled window during a Space
            // transition. Hold the last valid frame until the size settles.
            if resizeTimeout == nil {
                resizeTimeout = Task { [region, continuation = frames.continuation] in
                    do {
                        try await Task.sleep(for: .milliseconds(350))
                        _ = try await region.currentWindow()
                    } catch {
                        if !Task.isCancelled { continuation.finish() }
                    }
                }
            }
            return
        }
        resizeTimeout?.cancel()
        resizeTimeout = nil
        let pixels = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let rect = region.local.applying(CGAffineTransform(scaleX: pixels.width / size.width,
                                                           y: pixels.height / size.height))
            .insetBy(dx: 0.00001, dy: 0.00001).integral
        guard !rect.isEmpty, CGRect(origin: .zero, size: pixels).contains(rect) else {
            frames.continuation.finish()
            return
        }
        // A live pin has no playback clock. Supersede queued frames after a stall.
        sample.sampleAttachments[0][.displayImmediately] = true
        frames.continuation.yield(LiveFrame(sample: sample, crop: rect, size: pixels))
    }
}
