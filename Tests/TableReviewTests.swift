import AppKit

@MainActor
func testReviewData(_ layout: TextLayout) {
    let separated = TextLayout(lines:layout.fragments + layout.fragments.map { $0.translated(dx:0,dy:180) })
    let tables = TextTable.detect(separated)
    check(tables.count == 2 && tables[0].cells == tables[1].cells, "separate stacked tables")
    var grid = tables[0]
    let cell = TableCell(row:1,column:1)
    let area = grid.rect(CellRange(cell,cell))
    check(grid.cell(at:CGPoint(x:area.midX,y:area.midY)) == cell, "empty cell hit testing")
    grid.correct(cell,to:"20")
    let range = CellRange(.init(row:2,column:2),cell)
    check(grid.values(range) == [["20","12"],["2","3"]], "reverse range and corrected blank")
    grid.merge(range)
    check(grid.values(range) == [["20 12 2 3",""],["",""]] && grid.expanded(CellRange(cell,cell)) == range,
          "merged ranges copy once")
    grid.unmerge(range)
    check(grid.values(range) == [["20","12"],["2","3"]], "unmerge restores corrected values")
    let values = [["00123","1,200.00",""],["-0.25","","001"]]
    check(TableOutput.tsv.render(values) == "00123\t1,200.00\t\n-0.25\t\t001",
          "copy numeric-looking text verbatim and preserve empty columns")
    func field(_ text: String, at x: Int, _ y: Int) -> TextLine {
        TextLine(text: text, rect: CGRect(x: x, y: y, width: text.count * 10, height: 12),
                 boxes: Array(repeating: nil, count: text.count))
    }
    let invoice = TextLayout(lines: [
        field("ID", at: 0, 60), field("USD", at: 100, 60), field("Tag", at: 210, 60),
        field("00001234", at: 0, 35), field("1,200.00", at: 100, 35), field("A", at: 210, 35),
        field("00007890", at: 0, 10), field("B", at: 210, 10)
    ])
    let expected = "ID\tUSD\tTag\n00001234\t1,200.00\tA\n00007890\t\tB"
    let selected = TextTable(layout: invoice, area: CGRect(x: 0, y: 0, width: 250, height: 80))
    check(selected?.tsv == expected && TextTable(invoice)?.tsv == expected,
          "short headers do not cut long values or shift a sparse row")
    let clipped = TextLine(text:"ABCDEF",rect:CGRect(x:0,y:0,width:60,height:10),boxes:Array(repeating:nil,count:6))
    var manual = TextTable(layout:TextLayout(lines:[clipped]),area:CGRect(x:10,y:0,width:40,height:10))!
    check(manual.cells == [["BCDE"]], "manual clipping inside an OCR box")
    check(manual.divide(.column,at:1,position:30,insert:true) && manual.cells == [["BC","DE"]], "split merged run")
    check(manual.divide(.column,at:1,position:20) && manual.cells == [["B","CDE"]], "move divider")
    check(!manual.divide(.column,at:1,position:60), "prevent inverted columns")
    manual.correct(.init(row:0,column:0),to:"X")
    check(manual.divide(.column,at:1,position:nil) && manual.cells == [["X CDE"]], "preserve edits when combining columns")
    let special = [["a","a",""],["x,y","a\"b","a|b"]]
    check(TableOutput.csv.render(special) == "a,a,\r\n\"x,y\",\"a\"\"b\",a|b", "CSV quoting")
    check(TableOutput.markdown.render(special).contains("a\\|b"),"Markdown escapes pipes")
    let decoded = try? JSONDecoder().decode([[String:String]].self,from:Data(TableOutput.json.render(special).utf8))
    check(decoded == [["a":"x,y","a_2":"a\"b","C":"a|b"]], "JSON duplicate and missing header")
    check(ReadingFormat.single.render("中文\n内容") == "中文内容" && ReadingFormat.single.render("one\ntwo") == "one two",
          "join lines without inserting spaces inside Chinese words")
    check(ReadingFormat.paragraph.render("a\n\nb") == "a\n\nb","keep paragraph breaks")
    check(ReadingFormat.spaces.render(" a    b   \nc ") == "a b\nc", "clean spaces")
    check(ReadingFormat.indent.render("foo\nbar",boxes:[CGRect(x:0,y:50,width:30,height:10),CGRect(x:20,y:20,width:30,height:10)]) == "foo\n  bar","estimate code indentation")
}

@MainActor
func testReviewWindow(_ pin: Pin, board: NSPasteboard) {
    pin.makeKeyAndOrderFront(nil)
    let original = pin.bitmap
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let location = pin.picture.convert(CGPoint(x:x,y:y),to:nil)
        let event = NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                       windowNumber:pin.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0)!
        pin.sendEvent(event)
    }
    func key(_ panel: NSWindow, _ code: UInt16, _ value: String) {
        panel.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
            windowNumber:panel.windowNumber,context:nil,characters:value,charactersIgnoringModifiers:value,
            isARepeat:false,keyCode:code)!)
    }
    func sample(_ panel: NSWindow, _ name: String) {
        guard CommandLine.arguments.contains("inspect"), let view = panel.contentView else { return }
        panel.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { return }
        view.cacheDisplay(in:view.bounds,to:rep)
        let url = URL(fileURLWithPath:".build/ocr-" + name + ".png")
        try? rep.representation(using:.png,properties:[:])?.write(to:url)
    }
    pin.picture.mouseMoved(with:NSEvent.mouseEvent(with:.mouseMoved,location:CGPoint(x:165,y:75),
        modifierFlags:[],timestamp:0,windowNumber:pin.windowNumber,context:nil,eventNumber:1,clickCount:0,pressure:0)!)
    let hint = pin.childWindows?.compactMap { $0 as? TableHint }.first
    check(hint != nil && hint?.canBecomeKey == false,"table preview leaves keyboard on pin")
    pin.reviewTable()
    guard let grid = pin.gridEditor else { check(false,"open table review"); return }
    check(grid.strip.isVisible && grid.selection?.count == 9,"select entire grid initially")
    let language = AppLanguage.current
    for lang in [AppLanguage.english, .chinese] {
        AppLanguage.current = lang
        grid.refresh()
        for appearance in [NSAppearance.Name.aqua,.darkAqua] {
            grid.strip.appearance = NSAppearance(named:appearance)
            sample(grid.strip,lang.rawValue+appearance.rawValue)
        }
    }
    AppLanguage.current = language
    grid.refresh()
    mouse(.leftMouseDown,170,75)
    mouse(.leftMouseDragged,270,45)
    mouse(.leftMouseUp,270,45)
    check(grid.selection?.count == 4,"select multiple cells on the image")
    check(grid.strip.frame.height == DesignTokens.Link.height, "numeric selections keep one copy row")
    let popup = grid.strip.surface.controls.compactMap { $0 as? NSPopUpButton }.last!
    popup.menu?.performActionForItem(at:2)
    check(board.string(forType:.string) == ",12\r\n2,3","CSV action uses the current range")
    grid.copyCells()
    check(board.string(forType:.string) == "\t12\n2\t3","copy only selected cells")
    mouse(.leftMouseDown,170,75)
    mouse(.leftMouseUp,170,75)
    guard let field = grid.strip.firstResponder as? NSTextView else { check(false,"cell editor focus"); return }
    field.insertText("15",replacementRange:field.selectedRange())
    sample(grid.strip,"field")
    key(grid.strip,48,"\t")
    check(grid.table?.cells[1][1] == "15" && grid.selection?.first.column == 2, "Tab commits and advances")
    grid.strip.cancelOperation(nil)
    grid.history(redo:false)
    check(grid.table?.cells[1][1] == "", "undo cell correction")
    grid.history(redo:true)
    grid.adjusting = true
    grid.refresh()
    let x = grid.table!.x[1]
    pin.setZoom(1.25)
    mouse(.leftMouseDown,x,75)
    mouse(.leftMouseDragged,x+6,75)
    mouse(.leftMouseDragged,x+10,75)
    mouse(.leftMouseUp,x+10,75)
    check(abs(grid.table!.x[1]-x-10) < 0.1,"drag divider at fractional zoom")
    grid.history(redo:false)
    check(grid.table?.x[1] == x && grid.table?.cells[1][1] == "15","undo just one divider drag")
    pin.setZoom(1)
    grid.finish()
    pin.copyTable()
    check(board.string(forType:.string)?.contains("A\t15\t12") == true, "remember correction on this pin")
    pin.pickTable()
    mouse(.leftMouseDown,35,120)
    mouse(.leftMouseDragged,240,35)
    mouse(.leftMouseUp,240,35)
    check(pin.gridEditor?.table?.columns == 2, "manual table region")
    pin.endReview()
    pin.picture.selectText()
    pin.reviewText()
    guard let proof = pin.proof, let text = proof.firstResponder as? NSTextView else { check(false,"text editor focus"); return }
    text.insertText("corrected",replacementRange:text.selectedRange())
    sample(proof,"text")
    key(proof,36,"\r")
    check(pin.proof == nil && board.string(forType:.string) == "corrected","proofread to clipboard")
    check(pin.bitmap === original && !pin.reviewing,"review preserves image")
    pin.picture.resetReading()
    check(pin.tables.isEmpty && pin.picture.selectedText.isEmpty,"reread clears review data")
    print("Inline table and text review PASS")
}
