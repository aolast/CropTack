import AppKit

@MainActor
func testCaptureRecovery(_ image: CGImage) async {
    // Hold the simulated system callback even after its task is cancelled.
    var pending = [CheckedContinuation<CGImage, Error>]()
    var returned = 0
    var timeouts = 0
    let capture = Capture(timeout: .milliseconds(150), screenshot: { _, _ in
        defer { returned += 1 }
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }, onTimeout: { timeouts += 1 })
    let access = ScreenAccess(preflight: { true })
    func start() async {
        await capture.begin(pin: true, access: access) { _, _, _, _ in
            check(false, "discard obsolete capture")
        }
    }
    func until(_ message: String, _ ready: () -> Bool) async {
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while !ready() {
            check(ContinuousClock.now < limit, message)
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
    let first = Task { await start() }
    await until("snapshot started") { pending.count == 1 }
    await start()
    check(capture.active && pending.count == 1, "no overlapping requests")
    await until("timeout releases the caller without a system callback") { timeouts == 1 }
    await first.value
    check(!capture.active && returned == 0, "timeout clears busy state")

    let retry = Task { await start() }
    await until("retry starts immediately") { pending.count == 2 }
    pending.removeFirst().resume(returning: image)
    await until("late image returned") { returned == 1 }
    check(capture.active && timeouts == 1, "late success cannot end the retry")
    capture.displayChanged()
    check(!capture.active, "display change releases pending capture immediately")
    let next = Task { await start() }
    await until("new capture after display change") { pending.count == 2 }
    await retry.value
    pending.removeFirst().resume(throwing: WindowSource.Failure.changed)
    await until("late error returned") { returned == 2 }
    check(capture.active && timeouts == 1, "late error cannot cancel the next capture")
    capture.cancel()
    pending.removeFirst().resume(returning: image)
    await next.value
    await until("last callback drained") { returned == 3 }
    check(!capture.active && timeouts == 1, "cancellation is silent")
    print("Capture timeout, retry, display change and stale callbacks PASS")
}

extension CaptureTools {
    func testButton(_ title: String) -> NSButton {
        let children = subviews.flatMap(\.subviews)
        return (subviews + children + children.flatMap(\.subviews)).compactMap { $0 as? CaptureButton }
            .first { $0.accessibilityLabel() == title }!
    }

    func testScrollTools(pin: Bool) {
        let first = testButton(L10n.selectTool), last = testButton(pin ? L10n.fit : L10n.frameMenu)
        let previous = testButton(L10n.previousTools), next = testButton(L10n.nextTools)
        let output = testButton(pin ? L10n.done : L10n.pinResult)
        let history = [testButton(L10n.undo), testButton(L10n.redo)]
        let actions = [testButton(L10n.cancel), testButton(L10n.save), testButton(L10n.copyResult), output]
        let fixed = history + actions
        let anchors = fixed.map(\.frame)
        let lines = subviews.compactMap { $0 as? NSBox }.sorted { $0.frame.minX < $1.frame.minX }
        check(lines.count == 2 && next.frame.maxX < lines[0].frame.minX && lines[0].frame.maxX < history[0].frame.minX
              && history[1].frame.maxX < lines[1].frame.minX && lines[1].frame.maxX < actions[0].frame.minX,
              "history has its own section before the output actions")
        check(zip(actions, actions.dropFirst()).allSatisfy { $0.frame.maxX < $1.frame.minX }, "output action order")
        check(history.allSatisfy { !$0.isEnabled }, "history is disabled before editing")
        check(!(subviews + subviews.flatMap(\.subviews)).contains { $0.toolTip == L10n.scanCodes }, "no scan button")
        func fixedVisible() -> Bool {
            fixed.allSatisfy { $0.superview === self && !$0.isHidden && bounds.contains($0.frame) }
        }
        let clip = first.superview!
        func visible(_ b: NSButton) -> Bool {
            let center = b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: superview)
            return clip.bounds.contains(b.frame) && hitTest(center) === b
        }
        func wheel(_ target: NSButton, _ x: Int32, _ y: Int32, precise: Bool) {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                             wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)!
            target.scrollWheel(with: NSEvent(cgEvent: cg)!)
        }
        let step = testButton(L10n.shapeTool).frame.minX - first.frame.minX
        check(step == 34 && first.frame.height == 30 && output.frame.width == 32,
              "toolbar uses a 34 pt pitch with separate tool and output targets")
        func checkGrid() {
            let icons = (subviews + clip.subviews).compactMap { $0 as? CaptureButton }.filter {
                $0.superview !== clip || clip.bounds.contains($0.frame)
            }
            let disks = icons.map { $0.convert($0.highlightFrame, to: self) }.sorted { $0.minX < $1.minX }
            check(disks.count >= 9 && disks.allSatisfy {
                $0.width == 26 && $0.height == 26 && $0.midY == previous.frame.midY
            }, "one axis and round highlights throughout the toolbar")
            check(disks.first!.minX == bounds.maxX - disks.last!.maxX && zip(disks, disks.dropFirst()).allSatisfy {
                $1.midX - $0.midX == step
            }, "uniform pitch through arrows, separators and output actions")
        }
        checkGrid()
        check(first.frame.width >= 30 && step - first.frame.width >= 4, "room between tool targets")
        check(frame.width <= 620 && !previous.isEnabled && next.isEnabled, "toolbar starts on first page")
        check(visible(first) && !visible(last), "first tool hit test")
        wheel(first, 0, -1, precise: false)
        check(clip.bounds.minX == step && previous.isEnabled, "mouse wheel over button steps one tool")
        wheel(output, -12, 0, precise: true)
        check(clip.bounds.minX == step + 12, "precise horizontal scroll over output")
        wheel(output, 5000, 0, precise: true)
        check(visible(first) && !previous.isEnabled, "clamp left")
        next.performClick(nil)
        check(visible(last) && !visible(first) && !next.isEnabled, "last tool reachable on second page")
        checkGrid()
        wheel(last, 0, -1, precise: false)
        check(visible(last) && fixedVisible() && fixed.map(\.frame) == anchors, "keep history and output stationary")
        previous.performClick(nil)
        check(visible(first) && !previous.isEnabled, "previous page reaches start")
        let original = frame
        let narrow = CGRect(x: 0, y: 0, width: 360, height: 300)
        let small = place(near: CGRect(x: 10, y: 150, width: 170, height: 40), within: narrow)
        check(narrow.contains(small) && visible(first), "toolbar fits narrow display")
        checkGrid()
        wheel(first, -5000, 0, precise: true)
        check(visible(last) && fixedVisible(), "last page on narrow display")
        place(near: CGRect(x: original.minX, y: original.maxY + 9, width: original.width, height: 1),
              within: original.insetBy(dx: -20, dy: -20))
        check(visible(last) && !next.isEnabled, "clamp offset after widening")
        previous.performClick(nil)
    }
}

@MainActor
func testToolbar() async {
    let g = rgbaContext(1200, 800)!
    g.setFillColor(NSColor.white.cgColor)
    g.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    g.setFillColor(NSColor.darkGray.cgColor)
    g.fill(CGRect(x: 0, y: 0, width: 300, height: 800))
    g.fill(CGRect(x: 300, y: 700, width: 900, height: 100))
    let image = g.makeImage()!
    testOptionRows(image)
    let rect = CGRect(x: 0, y: 0, width: 600, height: 400)
    // A 2x display to the left and above the main screen. Repeating a
    // selection must preserve both the fractional origin and its alpha mask.
    let display = rect.offsetBy(dx: -600, dy: 300)
    let local = CGRect(x: 135.5, y: 325.5, width: 42, height: 50)
    let global = local.offsetBy(dx: display.minX, dy: display.minY)
    let repeated = CaptureRegion(global, radius: 9).crop(image, in: display)
    let expected = extract(image, rect: local, size: rect.size, radius: 9)!
    check(repeated?.mask != nil && pixelsEqual(repeated!.image, expected), "repeat rounded region on a 2x secondary display")
    check(CaptureRegion(global).crop(image, in: rect) == nil, "reject missing repeat display")
    let outline = [CGPoint(x:0,y:0), CGPoint(x:1,y:0), CGPoint(x:0.6,y:1)]
    let curve = CaptureRegion(global, outline: outline).crop(image, in: display)
    check(curve?.mask != nil && pixelsEqual(curve!.image, extract(image, rect: local, size: rect.size, outline: outline)!), "repeat custom contour")
    var map = RegionMap(image)!
    let region = map.panel(at: CGPoint(x: 300, y: 200), in: rect, bounds: rect)
    check(abs(region.minX-150) <= 3 && abs(region.maxY-350) <= 3, "sidebar and header boundaries")
    for x in 144...156 {
        let pane = map.panel(at: CGPoint(x: x, y: 140), in: rect, bounds: rect)
        check(pane.width < 460, "divider crossing must not flash the whole window")
    }
    let panel = KeyPanel(rect)
    defer { panel.close() }
    var choice: CaptureAction?
    let view = SelectionView(rect, image: image) { v, _ in choice = v.action }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x:x, y:y), modifierFlags: [],
                           timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: mouse(.leftMouseDown, 70, 150))
    view.mouseUp(with: mouse(.leftMouseUp, 540, 310))
    let bar = view.subviews.compactMap { $0 as? CaptureTools }.first!
    check(view.bounds.contains(bar.frame), "toolbar fits")
    func button(_ title: String) -> NSButton {
        bar.testButton(title)
    }
    bar.testScrollTools(pin: false)
    bar.place(near: view.selection, within: view.bounds)
    for action in CaptureAction.allCases {
        let b = button(action.title)
        check(b.title.isEmpty && b.imagePosition == .imageOnly && b.image != nil, "icon-only output action")
        check(b.accessibilityLabel() == action.title, "localized output action label")
    }
    check(button(L10n.copyResult).frame.width >= 32 && button(L10n.pinResult).frame.width >= 32, "primary targets")
    let prefs = UserDefaults(suiteName:"local.snapin.tests.toolbar")!
    prefs.removeObject(forKey:"disableCaptureTools")
    check(SelectionView.showsToolbar(.area,preferences:prefs) && SelectionView.showsToolbar(.window,preferences:prefs)
          && !SelectionView.showsToolbar(.scroll,preferences:prefs), "default capture toolbar, manual scrolling")
    prefs.set(true,forKey:"disableCaptureTools")
    check(!SelectionView.showsToolbar(.area,preferences:prefs),"instant capture override")
    prefs.removeObject(forKey:"disableCaptureTools")
    for b in bar.subviews.compactMap({ $0 as? NSButton }) {
        let center = b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: view)
        check(view.hitTest(center) === b, "clickable toolbar action " + (b.toolTip ?? ""))
    }
    check(!view.subviews.contains { $0 is Canvas },"no canvas until drawing")
    if CommandLine.arguments.contains("inspect") { panel.makeKeyAndOrderFront(nil); await inspect(panel,"bar-compact") }
    func command(_ key: String, code: UInt16) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: code)!)
    }
    command("e", code: 14)
    check(choice == nil, "shortcut edits without finishing the selection")
    guard let canvas = view.subviews.first(where: { $0 is Canvas }) as? Canvas else { check(false,"inline canvas");return }
    check(view.hitTest(CGPoint(x:200,y:200)) === canvas,"draw in place")
    check(canvas.frame == view.selection && canvas.bounds.size == CGSize(width:940,height:320),"retina canvas")
    let source = view.selection
    button(L10n.crop).performClick(nil)
    let crop = button(L10n.crop)
    check(crop.visibleRect == crop.bounds, "selecting an offscreen tool reveals it")
    canvas.mouseDown(with: mouse(.leftMouseDown, 120, 170))
    canvas.mouseUp(with: mouse(.leftMouseUp, 390, 240))
    check(view.selection == source && view.previewRect == CGRect(x: 120, y: 170, width: 270, height: 70)
          && view.markedDocument?.render()?.width == 540, "crop without marks preserves repeat region")
    bar.frameStyle?(.dark)
    check(view.previewRect.width > 270 && !canvas.overlay, "frame preview includes source")
    canvas.history(redo: false)
    canvas.history(redo: false)
    check(view.previewRect == source && view.markedDocument == nil && canvas.overlay, "undo crop and frame")
    button(L10n.lineAndArrow).performClick(nil)
    canvas.mouseDown(with:mouse(.leftMouseDown,210,200))
    canvas.mouseDragged(with:mouse(.leftMouseDragged,329,260))
    canvas.mouseUp(with:mouse(.leftMouseUp,329,260))
    check(view.markedDocument?.state.marks.first?.points == [CGPoint(x:280,y:100),CGPoint(x:518,y:220)],"annotation in image pixels")
    check(button(L10n.undo).isEnabled && !button(L10n.redo).isEnabled,"undo status")
    button(L10n.undo).performClick(nil)
    check(view.markedDocument == nil && button(L10n.redo).isEnabled,"inline undo")
    button(L10n.redo).performClick(nil)
    button(L10n.shapeTool).performClick(nil)
    canvas.shape = ShapeStyle(filled: true)
    canvas.color = .black
    canvas.mouseDown(with:mouse(.leftMouseDown,370,196))
    canvas.mouseUp(with:mouse(.leftMouseUp,480,244))
    check(view.markedDocument?.hex(at:CGPoint(x:660,y:160)) == "#000000","inline filled rectangle")
    check(view.markedDocument?.hex(at:CGPoint(x:660,y:12)) == "#FFFFFF","no toolbar pixels")
    if !quietTests { // The scan strip is a child window.
        command("b", code: 11)
        check(view.lens?.active == true && view.markedDocument != nil, "scan the marked result with Command-B")
        view.lens?.dismiss()
        check(view.markedDocument != nil && !bar.isHidden, "back to annotations after scan")
    }
    for action in CaptureAction.allCases {
        button(action.title).performClick(nil)
        check(choice == action, "correct toolbar action")
    }
    if CommandLine.arguments.contains("inspect") {
        let room = CGRect(x:0,y:0,width:1000,height:600)
        let preview = KeyPanel(room.offsetBy(dx:180,dy:180))
        defer { preview.close() }
        let v = SelectionView(room,image:image) { _,_ in }
        preview.contentView = v
        v.configure(.area,candidates:[],precise:true)
        v.mouseDown(with:mouse(.leftMouseDown,136,200))
        v.mouseUp(with:mouse(.leftMouseUp,850,505))
        let toolbar = v.subviews.compactMap { $0 as? CaptureTools }.first!
        preview.makeKeyAndOrderFront(nil)
        await inspect(preview,"bar-wide")
        toolbar.testButton(L10n.nextTools).performClick(nil)
        await inspect(preview,"bar-next")
        toolbar.testButton(L10n.previousTools).performClick(nil)
        toolbar.testButton(L10n.lineAndArrow).performClick(nil)
        let c = v.subviews.compactMap { $0 as? Canvas }.first!
        c.mouseDown(with:mouse(.leftMouseDown,370,270))
        c.mouseUp(with:mouse(.leftMouseUp,520,400))
        await inspect(preview,"bar-drawing")
    }
    for screen in [CGRect(x: -1440,y: 200,width: 1440,height: 900), CGRect(x: 1920,y: -300,width: 2560,height: 1440)] {
        check(topDown(topDown(screen, height: 1080), height: 1080) == screen, "non-primary coordinates")
    }
    check(extract(image, rect: CGRect(x: 10,y: 20,width: 100,height: 60), size: rect.size)?.width == 200, "2x crop")
    check(extract(image, rect: CGRect(x: 10,y: 20,width: 100,height: 60), size: CGSize(width:1200,height:800))?.width == 100, "1x crop")
    print("Smart region, toolbar hit testing, multi-display coordinates PASS")
}

@MainActor
private func testSelectionGuides(_ image: CGImage) {
    for scale in [1, 2] {
        let bounds = CGRect(x: 0, y: 0, width: image.width / scale, height: image.height / scale)
        let host = CALayer()
        let aids = SelectionAids(image: image, bounds: bounds, host: host, style: CapturePreferences())
        aids.enabled = true
        let guide = host.sublayers!.compactMap { $0 as? CAShapeLayer }.first { $0.lineDashPattern != nil }!
        let glass = host.sublayers!.last!
        let sample = glass.sublayers!.first!
        let cursor = sample.sublayers!.last as! CAShapeLayer
        check(guide.lineWidth == 1.5 && cursor.lineWidth == 1.5 &&
              guide.strokeColor == AppColor.accent.color.withAlphaComponent(0.9).cgColor &&
              cursor.strokeColor == guide.strokeColor, "capture and loupe share the accent guide at \(scale)x")
        for (x, u) in [(bounds.midX, 68), (bounds.minX, 4), (bounds.maxX, 132)] {
            for (y, v) in [(bounds.midY, 68), (bounds.minY, 4), (bounds.maxY, 132)] {
                aids.update(CGPoint(x: x, y: y), selection: .zero, adjusting: true, showHandles: false)
                check(!glass.isHidden && cursor.position == CGPoint(x: u, y: v),
                      "loupe follows the sampled pixel at edges and corners")
            }
        }
        let stroke = cursor.path!.copy(strokingWithWidth: cursor.lineWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
        check(!stroke.contains(.zero) && stroke.contains(CGPoint(x: 4, y: 2)) &&
              [-120.0, 120.0].allSatisfy { stroke.contains(CGPoint(x: $0, y: 0)) && stroke.contains(CGPoint(x: 0, y: $0)) },
              "loupe arms reach all sides and leave the target pixel clear")
        for cell in CapturePreferences.cells {
            let container = CALayer()
            let style = CapturePreferences(crosshair: false, width: 2.5, opacity: 0.5, cell: cell)
            let custom = SelectionAids(image: image, bounds: bounds, host: container, style: style)
            custom.enabled = true
            let grid = container.sublayers![1] as! CAShapeLayer
            let loupe = container.sublayers!.last!
            let sample = loupe.sublayers!.first!
            let reticle = sample.sublayers!.last as! CAShapeLayer
            custom.update(.zero, selection: .zero, adjusting: true, showHandles: false)
            check(grid.path == nil && !loupe.isHidden && bounds.contains(loupe.frame), "magnifier without crosshair")
            check(reticle.position == CGPoint(x: cell/2, y: cell/2) && sample.bounds.width == 17*cell,
                  "corner pixel and constant sample count")
            custom.update(.zero, selection: bounds, adjusting: true, showHandles: false)
            check(grid.path != nil && grid.lineWidth == 2.5 && reticle.lineWidth == 1.5 &&
                  grid.strokeColor == AppColor.accent.color.withAlphaComponent(0.5).cgColor, "independent thirds and reticle")
        }
        aids.enabled = false
        aids.update(.zero, selection: .zero, adjusting: true, showHandles: false)
        check(glass.isHidden && guide.path == nil, "disabling guides hides the loupe too")
    }
}

@MainActor
func testCaptureUX() async {
    let previousUnit = UserDefaults.standard.object(forKey: "sizeInPoints")
    defer { UserDefaults.standard.set(previousUnit, forKey: "sizeInPoints") }
    UserDefaults.standard.removeObject(forKey: "sizeInPoints")
    let bounds = CGRect(x:0,y:0,width:640,height:400)
    let g = rgbaContext(1280,800)!
    g.scaleBy(x:2,y:2)
    g.setFillColor(gray:1,alpha:1)
    g.fill(bounds)
    g.setFillColor(gray:0.12,alpha:1)
    g.fillEllipse(in:CGRect(x:100,y:90,width:120,height:120))
    g.setFillColor(gray:1,alpha:1)
    g.fillEllipse(in:CGRect(x:182,y:126,width:48,height:48))
    let image = g.makeImage()!
    testSelectionGuides(image)
    var trace = CurveTrace()
    let map = RegionMap(image)!
    let seed = CGPoint(x:150,y:150)
    guard let curve = trace.find(map, at:seed, bounds:bounds) else { check(false,"trace concave arc"); return }
    let path = curve.path(in:curve.rect)
    check(path.contains(seed) && !path.contains(CGPoint(x:198,y:150)), "concavity retained")
    check(trace.find(map, at:CGPoint(x:5,y:5), bounds:bounds) == nil,"open background")
    let mask = extract(image, rect:curve.rect, size:bounds.size, outline:curve.outline)!
    let data = rgbaContext(mask.width,mask.height)!
    data.draw(mask,in:CGRect(x:0,y:0,width:mask.width,height:mask.height))
    func alpha(_ x: Int) -> UInt8 { data.data!.load(fromByteOffset:data.bytesPerRow*(mask.height/2)+x*4+3, as:UInt8.self) }
    check(alpha(mask.width/2) == 255 && alpha(mask.width*85/100) == 0,"outline exported as alpha")

    let panel = KeyPanel(bounds.offsetBy(dx:130,dy:150))
    defer { panel.close() }
    var completed: CGRect?
    let view = SelectionView(bounds, image:image) { _,r in completed = r }
    panel.contentView = view
    view.configure(.area,candidates:[],precise:true)
    panel.makeFirstResponder(view)
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        NSEvent.mouseEvent(with:type,location:CGPoint(x:x,y:y),modifierFlags:[],timestamp:0,
            windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
    }
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        view.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,
            windowNumber:panel.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)!)
    }
    let smart = SelectionView(bounds,image:image) { _,_ in }
    panel.contentView = smart
    smart.configure(.area,candidates:[],precise:false,smart:true)
    smart.mouseMoved(with:mouse(.mouseMoved,seed.x,seed.y))
    for _ in 0..<100 where smart.selection.isEmpty { try? await Task.sleep(for:.milliseconds(2)) }
    smart.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:seed,modifierFlags:[],timestamp:0,
        windowNumber:panel.windowNumber,context:nil,characters:"r",charactersIgnoringModifiers:"r",isARepeat:false,keyCode:15)!)
    check(!smart.cropOutline.isEmpty && smart.selection.approximately(curve.rect),"hover concave shape and press R")
    guard !quietTests else { return }
    panel.contentView = view
    panel.makeFirstResponder(view)
    panel.makeKeyAndOrderFront(nil)
    key(3)
    let centered = view.subviews.compactMap { $0 as? SizeEditor }.first!
    check(centered.locksSize && centered.frame.midX == bounds.midX && centered.frame.midY == bounds.midY,
          "centered fixed mode only without selection")
    await inspect(panel, "size-centered")
    key(53)
    view.mouseDown(with:mouse(.leftMouseDown,50,50))
    view.mouseDragged(with:mouse(.leftMouseDragged,330,254))
    if CommandLine.arguments.contains("inspect") { panel.makeKeyAndOrderFront(nil); await inspect(panel,"guides") }
    view.mouseUp(with:mouse(.leftMouseUp,330,254))
    func expectResize(_ position: NSCursor.FrameResizePosition) {
        check(NSCursor.current === NSCursor.frameResize(position: position, directions: .all),
              "bidirectional cursor for grip \(position)")
    }
    expectResize(.topRight) // No mouse move after the first release.
    let grips: [(CGFloat, CGFloat, NSCursor.FrameResizePosition)] = [
        (50, 254, .topLeft), (190, 254, .top), (330, 254, .topRight),
        (46, 152, .left), (326, 152, .right),
        (50, 50, .bottomLeft), (190, 50, .bottom), (330, 50, .bottomRight),
    ]
    for (x, y, position) in grips {
        let move = mouse(.mouseMoved, x, y)
        view.mouseMoved(with: move)
        expectResize(position)
        NSCursor.crosshair.set()
        view.cursorUpdate(with: move)
        expectResize(position)
    }
    view.mouseMoved(with: mouse(.mouseMoved, 40, 152))
    check(NSCursor.current === NSCursor.crosshair, "crosshair outside grip")
    view.mouseMoved(with: mouse(.mouseMoved, 190, 152))
    check(NSCursor.current === NSCursor.openHand, "open hand inside selection")
    view.mouseDown(with: mouse(.leftMouseDown, 190, 152))
    check(NSCursor.current === NSCursor.closedHand, "closed hand during move")
    view.mouseUp(with: mouse(.leftMouseUp, 190, 152))
    check(NSCursor.current === NSCursor.openHand, "restore open hand on release")
    view.mouseDown(with:mouse(.leftMouseDown,50,254))
    view.mouseDragged(with: mouse(.leftMouseDragged, 120, 205))
    view.cursorUpdate(with: mouse(.mouseMoved, 200, 140))
    expectResize(.topLeft)
    view.mouseUp(with:mouse(.leftMouseUp,49.5,254.5))
    expectResize(.topLeft)
    check(view.selection == CGRect(x:49.5,y:50,width:280.5,height:204.5),"one-pixel corner drag")
    let oldSize = view.selection
    let tag = view.subviews.first { $0.toolTip == L10n.editSize }!
    let label = tag.frame
    func editSize() -> SizeEditor {
        view.mouseDown(with: mouse(.leftMouseDown, tag.frame.midX, tag.frame.midY))
        view.mouseUp(with: mouse(.leftMouseUp, tag.frame.midX, tag.frame.midY))
        return view.subviews.compactMap { $0 as? SizeEditor }.first!
    }
    func inputKey(_ code: UInt16, _ text: String) {
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code)!)
    }
    func inputs(_ editor: SizeEditor) -> [NSTextField] {
        editor.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
    }
    func button(_ editor: SizeEditor, _ label: String) -> NSButton {
        editor.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == label || $0.title == label }!
    }
    let clicked = editSize()
    check(clicked.frame.origin == label.origin && clicked.frame.height < 50 && tag.isHidden,
          "clicking size edits at the label")
    check(panel.firstResponder === inputs(clicked)[0].currentEditor(), "focus width")
    inputKey(48, "\t")
    check(inputs(clicked)[1].currentEditor() != nil, "Tab switches to height")
    inputs(clicked)[1].stringValue = "40"
    button(clicked,L10n.lockDimensions).performClick(nil)
    inputKey(53, "\u{1b}")
    check(clicked.superview == nil && view.selection == oldSize && !tag.isHidden && completed == nil,
          "Escape restores original selection and discards pending lock")
    key(3)
    let popup = view.subviews.compactMap { $0 as? SizeEditor }.first!
    check(popup.frame == clicked.frame && !popup.locksSize, "F uses same inline size editor")
    let fields = inputs(popup)
    let units = popup.subviews.compactMap { $0 as? NSSegmentedControl }.first!
    check(fields.map(\.integerValue) == [561,409], "size editor uses current pixels")
    await inspect(panel,"fixed")
    units.selectedSegment = 1
    _ = units.sendAction(units.action,to:units.target)
    check(fields.map(\.doubleValue) == [280.5,204.5],"points retain half-point")
    fields[0].stringValue = "160"
    fields[1].stringValue = "80"
    button(popup,L10n.lockRatio).performClick(nil)
    fields[0].stringValue = "173"
    popup.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:fields[0]))
    check(fields[1].doubleValue == 86.5 && !popup.locksSize, "ratio independent of size lock")
    let apply = button(popup,L10n.applyDimensions)
    fields[0].stringValue = "99999"
    apply.performClick(nil)
    check(popup.superview === view && view.selection == oldSize && view.bounds.contains(popup.frame),
          "invalid input stays in place")
    fields[0].stringValue = "173"
    inputKey(36, "\r")
    let changed = view.selection
    check(popup.superview == nil && completed == nil && changed.size == CGSize(width:173,height:86.5),
          "Return applies points to pixels without capturing")
    view.mouseDown(with:mouse(.leftMouseDown,changed.maxX,changed.midY))
    view.mouseUp(with:mouse(.leftMouseUp,changed.maxX+0.5,changed.midY))
    check(view.selection.width == 173.5, "resize after numeric edit")
    let lock = editSize()
    check(inputs(lock)[0].doubleValue == 173.5, "reopen with last applied unit")
    button(lock,L10n.lockDimensions).performClick(nil)
    button(lock,L10n.applyDimensions).performClick(nil)
    let locked = view.selection
    view.mouseDown(with:mouse(.leftMouseDown,locked.maxX,locked.midY))
    view.mouseUp(with:mouse(.leftMouseUp,locked.maxX+2,locked.midY))
    check(view.selection == locked.offsetBy(dx: 2, dy: 0), "locked edges move instead of resizing")
    let unlock = editSize()
    check(unlock.locksSize, "reopening shows lock")
    button(unlock,L10n.unlockDimensions).performClick(nil)
    button(unlock,L10n.applyDimensions).performClick(nil)
    key(124,[.shift])
    check(view.selection.width == 174, "unlock enables pixel adjustments")
    view.placeSize(CGSize(width:200,height:80), centeredAt:CGPoint(x:635,y:395), locked:false)
    let edge = editSize()
    check(view.bounds.contains(edge.frame) && edge.frame.intersects(tag.frame), "editor clamped at top right")
    check(!edge.frame.intersects(view.selection), "leave small top-edge selection visible")
    await inspect(panel, "size-edge")
    key(53)
    print("Size label, F, Tab, Escape, Return, ratio, edge placement and independent lock PASS")
    view.placeSize(CGSize(width:301,height:151), centeredAt:CGPoint(x:bounds.midX,y:bounds.midY))
    let first = view.selection
    view.mouseMoved(with: mouse(.mouseMoved, first.maxX, first.midY))
    check(NSCursor.current === NSCursor.openHand, "fixed size offers move only")
    print("First release, eight resize cursors, drag lock, move and fixed mode PASS")
    view.mouseDown(with:mouse(.leftMouseDown,first.midX,first.midY))
    view.mouseUp(with:mouse(.leftMouseUp,first.midX+10,first.midY+5))
    key(124,[.control])
    key(126,[.shift])
    key(36)
    check(completed == first.offsetBy(dx:15,dy:5.5),"fixed area drag and keys")
    let crop = extract(image,rect:completed!,size:bounds.size)!
    check(crop.width == 301 && crop.height == 151,"odd pixel export")
    var model = Markup(image)
    model.change { $0.crop = CGRect(x:100,y:120,width:600,height:360) }
    for style in ImageFrame.allCases where style != .none {
        model.change { $0.frame = style }
        let output = model.render()!
        check(output.width > 600 && output.height > 360 && output.width == Int(model.state.output.width),"frame bounds")
        let preview = rgbaContext(900,600)!
        preview.translateBy(x:100,y:0)
        model.draw(in:preview)
        let outside = preview.data!.load(fromByteOffset:300*preview.bytesPerRow+120*4+3, as:UInt8.self)
        check(outside == 0,"frame gradient stays inside preview canvas")
        if CommandLine.arguments.contains("inspect") && style == .dark {
            try? PNG.data(output).write(to:URL(fileURLWithPath:".build/dark-frame.png"))
        }
        model.undo()
        check(model.render()?.width == 600,"frame undo keeps crop")
        model.redo()
        check(model.state.frame == style,"frame redo")
        model.undo()
    }
    if CommandLine.arguments.contains("inspect") {
        model.change { $0.frame = .light }
        let pin = Pin(image: model.render()!, frame: model.state.output.offsetBy(dx: 180, dy: 210),
                      postpone: true, document: model)
        pin.edit()
        await inspect(pin, "framed-inline")
        pin.close()
    }
    let canvas = Canvas(model)
    canvas.tool = .line
    canvas.color = .systemBlue
    canvas.stroke = 8
    canvas.restyle()
    canvas.tool = .shape
    canvas.shape.kind = .ellipse
    canvas.color = .systemOrange
    canvas.stroke = 3
    canvas.restyle()
    canvas.tool = .line
    check(canvas.color == .systemBlue && canvas.stroke == 8,"line style")
    let second = Canvas(model)
    second.tool = .shape
    check(second.shape.kind == .ellipse && second.color == .systemOrange && second.stroke == 3,"shape style across editors")
    print("Concave outline, pixel resize, fixed size, ratio, frame export, undo and per-tool style PASS")
}
