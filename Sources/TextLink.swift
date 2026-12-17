import Foundation

extension URL {
    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return host?.isEmpty == false && user == nil && password == nil
    }
}

struct TextLink: Sendable {
    let url: URL
    let rect: CGRect

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func editedURL(_ value: String) -> URL? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0 == "\\" }),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let url: URL
        if text.contains("://") {
            guard let explicit = URL(string: text) else { return nil }
            url = explicit
        } else {
            // Allow bare domains only when the entire input is a single web link.
            let range = NSRange(text.startIndex..., in: text)
            guard let match = detector?.firstMatch(in: text, range: range), match.range == range,
                  let detected = match.url else { return nil }
            url = detected
        }
        guard url.isWebLink, let host = url.host, !host.hasPrefix("."), !host.contains(".."),
              (url.port ?? 0) <= 65535 else { return nil }
        return url
    }

    static func detect(in line: TextLine) -> [TextLink] {
        let text = line.text
        guard text.contains(".") || text.contains(":"), let detector else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap { match in
            guard let url = match.url, url.isWebLink, let span = Range(match.range, in: text) else { return nil }
            // Foundation reports UTF-16 ranges. OCR stops count Swift Characters.
            let start = text.distance(from: text.startIndex, to: span.lowerBound)
            let end = start + text[span].count
            guard end < line.stops.count, line.stops[end] > line.stops[start] else { return nil }
            let band = line.hitArea
            let rect = CGRect(x: line.stops[start], y: band.minY,
                              width: line.stops[end] - line.stops[start], height: band.height)
            return TextLink(url: url, rect: rect)
        }
    }
}
