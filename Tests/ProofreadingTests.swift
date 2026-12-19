import AppKit

@MainActor
func testProofreading() async {
    typealias Service = ProofMessage.Service
    for supportsClaude in [false, true] {
        check(Service.openAI.helper(supportsClaude: supportsClaude) == "CropTackProof" &&
              Service.bedrock.helper(supportsClaude: supportsClaude) == "CropTackProof",
              "OpenAI and Bedrock use the baseline worker on every OS")
        check(Service.anthropic.helper(supportsClaude: supportsClaude) == (supportsClaude ? "CropTackClaude" : nil),
              "Claude requires the isolated macOS 27 worker")
        let menu = NSPopUpButton()
        ProofAssistant.configure(menu, last: .anthropic, supportsClaude: supportsClaude)
        menu.menu?.update()
        check(menu.itemArray.map(\.isEnabled) == [true, supportsClaude, true] &&
              menu.indexOfSelectedItem == (supportsClaude ? 1 : 0) &&
              menu.itemTitles[1] == (supportsClaude ? L10n.aiClaude : L10n.aiClaudeRequires27),
              "unavailable Claude explains the OS requirement and cannot be restored as selected")
    }
    let draft = ProofDraft(text:"001\nTe5t",boxes:[])
    let response = #"{"changes":[{"row":1,"column":0,"from":"Te5t","to":"Test"}]}"#
    check((try? draft.validate(response)).map { draft.replacing($0) } == "001\nTest", "only patch the selected line")
    for bad in [
        #"{"changes":[{"row":2,"column":0,"from":"Te5t","to":"Test"}]}"#,
        #"{"changes":[{"row":0,"column":1,"from":"001","to":"1"}]}"#,
        #"{"changes":[{"row":1,"column":0,"from":"stale","to":"Text"}]}"#,
        #"{"changes":[{"row":1,"column":0,"from":"Te5t","to":"a\tb"}]}"#,
        #"{"changes":[{"row":1,"column":0,"from":"Te5t","to":"Test"},{"row":1,"column":0,"from":"Te5t","to":"X"}]}"#,
        #"{"changes":[{"row":0,"column":0,"from":"001","to":1}]}"#, "truncated"
    ] { check((try? draft.validate(bad)) == nil,"reject stale, malformed or structural suggestions") }

    let g = rgbaContext(160,100)!
    g.setFillColor(gray:0,alpha:1)
    g.fill(CGRect(x:0,y:0,width:160,height:100))
    let selection = ProofDraft(text:"foo\nbar",boxes:[CGRect(x:5,y:5,width:20,height:8),
                                                        CGRect(x:30,y:30,width:20,height:8)])
    let crop = selection.crop(g.makeImage()!,size:CGSize(width:80,height:50))!
    let pixels = rgbaContext(crop.width,crop.height)!
    pixels.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
    let buffer = pixels.data!.assumingMemoryBound(to:UInt8.self)
    check(crop.width == 90 && crop.height == 66 && buffer[0] == 255 && buffer[4*89] == 0 &&
          buffer[32*pixels.bytesPerRow+4*50] == 255, "only selected rectangles survive in the 2x attachment")
    // Exercise the real worker, with an invalid empty credential rejected
    // before any provider request can be constructed.
    for service in Service.allCases where service.helper() != nil {
        do {
            _ = try await ProofTransport.send(ProofMessage(service:service,model:"test",region:"",key:"",prompt:"test",png:nil))
            check(false,"empty API key rejected")
        } catch ProofReply.Failure.credentials {} catch { check(false,"signed worker transport: \(service) \(error)") }
    }
    print("Offline proofing protocol, response validation and masked crops PASS")
}

@MainActor
func testProofingPanel() async {
    let board = NSPasteboard.withUniqueName()
    let image = rgbaContext(640,280)!.makeImage()!
    let pin = Pin(image:image,frame:CGRect(x:220,y:450,width:320,height:140),board:board,postpone:true)
    let old = AppLanguage.current
    defer { pin.close(); board.releaseGlobally(); AppLanguage.current = old }
    func cell(_ text: String, _ x: Int, _ y: Int) -> TextLine {
        TextLine(text:text,rect:CGRect(x:x,y:y,width:text.count*10,height:16),boxes:Array(repeating:nil,count:text.count))
    }
    pin.picture.finishReading(TextLayout(lines:[cell("Item",20,95),cell("ID",160,95),
        cell("Tea",20,65),cell("0O1",160,65),cell("Rice",20,35),cell("0O2",160,35)]))
    pin.makeKeyAndOrderFront(nil)
    pin.reviewTable()
    let editor = pin.gridEditor!
    let range = CellRange(.init(row:1,column:1),.init(row:2,column:1))
    editor.select(range)
    let initial = board.changeCount
    AppLanguage.current = .chinese
    let shortcut = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,
        windowNumber:pin.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
        isARepeat:false,keyCode:36)!
    check(pin.performKeyEquivalent(with:shortcut),"open table preview via keyboard")
    let panel = editor.strip.assistant!
    check(panel.isVisible && panel.attach.state == .off && editor.strip.alphaValue == 0,"explicit preview, images off")
    panel.appearance = NSAppearance(named:.aqua)
    panel.model.stringValue = "demo"
    panel.key.stringValue = "test"
    panel.attach.state = .on
    panel.toggleImage()
    sample(panel,"ai-preview")
    panel.generate = { request in
        guard request.prompt == #"{"rows":[["0O1"],["0O2"]]}"#, request.png != nil else {
            throw ProofReply.Failure.invalid
        }
        return #"{"changes":[{"row":0,"column":0,"from":"0O1","to":"001"},{"row":1,"column":0,"from":"0O2","to":"002"}]}"#
    }
    panel.send()
    for _ in 0..<100 where panel.changes.isEmpty { try? await Task.sleep(for:.milliseconds(10)) }
    check(panel.changes.count == 2 && editor.table?.cells[1][1] == "0O1", "review before applying")
    sample(panel,"ai-suggestions")
    panel.accept()
    check(editor.table?.values(range) == [["001"],["002"]] && board.changeCount == initial, "offset cells and preserve clipboard")
    editor.history(redo:false)
    check(editor.table?.values(range) == [["0O1"],["0O2"]], "one undo for accepted batch")
    pin.endReview()

    AppLanguage.current = .english
    pin.reviewText()
    let proof = pin.proof!
    check(proof.performKeyEquivalent(with:shortcut),"open text preview via keyboard")
    let assistant = proof.assistant!
    assistant.appearance = NSAppearance(named:.darkAqua)
    sample(assistant,"ai-text")
    assistant.generate = { request in
        guard request.png == nil else { throw ProofReply.Failure.invalid }
        return #"{"changes":[{"row":2,"column":0,"from":"Tea","to":"Teas"},{"row":4,"column":0,"from":"Rice","to":"Ripe"}]}"#
    }
    assistant.send()
    for _ in 0..<100 where assistant.changes.isEmpty { try? await Task.sleep(for:.milliseconds(10)) }
    check(assistant.changes.count == 2,"text-only request")
    let list = assistant.surface.controls.compactMap { $0 as? NSScrollView }.first!.documentView!
    let choices = list.subviews.compactMap { $0 as? NSButton }
    choices[1].performClick(nil)
    check(choices[1].state == .off,"skip individual change")
    assistant.accept()
    check((proof.firstResponder as? NSTextView)?.string.contains("Teas") == true &&
          (proof.firstResponder as? NSTextView)?.string.contains("Rice") == true &&
          !pin.picture.selectedText.contains("Teas") && board.changeCount == initial, "update draft only")
    let input = proof.firstResponder as! NSTextView
    input.undoManager?.undo()
    check(input.string.contains("Tea") && !input.string.contains("Teas"),"undo text suggestion")
    input.undoManager?.redo()
    check(input.string.contains("Teas"),"redo text suggestion")
    proof.proofread()
    let stale = proof.assistant!
    stale.generate = { _ in
        try? await Task.sleep(for:.milliseconds(100))
        return #"{"changes":[{"row":2,"column":0,"from":"Teas","to":"stale"}]}"#
    }
    stale.send()
    pin.picture.resetReading()
    try? await Task.sleep(for:.milliseconds(120))
    check(stale.parent == nil && stale.changes.isEmpty && board.changeCount == initial,"discard late result after reread")
    print("Inline model review, selected cells, draft, cancellation and grouped undo PASS")
}
