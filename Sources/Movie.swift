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
        let b = end >= duration.seconds ? duration : CMTime(seconds: end, preferredTimescale: 60000)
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

    func composition(track: AVAssetTrack, sound: AVAssetTrack?, transform: CGAffineTransform = .identity) throws -> AVMutableComposition {
        let asset = AVMutableComposition()
        guard let output = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadCorruptFile) }
        output.preferredTransform = transform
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

// Automatic originals and the initial location of explicit MP4 exports.
struct MovieSaveFolder {
    private static let key = "movieSaveFolder"
    static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    let preferred: URL

    init(_ defaults: UserDefaults = .standard) {
        preferred = defaults.string(forKey: Self.key).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.downloads
    }

    static func choose(_ url: URL, in defaults: UserDefaults = .standard) {
        if url.standardizedFileURL.path == downloads.standardizedFileURL.path {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(url.path, forKey: key)
        }
    }

    var name: String {
        preferred == Self.downloads ? L10n.movieDownloads : preferred.lastPathComponent
    }

    // Only probe the custom directory on demand. Keep the preference if a disk is offline.
    var initialDirectory: URL {
        guard preferred != Self.downloads else { return Self.downloads }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: preferred.path, isDirectory: &directory),
              directory.boolValue, FileManager.default.isWritableFile(atPath: preferred.path)
        else { return Self.downloads }
        return preferred
    }
}

enum MovieName {
    private static let key = "movieNamePrefix"
    static let standard = "CropTack"

    static func prefix(_ defaults: UserDefaults = .standard) -> String {
        guard let value = defaults.string(forKey: key), valid(value) else { return standard }
        return value
    }

    static func valid(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix(".") && value.count <= 40 && value.utf8.count <= 160
            && value.rangeOfCharacter(from: .controlCharacters.union(.init(charactersIn: "/:"))) == nil
    }

    static func setPrefix(_ input: String, in defaults: UserDefaults = .standard) -> Bool {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value == standard {
            defaults.removeObject(forKey: key)
        } else {
            guard valid(value) else { return false }
            defaults.set(value, forKey: key)
        }
        return true
    }

    static func filename(at date: Date, defaults: UserDefaults = .standard) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return "\(prefix(defaults)) \(format.string(from: date)).mp4"
    }
}

// The editor, pending exports and drag sessions share the private working file.
// Removing it never touches the independently saved original.
final class MovieFile: Sendable {
    let url: URL
    private let directory: URL?
    @MainActor var savedOriginal: URL?
    @MainActor var savingOriginal = false

    init(start: Date = Date(), defaults: UserDefaults = .standard) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "CropTack-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent(MovieName.filename(at: start, defaults: defaults))
    }

    // Imported files belong to the user. Read in place and never clean up their parent.
    @MainActor init(opening url: URL) {
        self.url = url
        directory = nil
        savedOriginal = url
    }
    deinit { if let directory { try? FileManager.default.removeItem(at: directory) } }

    // A recording is already validated before reaching the library. Copy once,
    // then publish exclusively, even if another process takes the name first.
    func saveOriginal(in folder: URL, fallback: URL = MovieSaveFolder.downloads) async throws -> URL {
        do { return try publish(in: folder) }
        catch where folder != fallback { return try publish(in: fallback) }
    }

    private func publish(in folder: URL) throws -> URL {
        let fm = FileManager.default
        let staged = folder.appendingPathComponent(".CropTack-\(UUID().uuidString).mp4")
        defer { try? fm.removeItem(at: staged) }
        try fm.copyItem(at: url, to: staged)
        let stem = url.deletingPathExtension().lastPathComponent
        for index in 1...10000 {
            let name = index == 1 ? stem : "\(stem) (\(index))"
            let destination = folder.appendingPathComponent(name + ".mp4")
            if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code == EEXIST { continue }
            guard code == ENOTSUP || code == EINVAL else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            do {
                try fm.moveItem(at: staged, to: destination)
                return destination
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    func duration() async throws -> CMTime {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero, try await asset.load(.isPlayable),
            try await asset.load(.isComposable), try await !asset.load(.hasProtectedContent),
            try await asset.loadTracks(withMediaType: .video).count == 1,
            try await asset.loadTracks(withMediaType: .audio).count <= 1
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return duration
    }
}

// A selection can be exported without committing a trim. Restore the workspace
// (not just the output ranges) on undo or when a background export fails.
struct MovieDraft: Sendable {
    let edits: MovieEdits
    let selection: ClosedRange<Double>
    let head: Double

    init(_ edits: MovieEdits, selection: ClosedRange<Double>? = nil, head: Double = 0) {
        self.edits = edits
        self.selection = selection ?? 0...edits.duration.seconds
        self.head = head
    }
}

struct MovieExport: Sendable {
    let file: MovieFile
    let original: MovieEdits
    let edits: MovieEdits
    let destination: URL
    let id = UUID()
    var draft: MovieDraft?

    // Stage beside the destination. Never publish a partial MP4, and never
    // overwrite a file that appeared after the save panel was dismissed.
    func write(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let sourceURL = await file.savedOriginal ?? file.url
        guard destination.standardizedFileURL != sourceURL.standardizedFileURL,
              existing == nil || (try? Self.identity(sourceURL)) != existing else {
            throw CocoaError(.fileWriteFileExists)
        }
        let folder = destination.deletingLastPathComponent()
        let copy = original == edits && file.url.pathExtension.lowercased() == destination.pathExtension.lowercased()
        let staged = folder.appendingPathComponent(".CropTack-\(id)").appendingPathExtension(copy ? file.url.pathExtension : "mp4")
        defer { try? fm.removeItem(at: staged) }
        try Task.checkCancellation()
        if copy {
            try fm.copyItem(at: file.url, to: staged)
        } else {
            let source = AVURLAsset(url: file.url)
            guard let track = try await source.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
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
            render.renderSize = CGSize(width: ceil(bounds.width / 2) * 2, height: ceil(bounds.height / 2) * 2)
            // Average frame rate drops during long pauses. Use the shortest
            // source frame so brief clicks and fast drags still survive.
            let shortest = try? await track.load(.minFrameDuration)
            let rate: Int32 = [15, 24, 25, 30].first { fps in
                guard let shortest, shortest.isNumeric else { return false }
                return shortest >= CMTime(value: 1, timescale: fps)
            } ?? 30
            if let shortest, shortest.isNumeric, shortest.seconds >= 1.0 / 120, shortest.seconds < 1.0 / 30 {
                render.frameDuration = shortest
            } else {
                render.frameDuration = CMTime(value: 1, timescale: rate)
            }
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: movie.duration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            layer.setTransform(transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)), at: .zero)
            instruction.layerInstructions = [layer]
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

func movieTime(_ seconds: Double, precise: Bool = false) -> String {
    let scale = precise ? 100 : 10
    let ticks = max(0, Int((seconds * Double(scale)).rounded()))
    return String(format: precise ? "%02d:%02d.%02d" : "%02d:%02d.%d",
                  ticks / scale / 60, ticks / scale % 60, ticks % scale)
}
