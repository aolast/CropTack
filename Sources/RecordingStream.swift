@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

// Updating stream configuration stops SCRecordingOutput. Keep a single
// writer running while audio inputs come and go. All media and user changes
// are serialized on queue, independently of the AppKit event loop.
final class RecordingStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    enum Event: Sendable { case started, finished, failed(String), interrupted }
    private let pipe = AsyncStream<Event>.makeStream()
    var events: AsyncStream<Event> { pipe.stream }
    private let queue = DispatchQueue(label: "CropTack.recording", qos: .userInitiated)
    @MainActor private var stream: SCStream?
    private var movie: RecordingWriter?

    @MainActor func start(filter: SCContentFilter, config: SCStreamConfiguration, url: URL) async throws {
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        for type in [SCStreamOutputType.screen, .audio, .microphone] {
            try capture.addStreamOutput(self, type: type, sampleHandlerQueue: queue)
        }
        try queue.sync {
            movie = try RecordingWriter(config: config, url: url)
        }
        stream = capture
        try await capture.startCapture()
    }

    @MainActor func update(_ config: SCStreamConfiguration, source: SCStreamOutputType, on: Bool) async throws {
        guard let stream else { throw CancellationError() }
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        // Gate immediately on disable, including callbacks already in flight.
        if !on { queue.async { self.movie?.audio.set(source, on: false, at: time) } }
        try await stream.updateConfiguration(config)
        if on { queue.async { self.movie?.audio.set(source, on: true, at: time) } }
    }

    @MainActor func updateFilter(_ filter: SCContentFilter) async throws {
        guard let stream else { throw CancellationError() }
        try await stream.updateContentFilter(filter)
    }

    func flush() {
        queue.async {
            do { try self.movie?.flush(at: CMClockGetTime(CMClockGetHostTimeClock())) }
            catch { self.fail(error) }
        }
    }

    func levels() async -> (Int, Int) {
        await withCheckedContinuation { continuation in
            queue.async {
                let audio = self.movie?.audio
                continuation.resume(returning: (audio?.level(.microphone) ?? 0, audio?.level(.audio) ?? 0))
            }
        }
    }

    func cover(_ hidden: Bool) {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async {
            do { try self.movie?.cover(hidden, at: time) } catch { self.fail(error) }
        }
    }

    @MainActor func stop() async throws {
        guard let stream else { return }
        self.stream = nil
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        try await stream.stopCapture()
        finish(at: time)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        pipe.continuation.yield(.interrupted)
        finish(at: CMClockGetTime(CMClockGetHostTimeClock()))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        do {
            if try movie?.receive(sample, type: type) == true { pipe.continuation.yield(.started) }
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        movie = nil
        pipe.continuation.yield(.failed(error.localizedDescription))
        pipe.continuation.finish()
    }

    private func finish(at time: CMTime) {
        queue.async {
            guard let movie = self.movie else { return }
            self.movie = nil
            do {
                try movie.finish(at: time) { [pipe = self.pipe] error in
                    pipe.continuation.yield(error.map { .failed($0.localizedDescription) } ?? .finished)
                    pipe.continuation.finish()
                }
            } catch { self.fail(error) }
        }
    }
}

final class RecordingWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let frames: AVAssetWriterInputPixelBufferAdaptor
    private let sound: AVAssetWriterInput
    let audio = RecordingAudio()
    private var start: CMTime?
    private var lastTime = CMTime.negativeInfinity
    private var latest: CVPixelBuffer?
    private var black: CVPixelBuffer?
    private var covered = false

    init(config: SCStreamConfiguration, url: URL) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: config.width, AVVideoHeightKey: config.height,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoExpectedSourceFrameRateKey: 30],
        ])
        frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: config.width, kCVPixelBufferHeightKey as String: config.height,
        ])
        sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
            AVSampleRateKey: RecordingAudio.rate, AVEncoderBitRateKey: 160000,
        ])
        for input in [video, sound] {
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
            writer.add(input)
        }
        audio.set(.audio, on: config.capturesAudio, at: .zero)
        audio.set(.microphone, on: config.captureMicrophone, at: .zero)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    func receive(_ sample: CMSampleBuffer, type: SCStreamOutputType) throws -> Bool {
        let pts = sample.presentationTimeStamp
        guard pts.isNumeric, sample.isValid else { return false }
        let first = start == nil
        if type == .screen {
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first, let status = info[.status] as? Int,
                status == SCFrameStatus.complete.rawValue, let image = sample.imageBuffer else { return false }
            try frame(image, at: pts)
        } else if let start {
            try audio.receive(sample, source: type, start: start)
        }
        if let start { try drain(pts - start, final: false) }
        return first && start != nil
    }

    func frame(_ image: CVPixelBuffer, at time: CMTime) throws {
        if start == nil {
            start = time
            writer.startSession(atSourceTime: .zero)
        }
        latest = image
        if !covered && time > lastTime && video.isReadyForMoreMediaData { try append(image, at: time) }
        if writer.status == .failed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    // Insert the transition even on a static desktop. While covered, keep
    // just the current image for restoration and never send it to the encoder.
    func cover(_ hidden: Bool, at time: CMTime) throws {
        guard let latest, hidden != covered else { return }
        if hidden && black == nil {
            guard let pool = frames.pixelBufferPool,
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &black) == kCVReturnSuccess, let black,
                CVPixelBufferLockBaseAddress(black, []) == kCVReturnSuccess else { throw CocoaError(.fileWriteUnknown) }
            defer { CVPixelBufferUnlockBaseAddress(black, []) }
            memset(CVPixelBufferGetBaseAddress(black)!, 0, CVPixelBufferGetDataSize(black))
        }
        covered = hidden
        try append(hidden ? black! : latest, at: time)
    }

    private func append(_ image: CVPixelBuffer, at time: CMTime) throws {
        guard let start, frames.append(image, withPresentationTime: time - start) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        lastTime = time
    }

    func flush(at time: CMTime) throws {
        if let start { try drain(time - start, final: false) }
    }

    private func drain(_ elapsed: CMTime, final: Bool) throws {
        guard elapsed > .zero else { return }
        try audio.drain(until: elapsed, final: final) { sample in
            guard sound.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
    }

    func finish(at time: CMTime, completion: @escaping @Sendable (Error?) -> Void) throws {
        guard let start else { throw CocoaError(.fileWriteUnknown) }
        let duration = max(time - start, lastTime - start + CMTime(value: 1, timescale: 30))
        try drain(duration, final: true)
        // An idle display sends no complete frames. Extend its final still.
        if time - lastTime > CMTime(value: 1, timescale: 15), let image = covered ? black : latest {
            try append(image, at: time - CMTime(value: 1, timescale: 30))
        }
        writer.endSession(atSourceTime: duration)
        video.markAsFinished()
        sound.markAsFinished()
        // No more writes are possible once finishWriting takes ownership.
        nonisolated(unsafe) let output = writer
        writer.finishWriting {
            completion(output.status == .completed ? nil : output.error ?? CocoaError(.fileWriteUnknown))
        }
    }
}
