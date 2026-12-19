import AppKit

@MainActor
func testEditorGestures() {
    let empty = Markup(rgbaContext(640, 400)!.makeImage()!)
    let canvas = Canvas(empty)
    let panel = KeyPanel(canvas.bounds)
    defer { panel.close() }
    panel.contentView = canvas
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) {
        let e = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: flags,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: e)
        case .leftMouseDragged: canvas.mouseDragged(with: e)
        default: canvas.mouseUp(with: e)
        }
    }
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ chars: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: chars,
            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    let a = CGPoint(x: 80, y: 100)
    let line = Mark(tool: .pen, points: [a, CGPoint(x: 260, y: 100)], width: 20)
    let grip = MarkDrag(box: line.rect, start: CGPoint(x: 270, y: 110), grip: .edge(1,1))
    let half = grip.transform(line, to: CGPoint(x: 170, y: 100), unit: 1, snap: true)
    check(half.width == 10 && half.rect == CGRect(x: 70, y: 90, width: 100, height: 10), "shrink a straight brush stroke")
    for tool in [Tool.pen, .mosaic, .blur] {
        for tip in [EffectBrush.Shape.square, .round] {
            canvas.model = empty
            canvas.tool = tool
            if tool.isEffect { canvas.changeEffectBrush(tip) }
            else {
                canvas.penTip = tip == .round ? .round : .square
                canvas.opacity = 0.32
            }
            mouse(.leftMouseDown, 80, 100)
            mouse(.leftMouseDragged, 130, 180)
            mouse(.leftMouseDragged, 240, 109)
            let raw = canvas.draft
            canvas.updateModifiers(.shift)
            check(canvas.draft == raw, "Shift starts at the current tip without changing previous ink")
            mouse(.leftMouseDragged, 280, 157, .shift)
            mouse(.leftMouseDragged, 320, 121, .shift)
            var points = raw!.points + [CGPoint(x: 320, y: 109)]
            check(canvas.draft?.points == points && canvas.drawingCursorPoint == points.last,
                  "only the active segment snaps and its cursor follows the end")
            canvas.updateModifiers([])
            check(canvas.draft?.points == points && !canvas.model.canUndo, "release freezes the segment")
            mouse(.leftMouseDragged, 343, 142)
            points.append(CGPoint(x: 343, y: 130))
            check(canvas.draft?.points == points && canvas.drawingCursorPoint == points.last,
                  "freehand follows mouse movement from the snapped tip")
            mouse(.leftMouseDragged, 350, 214, .shift)
            points.append(CGPoint(x: 343, y: 202))
            check(canvas.drawingCursorPoint == points.last, "snap again from the new freehand tip")
            mouse(.leftMouseDragged, 361, 219)
            mouse(.leftMouseUp, 363, 216)
            points += [CGPoint(x: 354, y: 207), CGPoint(x: 356, y: 204)]
            check(canvas.model.state.marks.last?.points == points && canvas.drawingCursorPoint == nil,
                  "release detected on drag keeps movement and restores the normal cursor on mouse-up")
            canvas.history(redo: false)
            check(!canvas.model.canUndo && canvas.model.state.marks.isEmpty, "mixed stroke undoes once")
            canvas.history(redo: true)
            check(canvas.model.state.marks.last?.points == points, "redo restores the entire mixed stroke")
            mouse(.leftMouseDown, 80, 260)
            mouse(.leftMouseDragged, 130, 310)
            mouse(.leftMouseUp, 200, 260)
            check(canvas.model.state.marks.last?.points == [CGPoint(x: 80, y: 260), CGPoint(x: 130, y: 310),
                                                            CGPoint(x: 200, y: 260)], "next stroke is freehand")
            canvas.history(redo: false)
            canvas.history(redo: false)
            mouse(.leftMouseDown, 80, 100, .shift)
            mouse(.leftMouseDragged, 120, 140, .shift)
            mouse(.leftMouseDragged, 85, 200, .shift)
            check(canvas.draft?.points == [a, CGPoint(x: 80, y: 200)], "vertical preview")
            mouse(.leftMouseUp, 202, 200, .shift)
            var expected = raw!
            expected.points = [a, CGPoint(x: 180, y: 200)]
            check(canvas.model.state.marks == [expected] && !canvas.hasSelection,
                  "diagonal preserves brush and style, leaving every brush ready to draw")
            mouse(.leftMouseDown, 130, 150)
            mouse(.leftMouseUp, 130, 250)
            check(canvas.model.state.marks.count == 2 && canvas.model.state.marks.first == expected,
                  "painting across the previous stroke leaves it in place")
            canvas.history(redo: false)
            mouse(.leftMouseDown, 130, 150, .command)
            mouse(.leftMouseUp, 130, 150, .command)
            check(canvas.selectedMark == expected, "explicitly select an effect or pen stroke")
            canvas.history(redo: false)
            check(!canvas.model.canUndo && canvas.model.state.marks.isEmpty, "one history entry for stroke")
            mouse(.leftMouseDown, 80, 100, .shift)
            mouse(.leftMouseDragged, 120, 109, .shift)
            canvas.updateModifiers([])
            check(canvas.handleGestureKey(key(53)) && canvas.drawingCursorPoint == nil &&
                  canvas.draft == nil && !canvas.model.canUndo, "Esc clears snapped cursor and draft")
        }
        if tool.isEffect {
            canvas.changeEffectBrush(.rectangle)
            for (x, y) in [(200, 100), (80, 200)] {
                mouse(.leftMouseDown, 80, 100)
                mouse(.leftMouseUp, CGFloat(x), CGFloat(y))
                check(!canvas.hasSelection && !canvas.model.canUndo, "empty effect does not consume undo")
            }
        }
    }

    canvas.model = empty
    canvas.tool = .shape
    canvas.shape = ShapeStyle(filled: true)
    mouse(.leftMouseDown, 80, 100)
    mouse(.leftMouseUp, 280, 200)
    let original = canvas.selectedMark!
    canvas.tool = .select
    mouse(.leftMouseDown, 150, 140)
    mouse(.leftMouseDragged, 180, 150)
    canvas.updateModifiers(.shift)
    check(canvas.selectedMark == original.moved(dx: 30, dy: 0), "constrained motion preview")
    canvas.updateModifiers(.option)
    check(canvas.selectedMark == original.moved(dx: 30, dy: 10) && canvas.model.state.marks == [original],
          "copy remains a preview")
    mouse(.leftMouseUp, 155, 240, [.option,.shift])
    let copy = original.moved(dx: 0, dy: 100)
    check(canvas.model.state.marks == [original, copy] && canvas.selectedMark == copy, "constrained copy")
    canvas.history(redo: false)
    check(canvas.selectedMark == original && canvas.model.state.marks == [original], "undo drag copy selects original")
    canvas.history(redo: true)
    check(canvas.selectedMark == copy, "redo drag copy selects copy")
    canvas.history(redo: false)
    mouse(.leftMouseDown, 150, 140, .option)
    mouse(.leftMouseUp, 150, 140, .option)
    check(canvas.model.canRedo && canvas.model.state.marks == [original], "option click does not duplicate")
    mouse(.leftMouseDown, 284, 204)
    mouse(.leftMouseDragged, 384, 204)
    canvas.updateModifiers(.shift)
    check(canvas.selectedMark?.rect == CGRect(x: 80, y: 100, width: 280, height: 140), "proportional resize")
    canvas.updateModifiers([])
    check(canvas.selectedMark?.rect.size == CGSize(width: 300, height: 100), "live unconstrained resize")
    mouse(.leftMouseUp, 384, 254, .shift)
    check(canvas.selectedMark?.rect == CGRect(x: 80, y: 100, width: 300, height: 150), "fixed opposite corner")
    mouse(.leftMouseDown, 384, 254, .option)
    mouse(.leftMouseUp, 414, 269, [.option, .shift])
    check(canvas.selectedMark?.rect == CGRect(x: 50, y: 85, width: 360, height: 180), "scale around center")

    canvas.model = empty
    canvas.tool = .shape
    canvas.shape = ShapeStyle(kind: .ellipse)
    mouse(.leftMouseDown, 100, 100, .option)
    mouse(.leftMouseUp, 160, 180, [.option, .shift])
    check(canvas.selectedMark?.rect == CGRect(x: 40, y: 40, width: 120, height: 120), "centered circle")
    mouse(.leftMouseDown, 160, 100, .option)
    mouse(.leftMouseUp, 210, 175, .option)
    check(canvas.selectedMark?.rect == CGRect(x: 160, y: 100, width: 50, height: 75), "draw over same shape")
    canvas.tool = .crop
    mouse(.leftMouseDown, 40, 40)
    mouse(.leftMouseDragged, 240, 240)
    check(canvas.handleGestureKey(key(49)), "hold Space")
    mouse(.leftMouseDragged, 300, 250)
    check(canvas.draft?.rect == CGRect(x: 100, y: 50, width: 200, height: 200), "translate crop")
    let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
        isARepeat: false, keyCode: 49)!
    check(canvas.handleGestureKey(up), "resume crop")
    mouse(.leftMouseUp, 380, 280, .shift)
    check(canvas.model.state.crop == CGRect(x: 100, y: 50, width: 230, height: 230), "square crop")
    canvas.model = empty
    canvas.tool = .pen
    mouse(.leftMouseDown, 80, 100)
    mouse(.leftMouseUp, 150, 130)
    mouse(.leftMouseDown, 180, 275, .shift)
    mouse(.leftMouseUp, 180, 275, .shift)
    check(!canvas.hasSelection && canvas.model.state.marks.last?.points == [CGPoint(x: 150, y: 130), CGPoint(x: 180, y: 275)], "continue stroke")
    mouse(.leftMouseDown, 300, 200, .shift)
    mouse(.leftMouseDragged, 390, 200, .shift)
    mouse(.leftMouseUp, 300, 200, .shift)
    check(canvas.model.state.marks.last?.points == [CGPoint(x: 300, y: 200)],
          "a retracted Shift drag never connects to previous ink")
    canvas.tool = .number
    mouse(.leftMouseDown, 80, 100)
    mouse(.leftMouseDown, 250, 108, .shift)
    check(canvas.selectedMark?.points == [CGPoint(x: 250, y: 100)], "align numbers")
    canvas.tool = .text
    mouse(.leftMouseDown, 80, 100)
    mouse(.leftMouseUp, 80, 100)
    canvas.input!.insertText("Text", replacementRange: NSRange(location: NSNotFound, length: 0))
    let font = canvas.textFont
    check(canvas.input!.performKeyEquivalent(with: key(24, .command, "=")) && canvas.textFont.size == font.size+1,
          "text shortcut during input")
    canvas.finishText()
    check(canvas.handleMarkKey(key(27, .command, "-")) && canvas.selectedMark?.textFont == font, "shrink selected text")
    let textBox = canvas.selectedMark!.rect
    let corner = CGPoint(x: textBox.maxX+4, y: textBox.maxY+4)
    mouse(.leftMouseDown, corner.x, corner.y)
    mouse(.leftMouseUp, corner.x+textBox.width/2, corner.y+textBox.height/2, .shift)
    check(canvas.selectedMark?.textFont.size == Int((CGFloat(font.size)*1.5).rounded()), "scale text with its box")
    canvas.model = empty
    canvas.tool = .shape
    canvas.shape = ShapeStyle(kind: .freeform)
    mouse(.leftMouseDown, 80, 100)
    mouse(.leftMouseDragged, 120, 210)
    mouse(.leftMouseDragged, 150, 240, .shift)
    mouse(.leftMouseDragged, 270, 230, .shift)
    mouse(.leftMouseUp, 290, 105)
    check(canvas.selectedMark?.corners == [1,2] && canvas.selectedMark?.points.count == 4 &&
          canvas.selectedMark?.points[2] == CGPoint(x: 270, y: 230), "freeform has a straight section")

    canvas.model = empty
    canvas.tool = .shape
    canvas.shape = ShapeStyle(filled: true)
    for x: CGFloat in [50,150,350] {
        mouse(.leftMouseDown, x, 60)
        mouse(.leftMouseUp, x+50, 110)
    }
    let originals = canvas.model.state.marks
    check(canvas.handleGestureKey(key(9)) && canvas.tool == .select, "temporary pointer")
    let release = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v",
        isARepeat: false, keyCode: 9)!
    check(canvas.handleGestureKey(release) && canvas.tool == .shape, "restore previous tool")
    canvas.tool = .select
    let oldDistance = UserDefaults.standard.object(forKey: "alignmentDistance")
    defer { UserDefaults.standard.set(oldDistance, forKey: "alignmentDistance") }
    for (distance, expected) in [(0, 254), (2, 254), (5, 250)] {
        UserDefaults.standard.set(distance, forKey: "alignmentDistance")
        mouse(.leftMouseDown, 370, 80)
        mouse(.leftMouseDragged, 274, 84)
        check(canvas.selectedMark?.rect.minX == CGFloat(expected), "configured snap distance")
        mouse(.leftMouseUp, 370, 80)
    }
    UserDefaults.standard.removeObject(forKey: "alignmentDistance")
    mouse(.leftMouseDown, 370, 80)
    mouse(.leftMouseDragged, 271, 82)
    check(canvas.selectedMark?.rect.origin == CGPoint(x: 250, y: 60), "align top and even gaps")
    canvas.updateModifiers(.control)
    check(canvas.selectedMark?.rect.origin == CGPoint(x: 251, y: 62), "bypass alignment")
    mouse(.leftMouseUp, 370, 80)
    mouse(.leftMouseDown, 70, 80)
    mouse(.leftMouseUp, 70, 80)
    mouse(.leftMouseDown, 170, 80, .shift)
    mouse(.leftMouseUp, 170, 80, .shift)
    check(canvas.selection == [0,1], "add to selection")
    mouse(.leftMouseDown, 70, 80, .shift)
    mouse(.leftMouseUp, 70, 80, .shift)
    check(canvas.selection == [1], "toggle member off")
    mouse(.leftMouseDown, 240, 135)
    mouse(.leftMouseUp, 40, 45)
    check(canvas.selection == [0,1], "reverse marquee")
    mouse(.leftMouseDown, 70, 80)
    mouse(.leftMouseUp, 80, 160, [.option, .shift])
    let copies = originals.prefix(2).map { $0.moved(dx: 0, dy: 80) }
    check(canvas.selection == [3,4] && canvas.model.state.marks == originals+copies, "duplicate group")
    check(canvas.handleMarkKey(key(2, .command, "d")) && canvas.selection == [5,6] &&
          canvas.model.state.marks.suffix(2).elementsEqual(copies.map { $0.moved(dx: 0, dy: 80) }), "repeat offset")
    canvas.removeMark()
    check(canvas.model.state.marks == originals+copies, "delete group")
    canvas.history(redo: false)
    check(canvas.selection == [5,6] && canvas.model.state.marks.count == 7, "undo group delete")
    canvas.history(redo: false)
    canvas.history(redo: false)
    check(canvas.selection == [0,1] && canvas.model.state.marks == originals, "undo both duplicate gestures")
    check(canvas.handleMarkKey(key(124, .shift)) &&
          canvas.model.state.marks[0] == originals[0].moved(dx: 10, dy: 0), "nudge group")
    canvas.history(redo: false)
    check(canvas.selection == [0,1] && canvas.model.state.marks == originals, "undo nudge group")
    mouse(.leftMouseDown, 70, 80, .option)
    mouse(.leftMouseDragged, 70, 200, .option)
    check(canvas.handleGestureKey(key(53)), "escape cancels the pending drag")
    mouse(.leftMouseUp, 70, 200, .option)
    check(canvas.selection == [0,1] && canvas.model.state.marks == originals && canvas.model.canRedo,
          "cancel a copy without touching redo or selection")
    print("Annotation gestures PASS")
}
