import AppKit
@preconcurrency import AVFoundation

// Each selection uses the edited timeline. Only source ranges go into history.
struct MovieEdits: Equatable, Sendable {
    private(set) var ranges: [CMTimeRange]
    init(duration: CMTime) {
        ranges = [CMTimeRange(start: .zero, duration: duration)]
    }
    var duration: CMTime { ranges.reduce(CMTime.zero) { $0 + $1.duration } }

    func edited(from start: Double, to end: Double, keep: Bool) -> Self? {
        guard start.isFinite, end.isFinite, start >= 0, end > start,
            end <= duration.seconds + 0.00001
        else { return nil }
        let a = CMTime(seconds: start, preferredTimescale: 60000)
        let b = min(duration, CMTime(seconds: end, preferredTimescale: 60000))
        let wanted =
            keep
            ? [CMTimeRange(start: a, end: b)]
            : [CMTimeRange(start: .zero, end: a), CMTimeRange(start: b, end: duration)]
        var result = self
        result.ranges = []
        var offset = CMTime.zero
        for part in ranges {
            let segment = CMTimeRange(start: offset, duration: part.duration)
            for range in wanted {
                let common = segment.intersection(range)
                if common.duration.seconds > 0.00001 {
                    result.ranges.append(
                        CMTimeRange(
                            start: part.start + (common.start - offset),
                            duration: common.duration))
                }
            }
            offset = offset + part.duration
        }
        return result.duration.seconds >= 0.1 && result != self ? result : nil
    }

    func composition(track: AVAssetTrack, sound: AVAssetTrack?) throws -> AVMutableComposition {
        let asset = AVMutableComposition()
        guard let output = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadCorruptFile) }
        let audio = sound.flatMap { _ in
            asset.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        if sound != nil && audio == nil { throw CocoaError(.fileReadCorruptFile) }
        var offset = CMTime.zero
        for range in ranges {
            try output.insertTimeRange(range, of: track, at: offset)
            if let audio, let sound { try audio.insertTimeRange(range, of: sound, at: offset) }
            offset = offset + range.duration
        }
        return asset
    }
}

// The editor, pending exports and drag sessions share ownership of the same file.
final class MovieFile: Sendable {
    let url: URL
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "CropTack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent("CropTack.mp4")
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    func duration() async throws -> CMTime {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero, try await asset.load(.isPlayable),
            try await asset.loadTracks(withMediaType: .video).count == 1,
            try await asset.loadTracks(withMediaType: .audio).count <= 1
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return duration
    }
}

struct MovieExport: Sendable {
    let file: MovieFile
    let original: MovieEdits
    let edits: MovieEdits
    let destination: URL
    let id = UUID()

    // Stage beside the destination. Never publish a partial MP4, and never
    // overwrite a file that appeared after the save panel was dismissed.
    func write(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let folder = destination.deletingLastPathComponent()
        let staged = folder.appendingPathComponent(".CropTack-\(id).mp4")
        defer { try? fm.removeItem(at: staged) }
        try Task.checkCancellation()
        if original == edits {
            try fm.copyItem(at: file.url, to: staged)
        } else {
            let source = AVURLAsset(url: file.url)
            guard let track = try await source.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let size = try await track.load(.naturalSize)
            let sound = try await source.loadTracks(withMediaType: .audio).first
            let movie = try edits.composition(track: track, sound: sound)
            guard let session = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetHighestQuality),
                let video = movie.tracks(withMediaType: .video).first
            else {
                throw CocoaError(.fileWriteUnknown)
            }
            // Passthrough (including some "highest quality" exports) can leave
            // removed frames in edit lists. Force rendering of retained frames.
            let render = AVMutableVideoComposition()
            render.renderSize = size
            // Average frame rate drops during long pauses. Use the shortest
            // source frame so brief clicks and fast drags still survive.
            let shortest = try? await track.load(.minFrameDuration)
            let rate: Int32 = [15, 24, 25, 30].first { fps in
                guard let shortest, shortest.isNumeric else { return false }
                return shortest >= CMTime(value: 1, timescale: fps)
            } ?? 30
            render.frameDuration = CMTime(value: 1, timescale: rate)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: movie.duration)
            instruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: video)]
            render.instructions = [instruction]
            session.videoComposition = render
            // A sparse screen stream can end with a long still frame. Without an
            // explicit range the exporter may stop at its presentation time.
            session.timeRange = instruction.timeRange
            let states = session.states(updateInterval: 0.5)
            let reporting = Task {
                for await state in states {
                    if case .exporting(let value) = state { progress(value.fractionCompleted) }
                }
            }
            defer { reporting.cancel() }
            try await session.export(to: staged, as: .mp4)
        }
        let result = AVURLAsset(url: staged)
        guard try await result.load(.isPlayable),
            abs(try await result.load(.duration).seconds - edits.duration.seconds) < 0.15
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        if let existing {
            guard try Self.identity(destination) == existing else { throw CocoaError(.fileWriteFileExists) }
            _ = try fm.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
    }

    struct Identity: Equatable, Sendable {
        let inode: UInt64
        let modified: Date
    }
    let existing: Identity?
    static func identity(_ url: URL) throws -> Identity? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let info = try FileManager.default.attributesOfItem(atPath: url.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
            let date = info[.modificationDate] as? Date, let number = info[.systemFileNumber] as? NSNumber
        else { throw CocoaError(.fileWriteFileExists) }
        return Identity(inode: number.uint64Value, modified: date)
    }
}

func movieTime(_ seconds: Double) -> String {
    let tenth = max(0, Int((seconds * 10).rounded()))
    return String(format: "%02d:%02d.%d", tenth / 600, (tenth / 10) % 60, tenth % 10)
}
