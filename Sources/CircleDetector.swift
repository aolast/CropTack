import CoreGraphics

// A photograph is rarely one connected colour. Find the two ends of a
// horizontal chord, then test a diameter through its midpoint. Verify the
// silhouette against the surrounding surface, not the texture in the photo.
struct CircleDetector {
    private static let directions = (0..<24).map { i in
        let a = CGFloat(i) * .pi / 12
        return CGPoint(x: cos(a), y: sin(a))
    }
    private var recent = [ElementBox]()
    private var misses = Set<Int>()

    mutating func find(_ map: RegionMap, at point: CGPoint, bounds: CGRect) -> ElementBox? {
        let scale = CGFloat(map.width) / bounds.width
        let x = Int(point.x * scale), y = Int((bounds.height - point.y) * CGFloat(map.height) / bounds.height)
        guard x >= 0, x < map.width, y >= 0, y < map.height else { return nil }
        for item in recent where item.rect.contains(point) {
            let dx = item.rect.midX - point.x, dy = item.rect.midY - point.y
            if dx * dx + dy * dy < item.radius * item.radius { return item }
        }
        let key = y * map.width + x
        if misses.contains(key) { return nil }
        guard let circle = Self.match(map, x, y, bounds) else {
            if misses.count >= 1024 { misses.removeAll(keepingCapacity: true) }
            misses.insert(key)
            return nil
        }
        if recent.count == 24 { recent.removeFirst() }
        recent.append(circle)
        return circle
    }

    private struct Edge {
        let position, background: Int
    }

    private static func match(_ map: RegionMap, _ x: Int, _ y: Int, _ bounds: CGRect) -> ElementBox? {
        let w = map.width, h = map.height, gray = map.gray
        // Each edge is the boundary between pixels. Require a short stretch
        // of quiet background beyond it. Cap work even over densely packed text.
        func edges(_ origin: Int, _ line: Int, _ vertical: Bool, _ sign: Int, _ background: Int? = nil) -> [Edge] {
            let n = vertical ? h : w
            let step = vertical ? w : 1
            let offset = vertical ? line : line * w
            let limit = min(112, (sign > 0 ? n - origin - 1 : origin) - 3)
            guard limit > 0 else { return [] }
            var result = [Edge]()
            var last = -4
            for d in 1...limit {
                let outer = origin + d * sign
                let i = offset + outer * step
                let delta = step * sign
                let value = Int(gray[i])
                guard abs(value - Int(gray[i - delta])) >= 9,
                    d - last > 2, abs(value - Int(gray[i + delta])) <= 6,
                    abs(value - Int(gray[i + 3 * delta])) <= 6
                else { continue }
                if let background, abs(background - value) > 9 { continue }
                result.append(Edge(position: outer + (sign < 0 ? 1 : 0), background: value))
                last = d
                if result.count == 4 { break }
            }
            return result
        }
        let left = edges(x, y, false, -1)
        guard !left.isEmpty else { return nil }
        let right = edges(x, y, false, 1)
        var probes = 0
        for a in left {
            for b in right where abs(a.background - b.background) <= 9 {
                let span = b.position - a.position
                guard span >= 8 && span <= 148 else { continue }
                probes += 1
                if probes > 5 { return nil }
                let cx = CGFloat(a.position + b.position) / 2
                let top = edges(y, Int(cx), true, -1, a.background)
                let bottom = edges(y, Int(cx), true, 1, a.background)
                for t in top {
                    for u in bottom {
                        let cy = CGFloat(t.position + u.position) / 2
                        let radius = CGFloat(u.position - t.position) / 2
                        guard radius >= 7, radius <= 72,
                            abs(hypot(CGFloat(span) / 2, CGFloat(y) + 0.5 - cy) - radius) < 2,
                            hypot(CGFloat(x) + 0.5 - cx, CGFloat(y) + 0.5 - cy) <= radius,
                            cx >= radius + 3, cx + radius + 3 < CGFloat(w),
                            cy >= radius + 3, cy + radius + 3 < CGFloat(h)
                        else { continue }
                        var border = 0, contrast = 0
                        for direction in directions {
                            func distance(_ r: CGFloat) -> Int {
                                let index = Int(cy + r * direction.y) * w + Int(cx + r * direction.x)
                                return abs(Int(gray[index]) - a.background)
                            }
                            if distance(radius + 1.65) <= 10 {
                                border += 1
                                if distance(radius - 1.5) >= 12 { contrast += 1 }
                            }
                        }
                        guard border >= 22, contrast >= 18 else { continue }
                        let r = (radius * bounds.width / CGFloat(w)).rounded()
                        let frame = CGRect(
                            x: (cx * bounds.width / CGFloat(w)).rounded() - r,
                            y: (bounds.height - cy * bounds.height / CGFloat(h)).rounded() - r,
                            width: 2 * r, height: 2 * r)
                        return ElementBox(rect: frame, radius: r)
                    }
                }
            }
        }
        return nil
    }
}
