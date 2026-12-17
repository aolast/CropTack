import AppKit

final class Canvas: NSView {
    var model: Markup
    var overlay = false
    // Remember individual drawing styles across editors without retaining images.
    private static var styles = [Tool: (NSColor, CGFloat)]()
    private static var preferredShape = ShapeStyle()
    var shape = Canvas.preferredShape
    private static var preferredOpacity: CGFloat = 0.32
    var opacity = Canvas.preferredOpacity
    private static var preferredFont = AnnotationFont()
    var textFont = Canvas.preferredFont
    private(set) var input: AnnotationText?
    var tool = Tool.arrow {
        willSet { finishText() }
        didSet {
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
        var hit: Int?, interior: Int?
        for i in marks.indices.reversed() {
            let mark = marks[i]
            if !picking && mark.tool != tool { continue }
            if hit != nil && mark.tool != .redact { continue }
            if mark.hits(p, tolerance: tolerance, interior: false) {
                if mark.tool == .redact || !picking { return i }
                hit = i
            } else if picking && interior == nil && mark.tool == .shape
                        && mark.hits(p, tolerance: tolerance, interior: true) { interior = i }
        }
        return hit ?? interior
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if input != nil, bounds.contains(p), model.state.crop.contains(p), controls?.grip(at: p) != nil { return self }
        return super.hitTest(point)
    }

    func markCursor(at p: CGPoint) -> NSCursor? {
        if let drag { return drag.grip.cursor(dragging: true) }
        guard model.state.crop.contains(p) else { return nil }
        if let grip = controls?.grip(at: p) { return grip.cursor(dragging: false) }
        if let input, input.box.contains(p) { return .iBeam }
        if hitMark(at: p, picking: tool == .select) != nil { return .openHand }
        return nil
    }

    init(_ model: Markup) {
        self.model = model
        (color, stroke) = Self.styles[.arrow] ?? (.systemRed, 5)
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
            guard !mark.hasEndpoints, mark.tool != .pen, mark.rect.intersects(visibleRect) else { continue }
            addCursorRect(mark.rect.intersection(visibleRect), cursor: .openHand)
        }
        controls?.handles { c, grip in
            let r = CGRect(origin: c, size: .zero).insetBy(dx: -5*pointSize, dy: -5*pointSize)
            if r.intersects(visibleRect) { addCursorRect(r.intersection(visibleRect), cursor: grip.cursor(dragging: false)) }
        }
    }

    func clear(keeping index: Int? = nil) {
        model.endAdjustment()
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
        finishText()
        guard model.state.frame != style else { return }
        model.change { $0.frame = style }
        clear()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        model.draw(in: g, draft: draft, replacing: draft == nil && input == nil ? nil : selected, overlay:overlay)
        controls?.draw(in: g, crop: model.state.crop)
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

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard model.state.crop.contains(p) else { return }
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
        if tool == .shape { mark.shape = shape }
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
                let pad = max(10*unit, max(old.width,mark.width) * (mark.tool == .arrow ? 5 : 1))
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
        if tool == .pen {
            draft?.points.append(p)
        } else {
            if event.modifierFlags.contains(.shift) {
                let dx = p.x-start.x, dy = p.y-start.y
                if tool == .shape {
                    let d = min(abs(dx), abs(dy))
                    p = CGPoint(x:start.x + (dx < 0 ? -d : d), y:start.y + (dy < 0 ? -d : d))
                } else if tool == .line || tool == .arrow {
                    p = MarkDrag.snapped(p, from: start)
                }
            }
            draft?.points = [start, p]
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
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        guard let mark = draft else { return }
        draft = nil
        if mark.tool == .crop {
            let area = mark.rect.integral.intersection(model.state.crop)
            if area.width >= 2 && area.height >= 2 {
                model.change { $0.crop = area }
            }
        } else if max(mark.rect.width, mark.rect.height) > 1 {
            model.change { $0.marks.append(mark) }
            selected = model.state.marks.count - 1
        }
        clear(keeping: selected)
    }
    private func selectMark(_ index: Int) {
        let mark = model.state.marks[index]
        (color, stroke) = (mark.color, mark.width)
        if mark.tool == .text { textFont = mark.textFont }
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
        let pad = max(10*pointSize, max(old.width,mark.width) * (mark.tool == .arrow ? 5 : 1))
        setNeedsDisplay(old.rect.union(mark.rect).insetBy(dx: -pad, dy: -pad))
        if old.rect != mark.rect { window?.invalidateCursorRects(for: self) }
        // Holding an arrow changes no style, selection or canvas geometry.
        if !positionOnly || history != (model.canUndo, model.canRedo) { changed?() }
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
        var masks: [Int] = [], hits: [Int] = [], interiors: [Int] = []
        let tolerance = 3*pointSize
        for i in model.state.marks.indices.reversed() {
            let mark = model.state.marks[i]
            if mark.hits(p, tolerance: tolerance, interior: false) {
                if mark.tool == .redact { masks.append(i) } else { hits.append(i) }
            } else if mark.tool == .shape && mark.hits(p, tolerance: tolerance, interior: true) {
                interiors.append(i)
            }
        }
        return masks + hits + interiors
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
        if selectedMark?.tool != .redact {
            let layers = model.state.marks.indices.filter { model.state.marks[$0].tool != .redact }
            for (label, toFront) in [(L10n.markFront,true), (L10n.markBack,false)] {
                let item = menu.addItem(withTitle: label, action: #selector(reorder(_:)), keyEquivalent: "")
                item.target = self
                item.tag = toFront ? 1 : 0
                item.isEnabled = index != (toFront ? layers.last : layers.first)
            }
            menu.addItem(.separator())
        }
        let duplicate = menu.addItem(withTitle: L10n.duplicateMark, action: #selector(duplicateSelected), keyEquivalent: "d")
        duplicate.keyEquivalentModifierMask = .command
        duplicate.target = self
        let remove = menu.addItem(withTitle: L10n.deleteMark, action: #selector(removeMark), keyEquivalent: "")
        remove.target = self
        return menu
    }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = layerMenu(at: convert(event.locationInWindow, from: nil)) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }
    @objc private func reorder(_ item: NSMenuItem) {
        guard let selected, selectedMark?.tool != .redact else { return }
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
        finishText()
        if let index = redo ? model.redo() : model.undo() {
            if tool != .select && tool != model.state.marks[index].tool { tool = .select }
            selectMark(index)
            pickedLayer = true
        } else { clear() }
    }
}
