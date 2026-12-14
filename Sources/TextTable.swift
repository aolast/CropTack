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

struct TextTable {
    let cells: [[String]]
    var tsv: String { cells.map { $0.joined(separator: "\t") }.joined(separator: "\n") }

    // Evaluate only on a table command or menu open. Prefer the largest
    // contiguous grid with repeated left, right or center alignment.
    init?(_ layout: TextLayout) {
        let lines = layout.fragments.flatMap(\.fields).sorted { $0.rect.midY > $1.rect.midY }
        guard lines.count >= 4 else { return nil }
        var rows = [[TextLine]]()
        for line in lines {
            if let first = rows.last?.first,
               abs(first.rect.midY - line.rect.midY) < min(first.rect.height, line.rect.height) * 0.45 {
                rows[rows.count-1].append(line)
            } else { rows.append([line]) }
        }
        for i in rows.indices {
            rows[i].sort { $0.rect.minX < $1.rect.minX }
            var cells = [TextLine]()
            for field in rows[i] {
                if let left = cells.last, field.rect.minX-left.rect.maxX < min(field.rect.height,left.rect.height)*0.55,
                   let joined = left.joining(field) { cells[cells.count-1] = joined }
                else { cells.append(field) }
            }
            rows[i] = cells
        }
        var best = [[String]](), score = 0
        let seeds = rows.indices.filter { (2...48).contains(rows[$0].count) }
            .sorted { rows[$0].count > rows[$1].count }
        for seed in seeds.prefix(24) {
            let reference = rows[seed]
            func match(_ row: [TextLine]) -> [String]? {
                guard row.count <= reference.count else { return nil }
                var result = Array(repeating: "", count: reference.count)
                var next = 0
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
                    result[j] = field.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    next = j + 1
                }
                return result
            }
            let height = reference[0].rect.height
            var top = seed, bottom = seed
            func connected(_ i: Int, _ j: Int) -> Bool {
                abs(rows[i][0].rect.midY - rows[j][0].rect.midY) <= height * 4 && match(rows[j]) != nil
            }
            while top > 0 && connected(top, top-1) { top -= 1 }
            while bottom+1 < rows.count && connected(bottom, bottom+1) { bottom += 1 }
            while top < seed && rows[top].count < 2 { top += 1 }
            while bottom > seed && rows[bottom].count < 2 { bottom -= 1 }
            guard bottom > top else { continue }
            let grid = rows[top...bottom].compactMap(match)
            let hits = reference.indices.map { j in grid.reduce(0) { $0 + ($1[j].isEmpty ? 0 : 1) } }
            let value = hits.reduce(0,+)
            if hits.allSatisfy({ $0 >= 2 }), value > score { score = value; best = grid }
        }
        guard !best.isEmpty else { return nil }
        cells = best
    }
}
