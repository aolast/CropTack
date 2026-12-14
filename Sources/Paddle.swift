import Foundation
import CoreGraphics
import Accelerate

// Serialized by Reader. The runtime owns a single output tensor, consumed before the next run.
final class Paddle {
    enum Failure: Error { case model, image, prediction }
    #if OCR_DIRECT
    private let model: UnsafeMutableRawPointer?
    #endif
    private let worker: OCRWorker?
    var workerPID: pid_t? { worker?.pid }
    private let dictionary: [String]

    let engine: Engine
    private var fixedCanvas: Bool { engine == .coreml }
    private static let canvas = 960

    init(directory: URL, engine: Engine) throws {
        self.engine = engine
        let file = try String(contentsOf: directory.appendingPathComponent("dict.txt"), encoding: .utf8)
        dictionary = [""] + file.components(separatedBy: "\n")
        guard dictionary.count == 18710 else { throw Failure.model }
        let cache = engine == .coreml ? Self.modelCache(directory: directory) : ""
        #if OCR_DIRECT
        // Only the historical profiling and Python comparison targets link ORT.
        if engine != .mlx {
            guard let handle = ocrOpen(directory.path, engine == .coreml ? Int32(Self.canvas) : 0, cache)
            else { throw Failure.model }
            model = handle
            worker = nil
            return
        }
        model = nil
        #endif
        worker = try OCRWorker(directory:directory,engine:engine,cache:cache)
    }

    // ORT does not invalidate Core ML conversions when model contents change.
    // Include the two pinned SHA-256 prefixes, runtime, OS and canvas size.
    private static func modelCache(directory: URL) -> String {
        let fm = FileManager.default
        let root = directory.lastPathComponent != "Resources" ? directory :
            fm.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent(Bundle.main.bundleIdentifier ?? "CropTack")
        guard let root else { return "" }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let key = "coreml-d73e0058-5435fd74-ort1.22.0-\(canvas)-\(os.majorVersion).\(os.minorVersion)"
        let info = directory.deletingLastPathComponent().appendingPathComponent("Info.plist")
        let build = (NSDictionary(contentsOf:info)?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
        let cache = root.appendingPathComponent(key + "-b" + String(build))
        do {
            try fm.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return cache.path
        } catch { return "" }
    }

    #if OCR_DIRECT
    deinit { if let model { ocrClose(model) } }
    #endif

    func recognize(_ image: CGImage, size: CGSize) throws -> TextLayout {
        #if OCR_PROFILE
        let detLimit = Int(ProcessInfo.processInfo.environment["DET_LIMIT"] ?? "") ?? 960
        let recLimit = Int(ProcessInfo.processInfo.environment["REC_LIMIT"] ?? "") ?? 960
        #else
        let detLimit = 960, recLimit = 960
        #endif
        defer { worker?.clear() }
        let scale = min(1, CGFloat(detLimit) / CGFloat(max(image.width, image.height)))
        func rounded(_ n: Int) -> Int { max(32, Int((CGFloat(n) * scale / 32).rounded()) * 32) }
        let w = rounded(image.width), h = rounded(image.height)
        let map: UnsafePointer<Float>, rows: Int, cols: Int
        if let worker {
            map = try worker.run([image], width: w, height: h, detection: true)
            (rows, cols) = (h, w)
        } else {
            #if OCR_DIRECT
            (map, rows, cols) = try run(image, width: w, height: h, detection: true)
            #else
            throw Failure.model
            #endif
        }
        try Task.checkCancellation()
        #if OCR_PROFILE
        var decodeTime = 0.0
        #endif
        // Core ML sees a fixed canvas. Strip padding in model space before mapping to the pin.
        let visible = CGRect(x: 0, y: 0, width: 1, height: 1)
        let fragments = regions(map, width: cols, height: rows).compactMap { box -> CGRect? in
            let clipped = box.applying(CGAffineTransform(scaleX: CGFloat(cols) / CGFloat(w),
                                                          y: CGFloat(rows) / CGFloat(h))).intersection(visible)
            return clipped.isEmpty ? nil : clipped
        }
        let boxes = Self.readingOrder(fragments, imageSize: CGSize(width: image.width, height: image.height))
        func inputWidth(_ box: CGRect) -> Int {
            let ratio = (box.width * CGFloat(image.width)) / (box.height * CGFloat(image.height))
            return min(recLimit, max(16, Int(ceil(48 * ratio / 8)) * 8))
        }
        var lines = [TextLine?](repeating: nil, count: boxes.count)
        let widths = boxes.map(inputWidth)
        let pixels = CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height))
        let points = CGAffineTransform(scaleX: size.width, y: size.height)
        func rect(_ i: Int) -> CGRect { topDown(boxes[i].applying(points), height: size.height) }
        func crop(_ i: Int) throws -> CGImage {
            guard let part = image.cropping(to: boxes[i].applying(pixels).integral) else { throw Failure.image }
            return part
        }
        if let worker {
            // Never pad unrelated lines to the same width. That changes both CTC
            // positions and the context seen by the recognition transformer.
            let groups = Dictionary(grouping: boxes.indices, by: { widths[$0] })
            for width in groups.keys.sorted() {
                let indices = groups[width]!
                let steps = width / 8
                let batchSize = engine == .mlx ? 4 : 1
                for start in stride(from: 0, to: indices.count, by: batchSize) {
                    try Task.checkCancellation()
                    let batch = indices[start..<min(start + batchSize, indices.count)]
                    let result = try worker.run(batch.map(crop), width: width, height: 48, detection: false)
                    for (n, i) in batch.enumerated() {
                        lines[i] = try decode(steps: steps, rect: rect(i)) { t in
                            let pair = result.advanced(by: 2 * (n * steps + t))
                            guard pair[0] >= 0, pair[0] < Float(dictionary.count), pair[1].isFinite
                            else { throw Failure.prediction }
                            return (Int(pair[0]), pair[1])
                        }
                    }
                }
            }
            return TextLayout(lines: lines.compactMap { $0 })
        }
        #if OCR_DIRECT
        var order = Array(boxes.indices)
        #if OCR_PROFILE
        if ProcessInfo.processInfo.environment["OCR_GROUP"] != nil {
            order.sort { widths[$0] < widths[$1] }
        }
        #endif
        for index in order {
            try Task.checkCancellation()
            let width = widths[index]
            let (scores, steps, classes) = try run(crop(index), width: width, height: 48, detection: false)
            guard classes == dictionary.count else { throw Failure.prediction }
            #if OCR_PROFILE
            let decoding = ProcessInfo.processInfo.systemUptime
            #endif
            let validSteps = fixedCanvas ? steps * width / Self.canvas : steps
            lines[index] = decode(steps: validSteps, rect: rect(index)) { t in
                var score: Float = 0
                var best: vDSP_Length = 0
                vDSP_maxvi(scores.advanced(by: t * classes), 1, &score, &best, vDSP_Length(classes))
                return (Int(best), score)
            }
            #if OCR_PROFILE
            decodeTime += ProcessInfo.processInfo.systemUptime - decoding
            #endif
        }
        #if OCR_PROFILE
        print("decode", decodeTime * 1000)
        #endif
        return TextLayout(lines: lines.compactMap { $0 })
        #else
        throw Failure.model
        #endif
    }

    #if OCR_DIRECT
    private func run(_ image: CGImage, width: Int, height: Int, detection: Bool) throws
        -> (UnsafePointer<Float>, Int, Int) {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let stride = fixedCanvas ? Self.canvas : width
        let paddedHeight = fixedCanvas && detection ? Self.canvas : height
        guard width <= stride, height <= paddedHeight else { throw Failure.image }
        let n = stride * paddedHeight
        var input = [Float](repeating: 0, count: n * 3)
        let mean: [Float] = detection ? [0.485, 0.456, 0.406] : [0.5, 0.5, 0.5]
        let std: [Float] = detection ? [0.229, 0.224, 0.225] : [0.5, 0.5, 0.5]
        withExtendedLifetime(ctx) {
            for c in 0..<3 {
                let factor = 1 / (255 * std[c]), bias = mean[c] / std[c]
                for y in 0..<height {
                    let src = pixels.advanced(by: 4 * y * width + 2 - c)
                    let offset = c * n + y * stride
                    for x in 0..<width { input[offset+x] = Float(src[4*x]) * factor - bias }
                }
            }
        }
        var rows: Int64 = 0, cols: Int64 = 0
        guard let model, let output = ocrRun(model, detection ? 1 : 0, &input, Int32(stride), Int32(paddedHeight), &rows, &cols),
              rows > 0, cols > 0 else { throw Failure.prediction }
        return (output, Int(rows), Int(cols))
    }

    #endif

    // Connected regions of the DB probability map, expanded for horizontal screen text.
    private func regions(_ map: UnsafePointer<Float>, width: Int, height: Int) -> [CGRect] {
        var seen = [Bool](repeating: false, count: width * height)
        var stack = [Int](), boxes = [CGRect]()
        for index in seen.indices where !seen[index] && map[index] > 0.2 {
            var x0 = width, y0 = height, x1 = 0, y1 = 0, count = 0
            var sum: Float = 0
            stack.append(index)
            seen[index] = true
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
                sum += map[i]
                count += 1
                for yy in max(0,y-1)...min(height-1,y+1) {
                    for xx in max(0,x-1)...min(width-1,x+1) {
                        let k = yy * width + xx
                        if !seen[k] && map[k] > 0.2 {
                            seen[k] = true
                            stack.append(k)
                        }
                    }
                }
            }
            guard count >= 10, sum >= 0.45 * Float(count), y1-y0 >= 2 else { continue }
            let w = CGFloat(x1-x0+1), h = CGFloat(y1-y0+1)
            let margin = 0.7 * w * h / (w+h)
            let rect = CGRect(x: CGFloat(x0), y: CGFloat(y0), width: w, height: h)
                .insetBy(dx: -margin, dy: -margin)
                .applying(CGAffineTransform(scaleX: 1/CGFloat(width), y: 1/CGFloat(height)))
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            boxes.append(rect)
        }
        return boxes
    }

    // Detection rectangles are normalized, with y increasing downward. A slight
    // height difference must not put the right half of a row before its left.
    // Merge close fragments before recognition so shared glyphs are decoded once.
    static func readingOrder(_ boxes: [CGRect], imageSize: CGSize) -> [CGRect] {
        guard boxes.count > 1 else { return boxes }
        let sorted = boxes.sorted { $0.midY < $1.midY }
        var result = [CGRect]()
        var start = 0
        while start < sorted.count {
            let reference = sorted[start]
            var end = start + 1
            while end < sorted.count {
                let box = sorted[end]
                guard box.midY - reference.midY <= 0.35 * min(box.height, reference.height) else { break }
                end += 1
            }
            var row: CGRect?
            for box in sorted[start..<end].sorted(by: { $0.minX < $1.minX }) {
                guard let left = row else { row = box; continue }
                let gap = (box.minX - left.maxX) * imageSize.width
                let smaller = min(left.height, box.height)
                let joined = left.union(box)
                // Keep gutters, different font sizes and very long lines separate.
                if gap <= 0.2 * smaller * imageSize.height,
                   joined.height <= 1.5 * smaller,
                   joined.width * imageSize.width <= 36 * joined.height * imageSize.height {
                    row = joined
                } else {
                    result.append(left)
                    row = box
                }
            }
            if let row { result.append(row) }
            start = end
        }
        return result
    }

    // CTC blank is index zero. Estimate caret positions from the nonblank time steps.
    private func decode(steps: Int, rect: CGRect, winner: (Int) throws -> (Int, Float)) rethrows -> TextLine? {
        var prior = 0, text = "", centers = [CGFloat]()
        var confidence: Float = 0
        for t in 0..<steps {
            let (best, score) = try winner(t)
            if best != 0 && best != prior {
                text += dictionary[best]
                centers.append(rect.minX + (CGFloat(t) + 0.5) * rect.width / CGFloat(steps))
                confidence += score
            }
            prior = best
        }
        guard !text.isEmpty, confidence / Float(centers.count) >= 0.45 else { return nil }
        let boxes: [CGRect?] = centers.count == text.count
            ? centers.map { CGRect(x: $0 - 0.5, y: rect.minY, width: 1, height: rect.height) }
            : Array(repeating: nil, count: text.count)
        return TextLine(text: text, rect: rect, boxes: boxes)
    }
}
