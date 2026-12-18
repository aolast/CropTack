import AppKit

// Only explicit editing takes keyboard focus. Passive table hints and the
// selection toolbar leave the image as first responder.
class ReadingStrip: InlinePanel {
    private var rows = [[NSView]]()
    private var heights = [CGFloat]()
    var targetRect = CGRect.zero
    var assistant: ProofAssistant?

    func requestReview(_ draft: ProofDraft, apply: @escaping ([ProofDraft.Change]) -> Void) {
        guard assistant == nil, let pin = parent as? Pin else { return }
        assistant = ProofAssistant(owner:self,draft:draft,apply:apply)
        assistant?.present(on:pin)
    }
    override var canBecomeKey: Bool { false }

    func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let button = FloatingButton(title, target: self, action: action)
        button.primary = primary
        let width = ceil((title as NSString).size(withAttributes:[.font:DesignTokens.Font.hint]).width) + 20
        button.setFrameSize(CGSize(width:width,height:DesignTokens.Toolbar.optionHeight))
        return button
    }

    func menu(_ titles: [String], label: String, action: Selector, pull: Bool = false) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: pull)
        popup.controlSize = .small
        popup.font = DesignTokens.Font.hint
        popup.setAccessibilityLabel(label)
        if pull { popup.addItem(withTitle: label) }
        for (i,title) in titles.enumerated() {
            popup.addItem(withTitle: title)
            if pull, let item = popup.lastItem {
                item.target = self
                item.action = action
                item.tag = i
            }
        }
        if !pull {
            popup.target = self
            popup.action = action
        }
        popup.sizeToFit()
        return popup
    }

    func label(_ value: String) -> NSTextField {
        let label = NSTextField(labelWithString: value)
        label.font = DesignTokens.Font.digits
        label.sizeToFit()
        return label
    }

    func clear() {
        surface.controls.forEach { $0.removeFromSuperview() }
        rows = []
        heights = []
    }

    func addRow(_ views: [NSView], height: CGFloat = DesignTokens.Link.height) {
        for view in views { surface.addSubview(view) }
        rows.append(views)
        heights.append(height)
    }

    func show(on pin: Pin) {
        let gap = DesignTokens.Toolbar.gap
        let widths = rows.map { row in row.reduce(CGFloat(0)) { $0 + $1.frame.width + gap } - gap }
        let width = (widths.max() ?? 0) + 24
        let height = heights.reduce(0,+)
        position(on: pin, targetRect: targetRect, width: width, height: height)
        var top = height
        for (i,row) in rows.enumerated() {
            var x = (width-widths[i])/2
            for view in row {
                view.setFrameOrigin(CGPoint(x: x, y: round(top-(heights[i]+view.frame.height)/2)))
                x += view.frame.width + gap
            }
            top -= heights[i]
        }
        if parent == nil {
            level = pin.level
            pin.addChildWindow(self, ordered: .above)
        }
    }

    func detach() {
        assistant?.dismiss(restoreFocus:false)
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

final class ProofStrip: ReadingStrip, NSTextViewDelegate {
    private let input = NSTextView()
    private var original = ""
    private var boxes = [CGRect]()
    private var format = ReadingFormat.original
    override var canBecomeKey: Bool { true }

    func start(on pin: Pin) {
        original = pin.picture.selectedText
        boxes = pin.picture.selectedRects
        targetRect = boxes.first ?? .zero
        let scroll = NSScrollView(frame: CGRect(x: 0,y: 0,width: 418,height: 86))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        input.frame = scroll.contentView.bounds
        input.autoresizingMask = .width
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.textContainer?.widthTracksTextView = true
        input.isRichText = false
        input.drawsBackground = false
        input.font = DesignTokens.Font.body
        input.textColor = .labelColor
        input.allowsUndo = true
        input.string = original
        input.delegate = self
        input.setAccessibilityLabel(L10n.textReview)
        configure(input)
        scroll.documentView = input
        addRow([scroll], height: 100)
        let formats = menu(ReadingFormat.allCases.map(\.title), label: L10n.reviewFormat, action: #selector(change(_:)))
        addRow([formats, button(L10n.aiReview,#selector(proofread)), button(L10n.cancel,#selector(cancelOperation(_:))),
                button(L10n.reviewCopy,#selector(copyResult),primary:true)])
        show(on: pin)
        makeKey()
        makeFirstResponder(input)
        input.selectAll(nil)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command,
           [36,76].contains(event.keyCode) {
            proofread()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }

    @objc func proofread() {
        guard !input.hasMarkedText() else { return }
        let draft = ProofDraft(text:input.string,boxes:boxes)
        requestReview(draft) { [weak self] changes in
            guard let self, input.string == draft.preview else { return }
            makeFirstResponder(input)
            input.insertText(draft.replacing(changes),replacementRange:NSRange(location:0,length:input.string.utf16.count))
        }
    }

    @objc private func change(_ sender: NSPopUpButton) {
        let next = ReadingFormat.allCases[sender.indexOfSelectedItem]
        if input.string != format.render(original, boxes: boxes) { original = input.string }
        format = next
        input.insertText(next.render(original, boxes: boxes), replacementRange: NSRange(location: 0, length: input.string.utf16.count))
        makeFirstResponder(input)
    }

    @objc private func copyResult() {
        guard !input.hasMarkedText(), let pin = parent as? Pin else { return }
        pin.picture.correctSelection(input.string)
        pin.copyText(input.string)
        pin.endReview()
        pin.makeKey()
        pin.showHUD(L10n.reviewCopied, symbol: "checkmark")
    }

    override func cancelOperation(_ sender: Any?) {
        guard let pin = parent as? Pin else { return }
        pin.endReview()
        pin.makeKey()
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !input.hasMarkedText() else { return false }
        if command == #selector(cancelOperation(_:)) { cancelOperation(nil); return true }
        if command == #selector(insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.shift) != true {
            copyResult()
            return true
        }
        return false
    }
}
