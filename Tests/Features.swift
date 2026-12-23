import AppKit
import ScreenCaptureKit
import ImageIO

private func page(_ offset: Int, height: Int, scale: Int, fixed: Bool = true, periodic: Bool = false, chat: Bool = false) -> CGImage {
    let w = 384 * scale, h = height * scale
    let ctx = rgbaContext(w, h)!
    let base = ctx.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
        let row = base.advanced(by: ctx.bytesPerRow * y)
        let fixedTop = fixed && y < (chat ? 41 : 22) * scale
        let fixedBottom = fixed && y >= h - (chat ? 154 : 19) * scale
        let line = periodic ? (offset + y/scale) % 18 : offset + y/scale
        for x in 0..<w {
            let value: UInt8
            if chat && fixedTop {
                value = UInt8((x / (6 * scale) + y / scale) % 17 + 190)
            } else if chat && fixedBottom {
                let fromBottom = (h - y - 1) / scale
                let button = (12..<39).contains(fromBottom) && x > 300 * scale
                value = button ? 70 : (fromBottom == 153 ? 99 : 244)
            } else if fixedTop { value = 252 }
            else if fixedBottom { value = 7 }
            else {
                let seed = (line + 1) &* (31 + x / (scale * 5))
                value = UInt8((seed ^ (seed >> 4) ^ (seed >> 7)) & 255)
            }
            let i = x * 4
            row[i] = value
            row[i+1] = value
            row[i+2] = value
            row[i+3] = 255
        }
    }
    return ctx.makeImage()!
}

func pixelsEqual(_ lhs: CGImage, _ rhs: CGImage) -> Bool {
    guard lhs.width == rhs.width, lhs.height == rhs.height else { return false }
    let a = rgbaContext(lhs.width, lhs.height)!, b = rgbaContext(rhs.width, rhs.height)!
    let frame = CGRect(x: 0, y: 0, width: lhs.width, height: lhs.height)
    a.draw(lhs, in: frame)
    b.draw(rhs, in: frame)
    return memcmp(a.data!, b.data!, a.bytesPerRow * lhs.height) == 0
}

private func testStitch() async {
    for scale in 1...2 {
        let stitcher = Stitcher()
        for offset in [0, 1, 35, 125, 282, 308] {
            let result = await stitcher.add(page(offset, height: 330, scale: scale))
            print("join", scale, offset, result.status, result.height)
            check(result.status == .joined && result.height == (330 + offset) * scale, "scroll height")
            guard let output = await stitcher.composite() else { check(false, "long image"); return }
            check(pixelsEqual(output, page(0, height: 330 + offset, scale: scale)), "seam, sticky header/footer, and row order")
        }
        let still = await stitcher.add(page(308, height: 330, scale: scale))
        check(still.status == .unchanged, "stationary frame")
        let back = await stitcher.add(page(260, height: 330, scale: scale))
        check(back.status == .revisited && back.height == still.height && back.viewport.lowerBound == 260 * scale,
              "revisit updates position, without duplicating rows")
        check(back.preview == nil, "no preview recomposition while retracing")
        let jump = await stitcher.add(page(1400, height: 330, scale: scale))
        check(jump.status == .uncertain && jump.height == still.height, "reject discontinuity")
        let undo = await stitcher.undo()
        check(undo.height == (330 + 282) * scale, "undo join")
        let next = await stitcher.reset()
        check(next.height == 330 * scale && !next.canUndo, "segment reset")
    }
    for scale in 1...2 {
        let chat = Stitcher()
        var low = 200, high = 200
        for pos in [200, 145, 123, 135, 184, 227, 177, 129, 63, 0, 55, 130, 199, 235, 290, 281, 308] {
            low = min(low, pos)
            high = max(high, pos)
            let result = await chat.add(page(pos, height: 330, scale: scale, chat: true))
            let length = 330 + high - low
            check(result.height == length * scale && result.viewport.lowerBound == (pos - low) * scale,
                  "two-way viewport and height at " + String(pos))
            check(pixelsEqual(await chat.composite()!, page(low, height: length, scale: scale, chat: true)),
                  "header, tall input box and every message row exactly once")
        }
        let undone = await chat.undo()
        check(undone.height == 620 * scale && undone.viewport.lowerBound == 281 * scale, "undo across reversal")
        let segment = await chat.reset()
        check(segment.viewport == 0..<(330 * scale) && !segment.canUndo, "segment at current viewport")
        _ = await chat.add(page(227, height: 330, scale: scale, chat: true))
        check(pixelsEqual(await chat.composite()!, page(227, height: 384, scale: scale, chat: true)), "up after segment")
        _ = await chat.undo()
        check(pixelsEqual(await chat.composite()!, page(281, height: 330, scale: scale, chat: true)), "undo prepend")
    }
    let budget = Stitcher(pixels: 384 * 400)
    for pos in [100, 140, 70, 90, 140] {
        let result = await budget.add(page(pos, height: 330, scale: 1))
        check(result.status == .joined || result.status == .revisited, "revisits do not use pixel budget")
    }
    check(await budget.add(page(69, height: 330, scale: 1)).status == .limit, "upward limit")
    check(pixelsEqual(await budget.composite()!, page(70, height: 400, scale: 1)), "limit preserves confirmed range")
    print("Two-way scrolling with fixed chat header and input, undo, segment and budget PASS")
    let tiny = Stitcher(pixels: 384 * 331)
    _ = await tiny.add(page(0, height: 330, scale: 1))
    check(await tiny.add(page(20, height: 330, scale: 1)).status == .limit, "memory limit")
    check(await tiny.add(page(20, height: 335, scale: 1)).status == .changed, "resize stops session")
    let repeatRows = Stitcher()
    _ = await repeatRows.add(page(0, height: 330, scale: 1, periodic: true))
    check(await repeatRows.add(page(8, height: 330, scale: 1, periodic: true)).status == .uncertain, "periodic rows")
    print("Scrolling PASS")
}

@MainActor
private func testWindow(_ image: CGImage, size: CGSize) async {
    let frame = CGRect(origin: CGPoint(x: 150, y: 160), size: size)
    let panel = KeyPanel(frame)
    panel.hasShadow = false
    let view = SelectionView(frame, image: image) { _, _ in }
    panel.contentView = view
    panel.orderFrontRegardless()
    defer { panel.close() }
    try? await Task.sleep(for: .milliseconds(150))
    let target = TargetWindow(id: CGWindowID(panel.windowNumber), pid: getpid(), frame: frame)
    guard #available(macOS 15.2, *) else { return }
    do {
        let source = try await WindowSource(target, area: frame)
        let snap = try await source.take()
        check(snap.width == Int(frame.width * source.scale) && snap.height == Int(frame.height * source.scale), "window native resolution")
        let sub = try await WindowSource(target, area: frame.insetBy(dx: 30, dy: 12))
        let part = try await sub.take()
        check(part.height == Int((frame.height - 24) * sub.scale), "window crop")
        let control = Scrolling(source) { _, _ in }
        control.begin()
        try await Task.sleep(for: .milliseconds(400))
        if let panel = NSApp.windows.first(where: { $0.title == L10n.longCapture && $0.isVisible }) {
            let preview = panel.contentView!.subviews.compactMap { $0 as? NSImageView }.first!
            let more = panel.contentView!.subviews.compactMap { $0 as? NSButton }.first { $0.title == L10n.previewMore }!
            check(preview.isHidden && preview.image == nil, "compact mode starts without a preview")
            more.performClick(nil)
            for _ in 0..<20 where preview.image == nil { try await Task.sleep(for: .milliseconds(40)) }
            await inspect(panel, "scroll")
            check(!preview.isHidden && preview.image != nil, "live scrolling preview")
        } else { check(false, "control panel") }
        control.stop()
        panel.setFrameOrigin(CGPoint(x: 280, y: 220))
        try await Task.sleep(for: .milliseconds(120))
        do { _ = try await source.take(); check(false, "moved source accepted") }
        catch WindowSource.Failure.changed {}
        print("ScreenCaptureKit own-window capture PASS", snap.width, snap.height)
    } catch { print("Window capture error", error); check(false, "own-window capture") }
}

@MainActor
func testFeatures(_ image: CGImage, size: CGSize, engine: Engine) async {
    testClipboardImages()
    testReadingOrder()
    testFragmentSelection()
    await testStitch()
    let blank = rgbaContext(image.width, image.height)!
    blank.setFillColor(gray: 1, alpha: 1)
    blank.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    _ = try! await Reader.shared.recognize(image, size: size, engine: engine)
    let empty = try! await Reader.shared.recognize(blank.makeImage()!, size: size, engine: engine)
    check(empty.lines.isEmpty, "no text reused from prior image")
    testFineSelection(image, size)
    if !quietTests { await testLongWheel() }
    var model = Markup(image)
    check(pixelsEqual(model.render()!, image), "unchanged image render")
    let points = [CGPoint(x: 0, y: 120), CGPoint(x: 960, y: 280)]
    model.change { $0.marks.append(Mark(tool: .mosaic, points: points)) }
    model.change { $0.marks.append(Mark(tool: .shape, points: points, color: .black, shape: ShapeStyle(filled: true))) }
    check(model.hex(at: CGPoint(x: 32, y: 180)) == "#000000", "filled rectangle drawn above earlier effects")
    model.undo()
    check(model.canRedo && model.state.marks.count == 1, "markup undo")
    model.redo()
    check(model.state.marks.count == 2, "markup redo")
    model.change { $0.crop = CGRect(x: 0, y: 0, width: 880, height: 255) }
    let rendered = model.render()!
    check(rendered.width == 880 && rendered.height == 255, "pixel crop")
    let png = try! PNG.data(rendered)
    let reopened = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil)!
    check(pixelsEqual(rendered, reopened), "PNG round trip")
    let read = try! await Reader.shared.recognize(reopened, size: size, engine: engine)
    check(!read.all.contains("Snapin") && read.all.contains("截图"), "OCR on composited output")
    let promise = ImagePromise(rendered)
    check(promise.pasteboardPropertyList(forType: .png) as? Data == png, "drag image matches PNG")
    for style in Tool.allCases where style != .crop && style != .select && style != .picker {
        var m = Markup(image)
        m.change { $0.marks.append(Mark(tool: style, points: [CGPoint(x: 20, y: 120), CGPoint(x: 200, y: 250)], text: "1")) }
        check(!pixelsEqual(m.render()!, image), "visible annotation \(style)")
    }
    if !quietTests {
        let pin = Pin(image: image, frame: CGRect(origin: .zero, size: size))
        pin.edit()
        check(pin.editing?.canvas.bounds.size.width == 960, "edit in original pixels")
        await inspect(pin, "inline")
        pin.editing?.canvas.model = model
        pin.applyEditing()
        check(pin.editing == nil && pin.picture.selectedText.isEmpty && pin.picture.layoutText == nil, "reset OCR on apply")
        check(pixelsEqual(pin.bitmap, rendered), "pin matches export")
        pin.close()
    }
    let cache = Recovery()
    let lifetime = Duration.milliseconds(30)
    let start = ContinuousClock.now
    cache.keep(rendered, .zero, duration: lifetime)
    check(cache.last != nil, "restore available")
    // The expiry task starts its sleep only once it gets time on the main actor.
    let deadline = start.advanced(by: .seconds(2))
    while cache.last != nil {
        check(ContinuousClock.now < deadline, "recovery expires")
        try? await Task.sleep(for: .milliseconds(5))
    }
    check(start.duration(to: .now) >= lifetime, "recovery did not expire early")
    let lines = [(20, 80, "A"), (150, 80, "C"), (20, 30, "B"), (150, 30, "D")].map { x, y, s in
        TextLine(text: s, rect: CGRect(x: x, y: y, width: 60, height: 20), boxes: [nil])
    }
    check(TextLayout(lines: lines).columns().all == "A\nB\nC\nD", "column order")
    let long = rgbaContext(960, 2560)!
    long.setFillColor(NSColor.white.cgColor)
    long.fill(CGRect(x: 0, y: 0, width: 960, height: 2560))
    for y in [1140, 1900] { long.draw(image, in: CGRect(x: 0, y: y, width: 960, height: 280)) }
    let layout = try! await Reader.shared.strips(long.makeImage()!, size: CGSize(width: 480, height: 1280), engine: engine, dense: false)
    check(layout.all.components(separatedBy: "Snapin").count == 3 && layout.lines.count == 4, "long OCR strip overlap")
    print("Markup, crop, filled shapes, PNG, recovery, columns and strip OCR PASS")
    await Reader.shared.unload()
    await testTextPage()
    guard !quietTests else { return }
    await testWindow(image, size: size)
    await liveScrollTest()
}

@MainActor
func inspect(_ panel: NSWindow, _ name: String) async {
    guard CommandLine.arguments.contains("inspect") ||
          (CommandLine.arguments.contains("inspect-fonts") && name.hasPrefix("font-")) else { return }
    let target = TargetWindow(id: CGWindowID(panel.windowNumber), pid: getpid(), frame: panel.frame)
    do {
        try await Task.sleep(for: .milliseconds(250))
        let source = try await WindowSource(target, area: panel.frame)
        let image = try await source.take()
        if CommandLine.arguments.contains("inspect-retina") {
            try PNG.data(image).write(to: URL(fileURLWithPath: ".build/" + name + "@2x.png"))
        }
        let g = rgbaContext(image.width / 2, image.height / 2)!
        g.draw(image, in: CGRect(x: 0, y: 0, width: g.width, height: g.height))
        try PNG.data(g.makeImage()!).write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
    } catch { print("UI capture", error) }
}

@MainActor
private func testTextPage() async {
    let g = rgbaContext(1200, 4200)!
    g.setFillColor(NSColor.white.cgColor)
    g.fill(CGRect(x: 0, y: 0, width: 1200, height: 4200))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
    for row in 0..<100 {
        let sentence = "Line \(row) · Snapin 滚动长截图测试 · Document \(row * 137 + 17)"
        (sentence as NSString).draw(at: CGPoint(x: 30, y: 42 * row + 4),
            withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let original = g.makeImage()!
    let stitcher = Stitcher()
    let start = CACurrentMediaTime()
    for pos in [0, 200, 575, 889, 1180, 1730, 1999, 2460, 2875, 3000] {
        let result = await stitcher.add(original.cropping(to: CGRect(x: 0, y: pos, width: 1200, height: 1200))!)
        print("Numbered text", pos, result.status, result.height)
        check(result.height == pos+1200 && result.status == .joined, "numbered page join")
    }
    check(pixelsEqual(original, await stitcher.composite()!), "100 numbered lines pixel equality")
    print("Numbered text 10 frames including composite and compare ms", Int((CACurrentMediaTime()-start)*1000))
}

@MainActor
private func testFineSelection(_ image: CGImage, _ size: CGSize) {
    let frame = CGRect(origin: CGPoint(x: 200, y: 200), size: size)
    let panel = KeyPanel(frame)
    defer { panel.close() }
    var result: CGRect?
    let view = SelectionView(frame, image: image) { _, rect in result = rect }
    panel.contentView = view
    let candidate = TargetWindow(id: 42, pid: 32, frame: frame.insetBy(dx: 10, dy: 10))
    view.configure(.area, candidates: [candidate], precise: true)
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int, shift: Bool = false) {
        let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x,y: y), modifierFlags: shift ? .shift : [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        if type == .leftMouseDown { view.mouseDown(with: e) }
        else if type == .leftMouseDragged { view.mouseDragged(with: e) }
        else { view.mouseUp(with: e) }
    }
    func press(_ key: UInt16, shift: Bool = false) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)!)
    }
    mouse(.leftMouseDown, 20, 20)
    mouse(.leftMouseUp, 100, 100)
    check(result == nil, "precise area waits for confirmation")
    press(124)
    press(126, shift: true)
    press(36)
    check(result == CGRect(x: 20.5, y: 20, width: 80, height: 80.5), "single-pixel adjustment")
    press(49)
    mouse(.leftMouseDown, 70, 70)
    mouse(.leftMouseUp, 70, 70)
    press(36)
    check(view.target?.id == 42 && result == view.bounds.insetBy(dx: 10, dy: 10), "space toggles to window capture")
    result = nil
    view.configure(.scroll, candidates: [candidate], precise: false)
    mouse(.leftMouseDown, 50, 50)
    mouse(.leftMouseUp, 50, 50)
    check(result == nil, "scroll waits for area")
    press(36)
    press(76)
    check(result == nil && view.target?.id == 42, "neither Return nor keypad Enter accepts a locked window")
    mouse(.leftMouseDown, 40, 40)
    mouse(.leftMouseUp, 40, 40)
    press(36)
    check(result == nil, "a click is not a scrolling area")
    mouse(.leftMouseDown, 20, 20)
    mouse(.leftMouseDragged, 320, 110)
    press(36)
    check(result == nil, "Return cannot finish an in-progress drag")
    mouse(.leftMouseUp, 400, 130)
    check(result == CGRect(x: 20, y: 20, width: 380, height: 110), "scroll subregion")
    result = nil
    mouse(.leftMouseDown, 40, 25)
    mouse(.leftMouseUp, 240, 115, shift: true)
    check(result == nil, "manual scroll region waits for fine adjustment")
    press(124)
    press(76)
    check(result == CGRect(x: 40.5, y: 25, width: 200, height: 90) && view.target?.id == 42,
          "keypad Enter confirms only the adjusted manual region")
    print("Manual scrolling region, window capture and precise selection PASS")
}

@MainActor
private func liveScrollTest() async {
    let scale = Int(NSScreen.main?.backingScaleFactor ?? 2)
    let frame = CGRect(x: 130, y: 220, width: 384, height: 330)
    let panel = KeyPanel(frame)
    panel.hasShadow = false
    let view = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
    func set(_ y: Int) {
        view.image = NSImage(cgImage: page(y, height: 330, scale: scale), size: frame.size)
        view.displayIfNeeded()
    }
    set(75)
    panel.contentView = view
    panel.orderFrontRegardless()
    defer { panel.close() }
    try? await Task.sleep(for: .milliseconds(180))
    let target = TargetWindow(id: CGWindowID(panel.windowNumber), pid: getpid(), frame: frame)
    do {
        let source = try await WindowSource(target, area: frame)
        var output: CGImage?
        let controller = Scrolling(source) { image, _ in output = image }
        controller.begin()
        defer { controller.stop() }
        let controls = NSApp.windows.first { $0.title == L10n.longCapture && $0.isVisible }!.contentView!.subviews
        for (pos, span) in [(75, 0), (40, 35), (0, 75), (95, 95), (125, 125)] {
            set(pos)
            let text = L10n.pixelSize(String(384*scale), String((330+span)*scale))
            for _ in 0..<40 {
                if controls.compactMap({ $0 as? NSTextField }).contains(where: { $0.stringValue == text }) { break }
                try await Task.sleep(for: .milliseconds(55))
            }
            let labels = controls.compactMap { ($0 as? NSTextField)?.stringValue }
            print("Live scroll", labels)
            check(labels.contains(text), "live preview report")
        }
        controls.compactMap { $0 as? NSButton }.first(where: { $0.title == L10n.pinResult })?.performClick(nil)
        for _ in 0..<40 where output == nil { try await Task.sleep(for: .milliseconds(45)) }
        guard let result = output else { check(false, "finish scrolling to pin"); return }
        check(result.height == 455*scale, "live scrolling height")
        print("Live screen capture through preview to pin PASS")
    } catch { print(error); check(false, "live scroll test") }
}

@MainActor
func testInteractivePerformance(_ image: CGImage, size: CGSize, engine: Engine = .vision) async {
    var frames = [Double](), ocr = [Double]()
    let board = NSPasteboard.withUniqueName()
    let frame = CGRect(origin: CGPoint(x: 100, y: 120), size: size)
    let startCPU = clock()
    var weakPins = [() -> Pin?]()
    for _ in 0..<21 {
        let start = CACurrentMediaTime()
        let part = extract(image, rect: CGRect(origin: .zero, size: size), size: size)!
        let pin = Pin(image: part, frame: frame, board: board, engine: engine)
        weakPins.append({ [weak pin] in pin })
        pin.makeKeyAndOrderFront(nil)
        pin.displayIfNeeded()
        frames.append((CACurrentMediaTime()-start)*1000)
        for _ in 0..<4000 where pin.picture.layoutText == nil { try? await Task.sleep(for: .milliseconds(1)) }
        check(pin.picture.layoutText != nil, "recognition")
        if engine == .mlx {
            check(await Reader.shared.workerPID != nil, "no fallback in benchmark")
            check(pin.picture.layoutText?.all == "Snapin Hello World\n截图文字测试", "MLX pin output")
        }
        ocr.append((CACurrentMediaTime()-start)*1000)
        pin.close()
    }
    board.releaseGlobally()
    try? await Task.sleep(for: .milliseconds(350))
    check(weakPins.allSatisfy { $0() == nil }, "release after 21 pins")
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    for values in [frames, ocr] {
        let warm = values.dropFirst().sorted()
        print("first p50 p95 ms", values[0], warm[9], warm[18])
    }
    print("UI process peak RSS MiB", usage.ru_maxrss/1048576, "CPU ms", (clock() - startCPU)/1000)
}

@MainActor
func testWheel(_ pin: Pin) {
    // Deliver events only to this test panel, never to the system event queue.
    func wheel(_ amount: Int32, control: Bool = false, precise: Bool = false, x: Int32 = 0) {
        let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                         wheelCount: 2, wheel1: amount, wheel2: x, wheel3: 0)!
        cg.flags = control ? .maskControl : []
        cg.location = CGPoint(x: 120, y: NSScreen.screens[0].frame.height - 70)
        pin.sendEvent(NSEvent(cgEvent: cg)!)
    }
    let original = pin.frame
    let selected = pin.picture.selectedText
    let start = pin.picture.convert(CGPoint(x: 125, y: 70), from: nil)
    let cursor = pin.convertPoint(toScreen: CGPoint(x: 125, y: 70))
    pin.setZoom(1.1, anchor: CGPoint(x: 125, y: 70))
    let end = pin.picture.convert(pin.convertPoint(fromScreen: cursor), from: nil)
    check(abs(start.x - end.x) < 1 && abs(start.y - end.y) < 1, "keep pixel beneath cursor")
    pin.setZoom(1)
    pin.setFrameOrigin(original.origin)
    wheel(1)
    check(abs(pin.frame.width - original.width * 1.1) < 1, "wheel zoom")
    let enlarged = pin.frame
    wheel(-2, control: true, precise: true, x: 40)
    check(pin.alphaValue == 1 && pin.frame == enlarged, "horizontal drift never adjusts pin opacity")
    wheel(-1, control: true)
    check(pin.frame == enlarged && abs(pin.alphaValue - 0.95) < 0.001, "Ctrl wheel opacity without zoom")
    for _ in 0..<24 { wheel(-1, control: true) }
    check(abs(pin.alphaValue - 0.1) < 0.001, "opacity lower bound")
    for _ in 0..<24 { wheel(1, control: true) }
    check(pin.alphaValue == 1, "opacity upper bound")
    wheel(-1)
    check(pin.frame.size == original.size, "inverse wheel zoom")
    wheel(14, precise: true)
    check(pin.frame.width > original.width && pin.frame.width < enlarged.width, "smooth trackpad zoom")
    let scroll = pin.picture.enclosingScrollView!
    check(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller, "fractional zoom without scrollers")
    check(pin.picture.selectedText == selected, "preserve OCR selection")
    pin.setZoom(1)
    pin.setFrameOrigin(original.origin)
    print("Wheel zoom, pointer anchoring, precise input and opacity PASS")
}

@MainActor
private func testLongWheel() async {
    let bitmap = rgbaContext(300, 6000)!.makeImage()!
    let pin = Pin(image: bitmap, frame: CGRect(x: 250, y: -2300, width: 150, height: 3000))
    defer { pin.close() }
    pin.makeKeyAndOrderFront(nil)
    let p = CGPoint(x: 65, y: pin.frame.height / 2)
    let anchor = pin.convertPoint(toScreen: p)
    let focus = pin.picture.convert(p, from: nil)
    pin.setZoom(1.1, anchor: p)
    let after = pin.picture.convert(pin.convertPoint(fromScreen: anchor), from: nil)
    check(abs(focus.x - after.x) < 1 && abs(focus.y - after.y) < 1, "long image pointer anchoring")
    let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0)!
    cg.flags = .maskAlternate
    let frame = pin.frame
    let scroll = pin.picture.enclosingScrollView!
    let previousY = scroll.documentVisibleRect.minY
    pin.sendEvent(NSEvent(cgEvent: cg)!)
    for _ in 0..<25 where scroll.documentVisibleRect.minY == previousY {
        try? await Task.sleep(for:.milliseconds(10))
    }
    check(pin.frame == frame && scroll.magnification == 1.1, "Option scroll bypasses zoom")
    check(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller && scroll.documentVisibleRect.minY < previousY,
          "Option scroll moves a long image without scrollers")
    print("Long pin wheel routing PASS")
}

// Normalized top-down detector output. Padding can cover the same glyph twice
// when the right fragment starts a pixel above the left fragment.
private func testReadingOrder() {
    let size = CGSize(width: 998, height: 84)
    func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect {
        CGRect(x: x, y: y, width: w, height: h)
            .applying(CGAffineTransform(scaleX: 1/size.width, y: 1/size.height))
    }
    let left = box(25, 26, 256, 31), right = box(261, 25, 698, 33)
    let next = box(25, 62, 255, 20)
    check(Paddle.readingOrder([right, next, left], imageSize: size) == [left.union(right), next],
          "recognize overlapping same-row fragments as one crop")
    let column = box(360, 25, 180, 32)
    check(Paddle.readingOrder([column, next, left], imageSize: size) == [left, column, next],
          "read across a row without joining separate columns")
    let tiny = box(280, 34, 40, 14)
    check(Paddle.readingOrder([left, tiny], imageSize: size).count == 2, "avoid merging dissimilar heights")
    let near = box(284, 26, 140, 31)
    check(Paddle.readingOrder([near, left], imageSize: size) == [left.union(near)], "small gap between fragments")
    let row = TextLine(text: "中文。", rect: CGRect(x: 15, y: 13, width: 40, height: 15),
                       boxes: [nil, nil, nil])
    let layout = TextLayout(lines: [row])
    let first = layout.position(at: CGPoint(x: 6, y: 21))
    let last = layout.position(at: CGPoint(x: 65, y: 21))
    check(first != nil && last != nil && layout.selection(from: last!, to: first!).text == row.text,
          "reverse drag from beyond punctuation includes both ends")
    check(layout.position(at: CGPoint(x: 72, y: 21)) == nil, "leave surrounding background draggable")
    print("OCR fragment order, overlap, reverse selection and column separation PASS")
}

// Bypass Paddle.readingOrder entirely. Vision or any other reader can return
// the right half first, with a shared character in the overlapping crops.
@MainActor
private func testFragmentSelection() {
    func fragment(_ text: String, _ x: Int, _ y: Int = 10) -> TextLine {
        TextLine(text: text, rect: CGRect(x: x, y: y, width: text.count * 12, height: 16),
                 boxes: Array(repeating: nil, count: text.count))
    }
    let left = fragment("不要引入复杂模型，就", 12)
    let right = fragment("就使用算法", 120, 11)
    let end = fragment("就可以了。", 183, 9)
    let layout = TextLayout(lines: [right, end, left])
    let sentence = "不要引入复杂模型，就使用算法就可以了。"
    check(layout.all == sentence && layout.lines.count == 1, "deduplicate only the shared glyph")
    func drag(_ x: Int, _ y: Int) -> String {
        guard let a = layout.position(at: CGPoint(x: x, y: 18)),
              let b = layout.position(at: CGPoint(x: y, y: 18)) else { return "" }
        let selection = layout.selection(from: a, to: b)
        check(selection.rects.count == 1, "continuous highlight across fragments")
        return selection.text
    }
    check(drag(6, 249) == sentence && drag(249, 6) == sentence, "bidirectional selection across three boxes")
    check(drag(108, 156) == "，就使用" && drag(156, 108) == "，就使用", "partial selection at overlap")
    check(drag(168, 195) == "法就", "partial selection across gap")
    let repeated = TextLayout(lines: [fragment("看看", 33), fragment("看看", 10)])
    check(repeated.all == "看看看看", "keep real repetition when only padding overlaps")
    let words = TextLayout(lines: [fragment("World", 76), fragment("Hello", 10), fragment("Next", 10, -12)])
    check(words.all == "Hello World\nNext", "English word boundary and real line break")
    let split = TextLayout(lines: [fragment("in", 59), fragment("Snap", 10)])
    check(split.all == "Snapin", "preserve split words")
    let columns = TextLayout(lines: [fragment("右", 150, 11), fragment("左", 12)])
    check(columns.all == "左\n右" && columns.columns().all == columns.all,
          "large gutters remain separate in left-to-right order")
    guard !quietTests else { return }
    let board = NSPasteboard.withUniqueName()
    let frame = CGRect(x: 150, y: 180, width: 270, height: 48)
    let pin = Pin(image: rgbaContext(540, 96)!.makeImage()!, frame: frame, board: board)
    defer { pin.close(); board.releaseGlobally() }
    pin.makeKeyAndOrderFront(nil)
    func mouse(_ type: NSEvent.EventType, _ x: Int) {
        pin.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 18), modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: pin.windowNumber, context: nil, eventNumber: 1,
                                         clickCount: 1, pressure: 1)!)
    }
    for (from, to, pending) in [(6, 249, false), (249, 6, true)] {
        pin.picture.resetReading()
        if !pending { pin.picture.finishReading(layout) }
        mouse(.leftMouseDown, from)
        mouse(.leftMouseDragged, 140)
        mouse(.leftMouseUp, to)
        if pending { pin.picture.finishReading(layout) }
        board.clearContents()
        let copy = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                    windowNumber: pin.windowNumber, context: nil, characters: "c",
                                    charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        check(pin.performKeyEquivalent(with: copy) && board.string(forType: .string) == sentence
              && pin.frame == frame, "cross-box drag and copy even before OCR completes")
    }
    print("Engine-independent multi-box drag, duplicate glyph and partial selection PASS")
}

// Same frames and stitcher for both layouts. Exclude synthetic frame generation.
func measureScrollPanel(preview: Bool) async {
    let stitcher = Stitcher()
    var latency = [Double](), cpu = [Double]()
    for i in 0...20 {
        let image = page(i * 90, height: 540, scale: 2, chat: true)
        let ticks = clock(), start = CACurrentMediaTime()
        let result = await stitcher.add(image, preview: preview)
        latency.append((CACurrentMediaTime() - start) * 1000)
        cpu.append(Double(clock() - ticks) * 1000 / Double(CLOCKS_PER_SEC))
        check(result.status == .joined && (result.preview != nil) == preview, "scroll preview mode")
        if CommandLine.arguments.contains("paced") { try? await Task.sleep(for: .milliseconds(115)) }
        if CommandLine.arguments.contains("trace-rss") {
            var sample = rusage()
            getrusage(RUSAGE_SELF, &sample)
            print(i, sample.ru_maxrss / 1_048_576)
        }
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    for values in [latency, cpu] {
        let warm = values.dropFirst().sorted()
        print("first p50 p95 ms", values[0], warm[9], warm[18])
    }
    print("UI process peak RSS MiB", usage.ru_maxrss / 1_048_576)
    let output = await stitcher.composite()!
    check(pixelsEqual(output, page(0, height: 2340, scale: 2, chat: true)), "identical chat export")
}
