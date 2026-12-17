import AppKit

@MainActor
func testPanels(_ image: CGImage) async throws {
    let board = NSPasteboard.withUniqueName()
    let pin = Pin(image: image, frame: CGRect(x: 360, y: 280, width: 480, height: 140),
                  board: board, postpone: true)
    pin.makeKeyAndOrderFront(nil)
    defer { pin.close(); board.releaseGlobally() }
    let hud = PinFeedback()
    hud.show(L10n.zoomHUD("125%"), on: pin)
    check(hud.frame.height == 28 && hud.ignoresMouseEvents && !hud.frame.intersects(pin.frame),
          "compact HUD stays outside the image")
    hud.hide()
    func notice() -> PinFeedback? {
        NSApp.windows.compactMap { $0 as? PinFeedback }.first { $0.isVisible }
    }
    PinFeedback.notify(L10n.accessOK, kind: .success)
    check(notice()?.frame.height == 30 && notice()?.ignoresMouseEvents == true, "one-line passive notification")
    var attempts = 0
    PinFeedback.notify(L10n.windowUnavailable) { attempts += 1 }
    let recovery = notice()
    check(recovery?.frame.height == 36 && recovery?.isKeyWindow == false, "retry does not take focus")
    recovery?.contentView?.subviews.compactMap { $0 as? NSButton }.first?.performClick(nil)
    check(attempts == 1 && notice() == nil, "retry dismisses only the active notification")
    pin.edit()
    let canvas = pin.editing!.canvas
    func mouse(_ p: CGPoint, count: Int = 1) {
        let point = canvas.convert(p, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            pin.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: pin.windowNumber, context: nil, eventNumber: 1,
                clickCount: count, pressure: 1)!)
        }
    }
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        pin.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: pin.windowNumber, context: nil, characters: code == 53 ? "\u{1b}" : "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!)
    }
    func type(_ str: String) {
        canvas.input!.insertText(str, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    canvas.tool = .text
    canvas.stroke = 5
    let start = CGPoint(x: 535, y: 190)
    mouse(start)
    guard let field = canvas.input else { check(false, "inline typing"); return }
    check(pin.firstResponder === field && NSApp.modalWindow == nil, "in-place responder")
    field.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0))
    check(field.hasMarkedText(), "native candidate composition")
    type("文字")
    key(36, .shift)
    type("CropTack")
    canvas.color = .systemBlue
    canvas.restyle()
    check(canvas.model.state.marks.isEmpty && field.string == "文字\nCropTack", "draft only")
    await inspect(pin,"text-live")
    key(36)
    check(canvas.input == nil && canvas.model.state.marks.count == 1 && pin.editing != nil, "return commits only text")
    let mark = canvas.model.state.marks[0]
    check(mark.text == "文字\nCropTack" && mark.color == .systemBlue && mark.rect.height > 60, "multiline color")
    check(!pixelsEqual(image, canvas.model.render()!), "text on exported image")
    await inspect(pin,"text-final")
    canvas.history(redo: false)
    check(!canvas.model.canUndo && canvas.model.state.marks.isEmpty, "one undo for all typing")
    canvas.history(redo: true)
    pin.editZoom(1.25)
    let center = CGPoint(x: mark.rect.midX, y: mark.rect.midY)
    mouse(center, count: 2)
    check(canvas.input?.string == mark.text, "edit after zoom")
    type("!")
    key(53)
    check(canvas.input == nil && pin.editing != nil && canvas.model.state.marks[0] == mark, "cancel only text")
    mouse(center, count: 2)
    type("!")
    key(36)
    check(canvas.model.state.marks[0].text == mark.text + "!", "replace mark")
    canvas.history(redo: false)
    check(canvas.model.state.marks[0] == mark, "undo replacement")
    mouse(CGPoint(x: 70, y: 180))
    type("draft")
    pin.applyEditing()
    check(pin.editing == nil && pin.bitmap !== image, "finish includes current input")
    pin.orderOut(nil)

    let panel = KeyPanel(CGRect(x: 132, y: 100, width: 600, height: 400))
    defer { panel.close() }
    let g = rgbaContext(1200, 800)!
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
    var output: Markup?
    let view = SelectionView(panel.contentView!.bounds, image: g.makeImage()!) { v, _ in output = v.markedDocument }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    panel.makeKeyAndOrderFront(nil)
    func event(_ type: NSEvent.EventType, _ x: Int, _ y: Int) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x,y: y), modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, 70, 120))
    view.mouseUp(with: event(.leftMouseUp, 540, 355))
    let tools = view.subviews.compactMap { $0 as? CaptureTools }.first!
    tools.testButton(L10n.textTool).performClick(nil)
    let region = view.subviews.compactMap { $0 as? Canvas }.first!
    region.mouseDown(with: event(.leftMouseDown, 395, 300))
    region.input!.insertText("CropTack 自动换行测试", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(view.hitTest(CGPoint(x: 410, y: 305)) === region.input, "text input receives clicks")
    let liveHeight = region.input!.frame.height
    await inspect(panel,"text-area")
    tools.testButton(L10n.pinResult).performClick(nil)
    check(output?.state.marks.first?.text == "CropTack 自动换行测试", "export active text")
    check(output?.state.marks.first?.rect.height == liveHeight, "same live and exported line height")
    await inspect(panel,"text-area-final")
    let firstBox = region.model.state.marks[0]
    let originalImage = region.model.render()!
    check(region.hasSelection && firstBox.rect.maxX > region.model.state.crop.maxX,
          "return leaves the full, partly offscreen box selected")
    func drag(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) {
        region.mouseDown(with: event(.leftMouseDown, x, y))
        region.mouseDragged(with: event(.leftMouseDragged, x+dx/2, y+dy/2))
        region.mouseDragged(with: event(.leftMouseDragged, x+dx, y+dy))
        region.mouseUp(with: event(.leftMouseUp, x+dx, y+dy))
    }
    drag(430, 300, -225, -35)
    let moved = region.model.state.marks[0]
    check(moved.rect == firstBox.rect.offsetBy(dx: -450, dy: -70) && moved.typeset === firstBox.typeset,
          "move into view without wrapping or relayout")
    region.history(redo: false)
    check(pixelsEqual(region.model.render()!, originalImage), "single undo restores clipped output")
    region.history(redo: true)
    drag(260, 265, 0, 0)
    let right = region.convert(CGPoint(x: moved.rect.maxX, y: moved.rect.midY), to: nil)
    drag(Int(right.x), Int(right.y), -110, 0)
    let narrow = region.model.state.marks[0]
    check(narrow.rect.width == moved.rect.width-220 && narrow.rect.height > moved.rect.height &&
          narrow.rect.maxY == moved.rect.maxY, "drag right handle reflows only inside box")
    await inspect(panel, "box-wrapped")
    let plus = tools.subviews.flatMap(\.subviews).flatMap(\.subviews)
        .compactMap { $0 as? NSButton }.first { $0.toolTip == L10n.textLarger }!
    plus.performClick(nil)
    let styled = region.model.state.marks[0]
    check(styled.textFont.size > narrow.textFont.size && styled.rect.width == narrow.rect.width &&
          styled.rect.maxY == narrow.rect.maxY, "font size independent of box")
    region.history(redo: false)
    region.history(redo: false)
    check(region.model.state.marks[0] == moved, "resize and font each undo once")
    drag(100, 215, 210, -70)
    check(region.input?.box.size == CGSize(width: 420, height: 140), "drag creates explicit box")
    region.input!.insertText("新的文字框 · Line 2", replacementRange: NSRange(location: NSNotFound, length: 0))
    region.finishText()
    check(region.model.state.marks.count == 2 && region.model.state.marks.first == moved,
          "independent text layers")
    drag(310, 145, 60, -10)
    let resized = region.model.state.marks[1]
    check(resized.rect.size == CGSize(width: 540, height: 160), "corner adjusts width and height")
    await inspect(panel,"box-selected")
    let composed = region.model.render()!
    let pinned = Pin(image: composed, frame: view.selection, board: board, postpone: true, document: region.model)
    defer { pinned.close() }
    pinned.edit()
    let reopened = pinned.editing!.canvas
    check(reopened.tool == .select && reopened.model.state.marks == [moved,resized],
          "document remains editable after pinning")
    let point = reopened.convert(CGPoint(x: resized.rect.midX,y: resized.rect.midY), to: nil)
    reopened.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: pinned.windowNumber, context: nil, eventNumber: 2, clickCount: 2, pressure: 1)!)
    check(reopened.input?.string == resized.text && reopened.input?.box == resized.rect, "double-click restores box")
    reopened.input!.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
    pinned.applyEditing()
    pinned.edit()
    check(pinned.editing!.canvas.model.state.marks[1].text == resized.text + "!", "reopen applied edit")
    func fontControls(_ toolbar: CaptureTools) -> FontControls {
        toolbar.subviews.flatMap(\.subviews).compactMap { $0 as? FontControls }.first!
    }
    func chooseFamily(_ controls: FontControls, _ name: String?) {
        let menu = controls.makeMenu()
        let item = menu.items.first { !$0.isSeparatorItem && $0.representedObject as? String == name }!
        check(menu.items.filter { $0.state == .on }.count == 1, "exactly one current font")
        menu.performActionForItem(at: menu.index(of: item))
    }
    func enterSize(_ bar: CaptureTools, _ digits: String, cancel: Bool = false) {
        let pixels = bar.subviews.flatMap(\.subviews).compactMap { $0 as? PixelControls }.first { !$0.isHidden }!
        let field = pixels.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable }!
        let window = field.window!
        let center = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        check(window.contentView!.hitTest(center) === field && window.canBecomeKey, "pixel field accessible")
        window.sendEvent(down)
        guard let editor = field.currentEditor() else { check(false, "pixel field gets focus"); return }
        editor.insertText(digits)
        let key = cancel ? "\u{1b}" : "\r"
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: cancel ? 53 : 36)!)
        check(field.currentEditor() == nil, "number field ends editing")
    }
    let pinBar = pinned.editing!.tools
    pinBar.testButton(L10n.shapeTool).performClick(nil)
    enterSize(pinBar, "13")
    enterSize(pinBar, "21", cancel: true)
    check(pinned.editing!.canvas.stroke == 13 && pinned.firstResponder === pinned.editing!.canvas,
          "stroke width entry and escape restore pin focus")
    pinBar.testButton(L10n.number).performClick(nil)
    enterSize(pinBar, "100")
    check(pinned.editing!.canvas.stroke == 10 && pinned.firstResponder === pinned.editing!.canvas,
          "badge diameter accepts keyboard input in the pin toolbar")
    pinBar.testButton(L10n.effectTool).performClick(nil)
    pinBar.testButton(L10n.blockBrush).performClick(nil)
    enterSize(pinBar, "22")
    check(pinned.editing!.canvas.stroke == 5.5, "region strength accepts keyboard input without brush size")
    pinBar.testButton(L10n.selectTool).performClick(nil)
    let controls = fontControls(tools)
    if CommandLine.arguments.contains("font-perf") {
        var times = [Double](), cpu = [Double]()
        for _ in 0...20 {
            autoreleasepool {
                let start = CACurrentMediaTime(), ticks = clock()
                let menu = controls.makeMenu()
                check(menu.items.count > 2, "font menu populated")
                times.append((CACurrentMediaTime()-start)*1000)
                cpu.append(Double(clock()-ticks)*1000/Double(CLOCKS_PER_SEC))
            }
        }
        for values in [times,cpu] {
            let warm = values.dropFirst().sorted()
            print("Font menu first p50 p95 ms", values[0], warm[9], warm[18])
        }
    }
    chooseFamily(controls, "Menlo")
    let mono = region.model.state.marks[1]
    check(mono.textFont.resolved.familyName == "Menlo" && mono.rect == resized.rect &&
          !pixelsEqual(composed, region.model.render()!), "selected box rerenders with its own font")
    enterSize(tools, "48")
    let large = region.model.state.marks[1]
    check(large.textFont.size == 48 && large.textFont.family == "Menlo" && large.rect == resized.rect &&
          region.model.state.marks[0] == moved, "size independent of other boxes and geometry")
    enterSize(tools, "22", cancel: true)
    enterSize(tools, "257")
    check(region.model.state.marks[1] == large && panel.firstResponder === view, "escape and range validation")
    await inspect(panel, "font-controls")
    if controls.makeMenu().items.contains(where: { $0.representedObject as? String == "Songti SC" }) {
        chooseFamily(controls, "Songti SC")
        let song = region.model.state.marks[1]
        check(song.textFont.resolved.familyName == "Songti SC", "local CJK family")
        await inspect(panel, "font-chinese")
        region.history(redo: false)
        drag(155, 185, 0, 0)
        check(region.model.state.marks[1] == large && region.hasSelection, "undo Chinese family")
    }
    chooseFamily(controls, nil)
    check(region.model.state.marks[1].textFont.family == nil, "return to system font")
    for expected in [large, mono, resized] {
        region.history(redo: false)
        check(region.model.state.marks[1] == expected, "one undo per font change")
    }
    check(pixelsEqual(region.model.render()!, composed), "restore original glyphs")
    let live = pinned.editing!.canvas
    live.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: pinned.windowNumber, context: nil, eventNumber: 3, clickCount: 2, pressure: 1)!)
    let pinControls = fontControls(pinned.editing!.tools)
    let liveEditor = live.input!
    let originalSelection = liveEditor.selectedRange()
    chooseFamily(pinControls, "Menlo")
    enterSize(pinned.editing!.tools, "42")
    // The first glyph is Chinese and may use a fallback face. Check the
    // requested typing font and the actual Latin run separately.
    let latin = (liveEditor.string as NSString).range(of: "Line").location
    let run = liveEditor.textStorage?.attribute(.font, at: latin, effectiveRange: nil) as? NSFont
    let typing = liveEditor.typingAttributes[.font] as? NSFont
    check(pinned.firstResponder === liveEditor && liveEditor.selectedRange() == originalSelection,
          "pin retains text insertion point")
    check(typing?.familyName == "Menlo" && run?.familyName == "Menlo" && run?.pointSize == 42 &&
          liveEditor.font?.pointSize == 42, "mixed-script fallback keeps requested size and Latin family")
    liveEditor.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
    pinned.applyEditing()
    pinned.edit()
    let savedMark = pinned.editing!.canvas.model.state.marks[1]
    check(savedMark.textFont == AnnotationFont(family: "Menlo", size: 42) && savedMark.text == resized.text + "!?",
          "applied pin retains typed font, size and text")
    print("Font family, exact size, focus, undo, rendering and pin re-edit PASS")
    var clipped = region.model
    let part = CGRect(x: 110, y: 80, width: 240, height: 270)
    clipped.change { $0.crop = part }
    let expected = composed.cropping(to: topDown(part, height: CGFloat(composed.height)))!
    check(pixelsEqual(clipped.render()!, expected), "crop intersects boxes without reflow")
    print("Text box move, independent wrapping, sizing, pin re-edit, undo and pixel clipping PASS")
    print("Inline composition, multiline, zoom, cancellation, replace, single undo and export PASS")

    let settings = Settings(Updates())
    defer { settings.close() }
    var activations = 0
    settings.applyBindings = { keys in
        check(keys == ShortcutPair.standard.bindings, "editor starts with default shortcuts")
        activations += 1
        return 1
    }
    settings.showKeys()
    let editor = settings.contentView!.subviews.flatMap(\.subviews).compactMap { $0 as? ShortcutEditor }.first!
    editor.commit()
    check(activations == 1 && editor.subviews.contains { ($0 as? NSTextField)?.stringValue == L10n.shortcutConflict },
          "conflict inline")
    await inspect(settings,"keys-conflict")
    let choices = editor.subviews.compactMap { $0 as? NSPopUpButton }
    let controlKeys = editor.subviews.compactMap { $0 as? NSButton }.filter { $0.title == "⌃" }
    controlKeys[1].state = controlKeys[0].state
    choices[1].selectItem(at: choices[0].indexOfSelectedItem)
    editor.commit()
    check(activations == 1 && editor.subviews.contains { ($0 as? NSTextField)?.stringValue == L10n.hotkeyInvalid },
          "prevent duplicate without changing bindings")
    settings.showRecovery()
    await inspect(settings,"recovery")
    settings.orderOut(nil)

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = dir.appendingPathComponent("CropTack-001.png")
    let bytes = Data([7, 2, 9])
    try bytes.write(to: first)
    let n = try PNG.writeSegment(image, folder: dir, startingAt: 1)
    let original = try Data(contentsOf: first)
    let saved = try Data(contentsOf: dir.appendingPathComponent("CropTack-002.png"))
    check(n == 2 && original == bytes && NSImage(data: saved) != nil, "exclusive segment creation")
    let space = CGRect(x: -900, y: 40, width: 900, height: 600)
    let area = space.insetBy(dx: 18, dy: 0).offsetBy(dx: 0, dy: -240)
    let placed = Scrolling.placement(size: CGSize(width: 284, height: 204), around: area, in: space)
    check(space.contains(placed) && !placed.intersects(area), "place above on narrow secondary display")
    let stitcher = Stitcher()
    let compact = await stitcher.add(image, preview: false)
    let expanded = await stitcher.previewState()
    check(compact.preview == nil && expanded.preview != nil && compact.height == expanded.height, "lazy preview")
    print("Inline shortcut conflict, non-overwriting PNG, compact placement and lazy preview PASS")
    if CommandLine.arguments.contains("inspect") {
        let target = TargetWindow(id: CGWindowID(panel.windowNumber), pid: getpid(), frame: panel.frame)
        let source = try await WindowSource(target, area: target.frame)
        let scrolling = Scrolling(source) { _, _ in }
        scrolling.begin()
        defer { scrolling.stop() }
        let hud = NSApp.windows.first { $0.title == L10n.longCapture }!
        try await Task.sleep(for: .milliseconds(400))
        await inspect(hud, "scroll-compact")
        check(hud.contentView!.bounds.height == 174, "compact scroll panel")
        let expand = hud.contentView!.subviews.compactMap { $0 as? NSButton }.first { $0.title == L10n.previewMore }!
        expand.performClick(nil)
        await inspect(hud,"scroll-expanded")
        check(hud.contentView!.bounds.height > 174 && !hud.isKeyWindow, "expand without taking focus")
        expand.performClick(nil)
        scrolling.displayChanged()
        check(hud.contentView!.bounds.height > 174, "auto expand on changed display")
    }
}
