import AppKit

@MainActor
func testPinUX() {
    func cell(_ text: String, _ x: Int, _ y: Int) -> TextLine {
        TextLine(text:text,rect:CGRect(x:x,y:y,width:text.count*10,height:16),boxes:Array(repeating:nil,count:text.count))
    }
    let layout = TextLayout(lines:[
        cell("★",5,100),cell("Item",40,100),cell("Count",160,100),cell("Price",260,100),
        cell("A",40,70),cell("12",260,70),
        cell("茶",40,40),cell("2",160,40),cell("3",260,40)])
    let clean = layout.filteringIcons(true)
    let column = clean.rectangularSelection(from: CGPoint(x: 159, y: 120), to: CGPoint(x: 211, y: 35))
    check(column.text == "Count\n2" && column.rects.map(\.width) == [50, 10],
          "skip missing cells and neighboring columns")
    let lines = TextLayout(lines: [cell("甲乙丙丁", 0, 60), cell("a👋🏻cd", 0, 40), cell("1234", 0, 20)])
    let first = CGPoint(x: 15, y: 69), last = CGPoint(x: 25, y: 25)
    let block = lines.rectangularSelection(from: last, to: first)
    check(block.text == "乙丙\n👋🏻c\n23" && block.rects == [60,40,20].map { CGRect(x: 10,y: $0,width: 20,height: 16) },
          "reverse rectangle includes both edges and keeps graphemes intact")
    check(lines.rectangularSelection(from: first, to: last).text == block.text &&
          lines.rectangularSelection(from: first, to: first).text.isEmpty &&
          lines.rectangularSelection(from: CGPoint(x: 2,y: 58), to: CGPoint(x: 35,y: 59)).rects.isEmpty,
          "rectangle direction, single click and blank gap")
    check(lines.rectangularSelection(from: CGPoint(x: 12, y: 70), to: CGPoint(x: 12, y: 28)).text == "乙\n👋🏻\n2",
          "straight vertical stroke selects the character under it")
    check(layout.filteringIcons(false).fragments.count == 9 && clean.fragments.count == 8,"decorative glyph only")
    testReviewData(clean)
    let expected = "Item\tCount\tPrice\nA\t\t12\n茶\t2\t3"
    check(TextTable(clean)?.tsv == expected,"TSV includes blank cells")
    check(TextTable(TextLayout(lines:[cell("short line",0,10),cell("longer line",0,40)])) == nil,"no table for prose")
    let board = NSPasteboard.withUniqueName()
    let image = rgbaContext(320,140)!.makeImage()!
    func pin(_ x:Int) -> Pin { Pin(image:image,frame:CGRect(x:x,y:240,width:320,height:140),board:board,postpone:true) }
    let a = pin(140), b = pin(490), hidden = pin(670)
    defer { a.close(); b.close(); hidden.close(); board.releaseGlobally() }
    a.picture.finishReading(clean)
    a.copyTable()
    check(board.string(forType:.string) == expected && board.string(forType:.init("public.utf8-tab-separated-values-text")) == expected,"TSV clipboard")
    let shadow = a.glow
    a.toggleGlow()
    check(a.glow != shadow && a.lift == nil && a.contentView!.layer?.borderWidth == 0,"never tint an inactive pin")
    a.toggleLevel()
    check(a.level == .normal,"unpin")
    a.toggleLevel()
    check(a.level == .floating,"repin")
    b.picture.finishReading(TextLayout(lines: [cell("See a.com b.org", 10, 40)]))
    check(b.picture.link(at: CGPoint(x: 20, y: 48)) == nil, "no link preview over ordinary text")
    check(b.picture.link(at: CGPoint(x: 60, y: 48))?.url.host == "a.com", "preview the first link")
    check(b.picture.link(at: CGPoint(x: 105, y: 48)) == nil, "no link preview between URLs")
    check(b.picture.link(at: CGPoint(x: 120, y: 48))?.url.host == "b.org", "preview the second link")
    check(b.picture.link(at: CGPoint(x: 120, y: 80)) == nil, "no link preview in blank space")
    check(TextLink.editedURL("  example.org/path  ")?.host == "example.org", "allow complete bare domains")
    check(TextLink.editedURL("https://example.com/a?x=1#b")?.fragment == "b", "keep edited query and fragment")
    for invalid in ["", "https://", "https://.", "https://example.org:99999", "a.com b.org",
                    "look at example.org", "file:///tmp/a", "ftp://example.org",
                    "https://user@example.com", "javascript:alert(1)", "mailto:user@example.com"] {
        check(TextLink.editedURL(invalid) == nil, "reject invalid or non-web edits")
    }
    b.picture.resetReading()
    guard !quietTests else { return }
    testReviewWindow(a,board:board)
    a.orderFrontRegardless(); b.orderFrontRegardless()
    let solo = SoloPins()
    solo.toggle(a,among:[a,b,hidden])
    check(a.isVisible && !b.isVisible && !hidden.isVisible,"solo hides others")
    a.onClose = { solo.closing($0) }
    a.close()
    check(!a.isVisible && b.isVisible && !hidden.isVisible && !solo.active,"solo close restores only visible pins")
    print("OCR icon filtering, TSV clipboard, pin appearance and solo PASS")
}

@MainActor
func testTableImage(hasVision: Bool) async throws {
    let g = rgbaContext(1120,460)!
    g.setFillColor(gray:1,alpha:1)
    g.fill(CGRect(x:0,y:0,width:g.width,height:g.height))
    let rows = [["Name","Width","Height"], ["Alpha","120","180"], ["Beta","240","360"], ["Gamma","480","720"]]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext:g, flipped:false)
    for (i,row) in rows.enumerated() {
        for (j,value) in row.enumerated() {
            (value as NSString).draw(at:CGPoint(x:50+360*j,y:360-100*i),
                withAttributes:[.font:NSFont.systemFont(ofSize:40,weight:.medium),.foregroundColor:NSColor.black])
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let sample = g.makeImage()!
    for engine in [Engine.mlx,.vision] where engine != .vision || hasVision {
        let layout = try await Reader.shared.recognize(sample,size:CGSize(width:560,height:230),engine:engine)
        let table = TextTable(layout.filteringIcons(true))
        check(table?.cells == rows, "table \(engine) \(String(describing:table?.cells)) from \(layout.all)")
        print("Synthetic 4x3 table image to TSV",engine,"PASS")
    }
    await Reader.shared.unload()
}

@MainActor
private func testZoomEdges() async {
    // Both axes land half a point short of the rounded window at 110%.
    let frame = CGRect(x:160,y:180,width:355,height:115)
    let g = rgbaContext(710,230)!
    g.setFillColor(gray:1,alpha:1)
    g.fill(CGRect(x:0,y:0,width:710,height:230))
    let pin = Pin(image:g.makeImage()!,frame:frame,postpone:true)
    defer { pin.close() }
    pin.makeKeyAndOrderFront(nil)
    if pin.glow { pin.toggleGlow() }
    // Establish the initial surface before issuing ten synchronous resizes.
    // A real wheel gesture begins on a pin that has already been displayed.
    pin.displayIfNeeded()
    CATransaction.flush()
    for factor: CGFloat in [1.1,1.21,1/1.1,0.625,0.9,1.103,1.001,0.999,1,1.1] {
        pin.setZoom(factor,anchor:CGPoint(x:130,y:58))
        let rect = pin.picture.convert(pin.picture.bounds,to:nil)
        check(abs(rect.minX) < 0.001 && abs(rect.minY) < 0.001 &&
              abs(rect.maxX-pin.frame.width) < 0.001 && abs(rect.maxY-pin.frame.height) < 0.001,
              "fractional zoom fills viewport at \(factor)")
        check(pin.originalFrame.size == frame.size, "zoom retains source coordinates")
    }
    // Submit the final geometry before ScreenCaptureKit reads the surface.
    // Capture only the synthetic panel. An opaque background would hide the gap.
    pin.displayIfNeeded()
    CATransaction.flush()
    try? await Task.sleep(for:.milliseconds(120))
    do {
        let target = TargetWindow(id:CGWindowID(pin.windowNumber),pid:getpid(),frame:pin.frame)
        let source = try await WindowSource(target,area:pin.frame)
        // Including the external HUD scales the pin and its child into one image.
        source.config.includeChildWindows = false
        let image = try await source.take()
        let w = image.width, h = image.height
        let sample = rgbaContext(w,h)!
        sample.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        let bytes = sample.data!.assumingMemoryBound(to:UInt8.self)
        func opaque(_ x:Int, _ y:Int) -> Bool { bytes[y*sample.bytesPerRow+4*x+3] == 255 }
        check((0..<w).allSatisfy { opaque($0,0) && opaque($0,h-1) } &&
              (0..<h).allSatisfy { opaque(0,$0) && opaque(w-1,$0) }, "no transparent edge after wheel zoom (\(w) × \(h), center opaque \(opaque(w/2,h/2)))")
    } catch { check(false,"zoom edge capture: \(error)") }
    print("Fractional zoom and four opaque edges PASS")
}

@MainActor
func testPinShadow() async {
    await testZoomEdges()
    // Switching rapidly between nonactivating panels can deliver a previous
    // window's resign-key event on the following run loop. Establish focus
    // before inspecting the shadow, with a bounded wait for WindowServer.
    func focus(_ panel: NSPanel) async {
        panel.makeKeyAndOrderFront(nil)
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(20))
            if panel.isKeyWindow && NSApp.keyWindow === panel { return }
            panel.makeKey()
        }
        check(false, "could not focus synthetic panel")
    }
    let frame = CGRect(x:160,y:180,width:480,height:160)
    let g = rgbaContext(960,320)!
    g.setFillColor(gray:1,alpha:1)
    g.fill(CGRect(x:0,y:0,width:960,height:320))
    let image = extract(g.makeImage()!,rect:CGRect(origin:.zero,size:frame.size),size:frame.size)!
    let pin = Pin(image:image,frame:frame,postpone:true)
    let other = KeyPanel(frame.offsetBy(dx:0,dy:200))
    defer { pin.close(); other.close() }
    await focus(pin)
    if !pin.glow { pin.toggleGlow() }
    let scroll = pin.contentView as! NSScrollView
    check(scroll.borderType == .noBorder && scroll.focusRingType == .none,"no system border")
    guard let lift = pin.lift else { check(false,"shadow attached"); return }
    check(lift.isVisible && lift.ignoresMouseEvents && lift.parent === pin,"visible noninteractive shadow")
    check(pin.isKeyWindow && lift.tint == NSColor.controlAccentColor.cgColor &&
          scroll.layer!.borderWidth == 0 && !pin.hasShadow,"focused shadow without stroke or system shadow")
    let texture = lift.contentView!.layer!.contents as! CGImage
    let pixels = texture.dataProvider!.data!
    let bytes = CFDataGetBytePtr(pixels)!
    let edge = Int(PinShadow.margin*2)
    func alpha(_ x:Int) -> UInt8 { bytes[(texture.height/2)*texture.bytesPerRow+x*4+3] }
    check(alpha(edge-1) > alpha(edge-12) && alpha(edge-12) > alpha(0) &&
          alpha(edge) == 0 && alpha(texture.width/2) == 0,"shadow fades out and has a clear center")
    pin.setZoom(1.25)
    check(lift.frame == pin.frame.insetBy(dx:-PinShadow.margin,dy:-PinShadow.margin) &&
          (lift.contentView!.layer!.contents as! CGImage) === texture,"reuse focused shadow on resize")
    pin.setZoom(1)
    await focus(other)
    check(!pin.isKeyWindow && pin.lift === lift && lift.tint == nil && lift.isVisible &&
          (lift.contentView!.layer!.contents as! CGImage) !== texture && !pin.hasShadow,"focus loss restores neutral shadow")
    await inspect(lift,"shadow-ring")
    pin.alphaValue = 0.45
    check(abs(lift.alphaValue-0.45) < 0.01,"shadow opacity")
    pin.setZoom(1.5)
    check(pin.frame.insetBy(dx:-PinShadow.margin,dy:-PinShadow.margin) == lift.frame,"shadow follows zoom")
    pin.setFrameOrigin(CGPoint(x:260,y:260))
    check(pin.frame.insetBy(dx:-PinShadow.margin,dy:-PinShadow.margin) == lift.frame,"child follows native pin position")
    pin.orderOut(nil)
    check(!lift.isVisible,"hide pin hides shadow")
    pin.orderFrontRegardless()
    try? await Task.sleep(for:.milliseconds(40))
    check(pin.lift?.isVisible == true,"restore pin restores shadow")
    await focus(pin)
    check(pin.lift?.tint != nil && (pin.lift!.contentView!.layer!.contents as! CGImage) === texture,"focus restores cached accent shadow")
    pin.toggleGlow()
    check(pin.lift == nil && !pin.hasShadow,"disable highlight and shadow")
    let curve = [CGPoint(x:0,y:0),CGPoint(x:0,y:1),CGPoint(x:0.5,y:0.25),
                 CGPoint(x:1,y:1),CGPoint(x:1,y:0)]
    for points in [[],curve] {
        let crop = extractCrop(image,rect:CGRect(origin:.zero,size:frame.size),size:frame.size,
                               radius:points.isEmpty ? 20 : 0,outline:points)!
        var model = crop.document!
        let shaped = Pin(image:crop.image,frame:frame,postpone:true,document:model)
        defer { shaped.close() }
        await focus(shaped)
        if !shaped.glow { shaped.toggleGlow() }
        guard let contour = shaped.lift else { check(false,"shaped shadow"); return }
        let shape = contour.contentView!.layer!.contents as! CGImage
        let data = shape.dataProvider!.data!
        let samples = CFDataGetBytePtr(data)!
        let margin = Int(PinShadow.margin)
        let top = samples[(margin-2)*shape.bytesPerRow+4*(shape.width/2)+3]
        check(contour.tint != nil, "shaped pin focus tint")
        check(points.isEmpty ? top > 0 : top == 0, "shadow follows the recessed edge")
        shaped.setZoom(1.103)
        check((contour.contentView!.layer!.contents as! CGImage) !== shape &&
              contour.frame == shaped.frame.insetBy(dx:-PinShadow.margin,dy:-PinShadow.margin),
              "silhouette follows fractional zoom")
        model.change { $0.crop = CGRect(x:120,y:30,width:720,height:260) }
        let bounds = model.outputMask!.boundingBoxOfPath
        check(abs(bounds.minX) < 0.001 && abs(bounds.maxX-720) < 0.001 && abs(bounds.minY) < 0.001,
              "crop translates and intersects the contour within a thousandth of a pixel")
        model.change { $0.frame = .paper }
        check(model.outputMask == nil,"opaque frame restores rectangular focus")
    }
    print("Square, rounded and curved pin shadows PASS")
    print("Focus tint, inactive shadow, zoom, move, hide, restore and disable PASS")
}

// AppKit hands native drags to WindowServer, outside our synthetic event stream.
// Record the boundary without moving the user's physical mouse.
private final class DragProbePin: Pin {
    var starts = [(CGPoint, NSEvent.ModifierFlags)]()
    override func performDrag(with event: NSEvent) {
        check(event.type == .leftMouseDown && event.window === self, "original mouse down handed to WindowServer")
        check(isMovable && !isMovableByWindowBackground && !locked, "explicit native movement only")
        starts.append((event.locationInWindow, event.modifierFlags))
    }
}

@MainActor
func testPinDragZones() {
    let prefs = UserDefaults.standard
    let previous = prefs.object(forKey: TextAreaModifier.key)
    defer { prefs.set(previous, forKey: TextAreaModifier.key) }
    prefs.removeObject(forKey: TextAreaModifier.key)
    check(TextAreaModifier.current == .command, "default to Command for area selection")
    let board = NSPasteboard.withUniqueName()
    let pin = DragProbePin(image: rgbaContext(480, 160)!.makeImage()!,
        frame: CGRect(x: 120, y: 160, width: 240, height: 80), board: board, postpone: true)
    defer { pin.close(); board.releaseGlobally() }
    pin.makeKeyAndOrderFront(nil)
    let line = "abcdefghijklmnopqrstuvwx"
    let rows = [60, 39, 18, 0].map {
        TextLine(text: line, rect: CGRect(x: 0, y: $0, width: 240, height: 18),
                 boxes: Array(repeating: nil, count: line.count))
    }
    let layout = TextLayout(lines: rows)
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int, flags: NSEvent.ModifierFlags = []) {
        pin.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pin.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
    }
    func move(_ x: Int, _ y: Int) {
        let count = pin.starts.count
        mouse(.leftMouseDown, x, y)
        check(pin.starts.count == count + 1, "immediate grab at \(x), \(y)")
        mouse(.leftMouseDragged, 100, 48)
        mouse(.leftMouseUp, 100, 48)
        check(pin.starts.count == count + 1, "one native handoff")
    }
    move(2, 48)
    pin.picture.finishReading(layout)
    check(pin.starts.count == 1, "no delayed second move")
    for (x,y) in [(2,48),(238,48),(80,3),(80,76),(80,58),(80,56),(80,61)] { move(x,y) }
    let before = pin.starts.count
    mouse(.leftMouseDown, 20, 69)
    mouse(.leftMouseDragged, 120, 58)
    mouse(.leftMouseUp, 239, 48)
    check(pin.picture.selectedText == String(line.dropFirst(2)) + "\n" + line && pin.starts.count == before,
          "cross gap and finish selection in rim")
    move(238,48)
    check(!pin.picture.selectedText.isEmpty, "rim drag preserves selected text")
    move(80,56)
    pin.setZoom(2)
    move(4,96)
    mouse(.leftMouseDown, 7,96)
    mouse(.leftMouseUp, 60,96)
    check(pin.picture.selectedText == "abc", "rim stays five screen points after zoom")
    let moves = pin.starts.count
    mouse(.leftMouseDown, 80, 118, flags: .command)
    mouse(.leftMouseDragged, 120, 56, flags: .command)
    check(pin.picture.selectedText == "ef\nef", "Command drag starts in a gap at 2x zoom")
    mouse(.leftMouseUp, 120, 16)
    check(pin.picture.selectedText == "ef\nef\nef" && pin.starts.count == moves,
          "rectangle uses release position and keeps its mode when Command is lifted")
    pin.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: pin.windowNumber, context: nil, characters: "c", charactersIgnoringModifiers: "c",
        isARepeat: false, keyCode: 8)!)
    check(board.string(forType: .string) == "ef\nef\nef", "copy only highlighted column")
    TextAreaModifier.current = .control
    mouse(.leftMouseDown, 90, 96, flags: .control)
    mouse(.leftMouseDragged, 110, 48)
    check(pin.picture.selectedText == "ef\nef", "existing pin uses Control immediately")
    pin.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: pin.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: 53)!)
    mouse(.leftMouseUp, 110, 48)
    check(pin.isVisible && pin.picture.selectedText == "ef\nef\nef", "Escape restores previous selection")
    pin.picture.resetReading()
    mouse(.leftMouseDown, 2, 140, flags: .control)
    mouse(.leftMouseDragged, 18, 96)
    mouse(.leftMouseUp, 18, 96)
    check(pin.picture.hasPendingDrag, "remember area during recognition")
    pin.picture.finishReading(layout)
    check(pin.picture.selectedText == "a\na" && pin.starts.count == moves && !pin.picture.hasPendingDrag,
          "complete a rectangle starting at the rim after release")
    pin.picture.clearSelection()
    mouse(.leftMouseDown, 80, 138, flags: .command)
    mouse(.leftMouseUp, 120, 96, flags: .command)
    check(pin.picture.selectedText == String(line.dropFirst(4)) + "\nabcdef", "inactive modifier selects continuously")
    pin.picture.clearSelection()
    TextAreaModifier.current = .command
    pin.setZoom(0.25)
    move(2,12)
    mouse(.leftMouseDown, 10,12)
    mouse(.leftMouseUp, 25,12)
    check(pin.picture.selectedText == "efghij", "thumbnail keeps text selectable")
    pin.setZoom(1)
    pin.locked = true
    mouse(.leftMouseDown, 2,48)
    mouse(.leftMouseUp, 30,48)
    check(pin.picture.selectedText == "abc", "locked pin allows text start at edge")
    let tiny = TextLine(text: "x", rect: CGRect(x: 0, y: 0, width: 4, height: 6), boxes: [nil])
    check(tiny.hitArea.height == tiny.rect.height, "no extra narrowing of tiny text")
    print("Pin rim, dense rows, crossing, lock, thumbnail and zoom PASS")

    func fragment(_ text: String, x: Int = 0) -> TextLine {
        TextLine(text: text, rect: CGRect(x: x, y: 39, width: text.count * 10, height: 18),
                 boxes: Array(repeating: nil, count: text.count))
    }
    let address = "https://example.com"
    let mixed = TextLayout(lines: [fragment("👋🏻看：https://example.com/a?q=1。 www.example.org")])
    check(mixed.links.count == 2 && mixed.links[0].url.absoluteString == address + "/a?q=1"
          && mixed.links[1].url.host == "www.example.org", "websites within prose, punctuation and bare domains")
    check(mixed.links[0].rect.minX == 30 && mixed.links[0].rect.maxX == 30 + CGFloat((address + "/a?q=1").count * 10),
          "link bounds count graphemes, excluding surrounding text")
    for value in ["file:///tmp/test", "mailto:user@example.com", "ftp://example.com", "https://user@example.com"] {
        check(TextLayout(lines: [fragment(value)]).links.isEmpty, "skip non-web URLs and credentials")
    }
    let web = TextLayout(lines: [fragment("https://"), fragment("example.com", x: 80)]).columns()
    check(web.links.count == 1 && web.links[0].url.absoluteString == address, "detect after joining OCR fragments")
    var opened = [String]()
    pin.picture.openLink = { opened.append($0.absoluteString) }
    pin.locked = false
    pin.picture.resetReading()
    mouse(.leftMouseDown, 50, 48, flags: .command)
    pin.picture.finishReading(web)
    mouse(.leftMouseUp, 50, 48, flags: .command)
    func hover(_ x: Int, _ y: Int, flags: NSEvent.ModifierFlags = []) {
        pin.picture.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: x, y: y),
            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pin.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
    }
    func strip() -> LinkStrip? { pin.childWindows?.compactMap { $0 as? LinkStrip }.first }
    func marks() -> [CGRect] {
        pin.picture.layer?.sublayers?.compactMap { ($0 as? CAShapeLayer)?.path?.boundingBoxOfPath }
            .filter { !$0.isEmpty } ?? []
    }
    check(pin.picture.trackingAreas.contains { $0.options.contains(.activeAlways) }, "track links in inactive pins")
    hover(50, 20)
    check(strip() == nil && marks().isEmpty, "no link highlight or strip on pin entry")
    hover(50, 48)
    guard let bar = strip(), let views = bar.contentView?.subviews,
          let field = views.compactMap({ $0 as? NSTextField }).first,
          let arrow = views.compactMap({ $0 as? NSButton }).first
    else { check(false, "show destination and arrow over the URL"); return }
    check(field.stringValue == address && !field.isEditable && bar.ignoresMouseEvents && !arrow.isEnabled
          && bar.isVisible && !bar.frame.intersects(pin.frame), "passive preview outside pin")
    func checkLinkAlignment() {
        let icon = views.compactMap { $0 as? NSImageView }.first!
        check(icon.frame.midY == field.frame.midY && field.frame.midY == arrow.frame.midY,
              "link symbol, address and arrow share the same center")
        check(icon.frame.midX == bar.frame.width - arrow.frame.midX && field.frame.midX == bar.frame.width / 2,
              "symmetric link controls after resizing")
    }
    checkLinkAlignment()
    check(bar.frame.height == 34, "compact link preview")
    let previewWidth = bar.frame.width
    check(previewWidth < 240 && field.frame.width >= field.intrinsicContentSize.width
          && bar.contentView?.layer?.borderWidth == 0, "compact, borderless URL preview")
    hover(195, 48)
    check(strip() == nil && !bar.isVisible && marks().isEmpty, "leaving the URL hides the strip and highlight")
    hover(50, 48, flags: .command)
    check(!bar.selected && !arrow.isEnabled && views.compactMap { $0 as? NSTextField }.count == 1,
          "Command keeps the preview free of shortcut labels")
    pin.picture.mouseExited(with: NSEvent())
    check(strip() == nil && !bar.isVisible, "pointer exit hides link strip")
    hover(50, 48)
    mouse(.leftMouseDown, 50, 48)
    mouse(.leftMouseUp, 50, 48)
    hover(195, 48)
    pin.picture.mouseExited(with: NSEvent())
    check(bar.selected && !bar.ignoresMouseEvents && field.isEditable && arrow.isEnabled && opened.isEmpty,
          "click selects a persistent editor across the gap")
    checkLinkAlignment()
    check(bar.frame.width == previewWidth && arrow.contentTintColor == AppColor.accent.foreground && !arrow.isBordered,
          "arrow contrast follows the accent without resizing the strip")
    func arrowBackground() -> NSColor {
        let bitmap = arrow.bitmapImageRepForCachingDisplay(in: arrow.bounds)!
        arrow.cacheDisplay(in: arrow.bounds, to: bitmap)
        // Sample the padding to the left of the glyph.
        return bitmap.colorAt(x: bitmap.pixelsWide / 8, y: bitmap.pixelsHigh / 2)!
    }
    let idle = arrowBackground()
    arrow.mouseEntered(with: NSEvent())
    let hovered = arrowBackground()
    arrow.highlight(true)
    check(idle.alphaComponent == 1 && hovered != idle && arrowBackground() != hovered, "accent button responds to hover and press")
    arrow.highlight(false)
    arrow.mouseExited(with: NSEvent())
    check(arrowBackground() == idle && opened.isEmpty, "leaving restores the accent without opening")
    guard let editor = field.currentEditor() as? NSTextView else { check(false, "URL input has focus"); return }
    editor.selectAll(nil)
    editor.insertText("file:///tmp/not-a-website", replacementRange: editor.selectedRange())
    checkLinkAlignment()
    check(!arrow.isEnabled && arrow.toolTip == L10n.invalidLink, "disable arrow for non-web URLs")
    check(bar.frame.height > 34 && bar.contentView!.subviews.contains {
        ($0 as? NSTextField)?.stringValue == L10n.invalidLink
    }, "explain invalid address in the editor")
    arrow.mouseEntered(with: NSEvent())
    check(arrowBackground().alphaComponent == 0, "invalid URL has no accent or hover affordance")
    arrow.mouseExited(with: NSEvent())
    arrow.performClick(nil)
    check(opened.isEmpty && bar.selected, "invalid URL stays editable")
    editor.selectAll(nil)
    editor.insertText("https://a.co", replacementRange: editor.selectedRange())
    check(bar.frame.height == 34 && bar.frame.width < previewWidth && field.currentEditor() === editor, "short edits shrink without losing focus")
    let corrected = "https://example.org/fixed--path?q=" + String(repeating: "a", count: 100)
    editor.selectAll(nil)
    editor.insertText(corrected, replacementRange: editor.selectedRange())
    check(bar.frame.width == 480 && field.currentEditor() === editor && editor.string == corrected,
          "cap the bar without truncating an edited address")
    pin.picture.refreshLinks()
    check(arrow.isEnabled && arrow.toolTip == L10n.openWebsite, "enable arrow after correction")
    arrow.performClick(nil)
    check(opened == [corrected] && strip() == nil && pin.picture.layoutText?.all == address, "open edit once, preserve OCR")
    opened.removeAll()
    hover(50, 48, flags: .command)
    mouse(.leftMouseDown, 50, 48, flags: .command)
    check(opened.isEmpty && !bar.selected, "Command-click waits for release")
    mouse(.leftMouseUp, 50, 48, flags: .command)
    check(opened == [address] && strip() == nil, "Command-click opens the OCR URL once without editing")
    opened.removeAll()
    mouse(.leftMouseDown, 50, 48, flags: .command)
    mouse(.leftMouseUp, 50, 48)
    check(opened.isEmpty && !bar.selected, "releasing Command early cancels direct navigation")
    mouse(.leftMouseDown, 50, 48)
    mouse(.leftMouseUp, 50, 48, flags: .command)
    check(opened.isEmpty && bar.selected && field.stringValue == address, "late Command cannot turn editing into navigation")
    bar.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: bar.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: 53)!)
    check(strip() == nil && pin.isVisible && opened.isEmpty, "Escape closes the editor only")
    move(2, 48)
    mouse(.leftMouseDown, 50, 48, flags: .option)
    mouse(.leftMouseUp, 50, 48, flags: .option)
    mouse(.leftMouseDown, 195, 48, flags: .command)
    mouse(.leftMouseUp, 195, 48, flags: .command)
    check(opened.isEmpty, "no navigation before recognition, on moves or in selection padding")
    mouse(.leftMouseDown, 80, 48)
    mouse(.leftMouseDragged, 150, 48)
    check(strip() == nil, "no hint while selecting")
    mouse(.leftMouseUp, 150, 48)
    check(opened.isEmpty && pin.picture.selectedText == "example", "dragging inside a link selects text")
    mouse(.leftMouseDown, 90, 48, flags: .command)
    mouse(.leftMouseDragged, 120, 48, flags: .command)
    mouse(.leftMouseUp, 120, 48, flags: .command)
    check(pin.picture.selectedText == "xam" && strip() == nil && opened.isEmpty,
          "rectangle takes priority over link handling and dragging selected text out")
    mouse(.leftMouseDown, 30, 48, flags: .command)
    mouse(.leftMouseDragged, 140, 48, flags: .command)
    mouse(.leftMouseUp, 30, 48, flags: .command)
    check(opened.isEmpty, "returning to drag origin does not open a link")
    pin.setZoom(2)
    hover(370, 96)
    check(strip() === bar && field.stringValue == address, "hover follows zoom")
    mouse(.leftMouseDown, 370, 96)
    check(!bar.selected && opened.isEmpty, "wait for release")
    mouse(.leftMouseUp, 370, 96)
    check(bar.selected && opened.isEmpty && pin.picture.selectedText.isEmpty, "select zoomed link")
    arrow.performClick(nil)
    check(opened == [address], "open unedited URL once")
    pin.picture.selectText()
    mouse(.leftMouseDown, 370, 96, flags: .command)
    mouse(.leftMouseUp, 370, 96, flags: .command)
    check(opened == [address, address] && pin.picture.selectedText == address, "Command-click preserves selected text at zoom")
    TextAreaModifier.current = .control
    mouse(.leftMouseDown, 370, 96, flags: .command)
    mouse(.leftMouseUp, 370, 96, flags: .command)
    check(opened.popLast() == address && opened.count == 2, "Command-click also works in Control mode")
    mouse(.leftMouseDown, 180, 96, flags: .control)
    mouse(.leftMouseUp, 240, 96, flags: .control)
    check(pin.picture.selectedText == "xam" && opened.count == 2, "Control drag across a selected link")
    TextAreaModifier.current = .command
    pin.picture.resetReading()
    pin.picture.finishReading(layout)
    check(strip() == nil && !pin.acceptsMouseMovedEvents, "no background tracking without links")
    mouse(.leftMouseDown, 370, 96, flags: .command)
    mouse(.leftMouseUp, 370, 96, flags: .command)
    check(opened == [address, address], "new OCR replaces link targets")
    pin.setZoom(1)
    pin.picture.finishReading(TextLayout(lines: [fragment(corrected)]))
    hover(50, 48)
    check(strip()?.frame.width == 480, "cap long URL previews")
    if let area = pin.screen?.visibleFrame {
        pin.setFrameOrigin(CGPoint(x: area.midX - 120, y: area.minY + 1))
    }
    pin.picture.finishReading(TextLayout(lines: [fragment("a.com b.org")]))
    hover(160, 48)
    check(strip() == nil && marks().isEmpty, "no highlights on entry with multiple links")
    hover(20, 48)
    func shows(_ host: String, at x: CGFloat) -> Bool {
        let field = strip()?.contentView?.subviews.compactMap { $0 as? NSTextField }.first
        return field?.stringValue.contains(host) == true && marks().map { $0.midX } == [x]
    }
    check(shows("a.com", at: 25) && strip()!.frame.minY > pin.frame.maxY,
          "highlight only first destination and place above a bottom-edge pin")
    check(strip()!.frame.width < previewWidth, "fit short domains independently of the pin width")
    hover(55, 48)
    check(strip() == nil && marks().isEmpty, "no highlight in the gap between links")
    hover(90, 48)
    check(shows("b.org", at: 85), "highlight only the second destination")
    mouse(.leftMouseDown, 90, 48)
    mouse(.leftMouseUp, 90, 48)
    hover(20, 48)
    check(shows("b.org", at: 85), "crossing links preserves selection")
    mouse(.leftMouseDown, 20, 48)
    mouse(.leftMouseUp, 20, 48)
    check(shows("a.com", at: 25) && strip()?.selected == true, "click another link to switch")
    mouse(.leftMouseDown, 55, 48)
    mouse(.leftMouseUp, 55, 48)
    check(strip() == nil && marks().isEmpty, "click the gap to dismiss selection")
    mouse(.leftMouseDown, 20, 48)
    mouse(.leftMouseUp, 20, 48)
    pin.orderOut(nil)
    check(strip() == nil, "hide link strip with its pin")
    print("OCR link detection, click and drag PASS")
}

@MainActor
func testPin(image: CGImage, size: CGSize, engine: Engine) async {
    print("Testing", engine.name)
    let t = CACurrentMediaTime()
    let board = NSPasteboard.withUniqueName()
    var window: DragProbePin? = DragProbePin(image: image, frame: CGRect(origin: CGPoint(x: 100, y: 100), size: size), board: board, engine: engine)
    weak let reference = window
    window!.makeKeyAndOrderFront(nil)
    print("panel creation and order ms", (CACurrentMediaTime() - t) * 1000)
    let number = window!.windowNumber
    func mouse(_ type: NSEvent.EventType, _ x: Int, _ y: Int = 97, count: Int = 1,
               flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: flags,
                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                                      context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
        NSApp.sendEvent(event)
    }
    func select(_ x: Int, _ y: Int, _ endX: Int, _ endY: Int) {
        mouse(.leftMouseDown, x, y)
        mouse(.leftMouseDragged, endX, endY)
        mouse(.leftMouseUp, endX, endY)
    }
    let copy = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                timestamp: 0, windowNumber: number, context: nil, characters: "c",
                                charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
    select(11, 97, 122, 97)
    NSApp.sendEvent(copy)
    for _ in 0..<1200 where window!.picture.layoutText == nil { try? await Task.sleep(for: .milliseconds(25)) }
    guard let layout = window!.picture.layoutText else { print("OCR timeout"); exit(1) }
    print("OCR ms", (CACurrentMediaTime() - t) * 1000, layout.all)
    check(layout.all == "Snapin Hello World\n截图文字测试", "bilingual OCR")
    func expect(_ text: String) {
        let selected = window!.picture.selectedText
        print("selection", selected.debugDescription)
        check(selected == text, "expected " + text.debugDescription)
    }
    expect("Snapin")
    check(board.string(forType: .string) == "Snapin", "copy during OCR")
    let original = window!.frame
    select(131, 97, 205, 97)
    expect("Hello")
    NSApp.sendEvent(copy)
    check(board.string(forType: .string) == "Hello", "English copy")
    select(150, 38, 86, 38)
    expect("文字")
    NSApp.sendEvent(copy)
    check(board.string(forType: .string) == "文字", "Chinese copy")
    select(131, 97, 84, 38)
    expect("Hello World\n截图")
    select(150, 38, 11, 97)
    expect("Snapin Hello World\n截图文字")
    check(window!.frame == original && window!.starts.isEmpty, "selection must not move window")
    select(400, 70, 410, 80)
    check(window!.starts.count == 1 && window!.starts[0].0 == CGPoint(x:400,y:70), "native drag background")
    check(window!.frame == original, "no competing frame writes on drag")
    mouse(.leftMouseDown, 100, 38, flags: .option)
    mouse(.leftMouseDragged, 90, 28, flags: .option)
    mouse(.leftMouseUp, 90, 28, flags: .option)
    check(window!.starts.count == 2 && window!.starts[1].1.contains(.option) && window!.frame == original, "option drag on text")
    check(window!.performKeyEquivalent(with: copy) && board.canReadObject(forClasses: [NSImage.self], options: nil), "image copy")
    window!.setZoom(1.5)
    select(16, 145, 183, 145)
    expect("Snapin")
    window!.setZoom(1)
    testWheel(window!)
    window!.locked = true
    let locked = window!.frame
    select(400, 70, 410, 80)
    mouse(.leftMouseDown, 100, 38, flags:.option)
    mouse(.leftMouseUp, 100, 38, flags:.option)
    check(window!.frame == locked && window!.starts.count == 2 && !window!.isMovable, "position lock")
    window!.locked = false
    window!.picture.resetReading()
    mouse(.leftMouseDown, 400, 70)
    mouse(.leftMouseDragged, 412, 78)
    check(window!.starts.count == 2, "await text decision")
    window!.picture.finishReading(layout)
    check(window!.starts.count == 3 && window!.starts.last?.0 == CGPoint(x:400,y:70), "recover held background drag after OCR")
    for x in 413...485 { mouse(.leftMouseDragged, x, 80) }
    mouse(.leftMouseUp, 485, 80)
    check(window!.starts.count == 3 && window!.frame == locked, "one handoff, no per-event movement")
    window!.picture.resetReading()
    select(400, 70, 410, 80)
    window!.picture.finishReading(layout)
    check(window!.starts.count == 3, "late OCR never starts drag after release")
    window!.picture.resetReading()
    mouse(.leftMouseDown, 120, 38, flags:.option)
    check(window!.starts.count == 4, "option bypasses OCR wait")
    window!.picture.finishReading(layout)
    mouse(.leftMouseUp, 126, 50, flags:.option)
    check(window!.starts.count == 4, "no second handoff when OCR finishes")
    print("Native drag routing, pending OCR, lock and release PASS",engine)
    let initial = window!.frame
    window!.edit()
    check(window!.isVisible && window!.editing?.canvas.window === window!, "same visible pin")
    check(window!.editing?.tools.window?.parent === window!, "attached control strip")
    window!.cancelEditing()
    check(window!.isVisible && window!.editing == nil && window!.frame == initial, "cancel restores source")
    check(window!.picture.layoutText != nil && window!.picture.window === window!, "cancel retains OCR")
    board.releaseGlobally()
    mouse(.leftMouseDown, 100, 38)
    mouse(.leftMouseUp, 100, 38)
    check(window!.isVisible, "single click keeps pin")
    mouse(.leftMouseDown, 100, 38, count: 2)
    check(!window!.isVisible, "double click closes on text")
    window = nil
    try? await Task.sleep(for: .milliseconds(200))
    check(reference == nil, "panel released")
}
