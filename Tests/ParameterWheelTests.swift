import AppKit

@MainActor
private func parameterEvent(_ target: NSView, x: Int32 = 0, y: Int32, precise: Bool = false,
                            fast: Bool = false, inertia: Bool = false, flags: CGEventFlags = []) -> NSEvent {
    let p = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
    let screen = target.window!.convertPoint(toScreen: p)
    let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                     wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)!
    cg.location = CGPoint(x: screen.x, y: NSScreen.screens[0].frame.height - screen.y)
    cg.flags = fast ? flags.union(.maskShift) : flags
    if inertia { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2) }
    return NSEvent(cgEvent: cg)!
}

@MainActor
func testParameterWheel() async {
    let panel = KeyPanel(CGRect(x: 120, y: 170, width: 660, height: 390))
    defer { panel.close() }
    let background = rgbaContext(1320,780)!
    if CommandLine.arguments.contains("inspect") {
        background.setFillColor(gray: 1, alpha: 1)
        background.fill(CGRect(x: 0, y: 0, width: 1320, height: 780))
        background.setFillColor(NSColor.systemBlue.cgColor)
        for x in stride(from: 150, to: 1100, by: 24) {
            background.fill(CGRect(x: x, y: 260, width: 10, height: 320))
        }
    }
    var ticks = WheelTicks()
    check(ticks.take(17, precise: true, limit: 4) == 0 && ticks.take(-1, precise: true, limit: 4) == 0 &&
          ticks.take(-17, precise: true, limit: 4) == -1, "reversal discards the previous direction")
    check(ticks.take(180, precise: true, limit: 4) == 4 && ticks.take(180, precise: true, limit: 1) == 1,
          "same threshold with separate parameter and smart selection limits")
    let image = background.makeImage()!
    let view = SelectionView(panel.contentView!.bounds, image: image) { _,_ in }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    if !quietTests { panel.makeKeyAndOrderFront(nil) }
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x:x,y:y), modifierFlags: flags, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
    }
    view.mouseDown(with: mouse(.leftMouseDown,60,110))
    view.mouseUp(with: mouse(.leftMouseUp,600,340))
    let bar = view.subviews.compactMap { $0 as? CaptureTools }.first!
    bar.testButton(L10n.lineAndArrow).performClick(nil)
    let canvas = view.subviews.compactMap { $0 as? Canvas }.first!
    let empty = canvas.model
    func draw(_ tool: Tool) {
        canvas.model = empty
        canvas.tool = tool
        canvas.stroke = 5
        canvas.opacity = 0.32
        canvas.mouseDown(with: mouse(.leftMouseDown,150,270))
        canvas.mouseUp(with: mouse(.leftMouseUp,420,180))
    }
    func control(_ tools: CaptureTools, _ title: String) -> NSView {
        let children = tools.subviews.flatMap(\.subviews)
        return (children + children.flatMap(\.subviews)).first { $0.toolTip == title && !$0.isHiddenOrHasHiddenAncestor }!
    }
    func wheel(_ target: NSView, y: Int32 = 1, precise: Bool = false, fast: Bool = false) {
        target.scrollWheel(with: parameterEvent(target, y:y, precise:precise, fast:fast))
    }
    draw(.arrow)
    let width = control(bar,L10n.scrollStroke)
    let nudge = CommandLine.arguments.contains("nudge-perf")
    if nudge || CommandLine.arguments.contains("wheel-perf") {
        let original = canvas.selectedMark!
        var wall = [Double](), cpu = [Double]()
        panel.displayIfNeeded()
        CATransaction.flush()
        for i in 0...20 {
            autoreleasepool {
                let event = nudge ? NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: i > 0, keyCode: 124)! : parameterEvent(width, y:1)
                let start = CACurrentMediaTime(), ticks = clock()
                if nudge { view.keyDown(with: event) } else { width.scrollWheel(with: event) }
                panel.displayIfNeeded()
                CATransaction.flush()
                wall.append((CACurrentMediaTime()-start)*1000)
                cpu.append(Double(clock()-ticks)*1000/Double(CLOCKS_PER_SEC))
            }
        }
        if nudge {
            check(canvas.selectedMark == original.moved(dx: 21, dy: 0), "benchmark applies every nudge")
        } else { check(canvas.selectedMark?.width == 26, "benchmark applies every wheel step") }
        for series in [wall,cpu] {
            let warm = series.dropFirst().sorted()
            print("first p50 p95 ms",series[0],warm[9],warm[18])
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("peak RSS MiB",usage.ru_maxrss/1048576)
        return
    }
    var gesture = ParameterWheel()
    func motion(_ y: Int32, phase: CGScrollPhase) -> NSEvent {
        let event = parameterEvent(width, y: y, precise: true).cgEvent!
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        return NSEvent(cgEvent: event)!
    }
    func ignored(_ action: ParameterWheel.Action) -> Bool {
        if case .ignore = action { return true }
        return false
    }
    check(ignored(gesture.consume(motion(9, phase: .began), over: .brush, on: .toolbar)) &&
          ignored(gesture.consume(motion(18, phase: .changed), over: .brush, on: .canvas)) &&
          ignored(gesture.consume(motion(18, phase: .changed), over: .opacity, on: .toolbar)),
          "one trackpad gesture cannot switch surface or field")
    check(ignored(gesture.consume(motion(18, phase: .cancelled), over: .brush, on: .toolbar)) &&
          ignored(gesture.consume(motion(9, phase: .began), over: .brush, on: .toolbar)),
          "cancel clears pending movement")
    _ = gesture.consume(motion(12, phase: .began), over: nil, on: .toolbar)
    check(ignored(gesture.consume(motion(18, phase: .changed), over: .brush, on: .canvas)),
          "toolbar browsing cannot turn into canvas zoom")
    let cancel = motion(24, phase: .cancelled)
    check(WheelMotion(cancel).delta == 0, "cancellation cannot move the tool strip")
    let first = canvas.selectedMark!
    let viewport = bar.testButton(L10n.lineAndArrow).superview!
    let origin = viewport.bounds.origin
    wheel(width)
    wheel(control(bar,L10n.strokeLarger))
    check(canvas.selectedMark?.width == 7 && viewport.bounds.origin == origin, "vertical wheel adjusts stroke without paging")
    await inspect(panel,"wheel-width")
    wheel(width,fast:true)
    check(canvas.selectedMark?.width == 12, "coarse wheel step")
    canvas.history(redo:false)
    check(canvas.model.state.marks == [first] && canvas.selectedMark == first && canvas.stroke == 5, "undo one wheel burst")
    canvas.history(redo:true)
    check(canvas.model.state.marks[0].width == 12, "redo wheel burst")
    wheel(width)
    canvas.color = .systemGreen
    canvas.restyle()
    wheel(width)
    canvas.history(redo:false)
    check(canvas.selectedMark?.width == 13 && canvas.selectedMark?.color == .systemGreen, "color click splits history")
    draw(.line)
    wheel(width)
    wheel(width,y:-1)
    canvas.history(redo:false)
    check(canvas.model.state.marks.isEmpty, "reversed wheel leaves no empty undo step")
    wheel(width, y: 15, precise: true)
    draw(.shape)
    wheel(width,y:8,precise:true)
    check(canvas.selectedMark?.width == 5,"tiny trackpad motion ignored")
    wheel(width,y:10,precise:true)
    check(canvas.selectedMark?.width == 6,"trackpad threshold")
    let coast = parameterEvent(width,y:90,precise:true,inertia:true)
    check(!coast.momentumPhase.isEmpty, "synthetic momentum event")
    width.scrollWheel(with:coast)
    check(canvas.selectedMark?.width == 6 && viewport.bounds.origin == origin, "ignore inertial tail")
    width.scrollWheel(with: parameterEvent(width,x:-30,y:1,precise:true))
    check(canvas.selectedMark?.width == 6 && viewport.bounds.origin != origin, "horizontal scroll still browses")
    draw(.shape)
    for _ in 0..<8 { wheel(width, y:-1) }
    check(canvas.selectedMark?.width == 1, "lower bound")
    for _ in 0..<8 { wheel(width, fast:true) }
    check(canvas.selectedMark?.width == 32, "upper bound")
    let entry = width as! NSTextField
    func typeWidth(_ input: String) {
        entry.stringValue = input
        entry.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: entry))
    }
    typeWidth("22")
    let box = entry.superview as! PixelControls
    let suffix = box.subviews.compactMap { $0 as? NSTextField }.first { $0 !== entry }!
    let numberFrame = entry.frame
    let unitWidth = (suffix.stringValue as NSString).size(withAttributes: [.font: suffix.font!]).width
    let digitWidth = (entry.stringValue as NSString).size(withAttributes: [.font: entry.font!]).width
    let left = numberFrame.midX - digitWidth / 2
    let right = suffix.frame.midX + unitWidth / 2
    check(abs(left + right - box.bounds.width) < 0.5 && box.bounds.width == 54, "center number and unit together")
    box.mouseEntered(with: mouse(.mouseMoved, 0, 0))
    check(suffix.isHidden && entry.frame == numberFrame, "arrows replace the unit without shifting digits")
    await inspect(panel, "step-hover")
    box.mouseExited(with: mouse(.mouseMoved, 0, 0))
    check(!suffix.isHidden && entry.frame == numberFrame, "restore unit on exit")
    await inspect(panel, "step-rest")
    typeWidth("17")
    check(canvas.selectedMark?.width == 17 && entry.integerValue == 17, "enter an exact stroke width")
    typeWidth("33")
    check(canvas.selectedMark?.width == 17 && entry.integerValue == 17, "reject invalid stroke width")
    (control(bar, L10n.strokeSmaller) as! NSButton).performClick(nil)
    check(canvas.selectedMark?.width == 16, "decrement one pixel")
    bar.testButton(L10n.pen).performClick(nil)
    check(canvas.tool == .pen && bar.propertyMenu().items.isEmpty, "one pen without an opacity menu")
    draw(.pen)
    let originalPen = canvas.model.state.marks[0]
    let end = originalPen.points.last!
    let initialCursor = canvas.markCursor(at: end)!
    check(!canvas.hasSelection && initialCursor !== NSCursor.openHand, "pen remains active over finished ink")
    canvas.scrollWheel(with: parameterEvent(canvas, y: 1))
    canvas.scrollWheel(with: parameterEvent(canvas, y: 1, fast: true, flags: .maskCommand))
    canvas.scrollWheel(with: parameterEvent(canvas, y: -1, flags: .maskControl))
    check(canvas.stroke == 6 && entry.integerValue == 6 && canvas.opacity == 0.36 &&
          canvas.model.state.marks == [originalPen], "canvas wheel presets next size and opacity")
    let ink = canvas.markCursor(at: end)!
    check(ink !== initialCursor, "opacity updates even at minimum cursor size")
    canvas.mouseDown(with: mouse(.leftMouseDown,420,180,clicks:2))
    if !quietTests { NSCursor.closedHand.set() }
    canvas.mouseDragged(with: mouse(.leftMouseDragged,150,270))
    check(canvas.markCursor(at: end) === ink && (quietTests || NSCursor.current === ink),
          "drag across ink keeps the pen cursor")
    canvas.mouseUp(with: mouse(.leftMouseUp,150,270))
    let strokes = canvas.model.state.marks
    check(!canvas.hasSelection && strokes.count == 2 && strokes[0] == originalPen &&
          strokes[1].opacity == 0.36 && strokes[1].width == 6, "rapid overlapping gestures draw separate strokes")
    canvas.history(redo: false)
    canvas.mouseDown(with: mouse(.leftMouseDown,150,270,flags:.command))
    canvas.mouseUp(with: mouse(.leftMouseUp,150,270,flags:.command))
    check(canvas.selectedMark == originalPen, "explicit selection still edits existing ink")
    let opacity = control(bar, String.localizedStringWithFormat(L10n.scrollOpacity)) as! NSTextField
    let up = control(bar, L10n.opacityHigher) as! NSButton
    let down = control(bar, L10n.opacityLower) as! NSButton
    check(up.frame.midX == down.frame.midX && up.frame.minY == down.frame.maxY &&
          down.frame.minX >= opacity.frame.maxX, "stack adjustment arrows to the right")
    wheel(opacity)
    check(canvas.selectedMark?.opacity == 0.33 && canvas.selectedMark?.points == originalPen.points,
          "adjust opacity on the same pen stroke")
    typeWidth("64")
    wheel(control(bar, L10n.scrollBrush))
    check(canvas.selectedMark?.brushSize == 65 && canvas.selectedMark?.opacity == 0.33, "independent brush pixels")
    typeWidth("257")
    check(entry.integerValue == 65, "reject oversized brush")
    let roundButton = bar.testButton(L10n.roundBrush) as! CaptureButton
    let squareButton = bar.testButton(L10n.squareBrush) as! CaptureButton
    check(!roundButton.superview!.subviews.contains { !$0.isHidden && [L10n.mosaic, L10n.blur].contains($0.toolTip ?? "") },
          "pen palette has no effect swatches")
    roundButton.performClick(nil)
    let highlighted = canvas.selectedMark!
    let blank = CGPoint(x: 50, y: 60)
    let circle = canvas.markCursor(at: blank)!
    check(circle !== NSCursor.crosshair && circle === canvas.markCursor(at: blank) &&
          circle.hotSpot == CGPoint(x: 17, y: 17), "centered cached cursor follows Retina scale")
    squareButton.performClick(nil)
    let square = canvas.markCursor(at: blank)!
    check(square !== circle && square.hotSpot == circle.hotSpot && squareButton.highlightedTool &&
          !roundButton.highlightedTool, "change cursor with tip")
    func cursorInk(_ cursor: NSCursor, _ x: Int, _ y: Int) -> NSColor {
        let bitmap = NSBitmapImageRep(data: cursor.image.tiffRepresentation!)!
        return bitmap.colorAt(x: x * bitmap.pixelsWide / 34, y: y * bitmap.pixelsHigh / 34)!.usingColorSpace(.sRGB)!
    }
    check(cursorInk(circle, 3, 3).alphaComponent < 0.01 && abs(cursorInk(square, 3, 3).alphaComponent - 0.33) < 0.01 &&
          abs(cursorInk(circle, 17, 17).alphaComponent - 0.33) < 0.01 &&
          abs(cursorInk(square, 17, 17).alphaComponent - 0.33) < 0.01, "filled tips match shape and opacity")
    await inspect(panel, "pen-square")
    var expected = highlighted
    expected.penTip = .square
    check(canvas.selectedMark == expected, "switch tip without changing path, color, size or opacity")
    canvas.history(redo: false)
    check(canvas.selectedMark == highlighted && roundButton.highlightedTool, "undo the brush tip")
    bar.sampleScreenColor = { $0(.systemYellow) }
    bar.testButton(L10n.sampleColor).performClick(nil)
    check(canvas.selectedMark?.penTip == .round, "sampling color preserves the tip")
    let yellow = cursorInk(canvas.markCursor(at: blank)!, 17, 17)
    let reference = NSColor.systemYellow.usingColorSpace(.sRGB)!
    check(abs(yellow.greenComponent - reference.greenComponent) < 0.05 &&
          abs(yellow.redComponent - reference.redComponent) < 0.05 &&
          abs(yellow.blueComponent - reference.blueComponent) < 0.05, "cursor follows sampled color")
    func typeOpacity(_ value: Int) {
        opacity.integerValue = value
        opacity.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: opacity))
    }
    typeOpacity(99)
    up.performClick(nil)
    check(canvas.selectedMark?.opacity == 1 && canvas.selectedMark?.width == 65 &&
          canvas.selectedMark?.color == .systemYellow, "opaque pen keeps tip size and color")
    typeOpacity(101)
    check(opacity.integerValue == 100 && !up.isEnabled, "opacity upper limit")
    down.performClick(nil)
    wheel(opacity, fast: true)
    check(opacity.integerValue == 100 && canvas.selectedMark?.opacity == 1, "opacity arrow and fast wheel")
    await inspect(panel, "pen-round")
    for tool in [Tool.mosaic,.blur] {
        draw(tool)
        wheel(control(bar,L10n.effectSizeHint),y:-1)
        check(canvas.selectedMark?.width == 4.5, "filter pixels")
        let menu = bar.propertyMenu()
        check(menu.items.map(\.tag) == [8, 12, 18, 20, 32, 48] && menu.item(withTag: 18)?.state == .on,
              "filter menu includes the exact scrolled value")
        wheel(control(bar, L10n.effectSizeHint), fast: true)
        check(canvas.selectedMark?.width == 7, "accelerated filter step is ten source pixels")
        wheel(control(bar, L10n.effectSizeHint), y: -1, fast: true)
    }
    let brush = [L10n.blockBrush, L10n.squareBrush, L10n.roundBrush].map { bar.testButton($0) as! CaptureButton }
    func chooseBrush(_ index: Int) { brush[index].performClick(nil) }
    let rectangle = canvas.selectedMark!
    chooseBrush(2)
    check(!canvas.hasSelection && canvas.model.state.marks == [rectangle], "switch gesture without flattening the rectangle")
    canvas.mouseDown(with: mouse(.leftMouseDown,90,170))
    canvas.mouseDragged(with: mouse(.leftMouseDragged,130,150))
    canvas.mouseUp(with: mouse(.leftMouseUp,220,165))
    check(!canvas.hasSelection, "leave the effect brush ready for another stroke")
    canvas.mouseDown(with: mouse(.leftMouseDown,130,150,flags:.command))
    canvas.mouseUp(with: mouse(.leftMouseUp,130,150,flags:.command))
    typeWidth("80")
    wheel(control(bar,L10n.effectSizeHint))
    check(canvas.selectedMark?.points.count == 3 && canvas.selectedMark?.width == 5 &&
          canvas.selectedMark?.brushSize == 80, "brush size and blur radius change independently")
    await inspect(panel, "brush-blur")
    canvas.changeEffect(.mosaic)
    check(canvas.selectedMark?.tool == .mosaic && canvas.selectedMark?.brushSize == 80, "convert a round stroke")
    let round = canvas.selectedMark!
    chooseBrush(1)
    check(canvas.selectedMark?.effectBrush.shape == .square && canvas.selectedMark?.points == round.points,
          "change tip on the same path")
    await inspect(panel, "brush-square")
    canvas.history(redo: false)
    check(canvas.selectedMark == round && brush[2].highlightedTool, "undo the tip change")
    chooseBrush(0)
    check(canvas.sizeField == nil && canvas.model.state.marks.count == 2, "restore rectangular effect")
    draw(.number)
    wheel(control(bar,L10n.badgeSizeHint))
    wheel(control(bar,L10n.badgeIndexHint))
    check(canvas.selectedMark?.text == "2" && canvas.selectedMark?.width == 5.2, "independent number and diameter")
    canvas.history(redo:false)
    check(canvas.model.state.marks.first?.text == "1" && canvas.model.state.marks.first?.width == 5.2,
          "parameter switch separates undo groups")
    canvas.history(redo:false)
    check(canvas.model.state.marks.first?.width == 5, "second undo restores diameter")
    let badge = control(bar, L10n.badgeSizeHint)
    wheel(control(bar, L10n.badgeIndexHint), fast: true)
    check(canvas.selectedMark?.text == "2", "Shift never skips a badge number")
    canvas.stroke = 28
    canvas.restyle()
    wheel(badge)
    check(canvas.selectedMark?.rect.width == 280, "out-of-range badge cannot grow by scrolling")
    wheel(badge, y: -1, fast: true)
    check(canvas.selectedMark?.rect.width == 270 && bar.propertyMenu().item(withTag: 270)?.state == .on,
          "oversized badge moves gradually toward the preset range")
    wheel(badge, y: -1)
    check(canvas.selectedMark?.rect.width == 268, "normal diameter step is two pixels")
    canvas.history(redo: false)
    check(canvas.selectedMark?.rect.width == 280, "mixed step sizes share the same undo group")
    draw(.text)
    let field = control(bar,L10n.textSizeHint)
    let editor = canvas.input!
    editor.insertText("CropTack", replacementRange:NSRange(location:NSNotFound,length:0))
    let start = canvas.textFont.size
    wheel(field)
    check(canvas.textFont.size == start+1 && panel.firstResponder === editor, "live font size preserves typing")
    let selection = editor.selectedRange()
    func format(_ title: String) {
        let button = control(bar, title) as! CaptureButton
        check(button.image != nil, "visible text style symbol")
        button.performClick(nil)
    }
    format(L10n.textUnderline)
    let bold = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "b", charactersIgnoringModifiers: "b",
        isARepeat: false, keyCode: 11)!
    check(editor.performKeyEquivalent(with: bold), "bold shortcut while typing")
    format(L10n.textItalic)
    let all = Set(TextStyle.allCases)
    check(canvas.textFont.styles == all && editor.selectedRange() == selection &&
          editor.textStorage?.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int == 1 &&
          editor.typingAttributes[.underlineStyle] as? Int == 1, "combine styles without losing insertion point")
    editor.insertText("测试", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(editor.textStorage?.attribute(.underlineStyle, at: 8, effectiveRange: nil) as? Int == 1,
          "styles also apply to newly typed characters")
    canvas.finishText()
    let styled = canvas.model.render()!
    check(canvas.selectedMark?.textFont.styles == all, "committed style")
    func chineseText(italic: Bool) -> CGImage {
        var model = empty
        var mark = Mark(tool: .text, points: [.zero], text: "中文")
        if italic { mark.textFont.styles = [.italic] }
        mark.layoutText(in: CGRect(x: 10, y: 10, width: 160, height: 80))
        model.change { $0.marks.append(mark) }
        return model.render(CGRect(x: 0, y: 0, width: 180, height: 100))!
    }
    check(!pixelsEqual(chineseText(italic: false), chineseText(italic: true)), "italic applies to fallback glyphs")
    for style in TextStyle.allCases {
        format(style.presentation.title)
        check(canvas.selectedMark?.textFont.styles == all.subtracting([style]) &&
              !pixelsEqual(styled, canvas.model.render()!), "each style affects exported pixels")
        canvas.history(redo: false)
        check(canvas.selectedMark?.textFont.styles == all && pixelsEqual(styled, canvas.model.render()!),
              "one undo restores formatting")
    }
    check(canvas.handleMarkKey(bold) && !canvas.textFont.styles.contains(.bold), "bold shortcut on selected text")
    format(L10n.textItalic)
    format(L10n.textUnderline)
    check(canvas.textFont.styles.isEmpty, "independent text toggles")
    wheel(field, y:-1)
    check(canvas.selectedMark?.textFont.size == start, "committed text size")
    guard !quietTests else { return }
    let pin = Pin(image:canvas.model.render()!,frame:view.selection,postpone:true,document:canvas.model)
    defer { pin.close() }
    pin.edit()
    let editing = pin.editing!
    editing.canvas.tool = .shape
    let frame = pin.frame
    editing.canvas.stroke = 5
    let old = editing.canvas.stroke
    wheel(control(editing.tools,L10n.scrollStroke))
    check(editing.canvas.stroke == old+1 && pin.frame == frame && pin.alphaValue == 1, "pin toolbar isolated from pin zoom")
    editing.canvas.tool = .pen
    editing.canvas.stroke = 32
    editing.canvas.opacity = 0.5
    let penFrame = pin.frame
    pin.sendEvent(parameterEvent(editing.canvas, y: 1))
    pin.sendEvent(parameterEvent(editing.canvas, y: -1, flags: .maskControl))
    pin.sendEvent(parameterEvent(editing.canvas, y: -1, flags: .maskCommand))
    pin.sendEvent(parameterEvent(editing.canvas, y: 60, precise: true, inertia: true))
    check(editing.canvas.stroke == 33 && editing.canvas.opacity == 0.48 && pin.frame == penFrame &&
          pin.alphaValue == 1, "pen scroll takes priority over pin scrolling, zoom and opacity")
    let beforeZoom = editing.canvas.markCursor(at: blank)!
    pin.editZoom(1.5)
    let zoomed = editing.canvas.markCursor(at: blank)!
    check(zoomed.image.size.width > beforeZoom.image.size.width && editing.canvas.stroke == 33,
          "pin zoom scales the cursor without changing brush pixels")
    print("Wheel controls, precise input, inertia, grouped undo, live typing and pin routing PASS")
}
