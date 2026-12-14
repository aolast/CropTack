import CoreGraphics

// Bounded seed fill on the existing preview map. Its outermost loop is traced
// along cell edges, so concave silhouettes do not collapse into a convex hull.
struct CurveTrace {
    private var recent: [(ElementBox, CGPath)] = []
    private var misses = Set<Int>()

    mutating func find(_ map: RegionMap, at point: CGPoint, bounds: CGRect) -> ElementBox? {
        let sx = CGFloat(map.width)/bounds.width, sy = CGFloat(map.height)/bounds.height
        let x = Int(point.x*sx), y = Int((bounds.height-point.y)*sy)
        guard x > 0, x < map.width-1, y > 0, y < map.height-1 else { return nil }
        for (box,path) in recent where box.rect.contains(point) && path.contains(point) { return box }
        let key = (y/3)*map.width + x/3
        guard !misses.contains(key) else { return nil }
        guard let box = Self.trace(map, x, y, bounds) ?? Self.enclosingButton(map, x, y, point, bounds) else {
            if misses.count >= 1024 { misses.removeAll(keepingCapacity: true) }
            misses.insert(key)
            return nil
        }
        if recent.count == 24 { recent.removeFirst() }
        recent.append((box, box.path(in: box.rect)))
        return box
    }

    // A cursor over a glyph can seed the foreground instead of the button.
    // Only retry when three diagonal samples agree on a different fill.
    // Require that its *outer path* encloses the original point.
    private static func enclosingButton(_ map: RegionMap, _ x: Int, _ y: Int, _ point: CGPoint, _ bounds: CGRect) -> ElementBox? {
        let base = Int(map.gray[y * map.width + x])
        for d in [4, 8] {
            guard x > d, y > d, x + d < map.width - 1, y + d < map.height - 1 else { return nil }
            var count = 0, value = -1, px = 0, py = 0
            for (u,v) in [(x-d,y-d), (x+d,y-d), (x-d,y+d), (x+d,y+d)] {
                let sample = Int(map.gray[v * map.width + u])
                guard abs(sample - base) > 24 else { continue }
                if count == 0 { value = sample; px = u; py = v }
                if abs(sample - value) <= 6 { count += 1 }
            }
            guard count >= 3 else { continue }
            guard let box = trace(map, px, py, bounds), box.rect.contains(point),
                  box.path(in: box.rect).contains(point) else { return nil }
            return box
        }
        return nil
    }

    private static func trace(_ map: RegionMap, _ x: Int, _ y: Int, _ bounds: CGRect) -> ElementBox? {
        let width = map.width, height = map.height, seed = y*width+x
        let gray = map.gray, base = Int(gray[seed])
        let limit = 192
        // Reject open backgrounds and long dividers before allocating a fill.
        // Adapt to the weakest boundary. Include partially covered pixels at
        // high-contrast edges without erasing light-on-light controls.
        var threshold = 112
        for (step,length) in [(1,width-x),(-1,x+1),(width,height-y),(-width,y+1)] {
            var contrast = 0
            for i in 1..<min(limit,length) {
                let delta = abs(Int(gray[seed+i*step])-base)
                if delta < 9 { continue }
                contrast = max(delta, abs(Int(gray[seed+min(length-1,i+1)*step])-base))
                break
            }
            if contrast == 0 { return nil }
            threshold = min(threshold, contrast / 2)
        }
        let l = max(0,x-limit), t = max(0,y-limit)
        let w = min(width,x+limit)-l, h = min(height,y+limit)-t
        var inside = [Bool](repeating:false,count:w*h)
        var queue = [(y-t)*w+x-l]
        inside[queue[0]] = true
        var head = 0, minX = w, maxX = 0, minY = h, maxY = 0
        while head < queue.count {
            let k = queue[head], u = k%w, v = k/w
            head += 1
            guard u > 0, v > 0, u < w-1, v < h-1, head <= 24576 else { return nil }
            minX = min(minX,u); maxX = max(maxX,u); minY = min(minY,v); maxY = max(maxY,v)
            for n in [k-1,k+1,k-w,k+w] where !inside[n] {
                let index = (t+n/w)*width+l+n%w
                if abs(Int(gray[index])-base) <= threshold { inside[n] = true; queue.append(n) }
            }
        }
        let dx = maxX-minX+1, dy = maxY-minY+1
        guard dx >= 8, dy >= 8, head >= 48, head*4 > dx*dy, head*100 < dx*dy*94 else { return nil }
        // Clockwise wall following. Start at the topmost exposed edge to
        // ignore internal text or glyphs. Keep the component on the right.
        guard let first = (minX...maxX).first(where: { inside[minY*w+$0] }) else { return nil }
        var u = first, v = minY, dir = 0
        let du = [1,0,-1,0], dv = [0,1,0,-1]
        var points = [CGPoint]()
        repeat {
            points.append(CGPoint(x:CGFloat(u-minX)/CGFloat(dx), y:1-CGFloat(v-minY)/CGFloat(dy)))
            u += du[dir]; v += dv[dir]
            if u == first && v == minY { break }
            let k = v*w+u
            let right = [k,k-1,k-1-w,k-w]
            guard let next = [(dir+1)%4,dir,(dir+3)%4,(dir+2)%4].first(where: {
                inside[right[$0]] && !inside[right[($0+3)%4]]
            }) else { return nil }
            dir = next
            if points.count > 5*(dx+dy) { return nil }
        } while true
        let r = CGRect(x: CGFloat(l+minX)*bounds.width/CGFloat(width),
                       y: bounds.height-CGFloat(t+maxY+1)*bounds.height/CGFloat(height),
                       width: CGFloat(dx)*bounds.width/CGFloat(width), height: CGFloat(dy)*bounds.height/CGFloat(height))
        if min(r.width, r.height) < 18 {
            // Small round controls are often only 8–10 preview pixels across.
            // Exclude narrow text strokes and sparse punctuation.
            guard min(r.width, r.height) >= 12, abs(dx-dy) <= 2, head*10 >= 7*dx*dy else { return nil }
        }
        // Suppress traces of noisy text and square backgrounds with holes.
        var twiceArea: CGFloat = 0
        for i in points.indices {
            let a = points[i], b = points[(i+1)%points.count]
            twiceArea += a.x*b.y - b.x*a.y
        }
        guard abs(twiceArea) < 1.88, abs(twiceArea) > 0.62 else { return nil }
        let step = max(2, points.count/150)
        let samples = stride(from:0,to:points.count,by:step).map { i -> CGPoint in
            let a = points[(i+points.count-1)%points.count], b = points[i], c = points[(i+1)%points.count]
            return CGPoint(x:(a.x+2*b.x+c.x)/4, y:(a.y+2*b.y+c.y)/4)
        }
        return ElementBox(rect:r, outline:samples)
    }
}

extension ElementBox {
    func path(in area: CGRect) -> CGPath {
        guard !outline.isEmpty else {
            let r = min(radius,min(area.width,area.height)/2)
            return CGPath(roundedRect:area, cornerWidth:r, cornerHeight:r, transform:nil)
        }
        func position(_ i: Int) -> CGPoint {
            let p = outline[i]
            return CGPoint(x: area.minX+area.width*p.x, y: area.minY+area.height*p.y)
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
        }
        let path = CGMutablePath()
        path.move(to: mid(position(outline.count-1),position(0)))
        for i in outline.indices {
            let p = position(i)
            path.addQuadCurve(to: mid(p,position((i+1)%outline.count)), control: p)
        }
        path.closeSubpath()
        return path
    }
}
