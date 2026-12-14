import Foundation
import ImageIO

// Both processes execute the production crop, padding, decoding and layout code.
// The only substituted symbols for MLX are the three functions from Runtime.h.
private final class Trial {
    let image: CGImage
    let model: Paddle

    init?(path: String, fixed: Bool) {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let model = try? Paddle(directory: URL(fileURLWithPath: ".build/ocr"), engine: fixed ? .coreml : .paddle)
        else { return nil }
        self.image = image
        self.model = model
    }
}

@_cdecl("trialOpen")
public func trialOpen(_ path: UnsafePointer<CChar>, _ fixed: Int32) -> UnsafeMutableRawPointer? {
    guard let trial = Trial(path: String(cString: path), fixed: fixed != 0) else { return nil }
    return Unmanaged.passRetained(trial).toOpaque()
}

@_cdecl("trialRun")
public func trialRun(_ handle: UnsafeMutableRawPointer) -> UnsafeMutablePointer<CChar>? {
    autoreleasepool {
        let trial = Unmanaged<Trial>.fromOpaque(handle).takeUnretainedValue()
        let size = CGSize(width: CGFloat(trial.image.width) / 2, height: CGFloat(trial.image.height) / 2)
        guard let layout = try? trial.model.recognize(trial.image, size: size) else { return nil }
        return strdup(layout.all)
    }
}

@_cdecl("trialClose")
public func trialClose(_ handle: UnsafeMutableRawPointer) {
    Unmanaged<Trial>.fromOpaque(handle).release()
}

// RSS alone misses part of the unified memory used by Metal.
@_cdecl("trialPeakFootprint")
public func trialPeakFootprint() -> UInt64 {
    var usage = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    return status == 0 ? usage.ri_lifetime_max_phys_footprint : 0
}
