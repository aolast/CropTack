import Foundation

extension TextLine {
    // Conservative on purpose: a single letter, digit, math sign, currency
    // symbol, punctuation mark or Han character may be a real table cell.
    var likelyIcon: Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 2, rect.width < 2.5 * rect.height else { return false }
        return value.unicodeScalars.allSatisfy { s in
            let p = s.properties
            return p.generalCategory == .privateUse || p.isEmojiPresentation ||
                s.value == 0xfe0f || (0x25a0...0x25ff).contains(s.value) ||
                (0x2700...0x27bf).contains(s.value) || (0x2600...0x26ff).contains(s.value)
        }
    }

    // Preserve normal spaces in names. Only explicit tabs, long runs of
    // spaces or unusually wide whitespace can split a single OCR box.
    fileprivate var fields: [TextLine] {
        guard text.contains(where: { $0.isWhitespace }) else { return [self] }
        let chars = Array(text)
        guard stops.count == chars.count + 1 else { return [self] }
        var start = 0, i = 0, parts = [TextLine]()
        func append(_ end: Int) {
            guard start < end else { return }
            let part = CGRect(x: stops[start], y: rect.minY, width: stops[end]-stops[start], height: rect.height)
            let string = String(chars[start..<end])
            parts.append(TextLine(text: string, rect: part, boxes: Array(repeating: nil, count: string.count)))
        }
        while i < chars.count {
            guard chars[i].isWhitespace else { i += 1; continue }
            let left = i
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            if chars[left] == "\t" || i-left >= 2 || stops[i]-stops[left] >= rect.height * 1.25 {
                append(left)
                start = i
            }
        }
        append(chars.count)
        return parts
    }
}

struct TableCell: Equatable {
    var row: Int
    var column: Int

    var address: String {
        var n = column + 1, letters = ""
        while n > 0 {
            n -= 1
            letters = String(UnicodeScalar(65 + n % 26)!) + letters
            n /= 26
        }
        return letters + String(row + 1)
    }
}

struct CellRange: Equatable {
    let rows: ClosedRange<Int>
    let columns: ClosedRange<Int>

    init(_ a: TableCell, _ b: TableCell) {
        rows = min(a.row,b.row)...max(a.row,b.row)
        columns = min(a.column,b.column)...max(a.column,b.column)
    }
    var first: TableCell { TableCell(row: rows.lowerBound, column: columns.lowerBound) }
    var last: TableCell { TableCell(row: rows.upperBound, column: columns.upperBound) }
    var count: Int { rows.count * columns.count }

    func intersects(_ other: CellRange) -> Bool {
        rows.overlaps(other.rows) && columns.overlaps(other.columns)
    }

    func union(_ other: CellRange) -> CellRange {
        CellRange(.init(row: min(first.row, other.first.row), column: min(first.column, other.first.column)),
                  .init(row: max(last.row, other.last.row), column: max(last.column, other.last.column)))
    }
}

// Coordinates stay in the unscaled image, with rows ordered from top to bottom.
struct TextTable {
    private(set) var x: [CGFloat]
    private(set) var y: [CGFloat]
    private(set) var cells: [[String]]
    private var fragments: [TextLine]
    private(set) var merged = [CellRange]()
    var rows: Int { y.count - 1 }
    var columns: Int { x.count - 1 }
    var all: CellRange { CellRange(.init(row: 0, column: 0), .init(row: rows-1, column: columns-1)) }
    var bounds: CGRect { rect(all) }
    var tsv: String { TableOutput.tsv.render(cells) }

    func rect(_ range: CellRange) -> CGRect {
        let left = x[range.columns.lowerBound], bottom = y[range.rows.upperBound+1]
        return CGRect(x: left, y: bottom, width: x[range.columns.upperBound+1]-left,
                      height: y[range.rows.lowerBound]-bottom)
    }

    func cell(at point: CGPoint) -> TableCell {
        TableCell(row: y.dropFirst().firstIndex { $0 <= point.y }.map { $0-1 } ?? rows-1,
                  column: x.dropFirst().firstIndex { $0 >= point.x }.map { $0-1 } ?? columns-1)
    }

    func values(_ range: CellRange) -> [[String]] {
        cells[range.rows].map { Array($0[range.columns]) }
    }

    // A span always exports its value once, at the upper left. Keep the
    // individual source runs so splitting an untouched header is lossless.
    func expanded(_ range: CellRange) -> CellRange {
        var selection = range
        while true {
            let old = selection
            for span in merged where span.intersects(selection) { selection = selection.union(span) }
            if old == selection { return selection }
        }
    }

    mutating func merge(_ range: CellRange) {
        guard range.count > 1 else { return }
        let span = expanded(range)
        merged.removeAll { $0.intersects(span) }
        merged.append(span)
        rebuild()
    }

    mutating func unmerge(_ range: CellRange) {
        merged.removeAll { $0.intersects(range) }
        rebuild()
    }

    init?(_ layout: TextLayout) {
        guard let first = Self.detect(layout).first else { return nil }
        self = first
    }

    private static func lines(_ fragments: [TextLine]) -> [[TextLine]] {
        let lines = fragments.flatMap(\.fields).sorted { $0.rect.midY > $1.rect.midY }
        var rows = [[TextLine]]()
        for line in lines {
            if let first = rows.last?.first,
               abs(first.rect.midY - line.rect.midY) < min(first.rect.height, line.rect.height) * 0.45 {
                rows[rows.count-1].append(line)
            } else { rows.append([line]) }
        }
        return rows.map { row in
            var cells = [TextLine]()
            for field in row.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                if let left = cells.last, field.rect.minX-left.rect.maxX < min(field.rect.height,left.rect.height)*0.55,
                   let joined = left.joining(field) { cells[cells.count-1] = joined }
                else { cells.append(field) }
            }
            return cells
        }
    }

    private static func match(_ row: [TextLine], to reference: [TextLine]) -> [Int]? {
        guard row.count <= reference.count else { return nil }
        var next = 0, indices = [Int]()
        for field in row {
            let box = field.rect
            var candidate: Int?, distance = CGFloat.infinity
            for j in next..<reference.count {
                let r = reference[j].rect
                let d = min(abs(box.minX-r.minX), abs(box.midX-r.midX), abs(box.maxX-r.maxX))
                if d < distance && d < max(r.height,box.height)*0.95 {
                    distance = d
                    candidate = j
                }
            }
            guard let j = candidate else { return nil }
            indices.append(j)
            next = j + 1
        }
        return indices
    }

    // Try each unclaimed row as an alignment reference. A gap, a heading or
    // incompatible columns separates tables. Keep the largest first for ⇧⌘C.
    static func detectPage(_ layout: TextLayout) async -> [TextTable] {
        detect(layout)
    }

    static func detect(_ layout: TextLayout) -> [TextTable] {
        guard layout.fragments.count >= 4 else { return [] }
        let lines = lines(layout.fragments)
        var used = Set<Int>(), results = [(Int, TextTable)]()
        let seeds = lines.indices.filter { (2...48).contains(lines[$0].count) }
            .sorted { lines[$0].count > lines[$1].count }
        var rejected = Set<Int>()
        for seed in seeds where !used.contains(seed) && !rejected.contains(seed) {
            if Task.isCancelled { return [] }
            let reference = lines[seed]
            func match(_ i: Int) -> [Int]? {
                used.contains(i) ? nil : Self.match(lines[i], to: reference)
            }
            var top = seed, bottom = seed
            func connected(_ i: Int, _ j: Int) -> Bool {
                abs(lines[i][0].rect.midY - lines[j][0].rect.midY) <= reference[0].rect.height * 4 && match(j) != nil
            }
            while top > 0 && connected(top, top-1) { top -= 1 }
            while bottom+1 < lines.count && connected(bottom, bottom+1) { bottom += 1 }
            while top < seed && lines[top].count < 2 { top += 1 }
            while bottom > seed && lines[bottom].count < 2 { bottom -= 1 }
            guard bottom > top else { continue }
            let range = top...bottom
            var hits = [Int](repeating: 0, count: reference.count)
            var boxes = [CGRect](repeating: .null, count: reference.count)
            for i in range {
                for (field, j) in zip(lines[i], match(i) ?? []) {
                    hits[j] += 1
                    boxes[j] = boxes[j].union(field.rect)
                }
            }
            guard hits.allSatisfy({ $0 >= 2 }),
                  let table = TextTable(lines: Array(lines[range]), columns: boxes) else {
                // Avoid quadratic rescans of long, identical invalid grids.
                rejected.formUnion(range.filter { lines[$0].count == reference.count })
                continue
            }
            used.formUnion(range)
            results.append((hits.reduce(0,+),table))
        }
        return results.sorted { $0.0 > $1.0 }.map(\.1)
    }

    // Manual extraction accepts a single row or column and partially clipped
    // OCR boxes. Users can split a merged OCR run by adding a divider.
    init?(layout: TextLayout, area: CGRect) {
        let clipped = layout.fragments.compactMap { $0.slice(in: area) }
        let lines = Self.lines(clipped)
        guard let seed = lines.max(by: { $0.count < $1.count }) else { return nil }
        // A short header can leave a wide gap that is occupied by a longer
        // value below it. Place dividers in whitespace shared by aligned rows.
        var columns = seed.map(\.rect)
        for row in lines {
            guard let indices = Self.match(row, to: seed) else { continue }
            for (field, j) in zip(row, indices) {
                columns[j] = columns[j].union(field.rect)
            }
        }
        for j in columns.indices.dropFirst() where columns[j-1].maxX >= columns[j].minX {
            columns = seed.map(\.rect)
            break
        }
        self.init(lines: lines, columns: columns, area: area)
    }

    private init?(lines: [[TextLine]], columns: [CGRect], area: CGRect? = nil) {
        let bands = lines.map { $0.reduce(CGRect.null) { $0.union($1.rect) } }
        let box = area ?? bands.reduce(CGRect.null) { $0.union($1) }
        guard !box.isEmpty, columns.count <= 256, lines.count * columns.count <= 100_000 else { return nil }
        x = [box.minX]
        for (a,b) in zip(columns, columns.dropFirst()) {
            let split = (a.maxX + b.minX) / 2
            guard split > x.last!, split < box.maxX else { return nil }
            x.append(split)
        }
        x.append(box.maxX)
        y = [box.maxY]
        for (a,b) in zip(bands, bands.dropFirst()) {
            let split = (a.minY + b.maxY) / 2
            guard split < y.last!, split > box.minY else { return nil }
            y.append(split)
        }
        y.append(box.minY)
        fragments = lines.flatMap { $0 }
        cells = []
        rebuild()
    }

    private mutating func rebuild() {
        cells = Array(repeating: Array(repeating: "", count: columns), count: rows)
        var i = 0
        for line in fragments {
            while i > 0 && line.rect.midY >= y[i] { i -= 1 }
            while i+1 < rows && line.rect.midY < y[i+1] { i += 1 }
            for j in 0..<columns where line.rect.maxX > x[j] && line.rect.minX < x[j+1] {
                let box = rect(CellRange(.init(row:i,column:j), .init(row:i,column:j)))
                guard let part = line.slice(in: box) else { continue }
                let text = part.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                if !cells[i][j].isEmpty && !text.isEmpty { cells[i][j] += " " }
                cells[i][j] += text
            }
        }
        for span in merged {
            let combined = values(span).joined().filter { !$0.isEmpty }.joined(separator: " ")
            for row in span.rows {
                for column in span.columns { cells[row][column] = "" }
            }
            cells[span.first.row][span.first.column] = combined
        }
    }

    mutating func correct(_ cell: TableCell, to text: String) {
        let span = expanded(CellRange(cell,cell))
        let box = rect(span)
        // Keep both sides of a manually split OCR fragment intact.
        fragments = fragments.flatMap { line -> [TextLine] in
            guard line.slice(in: box) != nil else { return [line] }
            return [line.slice(in: CGRect(x: bounds.minX,y: box.minY,width: box.minX-bounds.minX,height:box.height)),
                    line.slice(in: CGRect(x: box.maxX,y: box.minY,width: bounds.maxX-box.maxX,height:box.height))].compactMap { $0 }
        }
        let clean = text.components(separatedBy: .newlines.union(.init(charactersIn: "\t"))).joined(separator: " ")
        if !clean.isEmpty {
            let first = rect(CellRange(span.first,span.first))
            fragments.append(TextLine(text: clean, rect: first.insetBy(dx: first.width*0.1, dy: first.height*0.1),
                                      boxes: Array(repeating: nil, count: clean.count)))
            fragments.sort { $0.rect.midY == $1.rect.midY ? $0.rect.minX < $1.rect.minX : $0.rect.midY > $1.rect.midY }
        }
        cells[span.first.row][span.first.column] = clean
    }

    enum Axis { case column, row }
    @discardableResult
    mutating func divide(_ axis: Axis, at index: Int, position: CGFloat?, insert: Bool = false) -> Bool {
        guard merged.isEmpty else { return false }
        var edges = axis == .column ? x : y
        guard index > 0, index < edges.count, insert || index < edges.count-1 else { return false }
        if insert {
            guard let position, (rows + 1) * (columns + 1) <= 100_000 else { return false }
            edges.insert(position, at: index)
        } else if let position { edges[index] = position }
        else { edges.remove(at: index) }
        if let position {
            let sign: CGFloat = axis == .column ? 1 : -1
            guard (position-edges[index-1])*sign > 0.5, (edges[index+1]-position)*sign > 0.5 else { return false }
        }
        if axis == .column { x = edges } else { y = edges }
        rebuild()
        return true
    }
}

private extension TextLine {
    func slice(in area: CGRect) -> TextLine? {
        guard !area.isEmpty, rect.midY >= area.minY, rect.midY < area.maxY,
              rect.maxX > area.minX, rect.minX < area.maxX else { return nil }
        if rect.minX >= area.minX && rect.maxX <= area.maxX { return self }
        var lo = 0
        while lo+1 < stops.count && (stops[lo]+stops[lo+1])/2 < area.minX { lo += 1 }
        var hi = lo
        while hi+1 < stops.count && (stops[hi]+stops[hi+1])/2 < area.maxX { hi += 1 }
        guard hi > lo else { return nil }
        let box = CGRect(x: stops[lo], y: rect.minY, width: stops[hi]-stops[lo], height: rect.height)
        return TextLine(text: String(text.dropFirst(lo).prefix(hi-lo)), rect: box, boxes: Array(repeating:nil,count:hi-lo))
    }
}
