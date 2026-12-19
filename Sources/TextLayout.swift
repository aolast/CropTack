import Foundation
import CoreGraphics

// Positions are insertion points in the same bottom-left coordinate space as the pin.
struct TextLine: Sendable {
    let text: String
    let rect: CGRect
    let stops: [CGFloat]

    init(text: String, rect: CGRect, boxes: [CGRect?]) {
        self.text = text
        self.rect = rect
        // Some Vision revisions return a single box for several letters of a word.
        // Interpolate missing boundaries (including whitespace) between known ones.
        var edges = Array<CGFloat?>(repeating: nil, count: boxes.count + 1)
        edges[0] = rect.minX
        edges[boxes.count] = rect.maxX
        for i in boxes.indices.dropFirst() {
            let left = boxes[i - 1], right = boxes[i]
            if let left, let right {
                if left.midX < right.midX { edges[i] = (left.maxX + right.minX) / 2 }
            } else {
                edges[i] = left?.maxX ?? right?.minX
            }
        }
        var result = [rect.minX]
        for end in edges.indices.dropFirst() {
            guard let x = edges[end], x > result.last!, x <= rect.maxX else { continue }
            let start = result.count - 1
            let first = result[start]
            for n in 1...(end - start) {
                result.append(first + (x - first) * CGFloat(n) / CGFloat(end - start))
            }
        }
        while result.count < edges.count { result.append(rect.maxX) }
        stops = result
    }

    func translated(dx: CGFloat, dy: CGFloat) -> TextLine {
        TextLine(text: text, rect: rect.offsetBy(dx: dx, dy: dy), stops: stops.map { $0 + dx })
    }
    private init(text: String, rect: CGRect, stops: [CGFloat]) {
        self.text = text
        self.rect = rect
        self.stops = stops
    }

    // The detector may report the same glyph at both crop edges. Matching
    // strings alone would incorrectly collapse adjacent repeated characters.
    private func overlap(with right: TextLine) -> Int {
        guard rect.maxX > right.rect.minX else { return 0 }
        let count = stops.count - 1
        var limit = 0
        while limit < min(count, right.stops.count - 1),
              stops[count - limit] > right.rect.minX, right.stops[limit] < rect.maxX {
            limit += 1
        }
        for n in stride(from: limit, through: 1, by: -1) {
            let aligned = (0..<n).allSatisfy { i in
                let j = count - n + i
                let width = min(stops[j+1] - stops[j], right.stops[i+1] - right.stops[i])
                let shared = min(stops[j+1], right.stops[i+1]) - max(stops[j], right.stops[i])
                return width > 0 && shared >= width * 0.55
            }
            if aligned && text.suffix(n) == right.text.prefix(n) { return n }
        }
        return 0
    }

    func joining(_ right: TextLine) -> TextLine? {
        let h = min(rect.height, right.rect.height)
        let gap = right.rect.minX - rect.maxX
        guard gap <= h * 0.85, max(rect.height, right.rect.height) <= 1.65 * h,
              right.rect.maxX >= rect.maxX else { return nil }
        let repeated = overlap(with: right)
        if repeated == stops.count - 1 { return right }
        var edges = Array(stops.dropLast(repeated))
        let leftText = text.dropLast(repeated)
        let wordGap = gap >= h * 0.16 && leftText.last?.isASCII == true && right.text.first?.isASCII == true
            && leftText.last?.isWhitespace == false && right.text.first?.isWhitespace == false
        if wordGap {
            edges.append(right.stops[0])
        } else {
            let previous = edges[edges.count - 2], next = right.stops[1]
            guard previous < next else { return nil }
            let seam = (edges.removeLast() + right.stops[0]) / 2
            edges.append(seam > previous && seam < next ? seam : (previous + next) / 2)
        }
        edges.append(contentsOf: right.stops.dropFirst())
        return TextLine(text: String(leftText) + (wordGap ? " " : "") + right.text,
                        rect: rect.union(right.rect), stops: edges)
    }

    func offset(at x: CGFloat) -> Int {
        for i in stops.indices.dropFirst() where x < (stops[i-1] + stops[i]) / 2 {
            return i - 1
        }
        return stops.count - 1
    }

    var hitArea: CGRect {
        // Keep the horizontal allowance for selecting a whole line in either
        // direction. Leave the leading between rows available for moving a pin.
        // Only the starting point uses this band. Never narrow tiny text further.
        let inset = min(rect.height * 0.15, max(0, (rect.height - 8) / 2))
        return rect.insetBy(dx: -min(12, max(6, rect.height * 0.75)), dy: inset)
    }
}

struct TextLayout: Sendable {
    struct Position: Comparable, Sendable {
        let line: Int
        let offset: Int
        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.line, lhs.offset) < (rhs.line, rhs.offset)
        }
    }

    let lines: [TextLine]
    let fragments: [TextLine]
    let links: [TextLink]

    func filteringIcons(_ enabled: Bool) -> TextLayout {
        guard enabled, fragments.contains(where: \.likelyIcon) else { return self }
        return TextLayout(lines: fragments.filter { !$0.likelyIcon })
    }

    // Selection, highlighting and copying share this order for every engine.
    // Group against a fixed baseline, avoiding a non-transitive sort predicate.
    init(lines fragments: [TextLine]) {
        let sorted = fragments.filter { !$0.text.isEmpty && !$0.rect.isEmpty }
            .sorted { $0.rect.midY > $1.rect.midY }
        self.fragments = sorted
        var result = [TextLine]()
        var start = 0
        while start < sorted.count {
            let first = sorted[start].rect
            var end = start + 1
            while end < sorted.count {
                let r = sorted[end].rect
                guard first.midY - r.midY <= 0.38 * min(first.height, r.height) else { break }
                end += 1
            }
            let row = sorted[start..<end].sorted { $0.rect.minX < $1.rect.minX }
            var current = row[0]
            for fragment in row.dropFirst() {
                if let joined = current.joining(fragment) { current = joined }
                else { result.append(current); current = fragment }
            }
            result.append(current)
            start = end
        }
        self.lines = result
        links = result.flatMap(TextLink.detect)
    }

    private init(ordered: [TextLine], fragments: [TextLine], links: [TextLink]) {
        lines = ordered
        self.fragments = fragments
        self.links = links
    }
    // Recursively split on vertical gutters shared by multiple lines.
    func columns() -> TextLayout {
        func ordered(_ rows: [TextLine], depth: Int) -> [TextLine] {
            guard rows.count >= 4, depth < 6 else { return rows }
            let byX = rows.sorted { $0.rect.minX < $1.rect.minX }
            var edge = byX[0].rect.maxX
            var best = 0, gap = max(8, rows.map { $0.rect.height }.sorted()[rows.count / 2])
            for i in 1..<byX.count {
                let space = byX[i].rect.minX - edge
                if i >= 2 && i <= rows.count - 2 && space > gap { gap = space; best = i }
                edge = max(edge, byX[i].rect.maxX)
            }
            guard best > 0 else { return rows }
            // Preserve the normalized reading order within each column.
            let split = byX[best].rect.minX
            return ordered(rows.filter { $0.rect.minX < split }, depth: depth + 1)
                + ordered(rows.filter { $0.rect.minX >= split }, depth: depth + 1)
        }
        return TextLayout(ordered: ordered(lines, depth: 0), fragments: fragments, links: links)
    }
    var all: String { lines.map(\.text).joined(separator: "\n") }

    func position(at point: CGPoint, clamp: Bool = false) -> Position? {
        var best: Position?
        var distance = CGFloat.infinity
        for (i, line) in lines.enumerated() where clamp || line.hitArea.contains(point) {
            let rect = line.rect
            let dx = max(0, rect.minX - point.x, point.x - rect.maxX)
            let dy = abs(rect.midY - point.y)
            let score = dy + min(dx, rect.height) * 0.4 + dx * 0.001
            if score < distance {
                distance = score
                best = Position(line: i, offset: line.offset(at: point.x))
            }
        }
        return best
    }

    func selection(from a: Position, to b: Position) -> (text: String, rects: [CGRect]) {
        let lower = min(a, b), upper = max(a, b)
        return selection(in: lower.line...upper.line) { i, line in
            let start = i == lower.line ? lower.offset : 0
            let end = i == upper.line ? upper.offset : line.stops.count - 1
            return start..<end
        }
    }

    func rectangularSelection(from a: CGPoint, to b: CGPoint) -> (text: String, rects: [CGRect]) {
        guard a != b else { return ("", []) }
        let left = min(a.x, b.x), right = max(a.x, b.x)
        let bottom = min(a.y, b.y), top = max(a.y, b.y)
        return selection(in: lines.indices) { _, line in
            guard line.rect.maxY > bottom, line.rect.minY < top,
                  line.rect.maxX > left, line.rect.minX <= right else { return nil }
            // Include character centers on either edge, even on a reverse drag.
            let start = line.offset(at: left.nextDown)
            let end = line.offset(at: right)
            if start < end { return start..<end }
            // A straight vertical stroke can pass through a glyph off-center.
            let x = (left + right) / 2
            guard x >= line.rect.minX, x < line.rect.maxX,
                  let i = line.stops.firstIndex(where: { $0 > x }) else { return nil }
            return (i - 1)..<i
        }
    }

    private func selection(in indices: some Sequence<Int>, offsets: (Int, TextLine) -> Range<Int>?)
        -> (text: String, rects: [CGRect]) {
        var parts = [String](), rects = [CGRect]()
        for i in indices {
            let line = lines[i]
            guard let range = offsets(i, line), !range.isEmpty else { continue }
            let start = range.lowerBound, end = range.upperBound
            parts.append(String(line.text.dropFirst(start).prefix(end - start)))
            rects.append(CGRect(x: line.stops[start], y: line.rect.minY,
                                width: line.stops[end] - line.stops[start], height: line.rect.height))
        }
        return (parts.joined(separator: "\n"), rects)
    }
}
