import AppKit
import Vision

// A manual scan always bypasses these limits. The caller additionally checks
// whether a selection is rectangular or a pin requires on-demand reading.
enum AutomaticScan {
    static let delay: Duration = .milliseconds(380)
    static func allows(_ pixels: CGSize) -> Bool {
        min(pixels.width, pixels.height) >= 32 && pixels.width * pixels.height <= 4_000_000
    }
}

struct ScannedCode: Sendable {
    let value: String
    let qr: Bool
    let bounds: CGRect

    var kind: String { qr ? L10n.qrCode : L10n.barcode }
    var website: URL? {
        guard !value.contains(where: { $0.isWhitespace || $0.isNewline }),
            let url = URL(string: value, encodingInvalidCharacters: false),
            let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
            url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}

// Serialize Vision work independently of text recognition.
actor BarcodeReader {
    static let shared = BarcodeReader()

    // Cheap gate for automatic hints only. A QR finder has dark/light runs in
    // roughly 1:1:3:1:1 proportions. Linear codes repeat transitions along a
    // perpendicular row. Avoid invoking Vision on ordinary text and empty pins.
    func likelyCode(_ image: CGImage) throws -> Bool {
        try Task.checkCancellation()
        let ratio = min(1, 960.0 / Double(max(image.width, image.height)))
        let w = Int(Double(image.width) * ratio), h = Int(Double(image.height) * ratio)
        guard min(w, h) >= 24,
            let g = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let data = g.data
        else { return false }
        g.interpolationQuality = .low
        g.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func matches(_ length: Int, _ lines: Int, _ dx: Int, _ dy: Int) -> Bool {
            var finders = 0
            for y in stride(from: 0, to: lines - 4, by: 3) {
                let row = pixels.advanced(by: y * dy)
                var last = 0, a = 0, b = 0, c = 0, d = 0, transitions = 0
                var dark = row[0] < 128
                for x in 1..<length {
                    guard (row[x * dx] < 128) != dark else { continue }
                    let e = x - last
                    if dark && c >= 3 && y > c && y + c < lines && min(a, b, d, e) * 6 >= c && max(a, b, d, e) * 2 <= c
                    {
                        // Cross-check the white ring and dark rim on the other
                        // axis. A single row of text produces many false matches.
                        let center = x - e - d - 1 - c / 2
                        let ring = (2 * c + 1) / 3
                        let p = row.advanced(by: center * dx)
                        if p[-c * dy] < 128 && p[-ring * dy] >= 128 && p[ring * dy] >= 128 && p[c * dy] < 128 {
                            finders += 1
                            if finders >= 2 { return true }
                        }
                    }
                    if y + 16 < lines, e <= 14,
                        (row[x * dx + 8 * dy] < 128) != dark, (row[(x - 1) * dx + 8 * dy] < 128) == dark,
                        (row[x * dx + 16 * dy] < 128) != dark, (row[(x - 1) * dx + 16 * dy] < 128) == dark
                    {
                        transitions += 1
                        if transitions >= 20 { return true }
                    } else {
                        transitions = 0
                    }
                    (a, b, c, d) = (b, c, d, e)
                    last = x
                    dark.toggle()
                }
            }
            return false
        }
        return matches(w, h, 1, w) || matches(h, w, w, 1)
    }

    func scan(_ image: CGImage, automatic: Bool = false) throws -> [ScannedCode] {
        if automatic, try !likelyCode(image) { return [] }
        let w = image.width, h = image.height
        var codes = [ScannedCode]()
        func detect(_ crop: CGImage, in rect: CGRect) throws {
            try Task.checkCancellation()
            try autoreleasepool {
                let request = VNDetectBarcodesRequest()
                try VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
                for result in request.results ?? [] {
                    guard let value = result.payloadStringValue, !value.isEmpty else { continue }
                    let box = result.boundingBox
                    let bounds = CGRect(
                        x: rect.minX + box.minX * rect.width, y: rect.minY + (1 - box.maxY) * rect.height,
                        width: box.width * rect.width, height: box.height * rect.height)
                    let qr = result.symbology == .qr || result.symbology == .microQR
                    codes.append(ScannedCode(value: value, qr: qr, bounds: bounds))
                }
            }
        }
        // Limit peak work on scrolling captures. Overlap covers codes across seams.
        func offsets(_ dimension: Int) -> [Int] {
            guard dimension > 4096 else { return [0] }
            let last = dimension - 3072
            return Array(stride(from: 0, to: last, by: 2304)) + [last]
        }
        let rows = offsets(h), columns = offsets(w)
        for y in rows {
            for x in columns {
                let area = CGRect(x: x, y: y, width: columns.count > 1 ? 3072 : w, height: rows.count > 1 ? 3072 : h)
                if rows.count == 1 && columns.count == 1 {
                    try detect(image, in: area)
                } else if let part = image.cropping(to: area) {
                    try detect(part, in: area)
                }
            }
        }
        // Tight selections can lose the white margin around a symbol.
        if !automatic, codes.isEmpty, max(w, h) <= 2048 {
            try Task.checkCancellation()
            let scale = max(1, min(6, 720 / max(w, h)))
            let width = w * scale, height = h * scale
            let margin = max(32, max(width, height) / 8)
            if let g = rgbaContext(width + margin * 2, height + margin * 2) {
                let area = CGRect(x: 0, y: 0, width: g.width, height: g.height)
                g.setFillColor(gray: 1, alpha: 1)
                g.fill(area)
                g.interpolationQuality = .none
                g.draw(image, in: area.insetBy(dx: CGFloat(margin), dy: CGFloat(margin)))
                if let padded = g.makeImage() {
                    let padding = CGFloat(margin) / CGFloat(scale)
                    let source = CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: -padding, dy: -padding)
                    try detect(padded, in: source)
                }
            }
        }
        var seen = [String: [CGRect]]()
        return codes.sorted {
            $0.bounds.minY == $1.bounds.minY ? $0.bounds.minX < $1.bounds.minX : $0.bounds.minY < $1.bounds.minY
        }.filter { code in
            // Merge tile overlaps but keep identical codes in separate places tappable.
            guard seen[code.value]?.contains(where: { $0.intersects(code.bounds) }) != true else { return false }
            seen[code.value, default: []].append(code.bounds)
            return true
        }
    }
}
