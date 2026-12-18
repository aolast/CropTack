import AppKit

@MainActor
func testSmartHover() async {
    let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
    let context = rgbaContext(1200, 800)!
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    context.setFillColor(NSColor.darkGray.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 300, height: 800))
    let image = context.makeImage()!
    let panel = KeyPanel(frame)
    defer { panel.close() }
    let candidate = TargetWindow(id: 40, pid: 42, frame: panel.frame)
    var results: [CGRect?] = []
    func setup() -> SelectionView {
        let view = SelectionView(frame, image: image) { _, rect in results.append(rect) }
        panel.contentView = view
        view.configure(.area, candidates: [candidate], precise: false, smart: true)
        return view
    }
    func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int = 200) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)!
    }
    let view = setup()
    view.mouseMoved(with: event(.mouseMoved, 70))
    view.mouseMoved(with: event(.mouseMoved, 350))
    let outline = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.last!
    for _ in 0..<100 where outline.path == nil { try? await Task.sleep(for: .milliseconds(5)) }
    check(abs((outline.path?.boundingBox.width ?? 0) - 450) < 3, "newest hover wins during indexing")
    view.mouseMoved(with: event(.mouseMoved, 70))
    check(abs((outline.path?.boundingBox.width ?? 0) - 150) < 3, "cached hover updates in the event handler")
    view.mouseDown(with: event(.leftMouseDown, 400))
    view.mouseUp(with: event(.leftMouseUp, 400))
    check(results.count == 1 && abs(results[0]!.width - 450) < 3, "click resolves its own pane")
    let fast = setup()
    fast.mouseDown(with: event(.leftMouseDown, 70))
    fast.mouseUp(with: event(.leftMouseUp, 70))
    fast.mouseMoved(with: event(.mouseMoved, 350))
    for _ in 0..<100 where results.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
    check(results.count == 2 && abs(results[1]!.width - 150) < 3, "click before indexing completes")
    let drag = setup()
    drag.mouseMoved(with: event(.mouseMoved, 320))
    drag.mouseDown(with: event(.leftMouseDown, 70))
    drag.mouseDragged(with: event(.leftMouseDragged, 320, 340))
    try? await Task.sleep(for: .milliseconds(40))
    drag.mouseUp(with: event(.leftMouseUp, 320, 340))
    check(results.last! == CGRect(x: 70, y: 200, width: 250, height: 140), "manual drag wins")
    let cancel = setup()
    cancel.mouseDown(with: event(.leftMouseDown, 70))
    cancel.mouseUp(with: event(.leftMouseUp, 70))
    cancel.cancelOperation(nil)
    try? await Task.sleep(for: .milliseconds(40))
    check(results.count == 4 && results[3] == nil, "cancel drops deferred click")
    print("Smart hover, click, manual drag and cancellation PASS")
}

// Match the half-point borders, row spacing and control height in Settings
// at desktop scale. Check the gap too, where joining two rows looks plausible.
@MainActor
private func testFaintElements() {
    let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let rows = [417, 501, 585].map { CGRect(x: 678, y: $0, width: 564, height: 76) }
    let button = CGRect(x: 870, y: 700, width: 184, height: 24)
    for scale in [1, 2] {
        for dark in [false, true] {
            let g = rgbaContext(1920 * scale, 1080 * scale)!
            g.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            g.setFillColor(gray: dark ? 0.12 : 1, alpha: 1)
            g.fill(bounds)
            g.setStrokeColor(gray: dark ? 0.22 : 0.90, alpha: 1)
            g.setLineWidth(0.5)
            for row in rows {
                g.addPath(CGPath(roundedRect: row.insetBy(dx: 0.25, dy: 0.25),
                                 cornerWidth: 12, cornerHeight: 12, transform: nil))
                g.strokePath()
            }
            // Two open dividers must not become a control.
            for y in [417, 493] {
                g.stroke(CGRect(x: 140, y: y, width: 280, height: 1))
            }
            g.setFillColor(gray: dark ? 0.19 : 0.92, alpha: 1)
            g.fill(button)
            // A stronger interior stroke used to pull the border in by 7 pt.
            g.setFillColor(gray: dark ? 1 : 0, alpha: 1)
            g.fill(button.insetBy(dx: 20, dy: 7))
            let image = g.makeImage()!
            let contours = Contours(RegionMap(image)!)
            for row in rows {
                let hits = contours.boxes(at: CGPoint(x: row.midX, y: row.midY), bounds: bounds)
                check(hits.contains { $0.rect.approximately(row) }, "faint settings row at desktop scale")
                check(hits.allSatisfy { $0.rect.height < row.height + 6 }, "no combined rows")
            }
            for p in [CGPoint(x: 960, y: 497), CGPoint(x: 280, y: 455)] {
                check(contours.boxes(at: p, bounds: bounds).isEmpty, "ignore gaps and open dividers")
            }
            let coarse = ElementBox(rect: button.insetBy(dx: 1, dy: 1))
            check(coarse.refined(in: image, bounds: bounds).rect.approximately(button, tolerance: 1),
                  "refine the button border without snapping to its label")
        }
    }

    // A smooth shadow under an icon must not produce a series of larger boxes.
    let sample = CGRect(x: 0, y: 0, width: 200, height: 160)
    let g = rgbaContext(200, 160)!
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(sample)
    g.setFillColor(gray: 0.2, alpha: 1)
    g.fill(CGRect(x: 64, y: 60, width: 48, height: 48))
    for i in 0..<20 {
        g.setFillColor(gray: 0.6 + CGFloat(i)*0.02, alpha: 1)
        g.fill(CGRect(x: 64, y: 59-i, width: 48, height: 1))
    }
    let icons = Contours(RegionMap(g.makeImage()!)!).boxes(at: CGPoint(x: 88, y: 84), bounds: sample)
    check(icons.contains { $0.rect.height == 48 }, "icon above a gradient")
    check(!icons.contains { (53...64).contains($0.rect.height) }, "ignore transitions inside the shadow")
}

@MainActor
func testElements() async {
    testFaintElements()
    testSimpleShapes()
    await testAvatars()
    testFloatingWindows()
    let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let backing = TargetWindow(id: 11, pid: 30, frame: bounds, isDock: true)
    for strip in [CGRect(x: 0,y: 0,width: 1920,height: 76), CGRect(x: 0,y: 0,width: 74,height: 1080),
                  CGRect(x: 1846,y: 0,width: 74,height: 1080)] {
        let visible = strip.height < 1080 ? CGRect(x: 0,y: 76,width: 1920,height: 1004) :
            CGRect(x: strip.minX == 0 ? 74 : 0,y: 0,width: 1846,height: 1080)
        check(backing.onDisplay(bounds,visible: visible)?.frame == strip, "limit Dock backing to reserved strip")
    }
    check(backing.onDisplay(bounds,visible: bounds) == nil, "hidden Dock cannot cover full screen")
    let tray = CGRect(x: 620, y: 3, width: 680, height: 78)
    let card = CGRect(x: 720, y: 420, width: 480, height: 240)
    let button = CGRect(x: 760, y: 500, width: 132, height: 38)
    let icons = (0..<9).map { CGRect(x: 640+72*$0, y: 14, width: 56, height: 56) }
    let point = CGPoint(x: icons[4].midX, y: icons[4].midY)
    for scale in [1, 2] {
        let g = rgbaContext(1920*scale,1080*scale)!
        g.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        func fill(_ rect: CGRect, _ radius: CGFloat, _ gray: CGFloat) {
            g.setFillColor(gray: gray, alpha: 1)
            g.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            g.fillPath()
        }
        fill(bounds,0,0.18)
        fill(tray,22,0.42)
        for icon in icons {
            fill(icon,12,0.95)
            fill(icon.insetBy(dx: 20,dy: 13),5,0.33)
        }
        fill(card,28,0.96)
        fill(button,8,0.18)
        let image = g.makeImage()!
        let started = CACurrentMediaTime()
        let map = RegionMap(image)!
        let shapes = Contours(map)
        let ready = CACurrentMediaTime()
        do {
            g.setFillColor(gray: 0.9, alpha: 1)
            g.fill(CGRect(x: 310,y: 0,width: 1,height: 1080))
            var thin = RegionMap(g.makeImage()!)!
            let left = thin.panel(at: CGPoint(x: 80,y: 200), in: bounds, bounds: bounds)
            check(abs(left.maxX-310) < 4, "thin line survives grayscale downsampling")
        }
        var picker = ElementPicker()
        func match(_ pt: CGPoint, _ window: CGRect) -> ElementBox? {
            picker.resolve(at: pt, bounds: bounds, window: window, pane: window,
                           shapes: shapes.boxes(at: pt, bounds: bounds), accessible: [], image: image)
        }
        for rect in icons {
            let box = match(CGPoint(x: rect.midX, y: rect.midY), tray)
            check(box?.rect.approximately(rect, tolerance: 1) == true, "individual icon")
            check(abs(box!.radius-12) <= 3, "rounded icon radius")
        }
        check(match(point,.zero)?.rect.approximately(icons[4]) == true, "icons without a window candidate")
        check(picker.levels.contains { $0.rect.approximately(tray) }, "visual dock grouping")
        let item = match(point, tray)!
        picker.step(4,precise: true,at: point)
        check(picker.current == item, "ignore trackpad jitter")
        picker.beginGesture()
        picker.step(1,precise: false,at: point)
        check(picker.current?.rect == tray, "icon to dock")
        picker.step(1,precise: false,at: point)
        check(picker.current?.rect == bounds, "dock to screen")
        picker.step(-1,precise: false,at: point)
        picker.step(-1,precise: false,at: point)
        check(picker.current == item, "wheel back to icon")
        let btn = match(CGPoint(x: button.midX,y: button.midY), bounds)
        check(btn?.rect.approximately(button) == true, "button within card")
        check(picker.levels.contains(where: { $0.rect.approximately(card) && abs($0.radius-28) < 6 }), "parent card")
        let ax = picker.resolve(at:point,bounds:bounds,window:tray,pane:tray,shapes:[],
                                accessible:[icons[4],tray],image:image)
        check(ax?.rect == icons[4] && picker.levels.count == 3, "accessibility geometry fallback")
        let mask = extract(image, rect: item.rect, size: bounds.size, radius: item.radius)!
        func verifyCorners(_ image: CGImage, _ transparent: Bool) {
            let ctx = rgbaContext(image.width,image.height)!
            ctx.draw(image, in: CGRect(x:0,y:0,width:image.width,height:image.height))
            let raw = ctx.data!.assumingMemoryBound(to:UInt8.self)
            check(raw[3] == (transparent ? 0 : 255) && raw[(image.height/2)*ctx.bytesPerRow+image.width/2*4+3] == 255, "alpha mask")
        }
        verifyCorners(extract(image,rect:item.rect,size:bounds.size)!,false)
        verifyCorners(mask,true)
        let encoded = try! PNG.data(mask)
        verifyCorners(NSBitmapImageRep(data: encoded)!.cgImage!,true)
        let board = NSPasteboard.withUniqueName()
        copyImage(mask,to:board)
        let copied = board.data(forType: .png) ?? board.data(forType: .tiff)
        check(copied != nil,"copy image")
        verifyCorners(NSBitmapImageRep(data: copied!)!.cgImage!,true)
        let pin = Pin(image:mask, frame:item.rect, board:board, postpone:true)
        check(!pin.isOpaque && pin.backgroundColor.alphaComponent == 0, "transparent pin")
        pin.close()
        board.releaseGlobally()
        let startCPU = clock(), t = CACurrentMediaTime()
        for n in 0..<1000 {
            let p = CGPoint(x:icons[n%9].midX, y:42)
            check(match(p,tray) != nil, "cached icon lookup")
        }
        print("Element map ms", (ready-started)*1000, "1000 icon lookups ms", (CACurrentMediaTime()-t)*1000, "CPU ms", Double(clock()-startCPU)*1000/Double(CLOCKS_PER_SEC))
        let panel = KeyPanel(bounds)
        defer { panel.close() }
        var chosen: CGRect?
        let view = SelectionView(bounds, image: image) { _, r in chosen = r }
        panel.contentView = view
        let target = TargetWindow(id: 111, pid: getpid(), frame: tray, isDock: true)
        view.configure(.area, candidates: [target], precise: false, smart: true)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type,location: point,modifierFlags: [],timestamp: 0,windowNumber:panel.windowNumber,
                               context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        view.mouseMoved(with: event(.mouseMoved))
        let outline = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.last!
        for _ in 0..<100 where outline.path == nil { try? await Task.sleep(for:.milliseconds(5)) }
        check(view.cropRadius == 0,"default rectangle")
        func wheel(_ delta: Int32) {
            let cg = CGEvent(scrollWheelEvent2Source:nil, units:.line, wheelCount:1, wheel1:delta, wheel2:0, wheel3:0)!
            let screen = panel.convertPoint(toScreen:point)
            cg.location = CGPoint(x:screen.x,y:NSScreen.screens[0].frame.height-screen.y)
            view.scrollWheel(with:NSEvent(cgEvent:cg)!)
        }
        wheel(1)
        check(outline.path?.boundingBox.approximately(tray) == true,"AppKit wheel to tray")
        wheel(-1)
        check(outline.path?.boundingBox.approximately(item.rect) == true,"AppKit wheel to icon")
        view.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:point,modifierFlags:[],timestamp:0,windowNumber:panel.windowNumber,context:nil,characters:"r",charactersIgnoringModifiers:"r",isARepeat:false,keyCode:15)!)
        view.mouseDown(with:event(.leftMouseDown))
        view.mouseUp(with:event(.leftMouseUp))
        check(chosen?.approximately(item.rect) == true && view.cropRadius == item.radius,"R then click rounded icon")
    }
    print("Icons, cards, hierarchy, corner mask, pin, clipboard and PNG PASS")
}
