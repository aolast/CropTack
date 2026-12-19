import Foundation
import CoreGraphics

// Reader owns the only worker. A short-lived process releases Metal's driver
// allocations as well as model weights when the app returns to idle.
final class OCRWorker {
    private let worker = Process()
    private let channel: FileHandle
    private let memory: UnsafeMutableRawPointer
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var used = 0
    var pid: pid_t { worker.processIdentifier }

    init(directory: URL, engine: Engine) throws {
        guard let pack = engine.pack else { throw Paddle.Failure.model }
        let packaged = directory.lastPathComponent == "Resources"
        let helpers = packaged ? directory.deletingLastPathComponent().appendingPathComponent("MacOS") :
            directory.deletingLastPathComponent().appendingPathComponent("mlx/mlx/lib")
        if engine == .mlx {
            worker.executableURL = helpers.appendingPathComponent(pack.executable)
            worker.arguments = [directory.appendingPathComponent("pp-mlx.bin").path,
                                (packaged ? directory : helpers).appendingPathComponent("mlx.metallib").path]
        } else {
            worker.executableURL = (packaged ? helpers : directory).appendingPathComponent(pack.executable)
            // Protocol v1 workers expect a third argument even in CPU mode.
            worker.arguments = [directory.path, engine.rawValue, ""]
        }
        worker.qualityOfService = .userInitiated
        let fd = snapMemory("/snapin-" + String(UUID().uuidString.prefix(20)))
        guard fd >= 0 else { throw Paddle.Failure.model }
        let shared = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? shared.close() }
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Paddle.Failure.model }
        channel = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        defer { try? child.close() }
        var one: Int32 = 1
        guard setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0,
              let mapped = mmap(nil, Int(snapSize), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              mapped != MAP_FAILED else { throw Paddle.Failure.model }
        memory = mapped
        worker.standardInput = shared
        worker.standardOutput = child
        do { try worker.run() }
        catch {
            munmap(mapped, Int(snapSize))
            throw error
        }
    }

    deinit {
        try? channel.close()
        munmap(memory, Int(snapSize))
    }

    func clear() {
        if used > 0 { memset(memory.advanced(by: Int(snapHeader)), 0, used) }
        used = 0
    }

    // The returned buffer is consumed before the next request.
    func run(_ images: [CGImage], width: Int, height: Int, detection: Bool) throws -> UnsafePointer<Float> {
        guard (1...8).contains(images.count), (1...960).contains(width), (1...960).contains(height),
              width * height * 4 * images.count <= Int(snapCapacity) else { throw Paddle.Failure.image }
        let bytes = width * height * 4
        let pixels = memory.advanced(by: Int(snapHeader))
        used = max(used, bytes * images.count)
        for (index, image) in images.enumerated() {
            guard let ctx = CGContext(data: pixels.advanced(by: index * bytes), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
            else { throw Paddle.Failure.image }
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        try Task.checkCancellation()
        memory.storeBytes(of: SnapRequest(width: Int32(width), height: Int32(height),
                                         batch: Int32(images.count), detect: detection ? 1 : 0), as: SnapRequest.self)
        guard snapExchange(channel.fileDescriptor) == 1 else {
            if worker.isRunning { worker.terminate() }
            throw Paddle.Failure.prediction
        }
        return UnsafePointer(pixels.assumingMemoryBound(to: Float.self))
    }
}
