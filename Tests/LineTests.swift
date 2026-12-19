import AppKit

@MainActor
func testLineStyles() {
    let prefs = UserDefaults.standard
    let mode = prefs.object(forKey: "preferLine")
    let savedLine = prefs.object(forKey: "lineStyle"), savedArrow = prefs.object(forKey: "arrowStyle")
    defer {
        prefs.set(mode, forKey: "preferLine")
        prefs.set(savedLine, forKey: "lineStyle")
        prefs.set(savedArrow, forKey: "arrowStyle")
    }
    prefs.removeObject(forKey: "lineStyle")
    prefs.removeObject(forKey: "arrowStyle")
    prefs.removeObject(forKey: "preferLine")
    let box = CGRect(x: 0, y: 0, width: 720, height: 480)
    let panel = KeyPanel(box)
    defer { panel.close() }
    let g = rgbaContext(720, 480)!
    g.setFillColor(NSColor.white.cgColor)
    g.fill(box)
    var finished = false
    let view = SelectionView(box, image: g.makeImage()!) { _, _ in finished = true }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    func event(_ type: NSEvent.EventType, _ p: CGPoint, _ count: Int = 1, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber,
                           context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
    }
    func key(_ code: UInt16) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: code)!)
    }
    view.mouseDown(with: event(.leftMouseDown, CGPoint(x: 30, y: 100)))
    view.mouseUp(with: event(.leftMouseUp, CGPoint(x: 690, y: 430)))
    let tools = view.subviews.compactMap { $0 as? CaptureTools }.first!
    let shared = tools.testButton(L10n.lineAndArrow)
    let buttons = shared.superview!.subviews.compactMap { $0 as? CaptureButton }
    check(buttons.filter { Tool(rawValue: $0.tag)?.isLine == true }.count == 1 &&
          shared.image === LineControls.icon && shared.tag == Tool.arrow.rawValue, "one combined tool, arrow by default")
    shared.performClick(nil)
    let canvas = view.subviews.compactMap { $0 as? Canvas }.first!
    let controls = tools.subviews.flatMap(\.subviews).compactMap { $0 as? LineControls }.first!
    func option(_ label: String) -> CaptureButton {
        controls.subviews.compactMap { $0 as? CaptureButton }.first { $0.toolTip == label }!
    }
    let line = option(L10n.lineTool), arrow = option(L10n.arrow)
    let menus = controls.subviews.compactMap { $0 as? ToolbarMenuButton }
    check(menus.map(\.toolTip) == LineControls.Field.allCases.map(\.title) && menus.allSatisfy {
        $0.frame.size == CGSize(width: 32, height: 24) && $0.frame.midY == arrow.frame.midY &&
        $0.image?.size == CGSize(width: 28, height: 20)
    }, "four equally sized line menus on the parameter row")
    for button in ([line, arrow] as [NSButton]) + menus {
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
        check(view.hitTest(center) === button, "line option can be clicked")
    }
    check(arrow.highlightedTool && !line.highlightedTool, "active arrow option")
    line.performClick(nil)
    check(line.highlightedTool && !arrow.highlightedTool && canvas.tool == .line && !canvas.model.canUndo &&
          shared.image === LineControls.icon && shared.tag == Tool.line.rawValue, "change mode without editing")
    check(CaptureTools().testButton(L10n.lineAndArrow).tag == Tool.line.rawValue &&
          Canvas(canvas.model).tool == .line, "remember the drawing mode across editors")
    func choose(_ field: LineControls.Field, _ name: String) {
        let menu = controls.menu(for: field)
        let i = menu.items.firstIndex { $0.toolTip == name } ?? -1
        check(!menu.showsStateColumn && menu.items.allSatisfy { $0.state == .off }, "no checkmark column")
        check(menu.items.map(\.toolTip) == field.choices(canvas.lineStyle).map(\.title), "all localized choices")
        check(menu.items.allSatisfy { item in
            guard let button = item.view as? NSButton, let image = button.image else { return false }
            return item.title.isEmpty && button.title.isEmpty && button.imagePosition == .imageOnly &&
                button.accessibilityLabel() == item.toolTip && image.isTemplate &&
                image.size == CGSize(width: 20, height: 20) && button.bounds.size == CGSize(width: 32, height: 22)
        }, "icon-only choices with accessible labels")
        check(i >= 0, "localized option exists")
        menu.performActionForItem(at: i)
        let updated = controls.menu(for: field).items
        check(updated.indices.filter { updated[$0].view?.isAccessibilitySelected() == true } == [i],
              "only the chosen style is highlighted")
    }
    func click(_ x: Int, _ y: Int, count: Int = 1, snap: Bool = false) {
        let p = CGPoint(x: x, y: y)
        canvas.mouseDown(with: event(.leftMouseDown, p, count, snap ? .shift : []))
        canvas.mouseUp(with: event(.leftMouseUp, p, count))
    }
    func drag(_ a: CGPoint, _ b: CGPoint) {
        canvas.mouseDown(with: event(.leftMouseDown, a))
        canvas.mouseDragged(with: event(.leftMouseDragged, b))
        canvas.mouseUp(with: event(.leftMouseUp, b))
    }

    func rightClick(_ x: Int, _ y: Int) {
        canvas.rightMouseDown(with: event(.rightMouseDown, CGPoint(x:x, y:y)))
    }

    let rawPoint = CGPoint(x: 210, y: 188)
    canvas.mouseDown(with: event(.leftMouseDown, CGPoint(x: 90, y: 180)))
    canvas.mouseDragged(with: event(.leftMouseDragged, rawPoint, 1, .shift))
    check(canvas.drawingCursorPoint == CGPoint(x: 180, y: 80) &&
          canvas.drawingCursorPoint == canvas.draft?.points.last, "drag cursor follows constrained line")
    canvas.updateModifiers([])
    check(canvas.drawingCursorPoint == nil && canvas.draft?.points.last == CGPoint(x: 180, y: 88),
          "line tool resumes unconstrained preview")
    key(53)
    click(80, 160)
    check(canvas.placingPoints && !canvas.model.canUndo, "first click places a point without committing")
    view.rightMouseDown(with: event(.rightMouseDown, CGPoint(x: 5, y: 5)))
    check(!canvas.placingPoints && !finished, "right-click outside the selection removes the point")
    choose(.route, L10n.polyline)
    choose(.start, L10n.filledDot)
    choose(.end, L10n.filledArrow)
    choose(.pattern, L10n.solidLine)
    choose(.pattern, L10n.dashedLine)
    click(90, 180)
    canvas.mouseMoved(with: event(.mouseMoved, rawPoint, 1, .shift))
    check(canvas.drawingCursorPoint == CGPoint(x: 180, y: 80), "polyline cursor follows snapped vertex")
    canvas.updateModifiers([])
    check(canvas.drawingCursorPoint == nil, "release restores polyline crosshair")
    click(210, 188, snap: true)
    arrow.performClick(nil)
    check(canvas.placingPoints && canvas.lineStyle.route == .polyline && canvas.lineStyle.end == .open &&
          !canvas.model.canUndo, "switching a draft preserves its vertices")
    line.performClick(nil)
    tools.testButton(L10n.undo).performClick(nil)
    check(tools.testButton(L10n.redo).isEnabled, "redo removed vertex")
    tools.testButton(L10n.redo).performClick(nil)
    click(230, 250)
    click(240, 270)
    rightClick(240, 270)
    check(canvas.placingPoints && canvas.model.state.marks.isEmpty && canvas.canRedo, "right-click removes a single vertex")
    key(51)
    click(210, 310)
    click(420, 310)
    click(420, 310, count: 2)
    let path = canvas.selectedMark!
    check(path.points == [CGPoint(x: 60,y: 80), CGPoint(x: 180,y: 80), CGPoint(x: 180,y: 210), CGPoint(x: 390,y: 210)],
          "click vertices, snap, delete and finish without a duplicate")
    check(path.hits(CGPoint(x: 180, y: 150), tolerance: 1, interior: false) &&
          !path.hits(CGPoint(x: 225, y: 145), tolerance: 1, interior: false), "hit actual polyline, not chord")
    let dashed = canvas.model.render()!
    drag(CGPoint(x: 210,y: 310), CGPoint(x: 260,y: 350))
    check(canvas.selectedMark?.points[2] == CGPoint(x: 230,y: 250), "drag an interior vertex")
    canvas.history(redo: false)
    check(canvas.model.state.marks == [path], "undo vertex drag")
    canvas.history(redo: false)
    check(canvas.model.state.marks.isEmpty, "polyline creation is one undo step")
    canvas.history(redo: true)
    click(210, 240)
    choose(.pattern, L10n.dottedLine)
    check(!pixelsEqual(dashed, canvas.model.render()!), "dotted and dashed lines differ")
    let fields = controls.subviews.compactMap { $0 as? NSButton }
    let start = fields.first { $0.toolTip == L10n.startTip }!
    let end = fields.first { $0.toolTip == L10n.endTip }!
    check(end.frame.minX - start.frame.maxX == 4 && end.frame.maxX == controls.bounds.maxX,
          "adjacent endpoint controls with no extra button")
    choose(.start, L10n.outlineDot)
    check(canvas.selectedMark?.line.start == .ring && canvas.selectedMark?.line.end == .filled, "change start only")
    canvas.history(redo: false)
    check(canvas.selectedMark?.line.start == .dot, "undo endpoint change")
    canvas.history(redo: true)
    let remembered = canvas.lineStyle
    click(450, 230)
    click(550, 225)
    key(53)
    check(!finished && !canvas.placingPoints && canvas.model.state.marks.count == 1, "escape cancels only draft")
    click(460, 220)
    click(520, 230)
    canvas.mouseMoved(with: event(.mouseMoved, CGPoint(x: 610, y: 310)))
    key(36)
    check(!finished && canvas.model.state.marks.last?.points.count == 2, "return excludes unconfirmed preview")
    let previous = canvas.selectedMark!
    arrow.performClick(nil)
    check(canvas.selectedMark?.tool == .arrow && canvas.selectedMark?.points == previous.points &&
          canvas.lineStyle.route == .polyline && canvas.lineStyle.pattern == previous.line.pattern &&
          canvas.lineStyle.end == .open && shared.tag == Tool.arrow.rawValue, "convert selected line in place")
    canvas.history(redo: false)
    check(canvas.selectedMark == previous && line.highlightedTool && shared.tag == Tool.line.rawValue, "undo mode change")
    canvas.history(redo: true)
    check(canvas.selectedMark?.tool == .arrow && arrow.highlightedTool, "redo mode change")
    canvas.clear()
    line.performClick(nil)
    arrow.performClick(nil)
    check(canvas.lineStyle == .standard(for: .arrow), "separate arrow default")
    let before = canvas.model.state
    click(480, 300)
    canvas.mouseMoved(with: event(.mouseMoved, CGPoint(x: 550, y: 360)))
    check(canvas.placingPoints && canvas.model.state == before, "unconfirmed arrow does not affect the image")
    rightClick(550, 360)
    check(!canvas.placingPoints && canvas.model.state == before, "right-click clears only the pending arrow")
    click(480, 300)
    click(580, 305, snap: true)
    check(!canvas.placingPoints && canvas.selectedMark?.points == [CGPoint(x: 450, y: 200), CGPoint(x: 550, y: 200)],
          "two clicks draw a snapped arrow")
    canvas.history(redo: false)
    check(canvas.model.state == before, "two-click arrow undoes as one mark")
    choose(.route, L10n.curve)
    click(480, 300)
    canvas.mouseMoved(with: event(.mouseMoved, CGPoint(x: 560, y: 310)))
    click(580, 300)
    check(!canvas.placingPoints && canvas.selectedMark?.points.count == 3 && canvas.selectedMark?.line.route == .curve,
          "two clicks commit a curve and its handle")
    canvas.history(redo: false)
    choose(.start, L10n.outlineDot)
    choose(.end, L10n.outlineArrow)
    drag(CGPoint(x: 100,y: 230),CGPoint(x: 380,y: 230))
    let bend = canvas.selectedMark!.points[1]
    drag(canvas.convert(bend, to: nil), CGPoint(x: 240, y: 390))
    let curve = canvas.selectedMark!
    check(curve.points[1] == CGPoint(x: 210,y: 290) && curve.hits(CGPoint(x: 210,y: 210), tolerance: 1, interior: false) &&
          !curve.hits(CGPoint(x: 210,y: 130), tolerance: 1, interior: false), "quadratic hit testing follows handle")
    check(canvas.model.hex(at: CGPoint(x: 210,y: 210)) != "#FFFFFF", "curve rendered on path")
    for tip in LineStyle.Tip.allCases {
        choose(.end, tip.title)
        check(canvas.selectedMark?.line.end == tip && canvas.model.render() != nil, "endpoint style renders")
    }
    let other = Canvas(canvas.model)
    check(other.lineStyle == canvas.lineStyle, "new arrow uses saved style")
    other.tool = .line
    check(other.lineStyle == remembered, "line preset is independent")
    choose(.route, L10n.straightLine)
    check(canvas.selectedMark?.points.count == 2, "straighten a selected curve")
    canvas.history(redo: false)
    check(canvas.selectedMark?.points == curve.points, "undo restores control point")
    var sample = Markup(g.makeImage()!)
    var marked = Mark(tool: .arrow, points: [CGPoint(x: 100,y: 100), CGPoint(x: 300,y: 100)], color: .black, width: 8)
    marked.lineStyle = LineStyle(start: .ring, end: .filled)
    sample.change { $0.marks = [marked] }
    check(sample.hex(at: CGPoint(x: 100,y: 100)) == "#FFFFFF" && sample.hex(at: CGPoint(x: 302,y: 100)) == "#FFFFFF",
          "hollow center and clean filled apex")
    check(sample.hex(at: CGPoint(x: 280,y: 100)) == "#000000", "filled marker interior")
    marked.points = [CGPoint(x: 100,y: 100), CGPoint(x: 108,y: 100)]
    marked.lineStyle = LineStyle(start: .filled, end: .filled)
    sample.change { $0.marks = [marked] }
    check(sample.hex(at: CGPoint(x: 104,y: 100)) == "#000000", "short double-ended line")
    print("Polyline, curve, endpoint menus, line patterns and independent presets PASS")
}
