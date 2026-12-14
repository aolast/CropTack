import AppKit
import CoreImage

enum Tool: Int, CaseIterable {
    case select, box, ellipse, line, arrow, pen, text, highlight, number, redact, mosaic, blur, crop, picker

    var title: String {
        [L10n.selectTool, L10n.rectangle, L10n.ellipseTool, L10n.lineTool, L10n.arrow, L10n.pen, L10n.textTool, L10n.highlight,
         L10n.number, L10n.redact, L10n.mosaic, L10n.blur, L10n.crop, L10n.picker][rawValue]
    }
    var icon: String {
        ["cursorarrow", "rectangle", "oval", "line.diagonal", "arrow.up.right", "pencil.tip", "textformat", "highlighter",
         "1.circle", "rectangle.fill", "square.grid.3x3.fill", "drop", "crop", "eyedropper"][rawValue]
    }
}

// Text uses image pixels, independently of the drawing tools' stroke weights.
struct AnnotationFont: Equatable {
    static let sizes = 8...256
    var family: String?
    var size = 35

    var resolved: NSFont {
        let pixels = CGFloat(size)
        if let family, let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: pixels) {
            return font
        }
        return .systemFont(ofSize: pixels, weight: .semibold)
    }
}

struct Mark: Equatable {
    var tool: Tool
    var points: [CGPoint]
    var color: NSColor = .systemRed
    var width: CGFloat = 5
    var opacity: CGFloat = 0.32
    var text = ""
    var typeset: AnnotationLayout?
    // Click-created boxes grow downwards until the user sets a height.
    var textHeight: CGFloat?

    var textFont = AnnotationFont()
    @MainActor mutating func layoutText(in box: CGRect) {
        if typeset?.width != box.width { typeset = AnnotationLayout(self, width: box.width) }
        points = [CGPoint(x: box.minX, y: box.maxY - (textHeight ?? typeset!.size.height))]
    }

    var rect: CGRect {
        if tool == .number {
            return CGRect(origin: points[0], size: .zero).insetBy(dx: -width * 5, dy: -width * 5)
        }
        if tool == .text {
            guard let typeset else { return CGRect(origin: points[0], size: (text as NSString).size(withAttributes: attributes)) }
            return CGRect(x: points[0].x, y: points[0].y, width: typeset.width, height: textHeight ?? typeset.size.height)
        }
        return points.dropFirst().reduce(CGRect(origin: points[0], size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }.standardized
    }
    var attributes: [NSAttributedString.Key: Any] {
        [.font: tool == .number ? NSFont.systemFont(ofSize: width * 5, weight: .semibold) : textFont.resolved,
         .foregroundColor: tool == .number ? NSColor.white : color]
    }
    func moved(dx: CGFloat, dy: CGFloat) -> Mark {
        var m = self
        m.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return m
    }

    @MainActor private static let filters = CIContext(options: [.cacheIntermediates: false])
    @MainActor func draw(_ g: CGContext, original: CGImage) {
        g.saveGState()
        defer { g.restoreGState() }
        let r = rect, a = points[0], b = points.last!
        g.setStrokeColor(color.cgColor)
        g.setFillColor(color.cgColor)
        g.setLineWidth(width)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        switch tool {
        case .box, .crop:
            if tool == .crop { g.setLineDash(phase: 0, lengths: [10, 6]) }
            g.stroke(r)
        case .ellipse:
            g.strokeEllipse(in: r)
        case .line:
            g.move(to: a)
            g.addLine(to: b)
            g.strokePath()
        case .arrow:
            g.move(to: a)
            g.addLine(to: b)
            for wing in arrowWings {
                g.move(to: b)
                g.addLine(to: wing)
            }
            g.strokePath()
        case .pen:
            g.addLines(between: points)
            g.strokePath()
        case .text:
            if let typeset {
                g.clip(to: r)
                typeset.draw(in: g, at: CGPoint(x: r.minX, y: r.maxY - typeset.size.height))
            }
            else { (text as NSString).draw(at: a, withAttributes: attributes) }
        case .number:
            g.fillEllipse(in: r)
            let size = (text as NSString).size(withAttributes: attributes)
            let point = CGPoint(x: a.x - size.width/2, y: a.y - size.height/2)
            (text as NSString).draw(at: point, withAttributes: attributes)
        case .highlight:
            g.setAlpha(opacity)
            g.fill(r)
        case .redact:
            g.setShouldAntialias(false)
            g.setFillColor(NSColor.black.cgColor)
            g.fill(r.integral)
        case .blur, .mosaic:
            let image = CIImage(cgImage: original)
            let area = r.integral.intersection(image.extent)
            guard !area.isEmpty else { return }
            let result = image.cropped(to: area).clampedToExtent().applyingFilter(
                tool == .blur ? "CIGaussianBlur" : "CIPixellate",
                parameters: [tool == .blur ? kCIInputRadiusKey : kCIInputScaleKey: width * 4])
            if let output = Self.filters.createCGImage(result, from: area) { g.draw(output, in: area) }
            else { g.setFillColor(NSColor.black.cgColor); g.fill(area) }
        case .select, .picker: break
        }
    }
}

@MainActor
struct Markup {
    struct State: Equatable {
        var crop: CGRect
        var marks: [Mark] = []
        var frame: ImageFrame = .none
        var output: CGRect { frame.geometry(crop).bounds }
    }
    let original: CGImage
    private let mask: CGPath?
    var outputMask: CGPath? {
        guard state.frame == .none, let mask else { return nil }
        let crop = state.crop.integral
        if crop == CGRect(x:0,y:0,width:original.width,height:original.height) { return mask }
        var offset = CGAffineTransform(translationX:-crop.minX,y:-crop.minY)
        return mask.intersection(CGPath(rect:crop,transform:nil)).copy(using:&offset)
    }
    var hasOpaqueBackground: Bool {
        state.frame != .none || (mask == nil && [.none,.noneSkipFirst,.noneSkipLast].contains(original.alphaInfo))
    }
    private(set) var state: State
    private struct HistoryEntry {
        let state: State
        let selection: Int?
        let inverseSelection: Int?

        func inverse(_ current: State) -> HistoryEntry {
            HistoryEntry(state: current, selection: inverseSelection, inverseSelection: selection)
        }
    }
    private var past = [HistoryEntry]()
    private var future = [HistoryEntry]()
    private var undoGroup: UUID?
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    init(_ image: CGImage, mask: CGPath? = nil) {
        original = image
        self.mask = mask
        state = State(crop: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    mutating func endAdjustment() { undoGroup = nil }

    private mutating func remember(selection: Int? = nil, inverse: Int? = nil) {
        past.append(HistoryEntry(state: state, selection: selection, inverseSelection: inverse))
        if past.count > 80 { past.removeFirst() }
        future.removeAll()
    }

    mutating func change(_ edit: (inout State) -> Void) {
        endAdjustment()
        remember()
        edit(&state)
    }

    mutating func duplicate(_ copy: Mark, from index: Int) {
        endAdjustment()
        remember(selection: index, inverse: state.marks.count)
        state.marks.append(copy)
    }

    // Only successive changes to one property on one mark share a snapshot.
    mutating func adjust(_ mark: Mark, at index: Int, group: UUID) {
        if group != undoGroup || past.last?.selection != index {
            remember(selection: index, inverse: index)
            undoGroup = group
        }
        state.marks[index] = mark
        if past.last?.state.marks[index] == mark {
            past.removeLast()
            endAdjustment()
        }
    }

    @discardableResult mutating func undo() -> Int? {
        endAdjustment()
        guard let previous = past.popLast() else { return nil }
        future.append(previous.inverse(state))
        state = previous.state
        return previous.selection
    }
    @discardableResult mutating func redo() -> Int? {
        endAdjustment()
        guard let next = future.popLast() else { return nil }
        past.append(next.inverse(state))
        state = next.state
        return next.selection
    }

    func draw(in g: CGContext, draft: Mark? = nil, replacing index: Int? = nil, overlay: Bool = false) {
        g.saveGState()
        defer { g.restoreGState() }
        state.frame.draw(g, crop: state.crop)
        if !overlay { g.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height)) }
        g.clip(to: state.crop)
        if let mask { g.addPath(mask); g.clip() }
        // Keep opaque masks above every other operation, including filters that sample the source.
        for masks in [false, true] {
            for (i, saved) in state.marks.enumerated() where (saved.tool == .redact) == masks {
                // Preserve stacking order during drags, including under a mask.
                guard let mark = i == index ? draft : saved else { continue }
                if mark.rect.insetBy(dx: -mark.width * 5, dy: -mark.width * 5).intersects(g.boundingBoxOfClipPath) {
                    mark.draw(g, original: original)
                }
            }
            if index == nil, let draft, (draft.tool == .redact) == masks { draft.draw(g, original: original) }
        }
    }

    func render(_ area: CGRect? = nil) -> CGImage? {
        let crop = (area ?? state.output).intersection(state.output).integral
        guard !crop.isEmpty, let g = rgbaContext(Int(crop.width), Int(crop.height)) else { return nil }
        g.translateBy(x: -crop.minX, y: -crop.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
        draw(in: g)
        return g.makeImage()
    }

    func hex(at point: CGPoint) -> String? {
        let pixel = CGRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1)
        guard let image = render(pixel), let ctx = rgbaContext(1, 1), let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = data.assumingMemoryBound(to: UInt8.self)
        return String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
    }
}

func rgbaContext(_ width: Int, _ height: Int) -> CGContext? {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
}
