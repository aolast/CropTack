import Foundation
import Vision
import CoreVideo

enum Engine: String, CaseIterable {
    case vision, paddle, mlx
    var name: String {
        switch self {
        case .vision: L10n.vision
        case .paddle: L10n.paddle
        case .mlx: L10n.mlx
        }
    }

    static func preferred(in defaults: UserDefaults, store: OCRStore) -> Engine {
        let saved = defaults.string(forKey: "ocrEngine") ?? ""
        if saved == "coreml" {
            // Reuse the existing ONNX installation without downloading another pack.
            let replacement: Engine = store.installed(.onnx) == nil ? .vision : .paddle
            defaults.set(replacement.rawValue, forKey: "ocrEngine")
            return replacement
        }
        let requested = Engine(rawValue: saved) ?? .vision
        if let pack = requested.pack, store.installed(pack) == nil { return .vision }
        return requested
    }

    static var preferred: Engine {
        get { preferred(in: .standard, store: .standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "ocrEngine") }
    }
}

// A single worker bounds peak OCR memory. No Vision objects are retained by the UI.
actor Reader {
    static let shared = Reader(store:Bundle.main.bundleIdentifier == nil ? nil : .standard)
    private let store: OCRStore?
    private var stripsInProgress = 0

    init(store: OCRStore?) { self.store = store }

    func verifiedBuild(_ pack: OCRPack) -> Int? {
        guard let store else { return nil }
        return try? store.verify(pack,at:store.location(pack))
    }

    func install(_ archive: URL, for engine: Engine, expectedBuild: Int? = nil) async throws {
        guard let store, let pack = engine.pack else { throw OCRStore.Failure.invalid }
        let candidate = try await Task.detached(priority:.utility) {
            try store.stage(archive,pack:pack,expectedBuild:expectedBuild)
        }.value
        defer { try? FileManager.default.removeItem(at:candidate) }
        while stripsInProgress > 0 { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        try store.activate(candidate,for:engine)
        if paddle?.engine.pack == pack { unload() }
    }

    private func resources(for engine: Engine) throws -> URL {
        if let store, let pack = engine.pack {
            let url = store.location(pack)
            _ = try store.verify(pack,at:url)
            return url.appendingPathComponent("Contents/Resources")
        }
        // Only unbundled development tools use the build tree.
        guard let directory = Bundle.main.resourceURL else { throw Paddle.Failure.model }
        return directory.appendingPathComponent("ocr")
    }

    private var input: CVPixelBuffer?
    private var paddle: Paddle?
    var workerPID: pid_t? { paddle?.workerPID }
    private var eviction: Task<Void, Never>?

    func unload() {
        input = nil
        paddle = nil
        eviction?.cancel()
        eviction = nil
    }

    // Optional one-shot initialization. Never read a screen or clipboard to warm OCR.
    func warm(_ engine: Engine) {
        guard !Task.isCancelled, let g = rgbaContext(256, 80) else { return }
        g.setFillColor(gray: 1, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: 256, height: 80))
        g.setFillColor(gray: 0, alpha: 1)
        for x in stride(from: 12, to: 208, by: 24) {
            g.fill(CGRect(x: x, y: 20, width: 6, height: 40))
            g.fill(CGRect(x: x, y: 54, width: 17, height: 6))
        }
        guard let image = g.makeImage() else { return }
        _ = try? recognize(image, size: CGSize(width: 256, height: 80), engine: engine)
    }

    private func worker(for engine: Engine) throws -> Paddle {
        if let paddle, paddle.engine == engine { return paddle }
        unload()
        let worker = try Paddle(directory: resources(for: engine), engine: engine)
        paddle = worker
        return worker
    }

    func recognize(_ image: CGImage, size: CGSize, engine: Engine) throws -> TextLayout {
        try Task.checkCancellation()
        if engine != .vision {
            let worker = try worker(for: engine)
            scheduleUnload(after: engine == .mlx ? 12 : 30)
            do { return try worker.recognize(image, size: size) }
            catch {
                if !(error is CancellationError) { unload() }
                throw error
            }
        }
        return try autoreleasepool { try vision(image, size: size) }
    }

    // Use overlapping strips and assign each line to the strip containing its center.
    func strips(_ image: CGImage, size: CGSize, engine: Engine, dense: Bool) async throws -> TextLayout {
        stripsInProgress += 1
        defer { stripsInProgress -= 1 }
        // Paddle already limits the longest side; avoid an extra round trip
        // through a 2x buffer that the detector would immediately downsample.
        let height = dense ? 640 : (engine == .vision ? 1536 : 1280)
        let scale = size.height / CGFloat(image.height)
        var lines = [TextLine]()
        for y in stride(from: 0, to: image.height, by: height) {
            try Task.checkCancellation()
            await Task.yield()
            let bottom = min(y + height, image.height)
            let start = max(y - 96, 0), end = min(image.height, bottom + 96)
            try autoreleasepool {
                guard var tile = image.cropping(to: CGRect(x: 0, y: start, width: image.width, height: end-start))
                else { throw Paddle.Failure.image }
                if dense && engine == .vision && tile.width <= 1800, let g = rgbaContext(tile.width*2, tile.height*2) {
                    g.interpolationQuality = .high
                    g.draw(tile, in: CGRect(x: 0, y: 0, width: g.width, height: g.height))
                    if let upscaled = g.makeImage() { tile = upscaled }
                }
                let extent = CGSize(width: size.width, height: CGFloat(end - start) * scale)
                let part = try recognize(tile, size: extent, engine: engine)
                for row in part.fragments {
                    let line = row.translated(dx: 0, dy: CGFloat(image.height - end) * scale)
                    let center = (size.height - line.rect.midY) / scale
                    guard center >= CGFloat(y), center < CGFloat(bottom) else { continue }
                    if lines.suffix(10).contains(where: { $0.text == line.text && $0.rect.intersection(line.rect).height > line.rect.height * 0.6 && $0.rect.intersects(line.rect) }) { continue }
                    lines.append(line)
                }
            }
        }
        return TextLayout(lines: lines)
    }

    private func scheduleUnload(after seconds: Int = 30) {
        eviction?.cancel()
        eviction = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            if !Task.isCancelled { unload() }
        }
    }

    // Reader serializes synchronous Vision requests, so a matching IOSurface can
    // be overwritten once perform returns. Keep at most one small buffer briefly.
    private func visionHandler(_ image: CGImage) -> VNImageRequestHandler {
        let w = image.width, h = image.height
        if let input, CVPixelBufferGetWidth(input) != w || CVPixelBufferGetHeight(input) != h {
            self.input = nil
        }
        if input == nil {
            let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, options, &input)
        }
        guard let buffer = input, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            return VNImageRequestHandler(cgImage: image, options: [:])
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if w * h > 2_000_000 { input = nil } else { scheduleUnload() }
        guard let g = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return VNImageRequestHandler(cgImage: image, options: [:]) }
        g.setBlendMode(.copy)
        g.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return VNImageRequestHandler(cvPixelBuffer: buffer, options: [:])
    }

    private func vision(_ image: CGImage, size: CGSize) throws -> TextLayout {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.003
        let handler = visionHandler(image)
        defer {
            // Cache the allocation only, never retain the last screenshot as scratch data.
            if let input, CVPixelBufferLockBaseAddress(input, []) == kCVReturnSuccess {
                if let address = CVPixelBufferGetBaseAddress(input) {
                    memset(address, 0, CVPixelBufferGetBytesPerRow(input) * CVPixelBufferGetHeight(input))
                }
                CVPixelBufferUnlockBaseAddress(input, [])
            }
        }
        try handler.perform([request])
        let scale = CGAffineTransform(scaleX: size.width, y: size.height)
        var lines = [TextLine]()
        for row in request.results ?? [] {
            try Task.checkCancellation()
            guard let candidate = row.topCandidates(1).first else { continue }
            let text = candidate.string
            let rect = row.boundingBox.applying(scale)
            guard !text.isEmpty, !rect.isEmpty else { continue }
            let boxes: [CGRect?] = text.indices.map { i in
                let range = i..<text.index(after: i)
                guard let box = try? candidate.boundingBox(for: range)?.boundingBox,
                      !box.isEmpty else { return nil }
                return box.applying(scale)
            }
            lines.append(TextLine(text: text, rect: rect, boxes: boxes))
        }
        return TextLayout(lines: lines)
    }
}
