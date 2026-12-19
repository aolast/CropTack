import AppKit

@MainActor
enum OptionSymbols {
    private static func template(_ draw: @escaping (CGContext) -> Void) -> NSImage {
        let image = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { _ in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.setFillColor(NSColor.black.cgColor)
            g.setStrokeColor(NSColor.black.cgColor)
            g.setLineJoin(.round)
            g.setLineCap(.round)
            g.setLineWidth(1.6)
            draw(g)
            return true
        }
        return FloatingSymbol.centered(image)
    }

    static let blur = template { g in
        let colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: nil) else { return }
        let center = CGPoint(x: 10, y: 10)
        g.drawRadialGradient(gradient, startCenter: center, startRadius: 1.8, endCenter: center,
                             endRadius: 9.5, options: .drawsBeforeStartLocation)
    }

    static func effect(_ tool: Tool) -> NSImage? {
        tool == .blur ? blur : FloatingSymbol.image(tool.icon)
    }

    static let plainNumber = template { g in
        g.setLineWidth(1.8)
        g.addLines(between: [CGPoint(x: 8, y: 13), CGPoint(x: 11, y: 15), CGPoint(x: 11, y: 5)])
        g.strokePath()
    }

    static let diameter = template { g in
        g.setLineWidth(1.5)
        g.strokeEllipse(in: CGRect(x: 3.5, y: 3.5, width: 13, height: 13))
        g.addLines(between: [CGPoint(x: 5.5, y: 5.5), CGPoint(x: 14.5, y: 14.5)])
        g.strokePath()
    }

    private static let paints: [[NSImage]] = ShapeStyle.Kind.allCases.map { kind in
        [false, true].map { filled in
            template { g in
                let r = CGRect(x: 2.5, y: 4.5, width: 15, height: 11)
                switch kind {
                case .rectangle: g.addRect(r)
                case .ellipse: g.addEllipse(in: r)
                case .polygon:
                    g.addLines(between: [CGPoint(x: 10, y: 18), CGPoint(x: 18, y: 12),
                                         CGPoint(x: 15, y: 3), CGPoint(x: 5, y: 3), CGPoint(x: 2, y: 12)])
                case .freeform:
                    g.move(to: CGPoint(x: 3, y: 9))
                    g.addCurve(to: CGPoint(x: 11, y: 16), control1: CGPoint(x: 1, y: 17), control2: CGPoint(x: 6, y: 13))
                    g.addCurve(to: CGPoint(x: 17, y: 7), control1: CGPoint(x: 17, y: 20), control2: CGPoint(x: 19, y: 11))
                    g.addCurve(to: CGPoint(x: 3, y: 9), control1: CGPoint(x: 14, y: 1), control2: CGPoint(x: 6, y: 2))
                }
                g.closePath()
                g.drawPath(using: filled ? .fillStroke : .stroke)
            }
        }
    }

    static func paint(_ kind: ShapeStyle.Kind, filled: Bool) -> NSImage {
        paints[kind.rawValue][filled ? 1 : 0]
    }
}
