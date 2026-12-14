import CoreGraphics
import Foundation

// A strip of the source in display order. Discard the full frame after copying the strip.
func strip(_ image: CGImage, _ start: Int, _ height: Int) -> CGImage? {
    guard start >= 0, height > 0, start + height <= image.height,
          let part = image.cropping(to: CGRect(x: 0, y: start, width: image.width, height: height)),
          let context = rgbaContext(image.width, height) else { return nil }
    context.draw(part, in: CGRect(x: 0, y: 0, width: image.width, height: height))
    return context.makeImage()
}

// Compare horizontal texture at native vertical resolution. Three independent bands
// allow a moving cursor or a fixed sidebar to disagree with the document.
struct RowIndex {
    private let pixels: [UInt8]
    let height: Int
    static let width = 96

    // CG's scaled grayscale draw can retain full source frames in its cache.
    // Average each horizontal bin directly for the usual 8-bit capture formats.
    // Other layouts keep the color-managed Core Graphics path.
    private static func sample(_ image: CGImage) -> [UInt8]? {
        let stride = image.bytesPerRow, w = image.width, h = image.height
        guard w >= width, image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.colorSpace?.model == .rgb, stride >= w * 4, stride <= w * 4 + 256 else { return nil }
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        let red: Int
        switch image.alphaInfo {
        case .premultipliedLast, .noneSkipLast:
            guard order == .byteOrder32Big || order.isEmpty else { return nil }
            red = 0
        case .premultipliedFirst, .noneSkipFirst:
            guard order == .byteOrder32Little else { return nil }
            red = 2
        default: return nil
        }
        guard let data = image.dataProvider?.data, CFDataGetLength(data) >= stride * h,
              let source = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let edges = (0...width).map { $0 * w / width }
        var result = [UInt8](repeating: 0, count: width * h)
        for y in 0..<h {
            let row = source.advanced(by: y * stride)
            for x in 0..<width {
                let start = edges[x], end = edges[x+1]
                var sum = 0
                for i in start..<end {
                    let p = row.advanced(by: i * 4)
                    sum += 77 * Int(p[red]) + 150 * Int(p[1]) + 29 * Int(p[2-red])
                }
                result[y * width + x] = UInt8((sum / (end - start)) >> 8)
            }
        }
        return result
    }

    init?(_ image: CGImage) {
        if let values = Self.sample(image) {
            pixels = values
            height = image.height
            return
        }
        let w = Self.width
        guard let ctx = CGContext(data: nil, width: w, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        height = image.height
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: image.height))
        guard let bytes = ctx.data else { return nil }
        pixels = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: w * height))
    }

    private func hash(_ row: Int, _ band: Int) -> UInt64? {
        let start = row * Self.width + 6 + band * 28
        var lo = 255, hi = 0
        var code = UInt64(band + 1)
        for i in start..<(start + 28) {
            let v = Int(pixels[i])
            lo = min(lo, v)
            hi = max(hi, v)
            code = code &* 16777619 ^ UInt64(v / 4)
        }
        return hi - lo < 6 ? nil : code
    }

    enum Match: Equatable {
        case unchanged, uncertain, offset(Int, Int)
    }
    func match(_ next: RowIndex) -> Match {
        guard next.height == height, height >= 48 else { return .uncertain }
        if pixels == next.pixels { return .unchanged }
        // Ignore a blinking caret, tiny hover effects and other local changes.
        var affected = 0
        for y in 0..<height {
            let base = y * Self.width
            if (4..<(Self.width - 4)).contains(where: {
                abs(Int(pixels[base + $0]) - Int(next.pixels[base + $0])) > 6
            }) { affected += 1 }
            if affected > height / 12 { break }
        }
        if affected <= height / 12 { return .unchanged }
        var index = [UInt64: [Int]]()
        for y in 0..<height {
            for band in 0..<3 {
                guard let key = hash(y, band), (index[key]?.count ?? 0) < 9 else { continue }
                index[key, default: []].append(y)
            }
        }
        var votes = [Int: Int]()
        let maxJump = height * 3 / 4
        for y in 0..<height {
            for band in 0..<3 {
                guard let key = next.hash(y, band), let rows = index[key], rows.count < 9, !rows.contains(y) else { continue }
                for old in rows where abs(old - y) <= maxJump {
                    votes[old - y, default: 0] += 1
                }
            }
        }
        let ranked = votes.sorted { $0.value > $1.value }
        guard let best = ranked.first, best.value >= max(6, height/100) else { return .uncertain }
        if ranked.count > 1, ranked[1].value * 10 >= best.value * 8 { return .uncertain }
        let delta = best.key
        // Always compare the upper viewport to the lower one, regardless of
        // arrival order. The seam is relative to the lower viewport.
        let gap = abs(delta)
        let upper = delta > 0 ? pixels : next.pixels
        let lower = delta > 0 ? next.pixels : pixels
        var good = 0, bad = 0, run = 0, longest = 0
        var first: Int?, evidence = 0, bestEvidence = 0, seam = 0
        for y in 0..<(height - gap) {
            var still = 0, stillEnd = 0, shifted = 0
            for x in stride(from: 5, to: Self.width - 5, by: 2) {
                let a = y * Self.width + x, b = a + gap * Self.width
                let value = Int(lower[a])
                shifted += min(24, abs(Int(upper[b]) - value))
                still += min(24, abs(Int(upper[a]) - value))
                stillEnd += min(24, abs(Int(upper[b]) - Int(lower[b])))
            }
            if shifted > 85 && still > 85 && stillEnd > 85 { bad += 1 }
            guard shifted <= 42 || shifted * 3 < min(still, stillEnd) else {
                run = 0
                first = nil
                evidence = 0
                continue
            }
            run += 1
            longest = max(longest, run)
            // A tall, flat input box can have the longest apparent overlap.
            // Only rows showing motion at both coordinates may anchor a cut.
            guard min(still, stillEnd) - shifted > 14 else { continue }
            good += 1
            if first == nil { first = y }
            evidence += 1
            if evidence > bestEvidence {
                bestEvidence = evidence
                seam = ((first ?? y) + y + 1) / 2
            }
        }
        guard good >= max(4, height/120), bad < max(5, (height - gap) / 8),
              bestEvidence >= 3, longest >= min(24, max(5, height / 12)) else { return .uncertain }
        return .offset(delta, seam)
    }
}

actor Stitcher {
    enum Status: Equatable { case joined, revisited, unchanged, uncertain, limit, changed }
    struct Update {
        let status: Status
        let height: Int
        let preview: CGImage?
        let canUndo: Bool
        let viewport: Range<Int>
    }
    // Coordinates are measured from the top of the assembled image. A viewport
    // can move independently of the two edges, including after a direction change.
    private struct State {
        var frame: CGImage
        var rows: RowIndex
        var top: Int
        let height: Int
        let pieces: [CGImage]
        let seam: Int?

        init(_ frame: CGImage, _ rows: RowIndex, top: Int = 0, height: Int? = nil,
             pieces: [CGImage]? = nil, seam: Int? = nil) {
            self.frame = frame
            self.rows = rows
            self.top = top
            self.height = height ?? frame.height
            self.pieces = pieces ?? [frame]
            self.seam = seam
        }

        // Materialize the cut strip so a small interior piece doesn't retain
        // a whole screen capture. Complete strips are shared with the undo state.
        func keeping(_ range: Range<Int>) -> [CGImage]? {
            var result: [CGImage] = []
            var cursor = 0
            for piece in pieces {
                let end = cursor + piece.height
                let lo = max(cursor, range.lowerBound), hi = min(end, range.upperBound)
                if lo < hi {
                    if hi - lo == piece.height { result.append(piece) }
                    else if let part = strip(piece, lo - cursor, hi - lo) { result.append(part) }
                    else { return nil }
                }
                if end >= range.upperBound { break }
                cursor = end
            }
            return result
        }
    }
    private var current: State?
    private var previous: State?
    private let pixels: Int
    init(pixels: Int = 20_000_000) { self.pixels = pixels }

    func add(_ image: CGImage, preview: Bool = true) -> Update {
        guard let next = RowIndex(image) else { return update(.changed) }
        guard let old = current else {
            current = State(image, next)
            return update(.joined, preview: preview)
        }
        guard image.width == old.frame.width, image.height == old.frame.height else { return update(.changed) }
        switch old.rows.match(next) {
        case .unchanged: return update(.unchanged)
        case .uncertain: return update(.uncertain)
        case let .offset(delta, seam):
            let top = old.top + delta
            let growth = max(0, -top, top + image.height - old.height)
            if growth == 0 {
                current?.top = top
                current?.frame = image
                current?.rows = next
                return update(.revisited)
            }
            let height = old.height + growth
            guard height * image.width <= pixels, height < 32000 else { return update(.limit) }
            let pieces: [CGImage]
            let cut: Int
            if top < 0 {
                // The new frame supplies the header and the previously unseen rows.
                let start = old.top + seam
                cut = start + growth
                guard let prefix = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: cut)),
                      let suffix = old.keeping(start..<old.height) else { return update(.changed) }
                pieces = [prefix] + suffix
            } else {
                cut = top + seam
                guard let prefix = old.keeping(0..<cut),
                      let suffix = image.cropping(to: CGRect(x: 0, y: seam, width: image.width, height: image.height - seam))
                else { return update(.changed) }
                pieces = prefix + [suffix]
            }
            previous = old
            current = State(image, next, top: max(0, top), height: height, pieces: pieces, seam: cut)
            return update(.joined, preview: preview)
        }
    }
    func undo() -> Update {
        if let previous {
            current = previous
            self.previous = nil
        }
        return update(.joined)
    }
    func reset() -> Update {
        if let current { self.current = State(current.frame, current.rows) }
        previous = nil
        return update(.joined)
    }
    func previewState() -> Update { update(.joined) }
    private func update(_ status: Status, preview: Bool = true) -> Update {
        let top = current?.top ?? 0
        return Update(status: status, height: current?.height ?? 0,
                      preview: preview && status == .joined ? composite(preview: true) : nil,
                      canUndo: previous != nil, viewport: top..<(top + (current?.frame.height ?? 0)))
    }
    func composite(preview: Bool = false) -> CGImage? {
        guard let current else { return nil }
        let width = current.frame.width, total = current.height
        let scale: CGFloat = preview ? min(180 / CGFloat(width), 280 / CGFloat(total)) : 1
        let w = max(1, Int(CGFloat(width)*scale)), h = max(1, Int(CGFloat(total)*scale))
        guard let g = rgbaContext(w, h) else { return nil }
        g.scaleBy(x: CGFloat(w)/CGFloat(width), y: CGFloat(h)/CGFloat(total))
        g.setShouldAntialias(false)
        var y = total
        for piece in current.pieces {
            y -= piece.height
            g.draw(piece, in: CGRect(x: 0, y: y, width: width, height: piece.height))
        }
        guard y == 0 else { return nil }
        if preview, let seam = current.seam {
            g.setFillColor(red: 0.05, green: 0.7, blue: 0.65, alpha: 1)
            g.fill(CGRect(x: 0, y: CGFloat(total - seam), width: CGFloat(width), height: 1.5/scale))
        }
        return g.makeImage()
    }
}
