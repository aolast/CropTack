import AppKit

final class Canvas: NSView {
    var model: Markup
    var overlay = false
    // Remember individual drawing styles across editors without retaining images.
    private static var styles = [Tool: (NSColor, CGFloat)]()
    private(set) var lineStyle: LineStyle
    private static var preferredShape = ShapeStyle()
    var shape = Canvas.preferredShape
    private static var preferredOpacity: CGFloat = 0.32
    var opacity = Canvas.preferredOpacity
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
            if tool == .highlight { opacity = Self.preferredOpacity }
            if tool == .text { textFont = Self.preferredFont }
            (color, stroke) = Self.styles[tool] ?? (.systemRed, 5)
            clear()
            window?.invalidateCursorRects(for: self)
        }
    }
    var color = NSColor.systemRed
    var stroke: CGFloat = 5
    var changed: (() -> Void)?
    private var draft: Mark?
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
    var hasSelection: Bool { selected != nil }
    var board = NSPasteboard.general
    var pickedColor: ((String) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private var start: CGPoint?
    private var drag: MarkDrag?
    private var drawingBox = false
    var selectedMark: Mark? {
        guard let selected, model.state.marks.indices.contains(selected) else { return nil }
        return draft ?? model.state.marks[selected]
    }
    var styleTool: Tool { input != nil ? .text : selectedMark?.tool ?? tool }
    var isTextStyle: Bool { styleTool == .text }
    var hasStroke: Bool {
        switch styleTool {
        case .shape: !shape.filled
        case .line, .arrow, .pen: true
        default: false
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
        if !picking && [.crop, .picker].contains(tool) { return nil }
        let marks = model.state.marks, tolerance = 3*pointSize
        var interior: Int?
        for i in marks.indices.reversed() {
            let mark = marks[i]
            if !picking && mark.tool != tool { continue }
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

    func markCursor(at p: CGPoint) -> NSCursor? {
        if placingPoints { return .crosshair }
        if let drag { return drag.grip.cursor(dragging: true) }
        guard model.state.crop.contains(p) else { return nil }
        if let grip = controls?.grip(at: p) { return grip.cursor(dragging: false) }
        if let input, input.box.contains(p) { return .iBeam }
        if hitMark(at: p, picking: tool == .select) != nil { return .openHand }
        return nil
    }

    init(_ model: Markup) {
        self.model = model
        let initial = Tool.preferredLine
        activeTool = initial
        lineStyle = .preferred(for: initial)
        (color, stroke) = Self.styles[initial] ?? (.systemRed, 5)
        super.init(frame: CGRect(origin: .zero, size: model.state.output.size))
        bounds = model.state.output
        AppColor.accent.observe(self, #selector(refreshAccent))
    }
    @objc private func refreshAccent() { if hasSelection { needsDisplay = true } }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: tool == .select ? .arrow : .crosshair)
        guard superview is PinEditing else { return }
        for mark in model.state.marks where tool == .select || tool == mark.tool {
            guard !mark.hasEndpoints, !mark.usesContour, mark.tool != .pen, mark.rect.intersects(visibleRect) else { continue }
            addCursorRect(mark.rect.intersection(visibleRect), cursor: .openHand)
        }
        controls?.handles { c, grip in
            let r = CGRect(origin: c, size: .zero).insetBy(dx: -5*pointSize, dy: -5*pointSize)
            if r.intersects(visibleRect) { addCursorRect(r.intersection(visibleRect), cursor: grip.cursor(dragging: false)) }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stopPreviewEvents() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func stopPreviewEvents() {
        previewWindow?.acceptsMouseMovedEvents = false
        previewWindow = nil
    }

    func clear(keeping index: Int? = nil) {
        model.endAdjustment()
        if let vertexTracking {
            stopPreviewEvents()
            removeTrackingArea(vertexTracking)
            self.vertexTracking = nil
            vertices.removeAll()
            removedVertices.removeAll()
        }
        selected = index
        pickedLayer = false
        nudgeGroup = nil
        drawingBox = false
        drag = nil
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
        model.draw(in: g, draft: draft, replacing: draft == nil && input == nil ? nil : selected, overlay:overlay)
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
        if let index {
            let mark = model.state.marks[index]
            (color, stroke) = (mark.color, mark.width)
            textFont = mark.textFont
        }
        clear(keeping: index)
    }

    func finishEditing(commit: Bool = true) {
        finishText(commit: commit)
        guard placingPoints else { return }
        if commit, vertices.count >= 2, var mark = draft, !mark.isPolygon || Mark.spansArea(vertices) {
            mark.points = vertices
            model.change { $0.marks.append(mark) }
            clear(keeping: model.state.marks.count-1)
        } else { clear() }
    }

    private func beginPath(_ mark: Mark, at origin: CGPoint) {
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
        previewVertex(model.state.crop.contains(p) ? vertex(at: p, snap: event.modifierFlags.contains(.shift)) : nil)
    }

    override func mouseExited(with event: NSEvent) {
        if placingPoints { previewVertex(nil) }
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
        let picking = tool == .select || event.clickCount == 2
        let forceNew = event.modifierFlags.contains(.option) && !picking
        if !forceNew, event.clickCount == 1, let controls, let grip = controls.grip(at: p) {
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
            selectMark(index)
            pickedLayer = preferred
            if mark.tool == .text, event.clickCount == 2 { beginText(mark) }
            else {
                drag = MarkDrag(box: mark.rect, start: p, grip: .move)
                NSCursor.closedHand.set()
            }
            return
        }
        clear()
        if picking { return }
        var mark = Mark(tool: tool, points: [p], color: color, width: stroke)
        if tool.isLine {
            mark.lineStyle = lineStyle
            if lineStyle.route == .polyline {
                beginPath(mark, at: p)
                return
            }
        }
        if tool == .shape {
            mark.shape = shape
            if mark.isPolygon {
                beginPath(mark, at: p)
                return
            }
        }
        if tool == .highlight { mark.opacity = opacity }
        switch tool {
        case .picker:
            if let hex = model.hex(at: p) {
                board.clearContents()
                board.setString(hex, forType: .string)
                pickedColor?(hex)
            }
        case .text:
            mark.textFont = textFont
            beginText(mark)
            start = p
            drawingBox = true
        case .number:
            mark.text = String(1 + (model.state.marks.filter { $0.tool == .number }.compactMap { Int($0.text) }.max() ?? 0))
            model.change { $0.marks.append(mark) }
            clear(keeping: model.state.marks.count - 1)
        default:
            start = p
            draft = mark
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if placingPoints { mouseMoved(with: event); return }
        guard start != nil || drag != nil else { return }
        autoscroll(with: event)
        var p = convert(event.locationInWindow, from: nil)
        if let drag {
            let unit = pointSize, crop = model.state.crop
            let rect = drag.rect(to: p, minimum: 16*unit)
            if isTextStyle {
                let visible = rect.intersection(crop), original = drag.box.intersection(crop)
                guard !visible.isEmpty, visible.width >= min(8*unit, original.width),
                      visible.height >= min(8*unit, original.height) else { return }
            }
            if let input {
                input.setBox(rect, fixedHeight: drag.fixesHeight)
            } else if let selected {
                let source = model.state.marks[selected]
                let old = draft ?? source
                var mark: Mark
                if source.tool == .text {
                    mark = old
                    if drag.fixesHeight { mark.textHeight = rect.height }
                    mark.layoutText(in: rect)
                } else {
                    if case .endpoint = drag.grip {
                        p.x = min(crop.maxX, max(crop.minX, p.x))
                        p.y = min(crop.maxY, max(crop.minY, p.y))
                    }
                    mark = drag.transform(source, to: p, unit: unit, snap: event.modifierFlags.contains(.shift))
                    let extent = mark.rect.insetBy(dx: -mark.width/2, dy: -mark.width/2)
                    guard extent.intersects(crop) else { return }
                }
                draft = mark
                let pad = max(10*unit, max(old.width,mark.width) * (mark.hasEndpoints ? 6 : 1))
                setNeedsDisplay(old.rect.union(mark.rect).insetBy(dx: -pad, dy: -pad))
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
        p.x = min(model.state.crop.maxX, max(model.state.crop.minX, p.x))
        p.y = min(model.state.crop.maxY, max(model.state.crop.minY, p.y))
        if tool == .shape && shape.kind == .freeform {
            guard let tail = draft?.points.suffix(2), let last = tail.last,
                  hypot(p.x-last.x, p.y-last.y) >= pointSize else { return }
            // Only the last curve and the closing edge change as the hand moves.
            var dirty = CGRect(origin: start, size: .zero)
            for q in tail { dirty = dirty.union(CGRect(origin: q, size: .zero)) }
            draft?.points.append(p)
            let pad = stroke/2 + 2*pointSize
            setNeedsDisplay(dirty.union(CGRect(origin: p, size: .zero)).insetBy(dx: -pad, dy: -pad))
            return
        } else if tool == .pen {
            draft?.points.append(p)
        } else {
            if event.modifierFlags.contains(.shift) {
                let dx = p.x-start.x, dy = p.y-start.y
                if tool == .shape {
                    let d = min(abs(dx), abs(dy))
                    p = CGPoint(x:start.x + (dx < 0 ? -d : d), y:start.y + (dy < 0 ? -d : d))
                } else if tool.isLine {
                    p = MarkDrag.snapped(p, from: start)
                }
            }
            draft?.points = tool.isLine ? lineStyle.vertices(from: start, to: p, in: model.state.crop) : [start, p]
        }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if drawingBox {
            mouseDragged(with: event)
            drawingBox = false
            start = nil
            window?.invalidateCursorRects(for: self)
            return
        }
        if let drag {
            let p = convert(event.locationInWindow, from: nil)
            if p != drag.start || draft != nil { mouseDragged(with: event) }
            self.drag = nil
            if let draft, let selected, draft != model.state.marks[selected] {
                model.change { $0.marks[selected] = draft }
                stroke = draft.width
            }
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
        start = nil
        guard let mark = draft else { return }
        draft = nil
        if mark.tool == .crop {
            let area = mark.rect.integral.intersection(model.state.crop)
            if area.width >= 2 && area.height >= 2 {
                model.change { $0.crop = area }
            }
        } else if mark.usesContour ? Mark.spansArea(mark.points) : max(mark.rect.width, mark.rect.height) > 1 {
            model.change { $0.marks.append(mark) }
            selected = model.state.marks.count - 1
        }
        clear(keeping: selected)
    }
    private func selectMark(_ index: Int) {
        let mark = model.state.marks[index]
        (color, stroke) = (mark.color, mark.width)
        if mark.tool == .text { textFont = mark.textFont }
        if mark.hasEndpoints { lineStyle = mark.line }
        if mark.tool == .shape { shape = mark.shape }
        if mark.tool == .highlight { opacity = mark.opacity }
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
            if tool == .highlight { Self.preferredOpacity = opacity }
        }
        if placingPoints {
            draft?.color = color
            draft?.width = stroke
            if placingPolygon { draft?.shape = shape }
            needsDisplay = true
        }
        if let selected {
            let color = color, stroke = stroke
            var mark = model.state.marks[selected]
            mark.color = color
            mark.width = stroke
            if mark.tool == .shape { mark.shape = shape }
            if mark.tool == .highlight { mark.opacity = opacity }
            if mark.tool == .text {
                let box = model.state.marks[selected].rect
                mark.textFont = textFont
                mark.typeset = nil
                mark.layoutText(in: box)
            }
            guard mark != model.state.marks[selected] else { return }
            replaceMark(mark, at: selected, group: group)
        }
    }
    private func replaceMark(_ mark: Mark, at index: Int, group: UUID?, positionOnly: Bool = false) {
        let history = (model.canUndo, model.canRedo)
        let old = model.state.marks[index]
        if let group { model.adjust(mark, at: index, group: group) }
        else { model.change { $0.marks[index] = mark } }
        let pad = max(10*pointSize, max(old.width,mark.width) * (mark.hasEndpoints ? 6 : 1))
        setNeedsDisplay(old.rect.union(mark.rect).insetBy(dx: -pad, dy: -pad))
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
        guard input == nil, start == nil, drag == nil, let selected, let mark = selectedMark,
              (window?.firstResponder as? NSTextView)?.isFieldEditor != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command, mark.tool == .text,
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
        let rect = mark.rect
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
            let moved = mark.moved(dx: x, dy: y)
            replaceMark(moved, at: selected, group: nudgeGroup, positionOnly: true)
            if superview is PinEditing {
                let target = moved.rect.insetBy(dx: -6*pointSize, dy: -6*pointSize)
                if target.height <= visibleRect.height && target.width <= visibleRect.width && !visibleRect.contains(target) {
                    scrollToVisible(target)
                }
            }
        }
        return true
    }

    @objc private func duplicateSelected() {
        guard input == nil, let selected, let mark = selectedMark else { return }
        let box = mark.rect, crop = model.state.crop
        let offset = max(1, (12*pointSize).rounded())
        // Prefer down and right. Near an edge use the side with more room.
        func shift(_ forward: CGFloat, _ backward: CGFloat) -> CGFloat {
            if forward >= offset || forward >= backward { return min(offset, max(0, floor(forward))) }
            return -min(offset, max(0, floor(backward)))
        }
        let dx = shift(crop.maxX-box.maxX, box.minX-crop.minX)
        let dy = -shift(box.minY-crop.minY, crop.maxY-box.maxY)
        let copy = mark.moved(dx: dx, dy: dy)
        model.duplicate(copy, from: selected)
        selectMark(model.state.marks.count - 1)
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
                case .number: name = L10n.badgeNumber(mark.text)
                default: name = mark.tool.title
                }
                let label = L10n.layerItem(String(position+1), name)
                let item = choices.addItem(withTitle: label, action: #selector(chooseLayer(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                item.state = index == i ? .on : .off
                let icon = mark.tool == .shape ? mark.shape.kind.icon : mark.tool.icon
                item.image = NSImage(systemSymbolName: icon, accessibilityDescription: name)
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
                vertices.append(q)
                draft?.points = vertices
                needsDisplay = true
                if removedVertices.isEmpty { changed?() }
            }
            return
        }
        finishText()
        if let index = redo ? model.redo() : model.undo() {
            let restored = model.state.marks[index].tool
            if (tool.isEffect && restored.isEffect) || (tool.isLine && restored.isLine) { activeTool = restored }
            else if tool != .select && tool != restored { tool = .select }
            selectMark(index)
            pickedLayer = true
        } else { clear() }
    }
}
