import AppKit

extension Tool {
    var isLine: Bool { self == .line || self == .arrow }
    static var preferredLine: Tool {
        get { UserDefaults.standard.bool(forKey: "preferLine") ? .line : .arrow }
        set { UserDefaults.standard.set(newValue == .line, forKey: "preferLine") }
    }
}

struct LineStyle: Codable, Equatable {
    enum Route: String, Codable, CaseIterable {
        case straight, polyline, curve
        var title: String {
            switch self {
            case .straight: L10n.straightLine
            case .polyline: L10n.polyline
            case .curve: L10n.curve
            }
        }
    }
    enum Pattern: String, Codable, CaseIterable {
        case solid, dashed, dotted
        var title: String {
            switch self {
            case .solid: L10n.solidLine
            case .dashed: L10n.dashedLine
            case .dotted: L10n.dottedLine
            }
        }
    }
    enum Tip: String, Codable, CaseIterable {
        case none, open, filled, outline, dot, ring, bar
        var title: String {
            switch self {
            case .none: L10n.noTip
            case .open: L10n.openArrow
            case .filled: L10n.filledArrow
            case .outline: L10n.outlineArrow
            case .dot: L10n.filledDot
            case .ring: L10n.outlineDot
            case .bar: L10n.barTip
            }
        }
    }
    var route = Route.straight
    var pattern = Pattern.solid
    var start = Tip.none
    var end = Tip.none

    static func standard(for tool: Tool) -> Self { Self(end: tool == .arrow ? .open : .none) }

    private static func key(_ tool: Tool) -> String { tool == .arrow ? "arrowStyle" : "lineStyle" }

    static func preferred(for tool: Tool) -> Self {
        if let data = UserDefaults.standard.data(forKey: key(tool)),
           let style = try? JSONDecoder().decode(Self.self, from: data) { return style }
        return standard(for: tool)
    }

    func remember(for tool: Tool) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key(tool)) }
    }

    // A quadratic curve has one draggable handle. Keep it inside the image,
    // bending toward the side with more room near a crop edge.
    func vertices(from a: CGPoint, to b: CGPoint, in crop: CGRect) -> [CGPoint] {
        guard route != .straight else { return [a, b] }
        let middle = CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
        if route == .polyline { return [a, middle, b] }
        let dx = (a.y-b.y)*0.32, dy = (b.x-a.x)*0.32
        for sign: CGFloat in [1, -1] {
            let control = CGPoint(x: middle.x + sign*dx, y: middle.y + sign*dy)
            if crop.contains(control) { return [a, control, b] }
        }
        return [a, middle, b]
    }
}

// Both hit testing and drawing use the same shaft and terminal geometry.
// The first and last adjacent vertices give the tangents of a quadratic.
struct LineGeometry {
    private struct TipPath {
        let path: CGPath
        let filled: Bool
        let cutout: CGPath?
        let closed: Bool

        func draw(in g: CGContext) {
            g.addPath(path)
            g.drawPath(using: filled ? .fill : .stroke)
        }
    }
    private let shaft: CGPath
    private let tips: [TipPath]
    private let pattern: LineStyle.Pattern
    private let width: CGFloat

    init(_ style: LineStyle, points: [CGPoint], width: CGFloat) {
        self.width = width
        pattern = style.pattern
        let path = CGMutablePath()
        if style.route == .curve && points.count == 3 {
            path.move(to: points[0])
            path.addQuadCurve(to: points[2], control: points[1])
        } else {
            path.addLines(between: points)
        }
        shaft = path
        guard points.count > 1 else { tips = []; return }
        let last = points.count-1
        let limit: CGFloat = last == 1 && style.start != .none && style.end != .none ? 0.44 : 0.55
        func tip(_ kind: LineStyle.Tip, _ point: CGPoint, _ neighbor: CGPoint) -> TipPath? {
            guard kind != .none else { return nil }
            let dx = neighbor.x-point.x, dy = neighbor.y-point.y
            let distance = hypot(dx, dy)
            guard distance > 0 else { return nil }
            let length = min(width*5, distance*limit)
            let ux = dx/distance, uy = dy/distance
            func local(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: point.x + length*(ux*x-uy*y), y: point.y + length*(uy*x+ux*y))
            }
            let tip = CGMutablePath()
            switch kind {
            case .none: return nil
            case .open, .filled, .outline:
                tip.addLines(between: [local(0.88, 0.48), point, local(0.88, -0.48)])
                if kind != .open { tip.closeSubpath() }
            case .dot, .ring:
                let r = length*0.37
                tip.addEllipse(in: CGRect(x: point.x-r, y: point.y-r, width: r*2, height: r*2))
            case .bar:
                tip.addLines(between: [local(0, -0.5), local(0, 0.5)])
            }
            let cutout: CGPath?
            switch kind {
            case .outline, .ring: cutout = tip
            case .filled:
                // Hide the round line cap at the apex, but overlap the base to avoid a seam.
                let radius = min(length*0.6, width*1.6)
                let bounds = CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius)
                cutout = CGPath(ellipseIn: bounds, transform: nil)
            default: cutout = nil
            }
            return TipPath(path: tip, filled: kind == .filled || kind == .dot,
                           cutout: cutout, closed: kind != .bar && kind != .open)
        }
        tips = [tip(style.start, points[0], points[1]), tip(style.end, points[last], points[last-1])].compactMap { $0 }
    }

    func draw(in g: CGContext) {
        g.saveGState()
        g.setLineWidth(width)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        g.saveGState()
        // Punch the shaft out of hollow markers without painting over the image.
        for tip in tips {
            guard let cutout = tip.cutout else { continue }
            g.addRect(g.boundingBoxOfClipPath.insetBy(dx: -width, dy: -width))
            g.addPath(cutout)
            g.clip(using: .evenOdd)
        }
        switch pattern {
        case .solid: break
        case .dashed: g.setLineDash(phase: 0, lengths: [4*width, 2.6*width])
        case .dotted: g.setLineDash(phase: 0, lengths: [0, 2.5*width])
        }
        g.addPath(shaft)
        g.strokePath()
        g.restoreGState()
        for tip in tips { tip.draw(in: g) }
        g.restoreGState()
    }

    // Center just the marker, without the shaft. A dash represents no marker.
    func drawTipSample(in g: CGContext, center: CGPoint) {
        g.saveGState()
        defer { g.restoreGState() }
        g.setLineWidth(width)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        if let tip = tips.first {
            let box = tip.path.boundingBoxOfPath
            g.translateBy(x: center.x - box.midX, y: center.y - box.midY)
            tip.draw(in: g)
        } else {
            g.move(to: CGPoint(x: center.x - 5, y: center.y))
            g.addLine(to: CGPoint(x: center.x + 5, y: center.y))
            g.strokePath()
        }
    }

    func hits(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        func near(_ path: CGPath) -> Bool {
            path.copy(strokingWithWidth: width+2*tolerance, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p)
        }
        return near(shaft) || tips.contains { near($0.path) || ($0.closed && $0.path.contains(p)) }
    }
}
