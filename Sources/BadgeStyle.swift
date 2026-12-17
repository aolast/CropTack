import AppKit

/// Keep the numeric index in Mark.text so changing the alphabet never renumbers other layers.
struct BadgeStyle: Equatable {
    enum Shape: Int, CaseIterable {
        case disk, ring, square, outline, plain

        var title: String {
            switch self {
            case .disk: L10n.badgeDisk
            case .ring: L10n.badgeRing
            case .square: L10n.badgeSquare
            case .outline: L10n.badgeOutline
            case .plain: L10n.badgePlain
            }
        }
        var filled: Bool { self == .disk || self == .square }
        var circular: Bool { self == .disk || self == .ring }
        @MainActor var icon: NSImage? {
            switch self {
            case .disk: FloatingSymbol.image("1.circle.fill")
            case .ring: FloatingSymbol.image("1.circle")
            case .square: FloatingSymbol.image("1.square.fill")
            case .outline: FloatingSymbol.image("1.square")
            case .plain: OptionSymbols.plainNumber
            }
        }
    }

    enum Format: Int, CaseIterable {
        case decimal, uppercase, lowercase

        var title: String {
            switch self {
            case .decimal: L10n.badgeDigits
            case .uppercase: L10n.badgeUppercase
            case .lowercase: L10n.badgeLowercase
            }
        }
        func label(_ index: String) -> String {
            guard self != .decimal, var n = Int(index), n > 0 else { return index }
            var result = ""
            let first = self == .uppercase ? 65 : 97
            while n > 0 {
                n -= 1
                result.insert(Character(UnicodeScalar(first + n % 26)!), at: result.startIndex)
                n /= 26
            }
            return result
        }
    }

    var shape: Shape = .disk
    var format: Format = .decimal

    @MainActor func draw(_ index: String, color: NSColor, in rect: CGRect, context g: CGContext) {
        let diameter = rect.width
        let contrasting = AppColor.contrastingText(on: color)
        if shape != .plain {
            let box = shape.filled ? rect : rect.insetBy(dx: diameter * 0.045, dy: diameter * 0.045)
            let path = shape.circular ? CGPath(ellipseIn: box, transform: nil) :
                CGPath(roundedRect: box, cornerWidth: diameter * 0.2, cornerHeight: diameter * 0.2, transform: nil)
            if shape.filled {
                g.addPath(path)
                g.fillPath()
            } else {
                for (ink, width) in [(contrasting, 0.09), (color, 0.055)] {
                    g.addPath(path)
                    g.setStrokeColor(ink.cgColor)
                    g.setLineWidth(diameter * width)
                    g.strokePath()
                }
            }
        }
        // Fit visible glyphs at a reference size. Font line height includes unused descenders.
        let text = format.label(index)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 100, weight: .semibold),
            .foregroundColor: shape.filled ? contrasting : color
        ]
        if !shape.filled {
            attributes[.strokeColor] = contrasting
            attributes[.strokeWidth] = -3.0
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard ink.width > 0, ink.height > 0 else { return }
        let scale = min(diameter * 0.48 / ink.height, diameter * 0.74 / ink.width)
        g.saveGState()
        defer { g.restoreGState() }
        g.translateBy(x: rect.midX, y: rect.midY)
        g.scaleBy(x: scale, y: scale)
        g.textMatrix = .identity
        g.textPosition = CGPoint(x: -ink.midX, y: -ink.midY)
        CTLineDraw(line, g)
    }
}
