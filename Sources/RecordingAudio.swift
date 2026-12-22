@preconcurrency import AVFoundation
import ScreenCaptureKit

// Both sources use the host clock. Convert the device's native PCM to the
// same format as system audio, then mix by timestamp, not callback order.
final class RecordingAudio {
    static let rate: Int32 = 48000
    static let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
    private static let frames = 4800
    private var converters: [SCStreamOutputType: AVAudioConverter] = [:]
    private var enabled: [SCStreamOutputType: CMTime] = [:]
    private var blocks: [Int: [Float]] = [:]
    private var next: Int?
    private var peaks: [SCStreamOutputType: Float] = [:]

    func level(_ source: SCStreamOutputType) -> Int {
        // Peak bands at about -48, -30 and -12 dBFS, before mixing.
        switch peaks.removeValue(forKey: source) ?? 0 {
        case 0.25...: return 3
        case 0.032...: return 2
        case 0.004...: return 1
        default: return 0
        }
    }

    func set(_ source: SCStreamOutputType, on: Bool, at time: CMTime) {
        enabled[source] = on ? time : nil
        converters[source] = nil
        peaks[source] = nil
    }

    func receive(_ sample: CMSampleBuffer, source: SCStreamOutputType, start: CMTime) throws {
        let pts = sample.presentationTimeStamp
        guard let since = enabled[source], pts.isNumeric, pts >= max(start, since),
            let description = sample.formatDescription, sample.numSamples > 0 else { return }
        let input = AVAudioFormat(cmAudioFormatDescription: description)
        let count = AVAudioFrameCount(sample.numSamples)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: count) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        pcm.frameLength = count
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
            into: pcm.mutableAudioBufferList) == noErr else { throw CocoaError(.fileReadCorruptFile) }
        let converted: AVAudioPCMBuffer
        if input == Self.format {
            converted = pcm
        } else {
            if converters[source]?.inputFormat != input {
                converters[source] = AVAudioConverter(from: input, to: Self.format)
                converters[source]?.primeMethod = .none
            }
            let capacity = ceil(Double(count) * Self.format.sampleRate / input.sampleRate) + 32
            guard let converter = converters[source],
                let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(capacity))
            else { throw CocoaError(.fileReadCorruptFile) }
            var error: NSError?
            var supplied = false
            let status = converter.convert(to: output, error: &error) { _, status in
                status.pointee = supplied ? .noDataNow : .haveData
                if supplied { return nil }
                supplied = true
                return pcm
            }
            if status == .error { throw error ?? CocoaError(.fileReadCorruptFile) as NSError }
            converted = output
        }
        guard let channels = converted.floatChannelData else { return }
        let first = Int((pts - start).convertScale(Self.rate, method: .default).value)
        let size = Self.frames
        let gain: Float = enabled.count == 2 ? 0.5 : 1
        var peak = peaks[source] ?? 0
        var offset = 0
        while offset < converted.frameLength {
            let index = (first + offset) / size
            let local = (first + offset) % size
            let length = min(size - local, Int(converted.frameLength) - offset)
            defer { offset += length }
            if let next, index < next { continue }
            if next == nil { next = index }
            var block = blocks.removeValue(forKey: index) ?? [Float](repeating: 0, count: size * 2)
            for channel in 0..<2 {
                for frame in 0..<length {
                    let value = channels[channel][offset + frame]
                    peak = max(peak, abs(value))
                    block[channel * size + local + frame] += value * gain
                }
            }
            blocks[index] = block
        }
        peaks[source] = peak
    }

    // Hold two blocks for callback skew. After the first audio sample, keep
    // gaps silent so muting and re-enabling never moves audio earlier.
    func drain(until elapsed: CMTime, final: Bool, append: (CMSampleBuffer) throws -> Void) throws {
        let end = Int(elapsed.convertScale(Self.rate, method: .roundTowardZero).value)
        let size = Self.frames
        while let index = next, index * size < end, final || (index + 3) * size <= end {
            let length = min(size, end - index * size)
            guard let pcm = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(length)),
                let channels = pcm.floatChannelData else { throw CocoaError(.fileWriteUnknown) }
            pcm.frameLength = AVAudioFrameCount(length)
            let block = blocks.removeValue(forKey: index)
            for channel in 0..<2 {
                for frame in 0..<length {
                    channels[channel][frame] = min(1, max(-1, block?[channel * size + frame] ?? 0))
                }
            }
            try append(Self.sample(pcm, at: CMTime(value: Int64(index * size), timescale: Self.rate)))
            next = index + 1
        }
    }

    static func sample(_ buffer: AVAudioPCMBuffer, at time: CMTime) throws -> CMSampleBuffer {
        var result: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(buffer.format.sampleRate)),
            presentationTimeStamp: time, decodeTimeStamp: .invalid)
        guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: buffer.format.formatDescription, sampleCount: Int(buffer.frameLength),
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
            sampleSizeArray: nil, sampleBufferOut: &result) == noErr, let result,
            CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList) == noErr,
            CMSampleBufferSetDataReady(result) == noErr else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
}
