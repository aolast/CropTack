import AppKit

extension Mark {
    var hasEndpoints: Bool { tool == .line || tool == .arrow }

    var arrowWings: [CGPoint] {
        let a = points[0], b = points.last!
        let angle = atan2(b.y - a.y, b.x - a.x)
        let length = min(width * 5, hypot(b.y - a.y, b.x - a.x) * 0.55)
        return [-0.5, 0.5].map { offset in
            CGPoint(x: b.x - length * cos(angle + offset), y: b.y - length * sin(angle + offset))
        }
    }

    // Avoid selecting the empty corners of a diagonal line or a curved path.
    func hits(_ p: CGPoint, tolerance: CGFloat, interior: Bool) -> Bool {
        let r = rect
        let d = tolerance + (tool == .shape && shape.filled ? 0 : width / 2)
        guard r.insetBy(dx: -d, dy: -d).contains(p) || tool == .arrow else { return false }
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(1, max(0, ((p.x - a.x)*dx + (p.y - a.y)*dy) / length))
            let x = a.x + t*dx - p.x, y = a.y + t*dy - p.y
            return x*x + y*y <= d*d
        }
        func ellipse(_ box: CGRect) -> Bool {
            guard box.width > 0, box.height > 0 else { return false }
            let x = (p.x - box.midX) / box.width, y = (p.y - box.midY) / box.height
            return x*x + y*y <= 0.25
        }
        switch tool {
        case .arrow, .line:
            if near(points[0], points.last!) { return true }
            return tool == .arrow && r.insetBy(dx: -width*5-d, dy: -width*5-d).contains(p)
                && arrowWings.contains { near(points.last!, $0) }
        case .pen:
            for i in points.indices.dropFirst() where near(points[i-1], points[i]) { return true }
            return false
        case .shape:
            let solid = interior || shape.filled || r.width <= 2*d || r.height <= 2*d
            switch shape.kind {
            case .rectangle: return solid || !r.insetBy(dx: d, dy: d).contains(p)
            case .ellipse: return ellipse(r.insetBy(dx: -d, dy: -d)) && (solid || !ellipse(r.insetBy(dx: d, dy: d)))
            }
        case .number: return ellipse(r.insetBy(dx: -tolerance, dy: -tolerance))
        default: return r.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }
}

enum MarkGrip: Equatable {
    case move
    case edge(Int, Int)
    case endpoint(Int)

    @MainActor func cursor(dragging: Bool) -> NSCursor {
        switch self {
        case .move: return dragging ? .closedHand : .openHand
        case .edge(let x, let y): return handleCursor((x, y), dragging: dragging)
        case .endpoint: return .crosshair
        }
    }
}

struct MarkControls {
    let box: CGRect
    let endpoints: [CGPoint]?
    let unit: CGFloat
    let outline: CGRect

    init(box: CGRect, mark: Mark?, unit: CGFloat) {
        self.box = box
        self.unit = unit
        endpoints = mark?.hasEndpoints == true ? mark?.points : nil
        outline = box.insetBy(dx: -4*unit, dy: -4*unit)
    }

    private static let sides = [(-1,1), (1,1), (1,-1), (-1,-1), (0,1), (1,0), (0,-1), (-1,0)]
    func handles(_ visit: (CGPoint, MarkGrip) -> Void) {
        if let endpoints {
            for (i, p) in endpoints.enumerated() { visit(p, .endpoint(i)) }
            return
        }
        for (x, y) in Self.sides {
            if (x == 0 && outline.width < 18*unit) || (y == 0 && outline.height < 18*unit) { continue }
            let p = CGPoint(x: outline.midX + CGFloat(x)*outline.width/2, y: outline.midY + CGFloat(y)*outline.height/2)
            visit(p, .edge(x, y))
        }
    }

    func grip(at p: CGPoint) -> MarkGrip? {
        let radius = 5*unit
        var best: MarkGrip?
        var distance = CGFloat.infinity
        handles { c, grip in
            let dx = abs(c.x - p.x), dy = abs(c.y - p.y)
            if max(dx, dy) <= radius && dx*dx + dy*dy < distance {
                distance = dx*dx + dy*dy
                best = grip
            }
        }
        if let best { return best }
        if endpoints == nil, outline.insetBy(dx: -radius, dy: -radius).contains(p),
           !outline.insetBy(dx: radius, dy: radius).contains(p) { return .move }
        return nil
    }

    @MainActor func draw(in g: CGContext, crop: CGRect) {
        g.saveGState()
        defer { g.restoreGState() }
        g.clip(to: crop)
        g.setLineWidth(unit)
        g.setStrokeColor(NSColor.controlAccentColor.cgColor)
        g.setFillColor(NSColor.white.cgColor)
        if endpoints == nil { g.stroke(outline) }
        handles { c, _ in
            let r = CGRect(x: c.x - 3*unit, y: c.y - 3*unit, width: 6*unit, height: 6*unit)
            g.fillEllipse(in: r)
            g.strokeEllipse(in: r)
        }
    }
}

// Derive every preview from the original press. This keeps the opposite edge
// fixed and avoids accumulating rounding errors over a long drag.
struct MarkDrag {
    let box: CGRect
    let start: CGPoint
    let grip: MarkGrip

    var fixesHeight: Bool {
        if case .edge(_, let y) = grip { return y != 0 }
        return false
    }

    func rect(to p: CGPoint, minimum: CGFloat) -> CGRect {
        let dx = p.x - start.x, dy = p.y - start.y
        guard case .edge(let x, let y) = grip else { return box.offsetBy(dx: dx, dy: dy) }
        let w = max(min(box.width, minimum), box.width + CGFloat(x)*dx)
        let h = max(min(box.height, minimum), box.height + CGFloat(y)*dy)
        return CGRect(x: x < 0 ? box.maxX - w : box.minX,
                      y: y < 0 ? box.maxY - h : box.minY, width: w, height: h)
    }

    func transform(_ source: Mark, to p: CGPoint, unit: CGFloat, snap: Bool) -> Mark {
        let dx = p.x-start.x, dy = p.y-start.y
        var mark = source
        switch grip {
        case .move: return source.moved(dx: dx, dy: dy)
        case .endpoint(let i):
            let other = source.points[1-i]
            var q = CGPoint(x: source.points[i].x+dx, y: source.points[i].y+dy)
            if snap { q = Self.snapped(q, from: other) }
            if hypot(q.x-other.x, q.y-other.y) > 1 { mark.points[i] = q }
        case .edge(let x, let y):
            if source.tool == .number {
                let delta = (CGFloat(x)*dx + CGFloat(y)*dy) / CGFloat(abs(x)+abs(y))
                mark.width = max(1, source.width + delta/5)
                return mark
            }
            let target = rect(to: p, minimum: 4*unit)
            if source.tool == .pen {
                mark.points = source.points.map {
                    CGPoint(x: box.width == 0 ? box.minX : target.minX + ($0.x-box.minX)*target.width/box.width,
                            y: box.height == 0 ? box.minY : target.minY + ($0.y-box.minY)*target.height/box.height)
                }
            } else {
                mark.points = [target.origin, CGPoint(x: target.maxX, y: target.maxY)]
            }
        }
        return mark
    }

    static func snapped(_ p: CGPoint, from start: CGPoint) -> CGPoint {
        let dx = p.x-start.x, dy = p.y-start.y
        if abs(dx) < abs(dy)*0.414 { return CGPoint(x: start.x, y: p.y) }
        if abs(dy) < abs(dx)*0.414 { return CGPoint(x: p.x, y: start.y) }
        let d = min(abs(dx),abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -d : d), y: start.y + (dy < 0 ? -d : d))
    }
}
