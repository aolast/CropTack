import AppKit
import ApplicationServices

struct ElementBox: Equatable, Sendable {
    let rect: CGRect
    var radius: CGFloat = 0
    var outline: [CGPoint] = []
    var area: CGFloat { rect.width * rect.height }
}

// Horizontal runs are indexed once on the same small gray image used for panes.
// Only pair lines enclosing the cursor, then verify the other two sides locally.
struct Contours: Sendable {
    private static let longRun = 24
    private struct Run: Sendable {
        let start, end, y, contrast: Int
        var faint: Bool { abs(contrast) < 11 }
        var length: Int { end - start }

        // A drop shadow often has several parallel runs of the same polarity.
        func inGradient(_ gray: [UInt8], width: Int, height: Int) -> Bool {
            guard faint, y > 1, y+1 < height else { return false }
            let mid = y*width + (start+end)/2
            let sign = contrast.signum()
            return (Int(gray[mid-width])-Int(gray[mid-2*width]))*sign >= 2 &&
                   (Int(gray[mid+width])-Int(gray[mid]))*sign >= 2
        }
    }
    private let width, height: Int
    private let pixels: [UInt8]
    private let runs: [Run]

    init(_ map: RegionMap) {
        let w = map.width, h = map.height, gray = map.gray
        width = w
        height = h
        pixels = gray
        var lines = [Run]()
        if w >= 10 && h >= 10 {
            for y in 1..<h {
                var start = 0, contrast = 0
                for x in 0..<w {
                    let i = y*w+x
                    let delta = Int(gray[i])-Int(gray[i-w])
                    if delta == 0 && contrast == 0 { continue }
                    // Index signed contrast bands separately. Require progressively
                    // longer runs as the signal approaches downsampling noise.
                    let strength: Int
                    switch abs(delta) {
                    case 11...: strength = 11
                    case 3...10: strength = 3
                    case 2: strength = 2
                    default: strength = 0
                    }
                    let next = delta < 0 ? -strength : strength
                    if next == contrast { continue }
                    let minimum = abs(contrast) == 2 ? Self.longRun : abs(contrast) == 3 ? 12 : 6
                    if contrast != 0 && x-start >= minimum {
                        let run = Run(start: start, end: x, y: y, contrast: contrast)
                        if !run.inGradient(gray, width: w, height: h) { lines.append(run) }
                    }
                    start = x
                    contrast = next
                }
                if lines.count > 8192 || Task.isCancelled { break }
            }
        }
        runs = lines
    }

    // A hairline can shrink to a difference of only a few gray levels.
    // Require a continuous edge with matching polarity, close to the ends
    // of the horizontal runs. A distant window edge is not a substitute.
    private func faintSide(_ anchor: Int, _ direction: Int, _ top: Int, _ bottom: Int,
                           sign: Int, threshold: Int) -> Int? {
        let span = bottom-top
        for distance in -2...min(10, span/2) {
            let x = anchor + direction*distance
            guard x > 0, x < width else { continue }
            let inset = min(span/4, max(3, distance+2))
            if (top+inset..<bottom-inset).allSatisfy({ row in
                let i = row*width+x
                return -direction*sign*(Int(pixels[i])-Int(pixels[i-1])) >= threshold
            }) { return x }
        }
        return nil
    }

    // Sample along the middle of each side, away from curved corners.
    private func side(_ anchor: Int, _ direction: Int, _ top: Int, _ bottom: Int, _ reach: Int) -> Int? {
        let span = bottom-top
        var best = 0, edge: Int?
        for distance in -2...reach {
            let x = anchor + direction*distance
            guard x > 0, x < width else { continue }
            var score = 0, hits = 0
            for n in 3...9 {
                let i = (top + n*span/12)*width+x
                let diff = abs(Int(pixels[i])-Int(pixels[i-1]))
                if diff > 8 { hits += 1 }
                score += min(64,diff)
            }
            if hits >= 5 && score > best {
                best = score
                edge = x
            }
        }
        return edge
    }

    // At 45 degrees a circular corner crosses the diagonal at r*(1-1/sqrt(2)).
    // Demand agreement between corners before applying any transparency.
    static func corner(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ l: Int, _ r: Int, _ t: Int, _ b: Int) -> CGFloat {
        let cap = min(64, min(r-l,b-t)/6)
        guard cap >= 2 else { return 0 }
        var offsets = [Int]()
        for (x,dx) in [(l,1),(r-1,-1)] {
            for (y,dy) in [(t,1),(b-1,-1)] {
                let base = y*width+x, step = dy*width+dx
                var previous = Int(pixels[base-step])
                for d in 0...cap {
                    let value = Int(pixels[base+step*d])
                    if abs(previous-value) > 12 { offsets.append(d); break }
                    previous = value
                }
            }
        }
        guard offsets.count >= 3 else { return 0 }
        offsets.sort()
        let mid = offsets[(offsets.count-1)/2]
        guard mid > 0, offsets.filter({ abs($0-mid) <= max(1,mid/3) }).count >= 3 else { return 0 }
        return min(CGFloat(mid)*3.4142, CGFloat(min(r-l,b-t))/2)
    }

    func boxes(at point: CGPoint, bounds: CGRect) -> [ElementBox] {
        guard !runs.isEmpty, bounds.contains(point) else { return [] }
        let sx = CGFloat(width)/bounds.width, sy = CGFloat(height)/bounds.height
        let x = Int(point.x*sx), y = Int((bounds.height-point.y)*sy)
        var above = [Run](), below = [Run]()
        for line in runs {
            guard abs(line.y-y) <= 520, line.start-16 <= x, x <= line.end+16 else { continue }
            if line.y <= y { above.append(line) }
            else if below.count < 32 { below.append(line) }
            else { break }
        }
        var result = [ElementBox]()
        var probes = 0
        for a in above.suffix(32).reversed() {
            for b in below {
                let h = b.y-a.y
                let faint = a.faint || b.faint
                // Wide rows often end near the edge of an unrelated window.
                // Cap the endpoint mismatch even for very long runs.
                let tolerance = min(faint ? 4 : 8, max(3, min(a.length,b.length)/8))
                guard h >= 9, abs(a.start-b.start) <= tolerance, abs(a.end-b.end) <= tolerance else { continue }
                if faint && a.contrast.signum() == b.contrast.signum() { continue }
                probes += 1
                if probes > 48 { return result }
                let l = (a.start+b.start)/2, r = (a.end+b.end)/2
                func edge(_ anchor: Int, _ direction: Int) -> Int? {
                    if faint {
                        return faintSide(anchor, direction, a.y, b.y, sign: a.contrast.signum(),
                                         threshold: r-l >= Self.longRun ? 2 : 3)
                    }
                    return side(anchor, direction, a.y, b.y, min(40, h/2, max(6, a.length)))
                }
                guard let left = edge(l, -1), let right = edge(r, 1),
                      right-left >= 9, x >= left, x < right,
                      h <= 8*(right-left), right-left <= 28*h else { continue }
                let rect = CGRect(x: (CGFloat(left)/sx).rounded(), y: (bounds.height-CGFloat(b.y)/sy).rounded(),
                                  width: (CGFloat(right)/sx).rounded()-(CGFloat(left)/sx).rounded(),
                                  height: (bounds.height-CGFloat(a.y)/sy).rounded()-(bounds.height-CGFloat(b.y)/sy).rounded())
                // A thin outline can contribute both its inner and outer edge.
                let mergeDistance = faint ? max(3, ceil(2/min(sx,sy))) : 3
                guard rect.contains(point), rect.width >= 14, rect.height >= 12,
                      !result.contains(where: { $0.rect.approximately(rect, tolerance: mergeDistance) }) else { continue }
                let curve = pixels.withUnsafeBufferPointer { Self.corner($0,width,left,right,a.y,b.y) }/min(sx,sy)
                result.append(ElementBox(rect: rect, radius: curve))
                if result.count == 8 { return result }
            }
        }
        return result
    }
}

extension CGRect {
    func approximately(_ box: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(minX-box.minX) <= tolerance && abs(maxX-box.maxX) <= tolerance &&
        abs(minY-box.minY) <= tolerance && abs(maxY-box.maxY) <= tolerance
    }
}

extension ElementBox {
    // Resample only the newly targeted element. Bound the scratch buffer even for
    // a large Retina window. Four independent straight edges must agree.
    func refined(in image: CGImage, bounds: CGRect) -> Self {
        let scale = CGFloat(image.width) / bounds.width
        // Limit the search to one preview pixel plus rounding. A stronger
        // stroke inside a button can otherwise displace its real border.
        let uncertainty = max(1, max(bounds.width, bounds.height) / RegionMap.maxDimension) + 0.5
        let padding = max(4, bounds.width / 245)
        let patch = rect.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds)
        let src = CGRect(x: patch.minX, y: bounds.height-patch.maxY, width: patch.width, height: patch.height)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let s = min(scale, 768 / max(patch.width, patch.height))
        let w = Int((s*patch.width).rounded()), h = Int((s*patch.height).rounded())
        guard w > 10, h > 10, let part = image.cropping(to: src),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = ctx.data else { return self }
        ctx.interpolationQuality = .low
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = data.assumingMemoryBound(to: UInt8.self)
        func edge(_ expected: CGFloat, _ vertical: Bool) -> Int? {
            let axis = vertical ? 1 : w, cross = vertical ? w : 1
            let span = vertical ? h : w, length = vertical ? w : h
            let d = Int(ceil(uncertainty*s))
            let center = Int((s*expected).rounded())
            var best = 0, offset: Int?
            for i in max(1,center-d)...min(length-1,center+d) {
                var score = 0, count = 0
                for n in 3...9 {
                    let k = i*axis + (span*n/12)*cross
                    let delta = abs(Int(p[k])-Int(p[k-axis]))
                    score += min(delta, 96)
                    if delta >= 8 { count += 1 }
                }
                if count >= 5 && score > best { best = score; offset = i }
            }
            return offset
        }
        guard let l = edge(rect.minX-patch.minX,true), let r = edge(rect.maxX-patch.minX,true),
              let t = edge(patch.maxY-rect.maxY,false), let b = edge(patch.maxY-rect.minY,false),
              r-l > 8, b-t > 8 else { return self }
        func snap(_ value: Int, _ length: CGFloat, _ samples: Int) -> CGFloat {
            (CGFloat(value) * length * scale / CGFloat(samples)).rounded() / scale
        }
        let x0 = snap(l, patch.width, w), x1 = snap(r, patch.width, w)
        let y0 = snap(t, patch.height, h), y1 = snap(b, patch.height, h)
        let adjusted = CGRect(x: patch.minX + x0, y: patch.maxY - y1, width: x1-x0, height: y1-y0)
        let corner = Contours.corner(UnsafeBufferPointer(start: p, count: h*w), w, l, r, t, b)/s
        return Self(rect: adjusted, radius: corner)
    }
}

// Resolve against the underlying process, never the screenshot overlay. Only
// geometry and role are requested. No value, label, text or key data is read.
actor ElementAccess {
    static let shared = ElementAccess()
    func frames(pid: pid_t, point: CGPoint) -> [CGRect] {
        guard !Task.isCancelled, pid > 0, pid != getpid(), AXIsProcessTrusted() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.04)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return [] }
        var frames: [CGRect] = []
        let attributes = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute] as CFArray
        for _ in 0..<5 {
            if Task.isCancelled { break }
            AXUIElementSetMessagingTimeout(element, 0.03)
            var output: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &output) == .success,
                  let values = output as? [AnyObject], values.count == 4 else { break }
            let role = values[0] as? String
            if role == kAXApplicationRole || role == kAXWindowRole { break }
            var origin = CGPoint.zero, size = CGSize.zero
            if role != kAXStaticTextRole, CFGetTypeID(values[1]) == AXValueGetTypeID(),
               CFGetTypeID(values[2]) == AXValueGetTypeID(),
               AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
               AXValueGetValue(values[2] as! AXValue, .cgSize, &size) {
                let frame = CGRect(origin: origin, size: size)
                if size.width >= 10, size.height >= 10, frame.contains(point) { frames.append(frame) }
            }
            guard CFGetTypeID(values[3]) == AXUIElementGetTypeID() else { break }
            element = values[3] as! AXUIElement
        }
        return frames
    }
}

// Each level contains the preceding level. Ignore unrelated overlapping elements.
struct ElementPicker {
    private(set) var levels = [ElementBox]()
    private var index = 0
    private var anchor: CGPoint?
    private var wheel = WheelTicks()
    private var refined = [CGRectKey: ElementBox]()
    private struct CGRectKey: Hashable {
        let x, y, width, height: Int
        init(_ rect: CGRect) {
            x = Int(rect.minX)
            y = Int(rect.minY)
            width = Int(rect.width)
            height = Int(rect.height)
        }
    }

    var current: ElementBox? { levels.indices.contains(index) ? levels[index] : nil }
    mutating func reset() {
        anchor = nil
        index = 0
        wheel = WheelTicks()
        levels.removeAll(keepingCapacity: true)
    }
    mutating func beginGesture() { wheel = WheelTicks() }
    mutating func step(_ delta: CGFloat, precise: Bool, at point: CGPoint) {
        guard levels.count > 1 else { return }
        let ticks = wheel.take(delta, precise: precise, limit: 1)
        guard ticks != 0 else { return }
        wheel = WheelTicks() // A selection advances one whole level at a time.
        index = min(levels.count-1, max(0, index + ticks))
        anchor = point
    }
    mutating func resolve(at point: CGPoint, bounds: CGRect, window: CGRect, pane: CGRect,
                          shapes: [ElementBox], accessible: [CGRect], image: CGImage, circle: ElementBox? = nil) -> ElementBox? {
        if let anchor, abs(point.x-anchor.x) <= 4, abs(point.y-anchor.y) <= 4,
           let current, current.rect.contains(point) { return current }
        anchor = nil
        index = 0
        levels.removeAll(keepingCapacity: true)
        var boxes = [ElementBox]()
        // A verified silhouette takes precedence over fragments of its texture.
        // Still offer the surrounding card, pane and window on the wheel.
        if let circle, window.isEmpty || window.insetBy(dx: -3,dy: -3).contains(circle.rect) {
            levels.append(circle)
        }
        for shape in shapes.prefix(5) {
            if let circle = levels.first, shape.area <= circle.area { continue }
            if !window.isEmpty && !window.insetBy(dx: -3,dy: -3).contains(shape.rect) { continue }
            if !shape.outline.isEmpty { boxes.append(shape); continue }
            let key = CGRectKey(shape.rect)
            if let cached = refined[key] { boxes.append(cached); continue }
            let result = shape.refined(in: image, bounds: bounds)
            if refined.count >= 96 { refined.removeAll(keepingCapacity: true) }
            refined[key] = result
            boxes.append(result)
        }
        for frame in accessible + [pane,window] {
            guard !frame.isEmpty, frame.contains(point), bounds.contains(frame) else { continue }
            if let i = boxes.firstIndex(where: { $0.rect.approximately(frame) }) {
                if frame == window && boxes[i].outline.isEmpty { boxes[i] = ElementBox(rect: frame, radius: boxes[i].radius) }
            } else { boxes.append(ElementBox(rect: frame)) }
        }
        boxes.sort { $0.area < $1.area }
        for box in boxes where box.rect.contains(point) {
            if let previous = levels.last, !box.rect.insetBy(dx: -3,dy: -3).contains(previous.rect) { continue }
            if let previous = levels.last, previous.rect.approximately(box.rect) { continue }
            levels.append(box)
        }
        if let last = levels.last, !last.rect.approximately(bounds) { levels.append(ElementBox(rect: bounds)) }
        return current
    }
}
