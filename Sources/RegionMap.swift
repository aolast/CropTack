import CoreGraphics
import Foundation

// Infer continuous dividers from the frozen image. No Accessibility access or
// per-mouse-move queries to the foreground application are needed.
struct RegionMap: Sendable {
    static let maxDimension = 900.0
    let width: Int
    let height: Int
    let gray: [UInt8]
    init?(_ image: CGImage) {
        let ratio = min(1, Self.maxDimension / Double(max(image.width, image.height)))
        width = max(1, Int(Double(image.width) * ratio))
        height = max(1, Int(Double(image.height) * ratio))
        guard
            let g = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
            let data = g.data
        else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        // CG may color-convert the full source before scaling. Downsample RGB
        // first so the conversion and temporary storage are bounded by 900².
        let sample: CGImage?
        if ratio < 0.55, let space = image.colorSpace, space.model == .rgb,
            let rgb = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        {
            rgb.interpolationQuality = .medium
            rgb.draw(image, in: frame)
            sample = rgb.makeImage()
        } else {
            sample = nil
        }
        g.interpolationQuality = .medium
        g.draw(sample ?? image, in: frame)
        gray = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }

    // Only the active window and its current column need cached divider lists.
    // Reuse them while the pointer moves, including across horizontal dividers.
    private var lastWindow = CGRect.null
    private var lastColumn: Range<Int>?
    private var columns: [Int] = []
    private var rows: [Int] = []

    private func dividers(_ range: Range<Int>, across span: Range<Int>, vertical: Bool) -> [Int] {
        let axis = vertical ? 1 : width
        let cross = vertical ? width : 1
        let step = max(1, span.count / 60)
        let threshold = ((span.count + step - 1) / step * 7 + 9) / 10
        // A single antialiased separator can occupy several map pixels. Collapse
        // it to one boundary so crossing it never highlights both panes together.
        var result: [Int] = []
        var first = -1, last = -1
        for i in (range.lowerBound + 1)..<range.upperBound {
            var rising = 0, falling = 0
            for j in stride(from: span.lowerBound, to: span.upperBound, by: step) {
                let offset = axis * i + cross * j
                let diff = Int(gray[offset + axis]) - Int(gray[offset - axis])
                if diff > 9 { rising += 1 }
                if diff < -9 { falling += 1 }
            }
            guard max(rising, falling) >= threshold else { continue }
            if first < 0 || i - last > 3 {
                if first >= 0 { result.append((first + last + 1) / 2) }
                first = i
            }
            last = i
        }
        if first >= 0 { result.append((first + last + 1) / 2) }
        return result
    }

    mutating func panel(at point: CGPoint, in window: CGRect, bounds: CGRect) -> CGRect {
        let sx = CGFloat(width) / bounds.width, sy = CGFloat(height) / bounds.height
        let x = Int(point.x * sx), y = Int((bounds.height - point.y) * sy)
        let left = max(0, Int(window.minX * sx)), right = min(width - 1, Int(window.maxX * sx))
        let top = max(0, Int((bounds.height - window.maxY) * sy))
        let bottom = min(height - 1, Int((bounds.height - window.minY) * sy))
        guard right - left > 32, bottom - top > 32, x >= left, x <= right, y >= top, y <= bottom else { return window }
        let key = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        if lastWindow != key {
            columns = dividers(left..<right, across: top..<bottom, vertical: true)
            lastWindow = key
            lastColumn = nil
        }
        let x0 = columns.last { $0 <= x } ?? left
        let x1 = columns.first { $0 > x } ?? right
        guard x1 - x0 >= 24 else { return window }
        let column = x0..<x1
        if lastColumn != column {
            rows = dividers(top..<bottom, across: column, vertical: false)
            lastColumn = column
        }
        let y0 = rows.last { $0 <= y } ?? top
        let y1 = rows.first { $0 > y } ?? bottom
        guard y1 - y0 >= 20 else { return window }
        let a = x0 == left ? window.minX : (CGFloat(x0) / sx).rounded()
        let b = x1 == right ? window.maxX : (CGFloat(x1) / sx).rounded()
        let c = y1 == bottom ? window.minY : (bounds.height - CGFloat(y1) / sy).rounded()
        let d = y0 == top ? window.maxY : (bounds.height - CGFloat(y0) / sy).rounded()
        return CGRect(x: a, y: c, width: b - a, height: d - c).intersection(window)
    }
}
