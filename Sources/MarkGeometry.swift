import AppKit

extension Mark {
    var hasEndpoints: Bool { tool.isLine }
    var isPolygon: Bool { tool == .shape && shape.kind == .polygon }
    var usesContour: Bool { tool == .shape && shape.kind.usesContour }

    var paintBounds: CGRect {
        let pad = hasEndpoints ? width * 6 : (tool.isEffect ? 0 : width)
        return rect.insetBy(dx: -pad, dy: -pad)
    }

    var hasDrawableExtent: Bool {
        if brushSize != nil { return true }
        if usesContour { return Mark.spansArea(points) }
        let box = rect
        return (!tool.isEffect || !box.isEmpty) && max(box.width, box.height) > 1
    }

    // Cover both sets of arrowheads and controls when reversing or resizing.
    func redrawBounds(from old: Mark, unit: CGFloat, effects: [CGRect] = []) -> CGRect {
        let pad = max(10 * unit, max(old.width, width) * (hasEndpoints ? 6 : 1))
        var dirty = old.rect.union(rect).insetBy(dx: -pad, dy: -pad)
        // Core Image can round a cropped blur differently. Include each touched
        // filter in full, even if growing the rectangle reaches another one.
        var previous: CGRect
        repeat {
            previous = dirty
            for area in effects where dirty.intersects(area) { dirty = dirty.union(area) }
        } while dirty != previous
        return dirty
    }

    // Reject taps and straight drags without rejecting self-crossing contours.
    static func spansArea(_ points: [CGPoint]) -> Bool {
        guard points.count >= 3 else { return false }
        let a = points[0]
        guard let b = points.first(where: { hypot($0.x-a.x, $0.y-a.y) > 1 }) else { return false }
        let dx = b.x-a.x, dy = b.y-a.y, length = hypot(dx, dy)
        return points.contains { abs(dx*($0.y-a.y) - dy*($0.x-a.x)) > length }
    }

    // Drawing and hit testing share the same closed path. Midpoint quadratics
    // smooth hand motion without overshooting the recorded bounds.
    func contourPath() -> CGPath {
        let path = CGMutablePath()
        guard points.count >= 2 else { return path }
        if isPolygon || points.count == 2 {
            path.addLines(between: points)
        } else {
            path.move(to: points[0])
            for i in 1..<(points.count - 1) {
                let a = points[i], b = points[i+1]
                if corners.contains(i) { path.addLine(to: b); continue }
                path.addQuadCurve(to: CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2), control: a)
            }
            path.addLine(to: points.last!)
        }
        if points.count >= 3 { path.closeSubpath() }
        return path
    }

    // Sweep an axis-aligned square between samples. Each hull winds in the
    // same direction so reversals and overlaps never cut holes in the mask.
    func squareBrushPath(radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        func stamp(_ p: CGPoint) -> CGRect {
            CGRect(origin: p, size: .zero).insetBy(dx: -radius, dy: -radius)
        }
        if points.count == 1 { path.addRect(stamp(points[0])) }
        for i in points.indices.dropFirst() {
            var a = stamp(points[i-1]), b = stamp(points[i])
            if a.minX > b.minX { swap(&a, &b) }
            let rising = a.minY <= b.minY
            path.move(to: a.origin)
            path.addLine(to: rising ? CGPoint(x: a.maxX, y: a.minY) : b.origin)
            path.addLine(to: CGPoint(x: b.maxX, y: b.minY))
            path.addLine(to: CGPoint(x: b.maxX, y: b.maxY))
            path.addLine(to: rising ? CGPoint(x: b.minX, y: b.maxY) : CGPoint(x: a.maxX, y: a.maxY))
            path.addLine(to: CGPoint(x: a.minX, y: a.maxY))
            path.closeSubpath()
        }
        return path
    }

    // Avoid selecting the empty corners of a diagonal line or a curved path.
    func hits(_ p: CGPoint, tolerance: CGFloat, interior: Bool) -> Bool {
        let r = rect
        let d = tolerance + (tool == .shape && shape.filled ? 0 : (brushSize ?? width) / 2)
        let pad = hasEndpoints ? width*5+d : (brushSize == nil ? d : tolerance)
        guard r.insetBy(dx: -pad, dy: -pad).contains(p) else { return false }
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
        if brushSize != nil {
            if usesSquareTip { return squareBrushPath(radius: d).contains(p) }
            if points.count == 1 { return near(points[0], points[0]) }
            for i in points.indices.dropFirst() where near(points[i-1], points[i]) { return true }
            return false
        }
        switch tool {
        case .arrow, .line:
            if line.route != .curve {
                for i in points.indices.dropFirst() where near(points[i-1], points[i]) { return true }
                func atTip(_ point: CGPoint) -> Bool {
                    abs(p.x-point.x) <= pad && abs(p.y-point.y) <= pad
                }
                if !(line.start != .none && atTip(points[0]) || line.end != .none && atTip(points.last!)) { return false }
            }
            return LineGeometry(line, points: points, width: width).hits(p, tolerance: tolerance)
        case .shape:
            let solid = interior || shape.filled || r.width <= 2*d || r.height <= 2*d
            switch shape.kind {
            case .rectangle: return solid || !r.insetBy(dx: d, dy: d).contains(p)
            case .ellipse: return ellipse(r.insetBy(dx: -d, dy: -d)) && (solid || !ellipse(r.insetBy(dx: d, dy: d)))
            case .polygon, .freeform:
                let path = contourPath()
                if solid && path.contains(p, using: .evenOdd) { return true }
                return path.copy(strokingWithWidth: 2*d, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p)
            }
        case .number:
            let target = r.insetBy(dx: -tolerance, dy: -tolerance)
            return badge.shape.circular ? ellipse(target) : target.contains(p)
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
    let polygon: Bool
    let curve: Bool
    let unit: CGFloat
    let outline: CGRect

    init(box: CGRect, mark: Mark?, unit: CGFloat) {
        self.box = box
        self.unit = unit
        curve = mark?.hasEndpoints == true && mark?.line.route == .curve
        polygon = mark?.isPolygon == true
        endpoints = mark?.hasEndpoints == true || polygon ? mark?.points : nil
        let margin = (polygon ? 8 : 4)*unit
        outline = box.insetBy(dx: -margin, dy: -margin)
    }

    private static let sides = [(-1,1), (1,1), (1,-1), (-1,-1), (0,1), (1,0), (0,-1), (-1,0)]
    func handles(_ visit: (CGPoint, MarkGrip) -> Void) {
        if let endpoints {
            for (i, p) in endpoints.enumerated() { visit(p, .endpoint(i)) }
            if !polygon { return }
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
        if endpoints == nil || polygon, outline.insetBy(dx: -radius, dy: -radius).contains(p),
           !outline.insetBy(dx: radius, dy: radius).contains(p) { return .move }
        return nil
    }

    @MainActor func draw(in g: CGContext, crop: CGRect) {
        g.saveGState()
        defer { g.restoreGState() }
        g.clip(to: crop)
        g.setLineWidth(unit)
        g.setStrokeColor(AppColor.accent.color.cgColor)
        g.setFillColor(NSColor.white.cgColor)
        if endpoints == nil || polygon { g.stroke(outline) }
        if curve, let endpoints, endpoints.count == 3 {
            g.saveGState()
            g.setLineDash(phase: 0, lengths: [3*unit, 3*unit])
            g.addLines(between: endpoints)
            g.strokePath()
            g.restoreGState()
        }
        handles { c, grip in
            let r = CGRect(x: c.x - 3*unit, y: c.y - 3*unit, width: 6*unit, height: 6*unit)
            let square: Bool
            if case .edge = grip { square = polygon }
            else { square = curve && grip == .endpoint(1) }
            if square {
                g.fill(r)
                g.stroke(r)
            } else {
                g.fillEllipse(in: r)
                g.strokeEllipse(in: r)
            }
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

    func offset(to p: CGPoint, snap: Bool) -> CGPoint {
        var d = CGPoint(x: p.x-start.x, y: p.y-start.y)
        if snap {
            if abs(d.x) >= abs(d.y) { d.y = 0 } else { d.x = 0 }
        }
        return d
    }

    func rect(to p: CGPoint, minimum: CGFloat, snap: Bool = false, centered: Bool = false) -> CGRect {
        let d = offset(to: p, snap: false)
        guard case .edge(let x, let y) = grip else {
            let move = offset(to: p, snap: snap)
            return box.offsetBy(dx: move.x, dy: move.y)
        }
        let factor: CGFloat = centered ? 2 : 1
        let dx = CGFloat(x)*d.x*factor, dy = CGFloat(y)*d.y*factor
        var w = max(min(box.width, minimum), box.width + dx)
        var h = max(min(box.height, minimum), box.height + dy)
        if snap, x != 0, y != 0, box.width > 0, box.height > 0 {
            // Project the pointer onto the original diagonal, keeping the opposite corner fixed.
            let scale = 1 + (dx*box.width + dy*box.height)/(box.width*box.width + box.height*box.height)
            let ratio = max(min(1, minimum/min(box.width, box.height)), scale)
            w = box.width*ratio
            h = box.height*ratio
        }
        return CGRect(x: centered ? box.midX-w/2 : (x < 0 ? box.maxX-w : box.minX),
                      y: centered ? box.midY-h/2 : (y < 0 ? box.maxY-h : box.minY), width: w, height: h)
    }

    func transform(_ source: Mark, to p: CGPoint, unit: CGFloat, snap: Bool, centered: Bool = false) -> Mark {
        let dx = p.x-start.x, dy = p.y-start.y
        var mark = source
        switch grip {
        case .move:
            let d = offset(to: p, snap: snap)
            return source.moved(dx: d.x, dy: d.y)
        case .endpoint(let i):
            guard source.points.count > 1 else { return source }
            let other = source.points[i == 0 ? (source.isPolygon ? source.points.count-1 : 1) : i-1]
            var q = CGPoint(x: source.points[i].x+dx, y: source.points[i].y+dy)
            if snap { q = Self.snapped(q, from: other) }
            guard hypot(q.x-other.x, q.y-other.y) > 1 else { return source }
            if source.isPolygon || (i > 0 && i+1 < source.points.count) {
                let next = source.points[(i+1) % source.points.count]
                guard hypot(q.x-next.x, q.y-next.y) > 1 else { return source }
            }
            mark.points[i] = q
            if source.isPolygon && !Mark.spansArea(mark.points) { return source }
        case .edge(let x, let y):
            if source.tool == .number {
                let delta = (CGFloat(x)*dx + CGFloat(y)*dy) / CGFloat(abs(x)+abs(y))
                let size = MarkSize.diameter
                let diameter = max(CGFloat(size.steps.range.lowerBound), size.pixels(for: source.width) + 2 * delta)
                mark.width = size.width(for: diameter)
                return mark
            }
            let diameter = source.brushSize ?? 0
            let scaleBrush = snap && x != 0 && y != 0 && diameter > 0
            let target = rect(to: p, minimum: scaleBrush ? 4*unit : max(4*unit, diameter), snap: snap, centered: centered)
            if scaleBrush {
                let limits = PixelField.brush.steps.range
                let scale = min(CGFloat(limits.upperBound) / diameter,
                                max(CGFloat(limits.lowerBound) / diameter, target.width / box.width))
                let anchor = CGPoint(x: centered ? box.midX : (x < 0 ? box.maxX : box.minX),
                                     y: centered ? box.midY : (y < 0 ? box.maxY : box.minY))
                mark.points = source.points.map {
                    CGPoint(x: anchor.x + ($0.x-anchor.x)*scale, y: anchor.y + ($0.y-anchor.y)*scale)
                }
                if source.tool == .pen { mark.width *= scale } else { mark.effectBrush.size *= scale }
                return mark
            }
            if source.usesContour || source.brushSize != nil {
                let path = box.insetBy(dx: diameter/2, dy: diameter/2)
                let resized = target.insetBy(dx: diameter/2, dy: diameter/2)
                mark.points = source.points.map {
                    CGPoint(x: path.width == 0 ? path.minX : resized.minX + ($0.x-path.minX)*resized.width/path.width,
                            y: path.height == 0 ? path.minY : resized.minY + ($0.y-path.minY)*resized.height/path.height)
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
