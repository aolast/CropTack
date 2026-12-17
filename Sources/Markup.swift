import AppKit
import CoreImage

enum Tool: Int, CaseIterable {
    case select, shape, line, arrow, pen, text, number, mosaic, blur, crop, picker

    static let effects: [Tool] = [.mosaic, .blur]
    var isEffect: Bool { Self.effects.contains(self) }
    var presentation: (icon: String, title: String) {
        switch self {
        case .select: ("cursorarrow", L10n.selectTool)
        case .shape: ("square.on.circle", L10n.shapeTool)
        case .line: ("line.diagonal", L10n.lineTool)
        case .arrow: ("arrow.up.right", L10n.arrow)
        case .pen: ("pencil.tip", L10n.pen)
        case .text: ("character.cursor.ibeam", L10n.textTool)
        case .number: ("1.circle", L10n.number)
        case .mosaic: ("square.grid.3x3.fill", L10n.mosaic)
        case .blur: ("drop", L10n.blur)
        case .crop: ("crop", L10n.crop)
        case .picker: ("eyedropper.halffull", L10n.picker)
        }
    }
    var title: String { presentation.title }
    var icon: String { presentation.icon }
}

enum PenTip: Int, CaseIterable {
    case round, square
    var icon: String { self == .round ? "circle" : "square" }
    var title: String { self == .round ? L10n.roundBrush : L10n.squareBrush }
}

struct EffectBrush: Equatable {
    enum Shape: Int, CaseIterable {
        case rectangle, square, round
        var title: String {
            switch self {
            case .rectangle: L10n.blockBrush
            case .square: L10n.squareBrush
            case .round: L10n.roundBrush
            }
        }
    }
    var shape: Shape = .rectangle
    var size: CGFloat = 32
}

struct ShapeStyle: Equatable {
    enum Kind: Int, CaseIterable {
        case rectangle, ellipse, polygon, freeform
        var usesContour: Bool { self == .polygon || self == .freeform }
        var title: String {
            switch self {
            case .rectangle: L10n.rectangle
            case .ellipse: L10n.ellipseTool
            case .polygon: L10n.polygonTool
            case .freeform: L10n.freeformTool
            }
        }
        var icon: String {
            switch self {
            case .rectangle: "rectangle"
            case .ellipse: "oval"
            case .polygon: "pentagon"
            case .freeform: "lasso"
            }
        }
    }
    var kind: Kind = .rectangle
    var filled = false
}

enum TextStyle: String, CaseIterable {
    case underline = "u", bold = "b", italic = "i"

    var presentation: (icon: String, title: String) {
        switch self {
        case .underline: ("underline", L10n.textUnderline)
        case .bold: ("bold", L10n.textBold)
        case .italic: ("italic", L10n.textItalic)
        }
    }
}

// Text uses image pixels, independently of the drawing tools' stroke weights.
struct AnnotationFont: Equatable {
    static let sizes = 8...256
    var family: String?
    var size = 35
    var styles: Set<TextStyle> = []

    var resolved: NSFont {
        let pixels = CGFloat(size)
        let bold = styles.contains(.bold)
        guard let family, let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: pixels)
        else { return .systemFont(ofSize: pixels, weight: bold ? .bold : .semibold) }
        guard bold, let face = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.bold), size: pixels),
              face.familyName == font.familyName, face.fontDescriptor.symbolicTraits.contains(.bold) else { return font }
        return face
    }

    func attributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        let font = resolved
        var result: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if styles.contains(.underline) { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if styles.contains(.bold), !font.fontDescriptor.symbolicTraits.contains(.bold) { result[.strokeWidth] = -3.0 }
        // Slant the glyphs after font fallback. An italic face alone leaves CJK fallback runs upright.
        if styles.contains(.italic) { result[.obliqueness] = 0.2 }
        return result
    }
}

struct Mark: Equatable {
    var tool: Tool
    var points: [CGPoint]
    var color: NSColor = .systemRed
    var width: CGFloat = 5
    var shape = ShapeStyle()
    var corners = IndexSet()
    var lineStyle: LineStyle?
    var line: LineStyle { lineStyle ?? .standard(for: tool) }
    var opacity: CGFloat = 1
    var penTip: PenTip = .round
    // Effect marks keep their block size or blur radius independent of the brush.
    var effectBrush = EffectBrush()
    var usesSquareTip: Bool { tool == .pen ? penTip == .square : effectBrush.shape == .square }
    var brushSize: CGFloat? {
        if tool == .pen { return width }
        return tool.isEffect && effectBrush.shape != .rectangle ? effectBrush.size : nil
    }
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
        let box = points.dropFirst().reduce(CGRect(origin: points[0], size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }.standardized
        guard let diameter = brushSize else { return box }
        return box.insetBy(dx: -diameter/2, dy: -diameter/2)
    }
    var attributes: [NSAttributedString.Key: Any] {
        if tool == .number {
            return [.font: NSFont.systemFont(ofSize: width * 5, weight: .semibold), .foregroundColor: NSColor.white]
        }
        return textFont.attributes(color: color)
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
        let r = rect, a = points[0]
        g.setStrokeColor(color.cgColor)
        g.setFillColor(color.cgColor)
        g.setLineWidth(width)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        switch tool {
        case .crop:
            g.setLineDash(phase: 0, lengths: [10, 6])
            g.stroke(r)
        case .shape:
            switch shape.kind {
            case .rectangle: g.addRect(r)
            case .ellipse: g.addEllipse(in: r)
            case .polygon, .freeform:
                g.addPath(contourPath())
                g.drawPath(using: shape.filled && points.count >= 3 ? .eoFill : .stroke)
                return
            }
            g.drawPath(using: shape.filled ? .fill : .stroke)
        case .line, .arrow:
            if points.count > 1 { LineGeometry(line, points: points, width: width).draw(in: g) }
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
        case .pen, .blur, .mosaic:
            if tool == .pen { g.setAlpha(opacity) }
            if let diameter = brushSize {
                // Paint once through the whole stroke, even where it crosses itself.
                if usesSquareTip { g.addPath(squareBrushPath(radius: diameter/2)) }
                else if points.count == 1 { g.addEllipse(in: r) }
                else {
                    g.setLineWidth(diameter)
                    g.addLines(between: points)
                    g.replacePathWithStrokedPath()
                }
                g.clip()
            }
            if tool == .pen { g.fill(r); return }
            let image = CIImage(cgImage: original)
            let region = r.integral.intersection(image.extent)
            let area = region.intersection(g.boundingBoxOfClipPath.integral)
            guard !area.isEmpty else { return }
            // A moving brush must sample the same source at every drag event.
            let source = brushSize == nil ? image.cropped(to: region) : image
            let result = source.clampedToExtent().applyingFilter(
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
        let selection: IndexSet
        let inverseSelection: IndexSet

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

    private mutating func remember(selection: IndexSet = [], inverse: IndexSet = []) {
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
        remember(selection: [index], inverse: [state.marks.count])
        state.marks.append(copy)
    }

    // Only successive changes to one property on one mark share a snapshot.
    mutating func adjust(_ mark: Mark, at index: Int, group: UUID) {
        if group != undoGroup || past.last?.selection != [index] {
            remember(selection: [index], inverse: [index])
            undoGroup = group
        }
        state.marks[index] = mark
        if past.last?.state.marks[index] == mark {
            past.removeLast()
            endAdjustment()
        }
    }

    // Keep all members in paint order, including when duplicating a group.
    mutating func editGroup(_ indices: IndexSet, offset: CGPoint?, copy: Bool = false, group: UUID? = nil) -> IndexSet {
        let result = offset == nil ? IndexSet() :
            (copy ? IndexSet(integersIn: state.marks.count..<(state.marks.count+indices.count)) : indices)
        if group == nil || group != undoGroup || past.last?.selection != indices {
            remember(selection: indices, inverse: result)
            undoGroup = group
        }
        if let offset {
            for i in indices {
                let moved = state.marks[i].moved(dx: offset.x, dy: offset.y)
                if copy { state.marks.append(moved) } else { state.marks[i] = moved }
            }
        } else {
            for i in indices.reversed() { state.marks.remove(at: i) }
        }
        return result
    }

    @discardableResult mutating func undo() -> IndexSet {
        endAdjustment()
        guard let previous = past.popLast() else { return [] }
        future.append(previous.inverse(state))
        state = previous.state
        return previous.selection
    }
    @discardableResult mutating func redo() -> IndexSet {
        endAdjustment()
        guard let next = future.popLast() else { return [] }
        past.append(next.inverse(state))
        state = next.state
        return next.selection
    }

    func draw(in g: CGContext, draft: Mark? = nil, replacing index: Int? = nil, overlay: Bool = false,
              moving: IndexSet = [], by offset: CGPoint = .zero, copy: Bool = false) {
        g.saveGState()
        defer { g.restoreGState() }
        state.frame.draw(g, crop: state.crop)
        if !overlay { g.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height)) }
        g.clip(to: state.crop)
        if let mask { g.addPath(mask); g.clip() }
        // Preserve stacking order while dragging an existing mark.
        for (i, saved) in state.marks.enumerated() {
            guard var mark = i == index ? draft : saved else { continue }
            if !copy && offset != .zero && moving.contains(i) { mark = saved.moved(dx: offset.x, dy: offset.y) }
            if mark.rect.insetBy(dx: -mark.width * 6, dy: -mark.width * 6).intersects(g.boundingBoxOfClipPath) {
                mark.draw(g, original: original)
            }
        }
        if copy, offset != .zero {
            for i in moving { state.marks[i].moved(dx: offset.x, dy: offset.y).draw(g, original: original) }
        }
        if index == nil { draft?.draw(g, original: original) }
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
