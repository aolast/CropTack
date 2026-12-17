import AppKit

@MainActor
func testMarkLayers() async {
    testLineStyles()
    let preference = UserDefaults.standard.object(forKey: "preferBlur")
    defer { UserDefaults.standard.set(preference, forKey: "preferBlur") }
    UserDefaults.standard.removeObject(forKey: "preferBlur")
    let size = CGRect(x: 0, y: 0, width: 600, height: 400)
    let panel = KeyPanel(size.offsetBy(dx: 120, dy: 140))
    defer { panel.close() }
    let g = rgbaContext(1200, 800)!
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    g.setFillColor(gray: 0.75, alpha: 1)
    for i in 0..<8 { g.fill(CGRect(x: 160 + 24*i, y: 300, width: 12, height: 150)) }
    let view = SelectionView(size, image: g.makeImage()!) { _,_ in }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    if !quietTests { panel.makeKeyAndOrderFront(nil) }
    func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x:x,y:y), modifierFlags: flags,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, 50, 100))
    view.mouseUp(with: event(.leftMouseUp, 550, 360))
    let tools = view.subviews.compactMap { $0 as? CaptureTools }.first!
    tools.testButton(L10n.lineAndArrow).performClick(nil)
    let canvas = view.subviews.compactMap { $0 as? Canvas }.first!
    let empty = canvas.model
    func drag(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat = 0, _ dy: CGFloat = 0, flags: NSEvent.ModifierFlags = []) {
        canvas.mouseDown(with: event(.leftMouseDown, x, y, flags: flags))
        if dx != 0 || dy != 0 {
            canvas.mouseDragged(with: event(.leftMouseDragged, x+dx/2, y+dy/2, flags: flags))
            canvas.mouseDragged(with: event(.leftMouseDragged, x+dx, y+dy, flags: flags))
        }
        canvas.mouseUp(with: event(.leftMouseUp, x+dx, y+dy, flags: flags))
    }
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false, in window: NSWindow? = nil) -> NSEvent {
        let chars = code == 2 ? "d" : code == 8 ? "c" : ""
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: (window ?? panel).windowNumber, context: nil, characters: chars,
            charactersIgnoringModifiers: chars, isARepeat: repeatKey, keyCode: code)!
    }
    func property(_ value: Int, number: Bool = false) {
        let menu = tools.propertyMenu(numbers: number)
        let i = menu.indexOfItem(withTag: value)
        check(i >= 0, "available property")
        menu.performActionForItem(at: i)
    }
    let effect = tools.testButton(L10n.effectTool)
    let row = effect.superview!.subviews.compactMap { $0 as? CaptureButton }
    check(row.filter { Tool(rawValue: $0.tag)?.isEffect == true }.count == 1 && effect.tag == Tool.mosaic.rawValue,
          "one effect button defaults to pixelate")
    effect.performClick(nil)
    let picker = tools.subviews.flatMap(\.subviews).compactMap { $0 as? NSSegmentedControl }.first { !$0.isHidden }!
    check(picker.label(forSegment: 0) == L10n.mosaic && picker.label(forSegment: 1) == L10n.blur &&
          picker.selectedSegment == 0 && effect.visibleRect == effect.bounds, "visible effect options")
    func chooseEffect(_ index: Int) {
        picker.selectedSegment = index
        check(picker.sendAction(picker.action, to: picker.target), "switch effect")
    }
    let mosaicIcon = effect.image
    chooseEffect(1)
    check(canvas.tool == .blur && effect.tag == Tool.blur.rawValue && effect.image != nil && effect.image !== mosaicIcon &&
          !canvas.model.canUndo, "switch the drawing effect without adding history")
    tools.testButton(L10n.lineAndArrow).performClick(nil)
    check(picker.isHidden, "hide effect options for other tools")
    effect.performClick(nil)
    check(canvas.tool == .blur && CaptureTools().testButton(L10n.effectTool).tag == Tool.blur.rawValue,
          "reuse blur in this capture and a new pin editor")
    drag(110, 160, 120, 80)
    property(32)
    let blurred = canvas.selectedMark!
    var pixelated = blurred
    pixelated.tool = .mosaic
    chooseEffect(0)
    check(canvas.selectedMark == pixelated && canvas.model.state.marks == [pixelated], "convert the same region and strength")
    canvas.history(redo: false)
    check(canvas.selectedMark == blurred && picker.selectedSegment == 1 && effect.tag == Tool.blur.rawValue, "undo effect change")
    canvas.history(redo: true)
    check(canvas.selectedMark == pixelated && picker.selectedSegment == 0 && canvas.tool == .mosaic, "redo effect change")
    canvas.tool = .select
    drag(170, 200)
    chooseEffect(1)
    check(canvas.tool == .select && canvas.selectedMark == blurred, "convert a selected region without leaving pointer mode")

    let cases: [(Tool, ShapeStyle.Kind)] = ShapeStyle.Kind.allCases.filter { !$0.usesContour }.map { (.shape, $0) }
        + [Tool.highlight, .mosaic, .blur, .pen, .line, .arrow].map { ($0, .rectangle) }
    for (tool, kind) in cases {
        canvas.model = empty
        canvas.tool = tool
        if tool == .shape { canvas.shape = ShapeStyle(kind: kind) }
        drag(110, 160, 120, 80)
        let mark = canvas.model.state.marks[0]
        check(canvas.selectedMark == mark && mark.tool == tool, "retains selected layer \(tool)")
        canvas.tool = .select
        if tool == .line || tool == .arrow || tool == .pen || kind == .ellipse {
            drag(115, 235)
            check(!canvas.hasSelection, "empty corner misses \(tool)")
        }
        drag(170, 200, 20, 15)
        let moved = mark.moved(dx: 40, dy: 30)
        check(canvas.selectedMark == moved && canvas.styleTool == tool, "move selected \(tool)")
        drag(250, 255, 30, 10)
        let resized = canvas.model.state.marks[0]
        check(resized.rect == CGRect(x: 160, y: 150, width: 300, height: 180), "resize \(tool) \(resized.rect)")
        canvas.history(redo: false)
        check(canvas.model.state.marks == [moved], "one undo per resize \(tool)")
        canvas.history(redo: true)
        check(canvas.model.state.marks == [resized], "redo resize \(tool)")
        drag(205, 220)
        if tool == .highlight {
            property(60)
            check(canvas.selectedMark?.opacity == 0.6, "opacity saved")
        } else if tool == .blur || tool == .mosaic {
            property(32)
            check(canvas.selectedMark?.width == 8, "filter strength")
            check(!tools.subviews.flatMap(\.subviews).contains { $0 is NSColorWell && !$0.isHidden }, "filter palette")
        } else {
            canvas.color = .systemBlue
            canvas.stroke = 8
            canvas.restyle()
            check(canvas.selectedMark?.color == .systemBlue && canvas.selectedMark?.width == 8, "style \(tool)")
        }
        if mark.hasEndpoints {
            drag(130, 175, 20, 95, flags: .shift)
            let ends = canvas.selectedMark!.points
            check(ends[1] == resized.points[1] && ends[0].y == ends[1].y, "snap first endpoint")
        }
        canvas.removeMark()
        check(canvas.model.state.marks.isEmpty, "delete \(tool)")
        canvas.history(redo: false)
        check(canvas.model.state.marks.count == 1, "undo delete \(tool)")
    }

    canvas.model = empty
    tools.testButton(L10n.shapeTool).performClick(nil)
    let palette = tools.testButton(L10n.rectangle).superview!
    let paint = palette.subviews.compactMap { $0 as? NSSegmentedControl }.first { !$0.isHidden }!
    let pixels = palette.subviews.compactMap { $0 as? PixelControls }.first!
    func fill(_ enabled: Bool) {
        paint.selectedSegment = enabled ? 1 : 0
        check(paint.sendAction(paint.action, to: paint.target), "change shape paint")
    }
    check(canvas.tool == .shape && !palette.subviews.contains { $0.toolTip == L10n.pixels("5") },
          "one shape tool and no stroke presets")
    tools.testButton(L10n.rectangle).performClick(nil)
    fill(false)
    drag(260, 145, 180, 120)
    let center = CGPoint(x: 600, y: 210), corner = CGPoint(x: 430, y: 100)
    let outline = canvas.selectedMark!
    check(!outline.hits(center, tolerance: 1, interior: false) && canvas.model.hex(at: center) == "#FFFFFF",
          "outline leaves the middle open")
    await inspect(panel, "shape-outline")
    let origin = paint.convert(CGPoint.zero, to: tools)
    fill(true)
    check(paint.convert(CGPoint.zero, to: tools) == origin, "paint controls stay under the cursor")
    check(pixels.isHidden && canvas.selectedMark!.hits(center, tolerance: 1, interior: false),
          "fill hides width and makes the middle draggable")
    let sampler = tools.testButton(L10n.sampleColor)
    let sampleBoard = NSPasteboard.withUniqueName()
    defer { sampleBoard.releaseGlobally() }
    canvas.board = sampleBoard
    let changes = sampleBoard.changeCount
    tools.sampleScreenColor = { $0(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)) }
    sampler.performClick(nil)
    check(canvas.model.hex(at: corner) == "#0000FF" && sampleBoard.changeCount == changes,
          "one-click sampling colors the selected shape without copying")
    tools.testButton(L10n.ellipseTool).performClick(nil)
    let ellipse = canvas.selectedMark!
    check(ellipse.shape == ShapeStyle(kind: .ellipse, filled: true) && ellipse.rect == outline.rect &&
          canvas.model.hex(at: center) == "#0000FF" && canvas.model.hex(at: corner) == "#FFFFFF" &&
          !ellipse.hits(corner, tolerance: 1, interior: false), "filled ellipse has curved hits and output")
    await inspect(panel, "shape-fill")
    tools.sampleScreenColor = { $0(nil) }
    sampler.performClick(nil)
    canvas.history(redo: false)
    check(canvas.selectedMark?.shape == ShapeStyle(filled: true), "cancel sampling adds no undo step")
    canvas.history(redo: true)
    canvas.tool = .select
    drag(350, 205)
    check(canvas.selectedMark == ellipse && paint.selectedSegment == 1, "reselect shows saved shape style")
    fill(false)
    check(!pixels.isHidden && canvas.selectedMark?.width == outline.width && canvas.model.hex(at: center) == "#FFFFFF",
          "switch back to outline with previous width")
    canvas.tool = .shape
    fill(false)
    canvas.model = empty
    let polygon = tools.testButton(L10n.polygonTool)
    let freeform = tools.testButton(L10n.freeformTool)
    for button in [polygon, freeform] {
        let p = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
        check(button.image != nil && view.hitTest(p) === button, "new shape icons are visible and clickable")
    }
    polygon.performClick(nil)
    drag(110, 160)
    drag(230, 160)
    drag(230, 240)
    canvas.rightMouseDown(with: event(.rightMouseDown, 230, 240))
    check(canvas.placingPoints && canvas.canRedo && !canvas.model.canUndo, "right-click undoes one polygon vertex")
    canvas.history(redo: true)
    canvas.mouseMoved(with: event(.mouseMoved, 150, 280))
    drag(112, 161)
    let triangle = canvas.selectedMark!
    let inside = CGPoint(x: 300, y: 160)
    let outside = CGPoint(x: 140, y: 250)
    check(triangle.isPolygon && triangle.points.count == 3 && !canvas.placingPoints &&
          triangle.hits(CGPoint(x: 240, y: 200), tolerance: 1, interior: false), "close on the first vertex without preview points")
    check(!triangle.hits(inside, tolerance: 1, interior: false) && triangle.hits(inside, tolerance: 1, interior: true) &&
          !triangle.hits(outside, tolerance: 1, interior: true), "polygon hits respect outline and empty corners")
    drag(230, 240, -20, 10)
    check(canvas.selectedMark?.points.last == CGPoint(x: 320,y: 300), "drag a polygon vertex")
    canvas.history(redo: false)
    check(canvas.model.state.marks == [triangle], "undo vertex edit")
    canvas.history(redo: false)
    check(canvas.model.state.marks.isEmpty, "closed polygon undoes in one step")
    canvas.history(redo: true)
    drag(200, 160)
    fill(true)
    check(canvas.model.hex(at: inside) != "#FFFFFF" && canvas.model.hex(at: outside) == "#FFFFFF", "polygon fill")
    let filledTriangle = canvas.model.state.marks[0]
    freeform.performClick(nil)
    check(canvas.model.state.marks == [filledTriangle] && !canvas.hasSelection, "a new drawing gesture retains existing geometry")
    drag(300, 160, 120, 80)
    check(canvas.model.state.marks.count == 1, "a straight drag has no enclosed area")
    canvas.mouseDown(with: event(.leftMouseDown, 300, 160))
    for (x,y) in [(300,200),(310,240),(360,250),(410,245),(420,190)] {
        canvas.mouseDragged(with: event(.leftMouseDragged, CGFloat(x), CGFloat(y)))
    }
    canvas.mouseUp(with: event(.leftMouseUp, 420, 160))
    let traced = canvas.selectedMark!
    let middle = CGPoint(x: 620, y: 200)
    check(traced.shape.kind == .freeform && traced.points.count == 7 && traced.hits(middle, tolerance: 1, interior: false)
          && canvas.model.hex(at: middle) != "#FFFFFF", "freeform closes and fills on release")
    fill(false)
    check(canvas.model.hex(at: middle) == "#FFFFFF" && canvas.model.hex(at: CGPoint(x: 620, y: 120)) != "#FFFFFF",
          "freeform outline includes closing edge")
    drag(422, 252, 20, 15)
    check(canvas.selectedMark?.points.count == traced.points.count && canvas.selectedMark?.rect.width == traced.rect.width + 40,
          "resizing retains each freeform point")
    polygon.performClick(nil)
    drag(90, 290)
    drag(170, 290)
    view.keyDown(with: key(53))
    check(!canvas.placingPoints && canvas.model.state.marks.count == 2, "escape discards just the unfinished polygon")
    drag(90, 290)
    drag(170, 290)
    drag(170, 330)
    view.keyDown(with: key(36))
    check(canvas.selectedMark?.isPolygon == true && canvas.model.state.marks.count == 3, "return closes polygon")
    tools.testButton(L10n.rectangle).performClick(nil)

    canvas.model = empty
    canvas.tool = .number
    drag(120, 140)
    property(8, number: true)
    property(80)
    check(canvas.selectedMark?.text == "8" && canvas.selectedMark?.width == 8, "badge properties")
    drag(144, 164, 10, 10)
    check(canvas.selectedMark?.rect.size == CGSize(width:120,height:120), "circular badge resize")

    canvas.model = empty
    canvas.tool = .highlight
    drag(110, 150, 180, 120)
    let first = canvas.selectedMark!
    drag(160, 200, 175, 100, flags: .option)
    canvas.color = .systemBlue
    canvas.restyle()
    let second = canvas.selectedMark!
    let overlap = CGPoint(x: 320, y: 240)
    let original = canvas.model.render()!
    let menu = canvas.layerMenu(at: overlap)!
    menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.markBack))
    check(canvas.model.state.marks == [second, first] && canvas.selectedMark == second &&
          !pixelsEqual(original, canvas.model.render()!), "send behind without flattening")
    canvas.history(redo: false)
    check(pixelsEqual(original, canvas.model.render()!), "undo stacking")
    canvas.tool = .mosaic
    drag(190, 195, 100, 60)
    canvas.tool = .blur
    drag(180, 185, 120, 85)
    let effectMenu = canvas.layerMenu(at: overlap)!
    check(effectMenu.item(withTitle: L10n.markFront)?.isEnabled == false &&
          effectMenu.item(withTitle: L10n.markBack)?.isEnabled == true &&
          effectMenu.item(withTitle: L10n.duplicateMark) != nil && canvas.styleTool == .blur,
          "top effect can be duplicated or sent back")

    let stack = canvas.model.state
    let choices = effectMenu.item(withTitle: L10n.chooseLayer)!.submenu!
    check(choices.items.map(\.tag) == [3,2,1,0] && choices.items.first?.state == .on, "layer menu follows hit priority")
    choices.performActionForItem(at: 3)
    check(canvas.selectedMark == first, "select a covered layer from the menu")
    drag(210, 220, flags: .command)
    check(canvas.styleTool == .blur, "cycle to top")
    drag(210, 220, flags: [.command, .shift])
    check(canvas.selectedMark == first && canvas.model.state == stack, "reverse cycle without reordering")
    drag(210, 220, 6, 4)
    check(canvas.selectedMark == first.moved(dx: 12, dy: 8) && canvas.model.state.marks.dropFirst() == stack.marks.dropFirst(),
          "drag covered layer without moving the effects")

    canvas.model = empty
    canvas.tool = .shape
    canvas.shape = ShapeStyle()
    drag(400, 102, 148, 75)
    let edge = canvas.selectedMark!
    view.keyDown(with: key(2, .command))
    check(canvas.selectedMark == edge.moved(dx: -24, dy: 24), "duplicate away from lower right corner")

    canvas.model = empty
    canvas.tool = .text
    drag(120, 200)
    canvas.input!.insertText("CropTack", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(!canvas.handleMarkKey(key(123)) && !canvas.handleMarkKey(key(2, .command)), "text input owns keys")
    canvas.finishText()
    let text = canvas.selectedMark!
    view.keyDown(with: key(2, .command))
    check(canvas.selectedMark == text.moved(dx: 24, dy: -24), "duplicate retains text layout and font")

    canvas.model = empty
    canvas.tool = .shape
    canvas.shape = ShapeStyle()
    drag(72, 135, 140, 110)
    canvas.tool = .arrow
    drag(245, 285, 100, -55)
    canvas.tool = .number
    drag(375, 210)
    property(80)
    canvas.tool = .highlight
    drag(280, 140, 180, 30)
    property(45)
    await inspect(panel, "mark-highlight")
    let source = canvas.selectedMark!
    let region = view.selection
    view.keyDown(with: key(124, [.numericPad, .function]))
    for _ in 0..<2 { view.keyDown(with: key(124, repeatKey: true)) }
    check(canvas.selectedMark == source.moved(dx: 3, dy: 0) && view.selection == region, "source pixel nudges on Retina")
    canvas.history(redo: false)
    check(canvas.selectedMark == source, "undo one held arrow")
    view.keyDown(with: key(126, .shift))
    check(canvas.selectedMark == source.moved(dx: 0, dy: 10), "coarse nudge")
    canvas.history(redo: false)
    view.keyDown(with: key(2, .command))
    view.keyDown(with: key(2, .command, repeatKey: true))
    let copy = source.moved(dx: 24, dy: -24)
    check(canvas.selectedMark == copy && canvas.model.state.marks.suffix(2) == [source, copy], "select independent copy")
    await inspect(panel, "layer-copy")
    canvas.history(redo: false)
    check(canvas.selectedMark == source && canvas.model.state.marks.count == 4, "undo selects original")
    canvas.history(redo: true)
    check(canvas.selectedMark == copy && canvas.model.state.marks.count == 5, "redo selects copy")
    canvas.history(redo: false)
    canvas.tool = .select
    drag(375, 210)
    await inspect(panel, "mark-number")
    drag(295, 258)
    await inspect(panel, "mark-arrow")
    guard !quietTests else { return }
    let document = canvas.model
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let pin = Pin(image: document.render()!, frame: view.selection, board: board, postpone: true, document: document)
    defer { pin.close() }
    pin.edit()
    let reopened = pin.editing!.canvas
    check(reopened.tool == .select && reopened.model.state == document.state, "pin reopens in selection mode")
    let arrow = document.state.marks[1]
    let actions = reopened.layerMenu(at: arrow.points[0])!
    pin.editZoom(1.25)
    pin.sendEvent(key(125, in: pin))
    check(reopened.selectedMark == arrow.moved(dx: 0, dy: -1), "zoomed pin moves one source pixel")
    reopened.history(redo: false)
    let count = board.changeCount
    check(pin.performKeyEquivalent(with: key(2, .command, in: pin)) && board.changeCount == count &&
          reopened.model.state.marks.count == 5, "duplicate bypasses clipboard")
    check(pin.performKeyEquivalent(with: key(8, .command, in: pin)), "pin still copies image")
    let data = board.data(forType: .png) ?? board.data(forType: .tiff)
    let bitmap = data.flatMap { NSBitmapImageRep(data: $0) }
    check(bitmap?.pixelsWide == 1000 && bitmap?.pixelsHigh == 520, "copy includes whole crop")
    reopened.history(redo: false)
    actions.performActionForItem(at: actions.indexOfItem(withTitle: L10n.markFront))
    pin.applyEditing()
    pin.edit()
    check(pin.editing!.canvas.model.state.marks.last?.tool == .arrow, "pin retains reordered editable layers")
    print("Annotation layers, grips, endpoints, styles, ordering and pin re-edit PASS")
}
