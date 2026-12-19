import AppKit
import WebKit
import PDFKit
import Carbon.HIToolbox

@MainActor
func testScenes() async throws {
    let rect = CGRect(x: 0, y: 0, width: 640, height: 480)
    let panel = KeyPanel(rect.offsetBy(dx: 120, dy: 140))
    panel.hasShadow = false
    defer { panel.close() }
    func measure(_ name: String, _ view: NSView, chat: Bool = false, _ change: (Int) async throws -> Void) async throws {
        panel.contentView = view
        panel.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(450))
        let target = TargetWindow(id: CGWindowID(panel.windowNumber), pid: getpid(), frame: panel.frame)
        let source = try await WindowSource(target, area: target.frame)
        var reference = [Int: CGImage]()
        var low = 196, high = 196
        let join = Stitcher()
        var start = 0
        for y in [196, 80, 0, 80, 196, 260, 320] {
            try await change(y)
            view.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            let shot = try await source.take()
            let r = await join.add(shot)
            if start == 0 { start = shot.height }
            print(name, y, r.status, r.height)
            low = min(low, y)
            high = max(high, y)
            check(r.status == .joined || r.status == .revisited, "two-way match in " + name)
            check(abs(r.height-start-Int(CGFloat(high-low)*source.scale)) <= 1, "actual viewport stitching in " + name)
            check(abs(r.viewport.lowerBound - Int(CGFloat(y-low)*source.scale)) <= 1, "viewport position in " + name)
            if chat { reference[y] = shot }
        }
        if chat {
            let output = await join.composite()!
            if CommandLine.arguments.contains("inspect") {
                try PNG.data(output).write(to: URL(fileURLWithPath: ".build/chat-scroll-example.png"))
            }
            // Independent cuts in the scrolling body. Compare every output pixel
            // against the source windows, including the header and composer.
            let scale = Int(source.scale)
            for (offset, y, count) in [(0, 0, 284), (196, 284, 164), (320, 448, 352)] {
                let expected = strip(reference[offset]!, (y - offset) * scale, count * scale)!
                let actual = strip(output, y * scale, count * scale)!
                check(pixelsEqual(actual, expected), "chat message pixels and fixed controls at " + String(y))
            }
            print("Synthetic chat viewport pixel comparison PASS")
        }
    }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let browser = WKWebView(frame: rect, configuration: config)
    for chat in [false,true] {
        let css = chat ? """
            body{margin:0;padding:52px 20px;background:#f4f5f7;color:#24272e}
            header,footer{position:fixed;left:0;right:0;background:white;padding:14px 20px}
            header{top:0;font-weight:600;border-bottom:1px solid #ddd}
            footer{bottom:0;height:122px;border-top:1px solid #ccc;color:#878890}
            p{margin:18px 0;width:fit-content;max-width:70%;border-radius:12px;background:white;padding:12px}
            p:nth-of-type(odd){margin-left:auto;background:#a7ef85}
            """ : "header{position:sticky;top:0;background:#224;color:white;padding:12px}p{border-bottom:1px solid #ddd;padding:8px}"
        let messages = ["周末去哪里拍照？", "想去海边，听说那边有座灯塔。", "那我们早上出发吧！", "好，八点在车站见。", "记得带上三脚架。", "没问题，我再带一块备用电池。", "午饭在附近的小店吃？", "好呀，我来订位。", "那周六见！", "到时候见！"]
        let lines = (1...80).map { n in
            chat ? "<p>\(n)　\(messages[(n-1) % messages.count])</p>" :
                "<p>第 \(n) 行 · Note \(n*79) — \(String(repeating: "Snapin ", count: n%6+1))</p>"
        }.joined()
        let footer = chat ? "<footer>输入消息…</footer>" : ""
        let title = chat ? "周末出游 · 合成聊天示例" : "Snapin"
        browser.loadHTMLString("<style>body{font:16px system-ui}::-webkit-scrollbar{display:none}\(css)</style><header>\(title)</header>"+lines+footer, baseURL: nil)
        try await measure(chat ? "Chat layout" : "WebKit", browser, chat: chat) { y in
            _ = try await browser.evaluateJavaScript("window.scrollTo(0,\(y));window.scrollY")
        }
    }
    let code = NSTextView(frame: CGRect(x:0,y:0,width:640,height:2800))
    code.string = (1...100).map { "\($0)  let sample\($0) = CGPoint(x: \($0 * 32), y: \($0 * 73))" }.joined(separator: "\n")
    code.font = .monospacedSystemFont(ofSize: 16, weight: .medium)
    code.isEditable = false
    code.isSelectable = false
    code.backgroundColor = .black
    code.textColor = .white
    let scroll = NSScrollView(frame: rect)
    scroll.documentView = code
    try await measure("Code view", scroll) { y in scroll.contentView.scroll(to: CGPoint(x: 0, y: y)) }
    let page = CGRect(x:0,y:0,width:640,height:2200)
    let paper = NSTextView(frame: page)
    paper.string = (1...90).map { "Paragraph \($0)     Snapin document sample \($0 * 893)" }.joined(separator:"\n")
    paper.font = .systemFont(ofSize: 18)
    let pdf = PDFView(frame: rect)
    pdf.document = PDFDocument(data: paper.dataWithPDF(inside: page))
    pdf.scaleFactor = 1
    pdf.displaysPageBreaks = false
    pdf.layoutDocumentView()
    guard let clip = pdf.documentView?.enclosingScrollView?.contentView else { throw CocoaError(.fileReadCorruptFile) }
    try await measure("PDFKit", pdf) { y in
        let yPos = clip.isFlipped ? CGFloat(y) : (clip.documentRect.maxY - clip.bounds.height - CGFloat(y))
        clip.scroll(to: CGPoint(x: 0, y: yPos))
    }
    print("Live viewports PASS")
}

@MainActor
func testManyPins(_ image: CGImage, size: CGSize) async {
    func rss() -> Int {
        var info = mach_task_basic_info()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: info)/4)
        let kr = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &n)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size) / 1048576 : -1
    }
    func footprint() -> Int {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint) / 1048576 : -1
    }
    let initial = rss()
    let first = footprint()
    if CommandLine.arguments.contains("vision-only") {
        for _ in 0..<32 { _ = try? await Reader.shared.recognize(image, size:size, engine:.vision) }
        print("32 Vision only RSS/footprint", rss(), footprint())
        return
    }
    let displayOnly = CommandLine.arguments.contains("display-only")
    var pins = [Pin]()
    var weakPins = [() -> Pin?]()
    var weakViews = [() -> PinView?]()
    for i in 0..<32 {
        let frame = CGRect(x: 160 + i*4, y: 90 + i*5, width: 480, height: 140)
        let fresh = CommandLine.arguments.contains("share") ? image : extract(image, rect: CGRect(origin:.zero, size:size), size:size)!
        let p = Pin(image:fresh, frame:frame, engine:.vision, postpone:displayOnly)
        weakPins.append { [weak p] in p }
        weakViews.append { [weak view = p.picture] in view }
        p.orderFrontRegardless()
        pins.append(p)
    }
    for _ in 0..<300 where !displayOnly && pins.last?.picture.layoutText == nil { try? await Task.sleep(for:.milliseconds(30)) }
    check(displayOnly || pins.allSatisfy { $0.picture.layoutText != nil }, "all pins recognized")
    try? await Task.sleep(for:.milliseconds(300))
    let full = rss(), peak = footprint()
    pins.forEach { $0.close() }
    pins.removeAll()
    try? await Task.sleep(for:.seconds(1))
    check(weakPins.allSatisfy { $0() == nil }, "32 pins released")
    check(weakViews.allSatisfy { $0() == nil }, "32 pin views released")
    print("Footprint before/full/after", first, peak, footprint())
    print("32 simultaneous independent pins RSS before/full/after MiB", initial, full, rss())
}

// Measure the real AppKit + ScreenCaptureKit path using only this test process.
// No keyboard input is posted to the system or other applications.
@MainActor
func measureOverlay() async throws {
    guard let display = NSScreen.screens.first else { throw CocoaError(.featureUnsupported) }
    let frame = display.frame
    let sample = KeyPanel(frame)
    sample.hasShadow = false
    sample.backgroundColor = .darkGray
    let label = NSTextField(labelWithString: "Snapin    /    截图延迟测试")
    label.textColor = .white
    label.font = .systemFont(ofSize: 32, weight: .medium)
    label.sizeToFit()
    label.frame.origin = CGPoint(x: frame.width/2-label.frame.width/2, y: frame.height/2)
    sample.contentView?.addSubview(label)
    sample.orderFrontRegardless()
    defer { sample.close() }
    try await Task.sleep(for: .milliseconds(150))
    guard let target = TargetWindow.list(height: frame.height, only: CGWindowID(sample.windowNumber)).first,
          target.pid == getpid() else { throw CocoaError(.fileNoSuchFile) }
    print("Latency sample frame",target.frame,"display",frame)
    let source = try await WindowSource(target, area: target.frame)
    var result: Task<KeyPanel, Error>?
    let access = ScreenAccess(preflight: { true })
    let keys = Shortcuts { _ in
        result = Task {
            _ = await access.status()
            let candidates = TargetWindow.list(height: frame.height)
            let image = try await source.take()
            let overlay = KeyPanel(frame)
            overlay.level = .screenSaver
            overlay.hasShadow = false
            let view = SelectionView(frame, image: image) { _, _ in }
            overlay.contentView = view
            overlay.setFrame(frame, display: false, animate: false)
            overlay.acceptsMouseMovedEvents = true
            view.configure(.area, candidates: candidates, precise: false, smart: true)
            overlay.makeFirstResponder(view)
            overlay.displayIfNeeded()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            overlay.orderFrontRegardless()
            overlay.makeKey()
            CATransaction.commit()
            CATransaction.flush()
            return overlay
        }
    }
    keys.install(preferred: .controlOptionShift)
    defer { keys.uninstall() }
    check(keys.active != nil, "test key registration")
    var readings = [Double]()
    for _ in 0...10 {
        var event: EventRef?
        var id = EventHotKeyID(signature: Shortcuts.signature, id: keys.id(for:.pin))
        check(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), 0, &event) == noErr, "Carbon event")
        defer { ReleaseEvent(event) }
        check(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                MemoryLayout.size(ofValue:id), &id) == noErr, "Carbon ID")
        check(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr, "hotkey")
        let overlay = try await result!.value
        let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(overlay.windowNumber)) as? [[String: Any]]
        check(windows?.first?[kCGWindowIsOnscreen as String] as? Bool == true, "overlay submitted to WindowServer")
        readings.append((CACurrentMediaTime() - keys.eventTime) * 1000)
        overlay.close()
        result = nil
        try await Task.sleep(for: .milliseconds(60))
    }
    let warm = readings.dropFirst().sorted()
    print("Process-local hotkey to WindowServer first/p50/p95 ms", readings[0], warm[4], warm[9])
}


// Send events only to a test view. This measures AppKit's path update, not scanout.
@MainActor
func measureHover() async {
    let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let context = rgbaContext(3840, 2160)!
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 3840, height: 2160))
    context.setFillColor(NSColor.darkGray.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 960, height: 2160))
    context.fill(CGRect(x: 2880, y: 0, width: 960, height: 2160))
    let image = context.makeImage()!
    let panel = KeyPanel(frame)
    defer { panel.close() }
    let candidate = TargetWindow(id: 40, pid: 42, frame: panel.frame)
    let view = SelectionView(frame, image: image) { _, _ in }
    panel.contentView = view
    view.configure(.area, candidates: [candidate], precise: false, smart: true)
    let outline = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.last!
    func move(_ x: Int) {
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: x, y: 500),
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)!
        view.mouseMoved(with: event)
    }
    func matches(_ x: Int) -> Bool {
        guard let rect = outline.path?.boundingBox else { return false }
        return rect.width < 1000 && rect.contains(CGPoint(x: x, y: 500))
    }
    var timings = [Double]()
    for i in 0...20 {
        let x = [180, 820, 1700][i % 3]
        let started = CACurrentMediaTime()
        move(x)
        while !matches(x), CACurrentMediaTime() - started < 1 {
            try? await Task.sleep(for: .milliseconds(1))
        }
        check(matches(x), "hover converges on the right pane")
        timings.append((CACurrentMediaTime() - started)*1000)
    }
    let warm = timings.dropFirst().sorted()
    print("4K hover to outline first/p50/p95 ms", timings[0], warm[9], warm[18])
    var hits = 0
    for i in 0..<60 {
        let x = 120 + 28*i
        move(x)
        try? await Task.sleep(for: .milliseconds(8))
        if matches(x) { hits += 1 }
    }
    print("Moving pointer matched within one sample", hits, "/ 60")
    func drag(_ i: Int) {
        let event = NSEvent.mouseEvent(with: i == 0 ? .leftMouseDown : .leftMouseDragged,
            location: CGPoint(x: 220+i*2,y:200+i), modifierFlags: [], timestamp:0,
            windowNumber:panel.windowNumber, context:nil,eventNumber:0,clickCount:1,pressure:1)!
        if i == 0 { view.mouseDown(with:event) } else { view.mouseDragged(with:event) }
    }
    drag(0)
    var costs = [Double]()
    for i in 1...600 {
        let t = CACurrentMediaTime()
        drag(i)
        costs.append((CACurrentMediaTime()-t)*1000)
        if i % 10 == 0 { await Task.yield() }
    }
    costs.sort()
    print("4K drag + guides + loupe p50/p95 ms",costs[299],costs[569])
    let started = CACurrentMediaTime()
    var map = RegionMap(image)!
    let ready = CACurrentMediaTime()
    var sum = 0
    for i in 0..<1000 {
        let r = map.panel(at: CGPoint(x: i + 48, y: 500), in: frame, bounds: frame)
        sum += Int(r.width)
    }
    print("4K map ms", (ready - started)*1000, "lookup mean us", (CACurrentMediaTime() - ready)*1000, "checksum", sum)
}

// Synthetic 2x capture. Measure only opening the editor through AppKit display
// submission, without reading the desktop or injecting global keyboard events.
@MainActor
func measureSelectionControl(toolbar: Bool) {
    let rect = CGRect(x: 0, y: 0, width: 960, height: 540)
    let g = rgbaContext(1920, 1080)!
    g.setFillColor(gray: 0.8, alpha: 1)
    g.fill(CGRect(x: 0, y: 0, width: g.width, height: g.height))
    let panel = KeyPanel(rect.offsetBy(dx: 100, dy: 150))
    defer { panel.close() }
    let view = SelectionView(rect, image: g.makeImage()!) { _, _ in }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    panel.makeFirstResponder(view)
    panel.makeKeyAndOrderFront(nil)
    func event(_ kind: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, 220, 135))
    if !toolbar { view.mouseUp(with: event(.leftMouseUp, 720, 400)) }
    panel.displayIfNeeded()
    var latency = [Double](), cpu = [Double]()
    for _ in 0...20 {
        autoreleasepool {
            let start = CACurrentMediaTime(), ticks = clock()
            var bar: CaptureTools?
            if toolbar {
                let tools = CaptureTools(defaultAction: .pin)
                view.addSubview(tools)
                tools.sync(nil)
                tools.place(near: CGRect(x: 220, y: 135, width: 500, height: 265), within: rect)
                bar = tools
            } else {
                view.requestSize()
            }
            panel.displayIfNeeded()
            CATransaction.flush()
            latency.append((CACurrentMediaTime() - start) * 1000)
            cpu.append(Double(clock() - ticks) * 1000 / Double(CLOCKS_PER_SEC))
            if let bar {
                bar.removeFromSuperview()
            } else {
                let input = view.subviews.compactMap { $0 as? SizeEditor }.first!
                input.cancel?()
            }
            panel.displayIfNeeded()
            CATransaction.flush()
        }
    }
    for values in [latency, cpu] {
        let warm = values.dropFirst().sorted()
        print("first p50 p95 ms", values[0], warm[9], warm[18])
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("UI process peak RSS MiB", usage.ru_maxrss / 1_048_576)
}

@MainActor
func measureMark(text: Bool) {
    let panel = KeyPanel(CGRect(x: 150, y: 160, width: 800, height: 400))
    defer { panel.close() }
    let model = Markup(rgbaContext(1600, 800)!.makeImage()!)
    let canvas = Canvas(model)
    panel.contentView = canvas
    canvas.bounds = model.state.output
    canvas.wantsLayer = true
    panel.makeKeyAndOrderFront(nil)
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    var times = [[Double]](repeating: [], count: 4)
    for _ in 0...20 {
        autoreleasepool {
            canvas.model = model
            canvas.tool = text ? .text : .arrow
            panel.displayIfNeeded()
            let start = CACurrentMediaTime(), ticks = clock()
            canvas.mouseDown(with: mouse(.leftMouseDown, 150, 220))
            if text {
                canvas.mouseUp(with: mouse(.leftMouseUp, 150, 220))
                canvas.input!.insertText("CropTack 文字标注", replacementRange: NSRange(location: NSNotFound, length: 0))
                canvas.finishText()
            } else {
                canvas.mouseDragged(with: mouse(.leftMouseDragged, 430, 100))
                canvas.mouseUp(with: mouse(.leftMouseUp, 430, 100))
            }
            panel.displayIfNeeded()
            CATransaction.flush()
            times[0].append((CACurrentMediaTime()-start)*1000)
            times[1].append(Double(clock()-ticks)*1000/Double(CLOCKS_PER_SEC))
            canvas.tool = .select
            let r = canvas.model.state.marks[0].rect
            let x = text ? Int(r.minX/2)+10 : Int(r.midX/2), y = Int(r.midY/2)
            canvas.mouseDown(with: mouse(.leftMouseDown,x,y))
            let move = CACurrentMediaTime(), cpu = clock()
            for i in 1...20 {
                canvas.mouseDragged(with: mouse(.leftMouseDragged,x+i,y+i))
                panel.displayIfNeeded()
                CATransaction.flush()
            }
            times[2].append((CACurrentMediaTime()-move)*50)
            times[3].append(Double(clock()-cpu)*50/Double(CLOCKS_PER_SEC))
            canvas.mouseUp(with: mouse(.leftMouseUp,x+20,y+20))
            check(canvas.model.state.marks[0].rect.origin == r.offsetBy(dx:40,dy:40).origin, "measured mark moved")
        }
    }
    for t in times {
        let warm = t.dropFirst().sorted()
        print("first p50 p95 ms", t[0], warm[9], warm[18])
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("peak RSS MiB", usage.ru_maxrss/1048576)
}

// Same drag and same image in both modes. Force full invalidation for the control.
@MainActor
func measureDraft(_ tile: CGImage) {
    let full = CommandLine.arguments.contains("full-redraw")
    let effects = CommandLine.arguments.contains("effects")
    let g = rgbaContext(3840, 2160)!
    for y in stride(from: 0, to: g.height, by: tile.height) {
        for x in stride(from: 0, to: g.width, by: tile.width) {
            g.draw(tile, in: CGRect(x: x, y: y, width: tile.width, height: tile.height))
        }
    }
    var model = Markup(g.makeImage()!)
    if effects {
        model.change { state in
            for i in 0..<6 {
                let y = 240 + i * 260
                state.marks.append(Mark(tool: .blur, points: [CGPoint(x: 120, y: y), CGPoint(x: 1220, y: y+144)], width: 18))
            }
        }
    }
    let panel = KeyPanel(CGRect(x: 50, y: 60, width: 1280, height: 720))
    defer { panel.close() }
    let canvas = Canvas(model)
    panel.contentView = canvas
    canvas.bounds = model.state.output
    canvas.wantsLayer = true
    canvas.tool = .arrow
    canvas.stroke = 8
    panel.orderFrontRegardless()
    func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        let p = canvas.convert(CGPoint(x: x, y: y), to: nil)
        return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    panel.displayIfNeeded()
    CATransaction.flush()
    canvas.mouseDown(with: event(.leftMouseDown, 1900, 1200))
    var wall = [Double](), cpu = [Double]()
    for i in 0...20 {
        autoreleasepool {
            let start = CACurrentMediaTime(), ticks = clock()
            canvas.mouseDragged(with: event(.leftMouseDragged, 2400+i*8, 900+i*6))
            if full { canvas.needsDisplay = true }
            panel.displayIfNeeded()
            CATransaction.flush()
            wall.append((CACurrentMediaTime()-start)*1000)
            cpu.append(Double(clock()-ticks)*1000/Double(CLOCKS_PER_SEC))
        }
    }
    canvas.mouseUp(with: event(.leftMouseUp, 2560, 1020))
    check(canvas.model.state.marks.last?.tool == .arrow, "new arrow committed after preview")
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("effects", effects, "force full", full, "scale", panel.backingScaleFactor, "peak RSS MiB", usage.ru_maxrss/1048576)
    for (name, values) in [("wall", wall), ("CPU", cpu)] {
        let warm = values.dropFirst().sorted()
        print(name, String(format: "first / p50 / p95 ms %.2f %.2f %.2f", values[0], warm[9], warm[18]))
    }
}
