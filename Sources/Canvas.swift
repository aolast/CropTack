import AppKit

final class Canvas: NSView {
    // Only saved layers have stable indices. Keep their filtered pixels during
    // a drag, and drop them on every document edit, undo or replacement.
    private let effectCache = NSCache<NSNumber, CGImage>()
    var model: Markup {
        didSet { effectCache.removeAllObjects() }
    }
    var overlay = false
    // Remember individual drawing styles across editors without retaining images.
    private static var styles = [Tool: (NSColor, CGFloat)]()
    private(set) var lineStyle: LineStyle
    private static var preferredShape = ShapeStyle()
    var shape = Canvas.preferredShape
    private static var preferredBadge = BadgeStyle()
    var badge = Canvas.preferredBadge
    private static var preferredOpacity: CGFloat = 1
    var opacity = Canvas.preferredOpacity {
        didSet { if opacity != oldValue && tool == .pen { window?.invalidateCursorRects(for: self) } }
    }
    private static var preferredPenTip = PenTip.round
    var penTip = Canvas.preferredPenTip {
        didSet { if penTip != oldValue && tool == .pen { window?.invalidateCursorRects(for: self) } }
    }
    private static var preferredEffectBrush = EffectBrush()
    private(set) var effectBrush = Canvas.preferredEffectBrush {
        didSet { if effectBrush != oldValue && tool.isEffect { window?.invalidateCursorRects(for: self) } }
    }
    private static var preferredFont = AnnotationFont()
    var textFont = Canvas.preferredFont
    private(set) var input: AnnotationText?
    private var activeTool: Tool
    var tool: Tool {
        get { activeTool }
        set {
            finishEditing()
            activeTool = newValue
            if tool.isLine { lineStyle = .preferred(for: tool) }
            if tool == .shape { shape = Self.preferredShape }
            if tool == .number { badge = Self.preferredBadge }
            if tool == .pen {
                opacity = Self.preferredOpacity
                penTip = Self.preferredPenTip
            }
            if tool.isEffect { effectBrush = Self.preferredEffectBrush }
            if tool == .text { textFont = Self.preferredFont }
            (color, stroke) = Self.styles[tool] ?? (.systemRed, 5)
            clear()
            window?.invalidateCursorRects(for: self)
        }
    }
    var color = NSColor.systemRed {
        didSet { if color != oldValue && tool == .pen { window?.invalidateCursorRects(for: self) } }
    }
    var stroke: CGFloat = 5 {
        didSet { if stroke != oldValue && tool == .pen { window?.invalidateCursorRects(for: self) } }
    }
    var changed: (() -> Void)?
    private(set) var draft: Mark?
    // Confirmed vertices are separate from the cursor preview and never include it on export.
    private var vertices = [CGPoint]()
    private var removedVertices = [CGPoint]()
    private var vertexTracking: NSTrackingArea?
    private weak var previewWindow: NSWindow?
    var placingPoints: Bool { !vertices.isEmpty }
    private var placingPolygon: Bool { draft?.isPolygon == true }
    var drawingShape: ShapeStyle.Kind? { tool == .shape && !hasSelection ? shape.kind : nil }
    var canRedo: Bool { placingPoints ? !removedVertices.isEmpty : model.canRedo }
    var pathRoute: LineStyle.Route? { styleTool.isLine ? lineStyle.route : nil }
    private var selected: Int?
    private var pickedLayer = false
    private var nudgeGroup: UUID?
    private var group = IndexSet()
    private var groupOffset = CGPoint.zero
    private var marquee: (origin: CGPoint, box: CGRect, previous: IndexSet)?
    private var toggleOnClick: IndexSet?
    private var alignment: MarkAlignment?
    private var alignmentStyle = AlignmentPreferences()
    private var guides = [MarkAlignment.Guide]()
    private var duplicateOrigin: CGPoint?
    private var temporaryTool: Tool?
    private var restoreOnRelease = false
    private var straightStart: Int?
    private var brushMoved = false
    private var originalFont: AnnotationFont?
    var hasSelection: Bool { selected != nil || !group.isEmpty }
    var selection: IndexSet { selected.map { [$0] } ?? group }
    var board = NSPasteboard.general
    var pickedColor: ((String) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private var start: CGPoint?
    private var drag: MarkDrag? {
        didSet { if drag?.grip == .move { alignmentStyle = AlignmentPreferences() } }
    }
    private var drawingBox = false
    private var draftEffects = [CGRect]()
    private var pointer: CGPoint?
    private var copying = false
    // Keep subsequent freehand movement relative to the last snapped tip.
    private var brushOffset = CGPoint.zero
    private var preserveOverlay = false
    private var movingBox: (pointer: CGPoint, origin: CGPoint, points: [CGPoint])?
    private var fontGroup: UUID?
    private var canDrawBox: Bool {
        tool == .crop || (tool == .shape && !shape.kind.usesContour) ||
            (tool.isEffect && effectBrush.shape == .rectangle)
    }
    private var previewModifiers: NSEvent.ModifierFlags = []
    var selectedMark: Mark? {
        guard let selected, model.state.marks.indices.contains(selected) else { return nil }
        return draft ?? model.state.marks[selected]
    }
    var styleTool: Tool { input != nil ? .text : selectedMark?.tool ?? tool }
    var isTextStyle: Bool { styleTool == .text }
    var usesBrush: Bool { sizeField == .brush }
    var pixelWidth: CGFloat {
        get { styleTool.isEffect ? effectBrush.size : stroke }
        set {
            if styleTool.isEffect { effectBrush.size = newValue }
            else { stroke = newValue }
        }
    }
    var sizeField: PixelField? {
        switch styleTool {
        case .text: .font
        case .shape: shape.filled ? nil : .stroke
        case .line, .arrow: .stroke
        case .pen: .brush
        case .mosaic, .blur: effectBrush.shape == .rectangle ? nil : .brush
        case .number, .select, .crop, .picker: nil
        }
    }
    private var pointSize: CGFloat { abs(convert(CGSize(width: 1, height: 0), from: nil).width) }
    private var controls: MarkControls? {
        guard let box = input?.box ?? selectedMark?.rect else { return nil }
        return MarkControls(box: box, mark: selectedMark, unit: pointSize)
    }

    // Hit test the marks in paint order, with hollow interiors as a fallback
    // only in pointer mode. This leaves room to draw inside another rectangle.
    private func hitMark(at p: CGPoint, picking: Bool) -> Int? {
        if !picking && (usesBrush || tool == .crop || tool == .picker) { return nil }
        let marks = model.state.marks, tolerance = 3*pointSize
        var interior: Int?
        for i in marks.indices.reversed() {
            let mark = marks[i]
            if !picking && mark.tool != tool { continue }
            if !picking && tool.isEffect && mark.effectBrush.shape != effectBrush.shape { continue }
            if mark.hits(p, tolerance: tolerance, interior: false) { return i }
            if picking && interior == nil && mark.tool == .shape &&
                mark.hits(p, tolerance: tolerance, interior: true) { interior = i }
        }
        return interior
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if input != nil, bounds.contains(p), model.state.crop.contains(p), controls?.grip(at: p) != nil { return self }
        return super.hitTest(point)
    }

    private var cachedTip: (shape: PenTip, size: CGFloat, color: NSColor, opacity: CGFloat, cursor: NSCursor)?
    private var penCursor: NSCursor {
        // Convert source pixels through both the image scale and the pin's magnification.
        let size = max(4, stroke / pointSize)
        let shape = penTip
        if let cachedTip, cachedTip.shape == shape, cachedTip.size == size,
           cachedTip.color == color, cachedTip.opacity == opacity { return cachedTip.cursor }
        let ink = color.cgColor, alpha = opacity
        let radius = ceil(size / 2)
        let image = NSImage(size: CGSize(width: 2*radius, height: 2*radius), flipped: false) { bounds in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.setFillColor(ink)
            g.setAlpha(alpha)
            let margin = (bounds.width - size)/2
            let box = bounds.insetBy(dx: margin, dy: margin)
            if shape == .round { g.fillEllipse(in: box) }
            else { g.fill(box) }
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: CGPoint(x: radius, y: radius))
        cachedTip = (shape, size, color, opacity, cursor)
        return cursor
    }

    var drawingBrush: Bool { start != nil && draft?.brushSize != nil }
    private var effectCursor: (brush: EffectBrush, size: CGFloat, cursor: NSCursor)?
    private var drawingCursor: NSCursor {
        if tool == .pen { return penCursor }
        guard tool.isEffect, effectBrush.shape != .rectangle else { return .crosshair }
        let size = max(4, effectBrush.size / pointSize)
        if let effectCursor, effectCursor.brush == effectBrush, effectCursor.size == size { return effectCursor.cursor }
        let radius = ceil(size / 2) + 2
        let round = effectBrush.shape == .round
        let image = NSImage(size: CGSize(width: radius * 2, height: radius * 2), flipped: false) { bounds in
            for (color, offset) in [(NSColor.black, -0.5), (.white, 0.5)] {
                color.setStroke()
                let margin = radius - size / 2 + offset
                let box = bounds.insetBy(dx: margin, dy: margin)
                (round ? NSBezierPath(ovalIn: box) : NSBezierPath(rect: box)).stroke()
            }
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: CGPoint(x: radius, y: radius))
        effectCursor = (effectBrush, size, cursor)
        return cursor
    }
    private static let transparentCursor = NSCursor(
        image: NSImage(size: CGSize(width: 16, height: 16), flipped: false) { _ in true }, hotSpot: .zero)

    // Keep the pointer and ink on the same canvas coordinate without moving the system mouse.
    private(set) var drawingCursorPoint: CGPoint?

    private func cursorFrame(at tip: CGPoint) -> CGRect {
        let cursor = drawingCursor, unit = pointSize
        let size = cursor.image.size, hot = cursor.hotSpot
        return CGRect(x: tip.x - hot.x*unit, y: tip.y - (size.height-hot.y)*unit,
                      width: size.width*unit, height: size.height*unit)
    }

    private func updateDrawingCursor(at tip: CGPoint?) {
        let old = drawingCursorPoint
        if old != tip {
            drawingCursorPoint = tip
            if let old { setNeedsDisplay(cursorFrame(at: old)) }
            if let tip { setNeedsDisplay(cursorFrame(at: tip)) }
            if old == nil || tip == nil { window?.invalidateCursorRects(for: self) }
        }
        if old != nil && tip == nil {
            if NSCursor.current === Self.transparentCursor { drawingCursor.set() }
        } else if window?.isVisible == true && (tip != nil || drawingBrush) {
            let cursor = tip == nil ? drawingCursor : Self.transparentCursor
            if NSCursor.current !== cursor { cursor.set() }
        }
    }

    func markCursor(at p: CGPoint) -> NSCursor? {
        if drawingCursorPoint != nil { return Self.transparentCursor }
        if placingPoints { return .crosshair }
        if let drag { return copying ? .dragCopy : drag.grip.cursor(dragging: true) }
        if drawingBrush { return drawingCursor }
        guard model.state.crop.contains(p) else { return nil }
        if let grip = controls?.grip(at: p) { return grip.cursor(dragging: false) }
        if let input, input.box.contains(p) { return .iBeam }
        if hitMark(at: p, picking: tool == .select) != nil { return .openHand }
        return tool == .pen || (tool.isEffect && usesBrush) ? drawingCursor : nil
    }

    init(_ model: Markup) {
        self.model = model
        let initial = Tool.preferredLine
        activeTool = initial
        lineStyle = .preferred(for: initial)
        (color, stroke) = Self.styles[initial] ?? (.systemRed, 5)
        super.init(frame: CGRect(origin: .zero, size: model.state.output.size))
        effectCache.totalCostLimit = 32 * 1024 * 1024
        bounds = model.state.output
        AppColor.accent.observe(self, #selector(refreshAccent))
    }
    @objc private func refreshAccent() { if hasSelection { needsDisplay = true } }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        if drawingCursorPoint != nil {
            addCursorRect(visibleRect, cursor: Self.transparentCursor)
            return
        }
        let cursor: NSCursor = tool == .select ? .arrow : drawingCursor
        addCursorRect(visibleRect, cursor: cursor)
        guard superview is PinEditing else { return }
        for mark in model.state.marks where tool == .select || tool == mark.tool {
            if tool.isEffect && mark.effectBrush.shape != effectBrush.shape { continue }
            guard !mark.hasEndpoints, !mark.usesContour, mark.brushSize == nil,
                  mark.rect.intersects(visibleRect) else { continue }
            addCursorRect(mark.rect.intersection(visibleRect), cursor: .openHand)
        }
        controls?.handles { c, grip in
            let r = CGRect(origin: c, size: .zero).insetBy(dx: -5*pointSize, dy: -5*pointSize)
            if r.intersects(visibleRect) { addCursorRect(r.intersection(visibleRect), cursor: grip.cursor(dragging: false)) }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            updateDrawingCursor(at: nil)
            stopPreviewEvents()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func stopPreviewEvents() {
        previewWindow?.acceptsMouseMovedEvents = false
        previewWindow = nil
    }

    func clear(keeping index: Int? = nil, group indices: IndexSet = []) {
        model.endAdjustment()
        if let vertexTracking {
            stopPreviewEvents()
            removeTrackingArea(vertexTracking)
            self.vertexTracking = nil
            vertices.removeAll()
            removedVertices.removeAll()
        }
        selected = index
        group = indices
        groupOffset = .zero
        marquee = nil
        toggleOnClick = nil
        alignment = nil
        guides = []
        duplicateOrigin = nil
        straightStart = nil
        brushMoved = false
        originalFont = nil
        pickedLayer = false
        nudgeGroup = nil
        drawingBox = false
        draftEffects = []
        drag = nil
        pointer = nil
        copying = false
        updateDrawingCursor(at: nil)
        brushOffset = .zero
        movingBox = nil
        preserveOverlay = false
        fontGroup = nil
        window?.invalidateCursorRects(for: self)
        draft = nil
        start = nil
        needsDisplay = true
        changed?()
    }
    func setFrameStyle(_ style: ImageFrame) {
        finishEditing()
        guard model.state.frame != style else { return }
        model.change { $0.frame = style }
        clear()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        model.draw(in: g, draft: draft, replacing: copying || (draft == nil && input == nil) ? nil : selected,
                   overlay: overlay, moving: group, by: groupOffset, copy: copying, effectCache: effectCache)
        if !group.isEmpty || marquee != nil || !guides.isEmpty {
            g.saveGState()
            g.clip(to: model.state.crop)
            let unit = pointSize
            g.setLineWidth(unit * alignmentStyle.width)
            g.setStrokeColor(AppColor.accent.color.cgColor)
            for guide in guides { guide.draw(in: g, unit: unit) }
            g.setLineWidth(unit)
            for i in group {
                let box = model.state.marks[i].rect.offsetBy(dx: groupOffset.x, dy: groupOffset.y)
                g.stroke(box.insetBy(dx: -4*unit, dy: -4*unit))
            }
            if let marquee {
                g.setFillColor(AppColor.accent.color.withAlphaComponent(DesignTokens.Color.hover).cgColor)
                g.fill(marquee.box)
                g.setLineDash(phase: 0, lengths: [4*unit, 3*unit])
                g.stroke(marquee.box)
            }
            g.restoreGState()
        }
        if placingPoints {
            g.saveGState()
            g.setFillColor(NSColor.white.cgColor)
            g.setStrokeColor(AppColor.accent.color.cgColor)
            let unit = pointSize
            g.setLineWidth(unit)
            for (i, point) in vertices.enumerated() {
                let radius = (placingPolygon && i == 0 ? 5 : 3)*unit
                let box = CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius)
                g.fillEllipse(in: box)
                g.strokeEllipse(in: box)
            }
            g.restoreGState()
        } else { controls?.draw(in: g, crop: model.state.crop) }
        if let tip = drawingCursorPoint { drawingCursor.image.draw(in: cursorFrame(at: tip)) }
    }
    private func beginText(_ mark: Mark) {
        var box = mark.rect
        if mark.text.isEmpty {
            let p = mark.points[0], line = ceil(CGFloat(mark.textFont.size) * 1.2)
            let top = min(model.state.crop.maxY, p.y + line * 0.7)
            box = CGRect(x: p.x, y: top - line, width: 220 * pointSize, height: line)
        }
        let editor = AnnotationText(mark, box: box, in: model.state.crop)
        input = editor
        editor.mount(on: self)
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (mark.text as NSString).length, length: 0))
        needsDisplay = true
        changed?()
    }

    func finishText(commit: Bool = true) {
        guard let editor = input else { return }
        input = nil
        var index = selected
        if commit, let mark = editor.result() {
            if let index {
                if mark != model.state.marks[index] { model.change { $0.marks[index] = mark } }
            } else {
                index = model.state.marks.count
                model.change { $0.marks.append(mark) }
            }
        }
        editor.superview?.removeFromSuperview()
        editor.removeFromSuperview()
        window?.makeFirstResponder((superview as? SelectionView) ?? self)
        if let index { selectMark(index) }
        else { clear() }
    }

    func finishEditing(commit: Bool = true) {
        finishText(commit: commit)
        // Keyboard output can arrive before mouse-up. Commit the visible tip once.
        if start != nil, let draft, draft.brushSize != nil || draft.tool.isEffect {
            if commit { finishDrawing() } else { clear() }
            return
        }
        guard placingPoints else { return }
        if commit, vertices.count >= 2, var mark = draft, !mark.isPolygon || Mark.spansArea(vertices) {
            mark.points = vertices
            model.change { $0.marks.append(mark) }
            clear(keeping: model.state.marks.count-1)
        } else { clear() }
    }

    private func beginPath(_ mark: Mark, at origin: CGPoint) {
        updateDrawingCursor(at: nil)
        start = nil
        vertices = [origin]
        draft = mark
        draft?.points = vertices
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self)
        // Capture overlays already receive moves. Enable them on a pin only while placing points.
        if let window, !window.acceptsMouseMovedEvents {
            previewWindow = window
            window.acceptsMouseMovedEvents = true
        }
        addTrackingArea(area)
        vertexTracking = area
        needsDisplay = true
        changed?()
    }

    private func path(to endpoint: CGPoint) -> [CGPoint] {
        if placingPolygon || lineStyle.route == .polyline { return vertices + [endpoint] }
        return lineStyle.vertices(from: vertices[0], to: endpoint, in: model.state.crop)
    }

    private func vertex(at p: CGPoint, snap: Bool) -> CGPoint? {
        guard let last = vertices.last else { return nil }
        let q = snap ? MarkDrag.snapped(p, from: last) : p
        return hypot(q.x-last.x, q.y-last.y) > 1 ? q : nil
    }

    private func previewVertex(_ point: CGPoint?) {
        guard let old = draft else { return }
        updateDrawingCursor(at: previewModifiers.contains(.shift) ? point : nil)
        let points = point.map { path(to: $0) } ?? vertices
        guard old.points != points else { return }
        draft?.points = points
        let pad = max(6*pointSize, stroke*6)
        if placingPolygon || lineStyle.route == .curve {
            setNeedsDisplay(old.rect.union(draft!.rect).insetBy(dx: -pad, dy: -pad))
            return
        }
        let last = vertices.last!
        var dirty = CGRect(origin: last, size: .zero)
        for p in [old.points.last!, points.last!] { dirty = dirty.union(CGRect(origin: p, size: .zero)) }
        setNeedsDisplay(dirty.insetBy(dx: -pad, dy: -pad))
    }

    override func mouseMoved(with event: NSEvent) {
        guard placingPoints else { super.mouseMoved(with: event); return }
        let p = convert(event.locationInWindow, from: nil)
        pointer = p
        previewModifiers = event.modifierFlags
        previewVertex(model.state.crop.contains(p) ? vertex(at: p, snap: previewModifiers.contains(.shift)) : nil)
    }

    override func mouseExited(with event: NSEvent) {
        if placingPoints { pointer = nil; previewVertex(nil) }
        else { super.mouseExited(with: event) }
    }

    func handlePathKey(_ event: NSEvent) -> Bool {
        guard placingPoints else { return false }
        switch event.keyCode {
        case 36, 76: finishEditing()
        case 53: clear()
        case 51, 117: removeVertex()
        default: return false
        }
        return true
    }

    private func removeVertex() {
        guard vertices.count > 1 else { clear(); return }
        updateDrawingCursor(at: nil)
        removedVertices.append(vertices.removeLast())
        draft?.points = vertices
        needsDisplay = true
        if removedVertices.count == 1 { changed?() }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard model.state.crop.contains(p) else { return }
        if placingPoints {
            let multiple = placingPolygon || lineStyle.route == .polyline
            if placingPolygon && vertices.count >= 3 && hypot(p.x-vertices[0].x, p.y-vertices[0].y) <= 6*pointSize {
                finishEditing()
                return
            }
            if multiple && event.clickCount >= 2 { finishEditing(); return }
            if let q = vertex(at: p, snap: event.modifierFlags.contains(.shift)) {
                if !multiple {
                    vertices = path(to: q)
                    finishEditing()
                    return
                }
                updateDrawingCursor(at: event.modifierFlags.contains(.shift) ? q : nil)
                vertices.append(q)
                if !removedVertices.isEmpty {
                    removedVertices.removeAll()
                    changed?()
                }
                draft?.points = vertices
                needsDisplay = true
            }
            return
        }
        if event.modifierFlags.contains(.command), input == nil {
            let layers = layers(at: p)
            guard !layers.isEmpty else { return }
            let step = event.modifierFlags.contains(.shift) ? -1 : 1
            let current = selected.flatMap { layers.firstIndex(of: $0) }
            let next = current.map { ($0 + step + layers.count) % layers.count } ?? 0
            pickLayer(layers[next])
            return
        }
        let previous = selection
        let repeatOrigin = duplicateOrigin
        let toggle = tool == .select && event.modifierFlags.contains(.shift) && event.clickCount == 1
        // Rapid taps and strokes starting on existing ink must keep painting.
        let picking = tool == .select || (!usesBrush && event.clickCount == 2)
        let forceNew = event.modifierFlags.contains(.option) && !picking
        let grip = controls?.grip(at: p)
        if event.clickCount == 1, let grip, let controls, !forceNew || input != nil {
            if toggle && grip == .move && input == nil { toggleOnClick = [] }
            if input != nil { originalFont = textFont }
            drag = MarkDrag(box: controls.box, start: p, grip: grip)
            grip.cursor(dragging: true).set()
            return
        }
        finishText()
        window?.makeFirstResponder((superview as? SelectionView) ?? self)
        let preferred = pickedLayer && selectedMark?.hits(p, tolerance: 3*pointSize, interior: true) == true
        if !forceNew, let index = preferred ? selected : hitMark(at: p, picking: picking) {
            let mark = model.state.marks[index]
            if tool != .select && tool != mark.tool { tool = .select }
            if !group.contains(index) || event.clickCount == 2 {
                selectMark(index)
                if previous == [index] { duplicateOrigin = repeatOrigin }
            }
            if toggle { toggleOnClick = previous.symmetricDifference([index]) }
            pickedLayer = preferred
            if mark.tool == .text, event.clickCount == 2 { beginText(mark) }
            else {
                drag = MarkDrag(box: group.isEmpty ? mark.rect : selectionBounds, start: p, grip: .move)
                NSCursor.closedHand.set()
            }
            return
        }
        let overlay = forceNew && canDrawBox && (grip != nil || hitMark(at: p, picking: false) != nil)
        clear()
        if picking {
            if tool == .select && event.clickCount == 1 {
                marquee = (p, CGRect(origin: p, size: .zero), toggle ? previous : [])
            }
            return
        }
        preserveOverlay = overlay
        var mark = Mark(tool: tool, points: [p])
        applyStyle(to: &mark)
        if tool.isLine { mark.lineStyle = lineStyle }
        if mark.isPolygon || (tool.isLine && lineStyle.route == .polyline) {
            beginPath(mark, at: p)
            return
        }
        if usesBrush, window?.isVisible == true { drawingCursor.set() }
        switch tool {
        case .picker:
            if let hex = model.hex(at: p) {
                board.clearContents()
                board.setString(hex, forType: .string)
                pickedColor?(hex)
            }
        case .text:
            beginText(mark)
            start = p
            drawingBox = true
        case .number:
            if event.modifierFlags.contains(.shift),
               let last = model.state.marks.last(where: { $0.tool == .number })?.points.first {
                mark.points = [abs(p.x-last.x) >= abs(p.y-last.y)
                    ? CGPoint(x: p.x, y: last.y) : CGPoint(x: last.x, y: p.y)]
            }
            mark.text = String(1 + (model.state.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0))
            model.change { $0.marks.append(mark) }
            clear(keeping: model.state.marks.count - 1)
        default:
            start = p
            pointer = p
            previewModifiers = event.modifierFlags
            // Measure saved strokes just once per drag, including long brush paths.
            if tool.isLine || canDrawBox {
                draftEffects = model.state.marks.compactMap { $0.tool.isEffect ? $0.rect.integral : nil }
            }
            draft = mark
        }
    }
    private var selectionBounds: CGRect {
        selection.reduce(CGRect.null) { $0.union(model.state.marks[$1].rect) }
    }

    private func selectIndices(_ indices: IndexSet) {
        if indices.count == 1, let index = indices.first { selectMark(index); return }
        clear(group: indices)
    }

    private func restoreTool() {
        if let temporaryTool { tool = temporaryTool }
        temporaryTool = nil
        restoreOnRelease = false
    }

    func handleGestureKey(_ event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 53, input == nil, !placingPoints,
           drag != nil || marquee != nil || start != nil {
            let restore = marquee?.previous ?? selection
            selectIndices(restore)
            if restoreOnRelease { restoreTool() }
            NSCursor.arrow.set()
            return true
        }
        if event.keyCode == 9, input == nil, !placingPoints, !drawingBox,
           (window?.firstResponder as? NSTextView)?.isFieldEditor != true {
            if event.type == .keyUp, temporaryTool != nil {
                if drag == nil && marquee == nil { restoreTool() } else { restoreOnRelease = true }
                return true
            }
            if event.type == .keyDown && event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               tool != .select, start == nil, drag == nil, !event.isARepeat {
                temporaryTool = tool
                tool = .select
                return true
            }
        }
        guard event.keyCode == 49, let start, canDrawBox, let pointer, let draft else { return false }
        if event.type == .keyUp {
            movingBox = nil
            updateDrag(at: pointer, flags: event.modifierFlags)
        } else if !event.isARepeat {
            movingBox = (pointer, start, draft.points)
        }
        return true
    }

    func handleFontKey(_ event: NSEvent) -> Bool {
        guard isTextStyle, input != nil || hasSelection, canAdjustStyle, !placingPoints,
              (window?.firstResponder as? NSTextView)?.isFieldEditor != true else { return false }
        let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
        guard flags == .command || flags == [.shift, .command] else { return false }
        let delta: Int
        switch event.charactersIgnoringModifiers {
        case "=", "+": delta = 1
        case "-" where flags == .command: delta = -1
        default: return false
        }
        let size = PixelField.font.steps.adjusted(textFont.size, ticks: delta, fast: false)
        guard size != textFont.size else { return true }
        if !event.isARepeat || fontGroup == nil { fontGroup = UUID() }
        textFont.size = size
        restyle(group: fontGroup)
        if input != nil || !hasSelection { changed?() }
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        if placingPoints { mouseMoved(with: event); return }
        guard start != nil || drag != nil || marquee != nil else { return }
        autoscroll(with: event)
        if let marquee {
            let p = convert(event.locationInWindow, from: nil)
            self.marquee?.box = CGRect(origin: marquee.origin, size: .zero).union(CGRect(origin: p, size: .zero))
            setNeedsDisplay(marquee.box.union(self.marquee!.box).insetBy(dx: -pointSize, dy: -pointSize))
            return
        }
        updateDrag(at: convert(event.locationInWindow, from: nil), flags: event.modifierFlags)
    }

    // A modifier event has no reliable pointer location. Reuse the last image
    // coordinate without autoscrolling or committing another edit.
    func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        guard let pointer, !flags.symmetricDifference(previewModifiers).intersection([.shift, .option, .control]).isEmpty else { return }
        if placingPoints {
            previewModifiers = flags
            previewVertex(model.state.crop.contains(pointer) ? vertex(at: pointer, snap: flags.contains(.shift)) : nil)
        } else if drag != nil || start != nil {
            updateDrag(at: pointer, flags: flags)
        }
    }

    private func scaledFont(_ font: AnnotationFont, drag: MarkDrag, rect: CGRect, snap: Bool) -> AnnotationFont {
        guard snap, case .edge(let x, let y) = drag.grip, x != 0, y != 0, drag.box.width > 0 else { return font }
        var result = font
        let size = Int((CGFloat(font.size) * rect.width / drag.box.width).rounded())
        result.size = min(AnnotationFont.sizes.upperBound, max(AnnotationFont.sizes.lowerBound, size))
        return result
    }

    private func updateDrag(at point: CGPoint, flags: NSEvent.ModifierFlags) {
        let previous = pointer ?? point
        pointer = point
        previewModifiers = flags
        var p = point
        let snap = flags.contains(.shift)
        if let drag {
            let unit = pointSize, crop = model.state.crop
            if drag.grip == .move {
                var offset = drag.offset(to: p, snap: snap)
                let oldGuides = guides
                guides = []
                if tool == .select, input == nil, alignmentStyle.distance > 0, !flags.contains(.control),
                   model.state.marks.count > selection.count, hypot(offset.x, offset.y) > 3*unit {
                    if alignment == nil {
                        let moving = selection
                        alignment = MarkAlignment(model.state.marks.enumerated().compactMap { i, mark in
                            moving.contains(i) || !mark.rect.intersects(crop) ? nil : mark.rect
                        })
                    }
                    (offset, guides) = alignment!.align(drag.box, by: offset, locked: snap, tolerance: alignmentStyle.distance*unit)
                    p = CGPoint(x: drag.start.x+offset.x, y: drag.start.y+offset.y)
                }
                for guide in oldGuides + guides {
                    let area = CGRect(origin: guide.a, size: .zero).union(CGRect(origin: guide.b, size: .zero))
                    setNeedsDisplay(area.insetBy(dx: -5*unit, dy: -5*unit))
                }
                if !group.isEmpty {
                    guard drag.box.offsetBy(dx: offset.x, dy: offset.y).intersects(crop) else { return }
                    let copy = flags.contains(.option) && offset != .zero
                    if copy != copying { (copy ? NSCursor.dragCopy : NSCursor.closedHand).set() }
                    for i in group {
                        let mark = model.state.marks[i]
                        let pad = max(6*unit, mark.width * (mark.hasEndpoints ? 6 : 1))
                        let area = mark.rect.insetBy(dx: -pad, dy: -pad)
                        if copy != copying { redrawMark(area, at: i) }
                        redrawMark(area.offsetBy(dx: groupOffset.x, dy: groupOffset.y), at: i)
                        redrawMark(area.offsetBy(dx: offset.x, dy: offset.y), at: i)
                    }
                    groupOffset = offset
                    copying = copy
                    return
                }
            }
            let centered = flags.contains(.option)
            let rect = drag.rect(to: p, minimum: 16*unit, snap: snap, centered: centered)
            if isTextStyle {
                let visible = rect.intersection(crop), original = drag.box.intersection(crop)
                guard !visible.isEmpty, visible.width >= min(8*unit, original.width),
                      visible.height >= min(8*unit, original.height) else { return }
            }
            if let input {
                if let originalFont {
                    let font = scaledFont(originalFont, drag: drag, rect: rect, snap: snap)
                    if font != textFont {
                        textFont = font
                        input.restyle(color: color, textFont: font)
                    }
                }
                input.setBox(rect, fixedHeight: drag.fixesHeight)
            } else if let selected {
                let source = model.state.marks[selected]
                let old = draft ?? source
                var mark: Mark
                if source.tool == .text {
                    mark = old
                    let font = scaledFont(source.textFont, drag: drag, rect: rect, snap: snap)
                    if mark.textFont != font {
                        mark.textFont = font
                        mark.typeset = nil
                    }
                    if drag.fixesHeight { mark.textHeight = rect.height }
                    mark.layoutText(in: rect)
                } else {
                    if case .endpoint = drag.grip {
                        p.x = min(crop.maxX, max(crop.minX, p.x))
                        p.y = min(crop.maxY, max(crop.minY, p.y))
                    }
                    mark = drag.transform(source, to: p, unit: unit, snap: snap, centered: centered)
                    let extent = mark.brushSize == nil ? mark.rect.insetBy(dx: -mark.width/2, dy: -mark.width/2) : mark.rect
                    guard extent.intersects(crop) else { return }
                }
                let copy = tool == .select && drag.grip == .move && flags.contains(.option) && mark != source
                if copying != copy {
                    copying = copy
                    redrawMark(source.rect.insetBy(dx: -max(12*unit,source.width*6), dy: -max(12*unit,source.width*6)), at: selected)
                    (copy ? NSCursor.dragCopy : drag.grip.cursor(dragging: true)).set()
                }
                draft = mark
                redrawMark(mark.redrawBounds(from: old, unit: unit), at: selected)
            }
            return
        }
        guard let start else { return }
        if drawingBox {
            let w = abs(p.x-start.x), h = abs(p.y-start.y)
            if max(w,h) > 4*pointSize {
                let width = max(16*pointSize, w), height = max(16*pointSize, h)
                let box = CGRect(x: p.x < start.x ? start.x - width : start.x,
                                 y: p.y > start.y ? start.y : start.y - height, width: width, height: height)
                input?.setBox(box, fixedHeight: h >= 12*pointSize)
            }
            return
        }
        if let move = movingBox {
            let crop = model.state.crop
            let area = CGRect(origin: move.points[0], size: .zero).union(CGRect(origin: move.points.last!, size: .zero))
            let dx = min(crop.maxX-area.maxX, max(crop.minX-area.minX, p.x-move.pointer.x))
            let dy = min(crop.maxY-area.maxY, max(crop.minY-area.minY, p.y-move.pointer.y))
            self.start = CGPoint(x: move.origin.x+dx, y: move.origin.y+dy)
            previewGeometry(move.points.map { CGPoint(x: $0.x+dx, y: $0.y+dy) })
            return
        }
        if drawingBrush {
            previewStroke(at: point, previous: previous, snap: snap)
            return
        }
        p.x = min(model.state.crop.maxX, max(model.state.crop.minX, p.x))
        p.y = min(model.state.crop.maxY, max(model.state.crop.minY, p.y))
        if tool == .shape && shape.kind == .freeform {
            if !snap { straightStart = nil }
            guard let tail = draft?.points.suffix(2), let last = tail.last,
                  hypot(p.x-last.x, p.y-last.y) >= pointSize else { return }
            // Only the last curve and the closing edge change as the hand moves.
            var dirty = CGRect(origin: start, size: .zero)
            for q in tail { dirty = dirty.union(CGRect(origin: q, size: .zero)) }
            if snap, let index = straightStart {
                draft?.points[index+1] = p
            } else {
                if snap, let count = draft?.points.count {
                    straightStart = count-1
                    draft?.corners.insert(integersIn: (count-1)...count)
                }
                draft?.points.append(p)
            }
            let pad = stroke/2 + 2*pointSize
            setNeedsDisplay(dirty.union(CGRect(origin: p, size: .zero)).insetBy(dx: -pad, dy: -pad))
            return
        } else if canDrawBox {
            let centered = flags.contains(.option) && !preserveOverlay && tool == .shape
            var dx = p.x-start.x, dy = p.y-start.y
            if centered {
                let crop = model.state.crop
                let w = min(start.x-crop.minX, crop.maxX-start.x)
                let h = min(start.y-crop.minY, crop.maxY-start.y)
                dx = min(w, max(-w, dx))
                dy = min(h, max(-h, dy))
            }
            if snap {
                let d = min(abs(dx), abs(dy))
                dx = dx < 0 ? -d : d
                dy = dy < 0 ? -d : d
            }
            previewGeometry([centered ? CGPoint(x: start.x-dx, y: start.y-dy) : start,
                             CGPoint(x: start.x+dx, y: start.y+dy)])
        } else if tool.isLine {
            if snap { p = MarkDrag.snapped(p, from: start) }
            updateDrawingCursor(at: snap ? p : nil)
            previewGeometry(lineStyle.vertices(from: start, to: p, in: model.state.crop))
        }
    }

    private func previewGeometry(_ points: [CGPoint]) {
        let old = draftEffects.isEmpty ? nil : draft
        draft?.points = points
        guard let old, let draft else { needsDisplay = true; return }
        setNeedsDisplay(draft.redrawBounds(from: old, unit: pointSize, effects: draftEffects))
    }

    private func previewStroke(at point: CGPoint, previous: CGPoint, snap: Bool) {
        guard let last = draft?.points.last, let count = draft?.points.count else { return }
        if point != previous { brushMoved = true }
        if snap {
            if straightStart == nil { straightStart = count - 1 }
        } else if straightStart != nil {
            // Shift-up may first arrive with a drag or mouse-up. Keep that event's movement.
            brushOffset = CGPoint(x: last.x - previous.x, y: last.y - previous.y)
            straightStart = nil
        }
        let crop = model.state.crop
        var end = CGPoint(x: min(crop.maxX, max(crop.minX, point.x + brushOffset.x)),
                          y: min(crop.maxY, max(crop.minY, point.y + brushOffset.y)))
        var dirty = CGRect(origin: last, size: .zero)
        if let index = straightStart, let anchor = draft?.points[index] {
            end = MarkDrag.snapped(end, from: anchor)
            if end != last {
                // Only the preview endpoint can move. Earlier sections are already fixed.
                if count > index + 1 { draft?.points.removeLast() }
                if end != anchor { draft?.points.append(end) }
                dirty = dirty.union(CGRect(origin: anchor, size: .zero))
            }
        } else if end != last { draft?.points.append(end) }

        updateDrawingCursor(at: snap || brushOffset != .zero ? end : nil)
        guard end != last else { return }
        let pad = (draft?.brushSize ?? stroke)/2 + 2*pointSize
        setNeedsDisplay(dirty.union(CGRect(origin: end, size: .zero)).insetBy(dx: -pad, dy: -pad))
    }

    override func mouseUp(with event: NSEvent) {
        defer { if restoreOnRelease { restoreTool() } }
        if let marquee {
            mouseDragged(with: event)
            let box = self.marquee!.box
            var indices = marquee.previous
            if max(box.width, box.height) > 2*pointSize {
                for (i, mark) in model.state.marks.enumerated() where box.contains(mark.rect) {
                    indices.insert(i)
                }
            }
            selectIndices(indices)
            return
        }
        if drawingBox {
            mouseDragged(with: event)
            drawingBox = false
            start = nil
            window?.invalidateCursorRects(for: self)
            return
        }
        if let drag {
            let p = convert(event.locationInWindow, from: nil)
            if let toggleOnClick, hypot(p.x-drag.start.x, p.y-drag.start.y) < 2*pointSize {
                selectIndices(toggleOnClick)
                NSCursor.openHand.set()
                return
            }
            if p != drag.start || draft != nil || groupOffset != .zero { mouseDragged(with: event) }
            toggleOnClick = nil
            alignment = nil
            guides = []
            if !group.isEmpty {
                let origin = copying ? drag.box.origin : duplicateOrigin
                if groupOffset != .zero {
                    let indices = model.editGroup(group, offset: groupOffset, copy: copying)
                    selectIndices(indices)
                    duplicateOrigin = origin
                } else { self.drag = nil; copying = false; pointer = nil; needsDisplay = true }
                NSCursor.openHand.set()
                return
            }
            self.drag = nil
            pointer = nil
            if let draft, let selected, draft != model.state.marks[selected] {
                if copying {
                    model.duplicate(draft, from: selected)
                    selectMark(model.state.marks.count - 1)
                    duplicateOrigin = drag.box.origin
                    pickedLayer = true
                } else {
                    model.change { $0.marks[selected] = draft }
                    stroke = draft.width
                    if draft.tool == .text { textFont = draft.textFont }
                    if draft.tool.isEffect { effectBrush = draft.effectBrush }
                }
            }
            copying = false
            draft = nil
            window?.invalidateCursorRects(for: self)
            drag.grip.cursor(dragging: false).set()
            needsDisplay = true
            changed?()
            return
        }
        guard let origin = start else { return }
        if tool.isLine, let draft {
            // A click fixes the first endpoint. Longer drags still draw in one gesture.
            let p = convert(event.locationInWindow, from: nil)
            if hypot(p.x-origin.x, p.y-origin.y) <= 2*pointSize {
                beginPath(draft, at: origin)
                return
            }
        }
        mouseDragged(with: event)
        finishDrawing()
    }

    private func finishDrawing() {
        guard let origin = start, var mark = draft else { return }
        start = nil
        draft = nil
        if mark.tool == .pen, previewModifiers.contains(.shift), !brushMoved,
           let last = model.state.marks.last(where: { $0.tool == .pen })?.points.last, last != origin {
            mark.points = [last, origin]
        }
        if mark.tool == .crop {
            var area = mark.rect.integral.intersection(model.state.crop)
            if previewModifiers.contains(.shift) {
                let side = min(area.width, area.height)
                area.size = CGSize(width: side, height: side)
            }
            if area.width >= 2 && area.height >= 2 {
                model.change { $0.crop = area }
            }
        } else if mark.hasDrawableExtent {
            model.change { $0.marks.append(mark) }
            if mark.brushSize == nil { selected = model.state.marks.count - 1 }
        }
        clear(keeping: selected)
    }

    // New marks and edits share these attributes. Line routes and endpoints
    // change geometry and are handled separately by the line editing commands.
    private func applyStyle(to mark: inout Mark) {
        mark.color = color
        mark.width = stroke
        switch mark.tool {
        case .shape: mark.shape = shape
        case .pen:
            mark.opacity = opacity
            mark.penTip = penTip
        case .mosaic, .blur: mark.effectBrush = effectBrush
        case .text: mark.textFont = textFont
        case .number: mark.badge = badge
        case .line, .arrow, .select, .crop, .picker: break
        }
    }

    private func selectMark(_ index: Int) {
        let mark = model.state.marks[index]
        (color, stroke) = (mark.color, mark.width)
        if mark.tool == .text { textFont = mark.textFont }
        if mark.hasEndpoints { lineStyle = mark.line }
        if mark.tool == .shape { shape = mark.shape }
        if mark.tool == .number { badge = mark.badge }
        if mark.tool == .pen {
            opacity = mark.opacity
            penTip = mark.penTip
        }
        if mark.tool.isEffect { effectBrush = mark.effectBrush }
        clear(keeping: index)
    }

    func toggleTextStyle(_ style: TextStyle) {
        guard isTextStyle, canAdjustStyle else { return }
        if let input {
            input.undoManager?.registerUndo(withTarget: input) { editor in
                editor.owner?.toggleTextStyle(style)
            }
        }
        textFont.styles.formSymmetricDifference([style])
        restyle(group: UUID())
        if input != nil || !hasSelection { changed?() }
    }

    func restyle(restoreFocus: Bool = true, group: UUID? = nil) {
        if tool == .text && isTextStyle { Self.preferredFont = textFont }
        if let input {
            if selected == nil { Self.styles[.text] = (color, stroke) }
            input.restyle(color: color, textFont: textFont)
            if restoreFocus { window?.makeFirstResponder(input) }
            return
        }
        if tool != .select && styleTool == tool {
            Self.styles[tool] = (color, stroke)
            if tool == .shape { Self.preferredShape = shape }
            if tool == .number { Self.preferredBadge = badge }
            if tool == .pen {
                Self.preferredOpacity = opacity
                Self.preferredPenTip = penTip
            }
            if tool.isEffect { Self.preferredEffectBrush = effectBrush }
        }
        if placingPoints, var mark = draft {
            applyStyle(to: &mark)
            draft = mark
            needsDisplay = true
        }
        if let selected {
            var mark = model.state.marks[selected]
            applyStyle(to: &mark)
            if mark.tool == .text {
                let box = model.state.marks[selected].rect
                mark.typeset = nil
                mark.layoutText(in: box)
            }
            guard mark != model.state.marks[selected] else { return }
            replaceMark(mark, at: selected, group: group)
        }
    }
    // A change below an effect can alter the whole block or blur, including
    // pixels beyond the edited mark. Propagate that damage in paint order.
    private func redrawMark(_ area: CGRect, at index: Int) {
        var dirty = area
        for mark in model.state.marks.dropFirst(index + 1) where mark.tool.isEffect {
            let region = mark.rect.integral.intersection(model.state.crop)
            if !region.isEmpty && mark.effectInput(for: region, crop: model.state.crop).intersects(dirty) {
                dirty = dirty.union(region)
            }
        }
        setNeedsDisplay(dirty)
    }

    private func replaceMark(_ mark: Mark, at index: Int, group: UUID?, positionOnly: Bool = false) {
        let history = (model.canUndo, model.canRedo)
        let old = model.state.marks[index]
        if let group { model.adjust(mark, at: index, group: group) }
        else { model.change { $0.marks[index] = mark } }
        redrawMark(mark.redrawBounds(from: old, unit: pointSize), at: index)
        if old.rect != mark.rect { window?.invalidateCursorRects(for: self) }
        // Holding an arrow changes no style, selection or canvas geometry.
        if !positionOnly || history != (model.canUndo, model.canRedo) { changed?() }
    }

    func changeShape(_ kind: ShapeStyle.Kind) {
        guard styleTool == .shape, kind != shape.kind, canAdjustStyle else { return }
        // A bounding box cannot describe a hand-drawn path. Keep that mark
        // intact and start a new shape when changing drawing gestures.
        if kind.usesContour || shape.kind.usesContour {
            finishEditing()
            if tool == .select { activeTool = .shape }
            shape.kind = kind
            clear()
            restyle()
        } else {
            shape.kind = kind
            restyle(group: UUID())
            if !hasSelection { changed?() }
        }
    }

    func changeLineTool(_ kind: Tool) {
        guard kind.isLine, styleTool.isLine, kind != styleTool, canAdjustStyle else { return }
        if tool.isLine { Tool.preferredLine = kind }
        guard hasSelection || placingPoints else {
            tool = kind
            return
        }
        // A path already on the canvas keeps its geometry, stroke and dash pattern.
        let preset = LineStyle.preferred(for: kind)
        lineStyle.start = preset.start
        lineStyle.end = preset.end
        if tool.isLine { activeTool = kind }
        if let selected, var mark = selectedMark {
            mark.tool = kind
            mark.lineStyle = lineStyle
            replaceMark(mark, at: selected, group: UUID())
            window?.invalidateCursorRects(for: self)
        } else {
            draft?.tool = kind
            draft?.lineStyle = lineStyle
            needsDisplay = true
            changed?()
        }
    }

    func changeLineStyle(_ style: LineStyle) {
        guard styleTool.isLine, canAdjustStyle, style != lineStyle else { return }
        if placingPoints && lineStyle.route != style.route {
            if vertices.count > 1 { finishEditing() }
            else {
                draft?.points = vertices
                removedVertices.removeAll()
            }
        }
        let previous = lineStyle
        lineStyle = style
        style.remember(for: styleTool)
        if let selected, var mark = selectedMark {
            if previous.route != style.route {
                let a = mark.points[0], b = mark.points.last!
                if style.route == .straight || mark.points.count != 3 {
                    mark.points = style.vertices(from: a, to: b, in: model.state.crop)
                }
            }
            mark.lineStyle = style
            replaceMark(mark, at: selected, group: UUID())
            window?.invalidateCursorRects(for: self)
        } else {
            draft?.lineStyle = style
            if placingPoints { needsDisplay = true }
            changed?()
        }
    }

    func changeEffectBrush(_ shape: EffectBrush.Shape) {
        guard canAdjustStyle, styleTool.isEffect, effectBrush.shape != shape else { return }
        let changesGesture = effectBrush.shape == .rectangle || shape == .rectangle
        effectBrush.shape = shape
        if changesGesture {
            // A rectangle has no freehand path. Start a new mark without changing the old one.
            if tool == .select { activeTool = styleTool }
            Self.preferredEffectBrush = effectBrush
            clear()
        } else {
            restyle(group: UUID())
            if !hasSelection { changed?() }
        }
    }

    func changeEffect(_ effect: Tool) {
        guard canAdjustStyle, effect.isEffect, styleTool.isEffect, effect != styleTool else { return }
        guard let selected, var mark = selectedMark else {
            tool = effect
            return
        }
        // Keep the selected region and its strength, including in pointer mode.
        mark.tool = effect
        if tool.isEffect { activeTool = effect }
        replaceMark(mark, at: selected, group: UUID())
        window?.invalidateCursorRects(for: self)
    }

    func renumber(_ number: Int, group: UUID? = nil) {
        guard let selected, var mark = selectedMark, mark.tool == .number, mark.text != String(number) else { return }
        mark.text = String(number)
        replaceMark(mark, at: selected, group: group)
    }

    var canAdjustStyle: Bool {
        start == nil && drag == nil && input?.hasMarkedText() != true
    }

    // All offsets here are source pixels, independent of Retina and pin zoom.
    func handleMarkKey(_ event: NSEvent) -> Bool {
        if handleFontKey(event) { return true }
        guard input == nil, start == nil, drag == nil, hasSelection,
              (window?.firstResponder as? NSTextView)?.isFieldEditor != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command, selectedMark?.tool == .text,
           let style = TextStyle(rawValue: event.charactersIgnoringModifiers?.lowercased() ?? "") {
            if !event.isARepeat { toggleTextStyle(style) }
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "d" {
            if !event.isARepeat { duplicateSelected() }
            return true
        }
        guard flags.isEmpty || flags == .shift else { return false }
        let distance: CGFloat = flags == .shift ? 10 : 1
        let dx: CGFloat = event.keyCode == 123 ? -distance : event.keyCode == 124 ? distance : 0
        let dy: CGFloat = event.keyCode == 125 ? -distance : event.keyCode == 126 ? distance : 0
        guard dx != 0 || dy != 0 else { return false }
        if !event.isARepeat || nudgeGroup == nil { nudgeGroup = UUID() }
        let rect = selectionBounds
        let crop = model.state.crop
        // Allow partially clipped marks to move back in. Keep a grab area
        // on screen, even on the zero-width axis of a straight line.
        func limited(_ delta: CGFloat, _ low: CGFloat, _ high: CGFloat, _ minEdge: CGFloat, _ maxEdge: CGFloat) -> CGFloat {
            let grip = min(8, high-low, maxEdge-minEdge)
            let lower = min(0, ceil(minEdge+grip-high))
            let upper = max(0, floor(maxEdge-grip-low))
            return min(upper, max(lower, delta))
        }
        let x = limited(dx, rect.minX, rect.maxX, crop.minX, crop.maxX)
        let y = limited(dy, rect.minY, rect.maxY, crop.minY, crop.maxY)
        if x != 0 || y != 0 {
            if let selected, let mark = selectedMark {
                replaceMark(mark.moved(dx: x, dy: y), at: selected, group: nudgeGroup, positionOnly: true)
            } else {
                _ = model.editGroup(group, offset: CGPoint(x: x, y: y), group: nudgeGroup)
                needsDisplay = true
                changed?()
            }
            if superview is PinEditing {
                let target = rect.offsetBy(dx: x, dy: y).insetBy(dx: -6*pointSize, dy: -6*pointSize)
                if target.height <= visibleRect.height && target.width <= visibleRect.width && !visibleRect.contains(target) {
                    scrollToVisible(target)
                }
            }
        }
        return true
    }

    @objc private func duplicateSelected() {
        guard input == nil, hasSelection else { return }
        let box = selectionBounds, crop = model.state.crop
        let offset = max(1, (12*pointSize).rounded())
        // Prefer down and right. Near an edge use the side with more room.
        func shift(_ forward: CGFloat, _ backward: CGFloat) -> CGFloat {
            if forward >= offset || forward >= backward { return min(offset, max(0, floor(forward))) }
            return -min(offset, max(0, floor(backward)))
        }
        var dx = shift(crop.maxX-box.maxX, box.minX-crop.minX)
        var dy = -shift(box.minY-crop.minY, crop.maxY-box.maxY)
        if let origin = duplicateOrigin {
            let x = box.minX-origin.x, y = box.minY-origin.y
            if (x != 0 || y != 0) && crop.contains(box.offsetBy(dx: x, dy: y)) { (dx, dy) = (x, y) }
        }
        let indices = model.editGroup(selection, offset: CGPoint(x: dx, y: dy), copy: true)
        selectIndices(indices)
        duplicateOrigin = box.origin
        pickedLayer = true
    }

    // Enumerate the full stack only for an explicit selection command.
    // Keep the common hover path allocation-free for rectangular marks.
    private func layers(at p: CGPoint) -> [Int] {
        var hits: [Int] = [], interiors: [Int] = []
        let tolerance = 3*pointSize
        for i in model.state.marks.indices.reversed() {
            let mark = model.state.marks[i]
            if mark.hits(p, tolerance: tolerance, interior: false) {
                hits.append(i)
            } else if mark.tool == .shape && mark.hits(p, tolerance: tolerance, interior: true) {
                interiors.append(i)
            }
        }
        return hits + interiors
    }

    private func pickLayer(_ index: Int) {
        guard model.state.marks.indices.contains(index) else { return }
        if tool != .select && tool != model.state.marks[index].tool { tool = .select }
        window?.makeFirstResponder((superview as? SelectionView) ?? self)
        selectMark(index)
        pickedLayer = true
    }

    @objc private func chooseLayer(_ sender: NSMenuItem) { pickLayer(sender.tag) }

    func layerMenu(at p: CGPoint) -> NSMenu? {
        guard input == nil, model.state.crop.contains(p) else { return nil }
        let stack = layers(at: p)
        guard let top = stack.first else { return nil }
        let index = pickedLayer ? selected.flatMap { stack.contains($0) ? $0 : nil } ?? top : top
        pickLayer(index)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if stack.count > 1 {
            let choices = NSMenu(title: L10n.chooseLayer)
            for (position, i) in stack.enumerated() {
                let mark = model.state.marks[i]
                let name: String
                switch mark.tool {
                case .shape: name = mark.shape.kind.title
                case .number: name = L10n.badgeNumber(mark.badge.format.label(mark.text))
                default: name = mark.tool.title
                }
                let label = L10n.layerItem(String(position+1), name)
                let item = choices.addItem(withTitle: label, action: #selector(chooseLayer(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                item.state = index == i ? .on : .off
                switch mark.tool {
                case .shape: item.image = OptionSymbols.paint(mark.shape.kind, filled: mark.shape.filled)
                case .number: item.image = mark.badge.shape.icon
                case .blur, .mosaic: item.image = OptionSymbols.effect(mark.tool)
                default: item.image = NSImage(systemSymbolName: mark.tool.icon, accessibilityDescription: name)
                }
            }
            let picker = menu.addItem(withTitle: L10n.chooseLayer, action: nil, keyEquivalent: "")
            picker.submenu = choices
            menu.addItem(.separator())
        }
        let layers = model.state.marks.indices
        for (label, toFront) in [(L10n.markFront,true), (L10n.markBack,false)] {
            let item = menu.addItem(withTitle: label, action: #selector(reorder(_:)), keyEquivalent: "")
            item.target = self
            item.tag = toFront ? 1 : 0
            item.isEnabled = index != (toFront ? layers.last : layers.first)
        }
        menu.addItem(.separator())
        let duplicate = menu.addItem(withTitle: L10n.duplicateMark, action: #selector(duplicateSelected), keyEquivalent: "d")
        duplicate.keyEquivalentModifierMask = .command
        duplicate.target = self
        let remove = menu.addItem(withTitle: L10n.deleteMark, action: #selector(removeMark), keyEquivalent: "")
        remove.target = self
        return menu
    }
    override func rightMouseDown(with event: NSEvent) {
        if placingPoints { removeVertex(); return }
        if let menu = layerMenu(at: convert(event.locationInWindow, from: nil)) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }
    @objc private func reorder(_ item: NSMenuItem) {
        guard let selected else { return }
        let destination = item.tag == 1 ? model.state.marks.count - 1 : 0
        guard selected != destination else { return }
        model.change { state in
            let mark = state.marks.remove(at: selected)
            state.marks.insert(mark, at: destination)
        }
        selectMark(destination)
    }
    @objc func removeMark() {
        if !group.isEmpty {
            _ = model.editGroup(group, offset: nil)
            clear()
            return
        }
        let index = selected
        finishText(commit: false)
        guard let selected = index else { return }
        model.change { $0.marks.remove(at: selected) }
        clear()
    }
    func history(redo: Bool) {
        if placingPoints {
            if !redo { removeVertex() }
            else if let q = removedVertices.popLast() {
                updateDrawingCursor(at: nil)
                vertices.append(q)
                draft?.points = vertices
                needsDisplay = true
                if removedVertices.isEmpty { changed?() }
            }
            return
        }
        finishText()
        let indices = redo ? model.redo() : model.undo()
        if indices.count > 1 {
            if tool != .select { tool = .select }
            selectIndices(indices)
        } else if let index = indices.first {
            let restored = model.state.marks[index].tool
            if (tool.isEffect && restored.isEffect) || (tool.isLine && restored.isLine) { activeTool = restored }
            else if tool != .select && tool != restored { tool = .select }
            selectMark(index)
            pickedLayer = true
        } else { clear() }
    }
}
