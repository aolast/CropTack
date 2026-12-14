import AppKit

@MainActor
func testInlineEditing() async {
    let board = NSPasteboard.withUniqueName()
    let g = rgbaContext(1700, 158)!
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(CGRect(x: 0, y: 0, width: g.width, height: g.height))
    let image = g.makeImage()!
    let pin = Pin(image: image, frame: CGRect(x: 130, y: 240, width: 850, height: 79), board: board, postpone: true)
    defer { pin.close(); board.releaseGlobally() }
    pin.makeKeyAndOrderFront(nil)
    let initial = pin.frame
    func key(_ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = []) {
        pin.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: pin.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, count: Int = 1) {
        pin.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
            modifierFlags: [], timestamp: 0, windowNumber: pin.windowNumber, context: nil,
            eventNumber: 1, clickCount: count, pressure: 1)!)
    }
    key(14, "e", .command)
    guard let edit = pin.editing, let strip = edit.tools.window else { check(false, "shortcut enters editing"); return }
    check(pin.frame == initial && edit.canvas.window === pin && edit.canvas.visibleRect == edit.canvas.bounds,
          "thin pin keeps its exact viewport")
    check(strip.isVisible && !strip.frame.intersects(pin.frame) && !strip.canBecomeKey, "controls outside image")
    func button(_ title: String) -> NSButton {
        edit.tools.testButton(title)
    }
    edit.tools.testScrollTools(pin: true)
    edit.position(on: pin)
    check(pin.frame == initial && edit.canvas.tool == .arrow, "tool scrolling leaves pin zoom and tool unchanged")
    for tool in Tool.allCases { check(button(tool.title).image != nil, "all inline tools have icons") }
    await inspect(pin, "inline-strip")
    pin.orderOut(nil)
    check(!strip.isVisible, "hide pin with tools")
    pin.makeKeyAndOrderFront(nil)
    check(strip.isVisible && pin.editing === edit, "show pin retains draft")
    mouse(.leftMouseDown, 80, 20, count: 2)
    mouse(.leftMouseUp, 80, 20, count: 2)
    check(pin.isVisible && pin.editing != nil, "editing suppresses double-click close")
    button(L10n.redact).performClick(nil)
    mouse(.leftMouseDown, 80, 20)
    mouse(.leftMouseDragged, 210, 60)
    mouse(.leftMouseUp, 210, 60)
    check(edit.canvas.model.state.marks.first?.rect == CGRect(x: 160, y: 40, width: 260, height: 80), "retina mark")
    button(L10n.picker).performClick(nil)
    mouse(.leftMouseDown, 100, 40)
    mouse(.leftMouseUp, 100, 40)
    check(board.string(forType: .string) == "#000000", "sample edited pixels")
    button(L10n.crop).performClick(nil)
    mouse(.leftMouseDown, 60, 10)
    mouse(.leftMouseDragged, 310, 70)
    mouse(.leftMouseUp, 310, 70)
    check(pin.frame.size == CGSize(width: 250, height: 60) && edit.canvas.bounds.origin == CGPoint(x: 120, y: 20),
          "crop changes viewport and retains source coordinates")
    key(6, "z", .command)
    check(pin.frame == initial, "undo crop in place")
    key(6, "z", [.command, .shift])
    edit.tools.frameStyle?(.paper)
    check(pin.frame.width > 250 && edit.canvas.bounds == edit.canvas.model.state.output, "framed draft")
    button(L10n.undo).performClick(nil)
    key(8, "c", .command)
    guard let data = board.data(forType: .png) ?? board.data(forType: .tiff),
          let copied = NSBitmapImageRep(data: data)?.cgImage else {
        check(false, "draft clipboard image")
        return
    }
    check(copied.width == 500 && copied.height == 120 && pin.bitmap === image, "copy edited draft before commit")
    key(53)
    check(pin.frame == initial && pin.bitmap === image && pin.editing == nil && !strip.isVisible,
          "escape restores same pin and releases controls")
    pin.edit()
    key(36)
    check(pin.bitmap === image && pin.editing == nil, "unchanged return keeps original bitmap")
    pin.edit()
    pin.editing?.canvas.setFrameStyle(.paper)
    pin.editing?.tools.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == L10n.done }?.performClick(nil)
    check(pin.bitmap.width > image.width && pin.editing == nil, "apply replaces only the pin contents")
    pin.edit()
    key(6, "z", .command)
    check(pin.editing?.canvas.model.state.frame == ImageFrame.none, "re-edit applied document")
    key(14, "e", .command)
    check(pin.bitmap.width == image.width && pin.editing == nil, "toggle commits")

    let tallImage = rgbaContext(480, 9600)!.makeImage()!
    let top = NSScreen.main!.visibleFrame.maxY
    let tall = Pin(image: tallImage, frame: CGRect(x: 240, y: top - 4800, width: 240, height: 4800), postpone: true)
    tall.makeKeyAndOrderFront(nil)
    let scroll = tall.contentView as! NSScrollView
    scroll.contentView.scroll(to: CGPoint(x: 0, y: 700))
    let visible = tall.picture.visibleRect
    tall.edit()
    let session = tall.editing!
    check(abs(session.visibleRect.maxY - visible.maxY) < 1, "long pin opens at same top row")
    check(!session.tools.window!.frame.intersects(tall.frame), "controls clear long pin")
    scroll.contentView.scroll(to: CGPoint(x: 0, y: 200))
    check(abs(session.visibleRect.minY - 200) < 1, "long pin scrolls while editing")
    tall.editZoom(0)
    check(abs(session.visibleRect.height - 4800) < 1, "fit entire image")
    tall.cancelEditing()
    check(tall.picture.visibleRect == visible, "cancel restores scroll origin and scale")
    tall.edit()
    let tools = tall.editing!.tools.window!
    tall.close()
    check(!tools.isVisible && tools.parent == nil, "close detaches active tools")
    print("Inline pin shortcuts, crop, frame, picker, draft export, undo, long scroll and cleanup PASS")
}
