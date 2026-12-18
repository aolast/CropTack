import Foundation

enum TableOutput: CaseIterable {
    case tsv, csv, markdown, plain, json

    var title: String {
        switch self {
        case .tsv: L10n.gridTSV
        case .csv: L10n.gridCSV
        case .markdown: L10n.gridMD
        case .plain: L10n.gridPlain
        case .json: L10n.gridJSON
        }
    }

    func render(_ cells: [[String]]) -> String {
        guard let header = cells.first else { return "" }
        switch self {
        case .tsv, .plain:
            return cells.map { $0.joined(separator: self == .tsv ? "\t" : " ") }.joined(separator: "\n")
        case .csv:
            return cells.map { row in
                row.map { field in
                    guard field.rangeOfCharacter(from: .init(charactersIn: ",\"\n\r")) != nil else { return field }
                    return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }.joined(separator: ",")
            }.joined(separator: "\r\n")
        case .markdown:
            var rows = cells.map { row in
                row.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|") }
            }
            rows.insert(Array(repeating: "---", count: header.count), at: 1)
            return rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
        case .json:
            var used = Set<String>()
            let keys = header.enumerated().map { i, name in
                let base = name.isEmpty ? TableCell(row: 0,column: i).address.dropLast().description : name
                var key = base, n = 1
                while !used.insert(key).inserted { n += 1; key = base + "_\(n)" }
                return key
            }
            let records = cells.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(keys,$0)) }
            guard let data = try? JSONSerialization.data(withJSONObject: records, options: [.sortedKeys,.prettyPrinted]) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
    }
}

enum ReadingFormat: CaseIterable {
    case original, single, paragraph, spaces, indent

    var title: String {
        switch self {
        case .original: L10n.keepBreaks
        case .single: L10n.oneLine
        case .paragraph: L10n.joinParagraphs
        case .spaces: L10n.cleanSpaces
        case .indent: L10n.codeIndent
        }
    }

    func render(_ text: String, boxes: [CGRect] = []) -> String {
        let lines = text.components(separatedBy: "\n")
        switch self {
        case .original: return text
        case .spaces: return lines.map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }.joined(separator: "\n")
        case .indent:
            guard boxes.count == lines.count, let left = boxes.map(\.minX).min() else { return text }
            return zip(lines,boxes).map { line, box in
                let space = box.width / CGFloat(max(1,line.count))
                return String(repeating: " ", count: min(128,Int(((box.minX-left)/max(1,space)).rounded()))) + line
            }.joined(separator: "\n")
        case .single, .paragraph:
            var result = ""
            for (i,line) in lines.enumerated() {
                let part = line.trimmingCharacters(in: .whitespaces)
                if i > 0, self == .paragraph, part.isEmpty || lines[i-1].isEmpty ||
                    (boxes.count == lines.count && boxes[i-1].minY - boxes[i].maxY > boxes[i].height * 0.8) {
                    result += "\n"
                } else if let a = result.last, let b = part.first, a.isASCII && b.isASCII && !a.isWhitespace {
                    result += " "
                }
                result += part
            }
            return result
        }
    }
}
