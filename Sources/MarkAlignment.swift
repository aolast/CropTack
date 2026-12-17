import AppKit

// Image-space geometry. Gather the other marks' bounds once when dragging starts.
struct MarkAlignment {
    private struct Span {
        let low, high, crossLow, crossHigh: CGFloat
        var mid: CGFloat { (low + high)/2 }
        init(_ box: CGRect, vertical: Bool) {
            low = vertical ? box.minY : box.minX
            high = vertical ? box.maxY : box.maxX
            crossLow = vertical ? box.minX : box.minY
            crossHigh = vertical ? box.maxX : box.maxY
        }
    }
    struct Guide: Equatable {
        let a, b: CGPoint
        let spacing: Bool
    }
    private let horizontal, vertical: [Span]
    init(_ boxes: [CGRect]) {
        horizontal = boxes.map { Span($0, vertical: false) }.sorted { $0.low < $1.low }
        vertical = boxes.map { Span($0, vertical: true) }.sorted { $0.low < $1.low }
    }

    func align(_ box: CGRect, by delta: CGPoint, locked: Bool, tolerance: CGFloat) -> (CGPoint, [Guide]) {
        var offset = delta, guides: [Guide] = []
        let target = box.offsetBy(dx: delta.x, dy: delta.y)
        for y in [false, true] {
            if locked && (y ? delta.y : delta.x) == 0 { continue }
            let current = Span(target, vertical: y)
            func point(_ axis: CGFloat, _ cross: CGFloat) -> CGPoint {
                y ? CGPoint(x: cross, y: axis) : CGPoint(x: axis, y: cross)
            }
            var best = tolerance.nextUp
            var match: [Guide] = []
            var before: Span?, previous: Span?, after: Span?, next: Span?
            for other in (y ? vertical : horizontal) {
                for (a, b) in [(current.low, other.low), (current.mid, other.mid), (current.high, other.high),
                               (current.low, other.high), (current.high, other.low)] where abs(b-a) < abs(best) {
                    best = b-a
                    match = [Guide(a: point(b, min(current.crossLow, other.crossLow)),
                                   b: point(b, max(current.crossHigh, other.crossHigh)), spacing: false)]
                }
                // Equal gaps only apply to neighbors sharing a row or column.
                guard other.crossHigh >= current.crossLow, other.crossLow <= current.crossHigh else { continue }
                if other.high <= current.low {
                    previous = before
                    before = other
                } else if other.low >= current.high {
                    if after == nil { after = other } else if next == nil { next = other }
                }
            }
            let mid = (current.crossLow+current.crossHigh)/2
            func gap(_ low: CGFloat, _ high: CGFloat) -> Guide {
                Guide(a: point(low, mid), b: point(high, mid), spacing: true)
            }
            if let left = before, let right = after {
                let d = (left.high+right.low)/2-current.mid
                if abs(d) <= abs(best), abs(d) <= tolerance {
                    best = d
                    match = [gap(left.high, current.low+d), gap(current.high+d, right.low)]
                }
            } else if let left = before, let prev = previous, left.low > prev.high {
                let d = left.high+left.low-prev.high-current.low
                if abs(d) <= abs(best), abs(d) <= tolerance {
                    best = d
                    match = [gap(prev.high, left.low), gap(left.high, current.low+d)]
                }
            } else if let right = after, let next, next.low > right.high {
                let d = right.low-(next.low-right.high)-current.high
                if abs(d) <= abs(best), abs(d) <= tolerance {
                    best = d
                    match = [gap(current.high+d, right.low), gap(right.high, next.low)]
                }
            }
            if !match.isEmpty {
                if y { offset.y += best } else { offset.x += best }
                guides += match
            }
        }
        return (offset, guides)
    }
}

extension MarkAlignment.Guide {
    func draw(in g: CGContext, unit: CGFloat) {
        g.move(to: a)
        g.addLine(to: b)
        if spacing {
            let x: CGFloat = a.x == b.x ? 3*unit : 0
            let y: CGFloat = a.y == b.y ? 3*unit : 0
            for p in [a,b] {
                g.move(to: CGPoint(x: p.x-x, y: p.y-y))
                g.addLine(to: CGPoint(x: p.x+x, y: p.y+y))
            }
        }
        g.strokePath()
    }
}
