import AppKit

/// Lives in image coordinates so zoom and scrolling are shared with the marks.
final class AnnotationText: NSTextView {
    private let storage = NSTextStorage()
    private let typingHistory = UndoManager()
    override var undoManager: UndoManager? { typingHistory }
    private let crop: CGRect
    private(set) var mark: Mark
    private(set) var box: CGRect
    weak var owner: Canvas?

    init(_ mark: Mark, box: CGRect, in crop: CGRect) {
        self.mark = mark
        self.crop = crop
        self.box = box
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: box.width, height: .greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        importsGraphics = false
        drawsBackground = false
        allowsUndo = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        textContainer?.heightTracksTextView = false
        string = mark.text
        setAccessibilityLabel(L10n.textTool)
        toolTip = L10n.textEntryHint
        restyle(color: mark.color, textFont: mark.textFont)
    }
    required init?(coder: NSCoder) { fatalError() }

    func restyle(color: NSColor, textFont: AnnotationFont) {
        mark.color = color
        mark.textFont = textFont
        let attributes = mark.attributes
        font = attributes[.font] as? NSFont
        textColor = color
        insertionPointColor = color
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        typingAttributes = attributes
        fitText()
    }

    override func didChangeText() {
        super.didChangeText()
        fitText()
    }

    func setBox(_ rect: CGRect, fixedHeight: Bool) {
        if fixedHeight { mark.textHeight = rect.height }
        box = rect
        fitText()
    }

    private func fitText() {
        guard let container = textContainer, let layoutManager, let font else { return }
        let line = layoutManager.defaultLineHeight(for: font)
        if frame.width != box.width { setFrameSize(CGSize(width: box.width, height: line)) }
        layoutManager.ensureLayout(for: container)
        let height = ceil(max(line, layoutManager.usedRect(for: container).maxY, layoutManager.extraLineFragmentRect.maxY))
        if mark.textHeight == nil {
            box.origin.y = box.maxY - height
            box.size.height = height
        }
        // Only the host clips. The text container always sees the full box width.
        let visible = box.intersection(crop)
        guard !visible.isNull else { return }
        superview?.frame = visible
        frame = CGRect(x: box.minX - visible.minX, y: box.maxY - visible.minY - height,
                       width: box.width, height: height)
        owner?.needsDisplay = true
    }

    func mount(on canvas: Canvas) {
        owner = canvas
        let host = NSView()
        host.clipsToBounds = true
        canvas.addSubview(host)
        host.addSubview(self)
        fitText()
    }

    func result() -> Mark? {
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var result = mark
        result.text = string
        result.typeset = nil
        result.layoutText(in: box)
        return result
    }

    override func keyDown(with event: NSEvent) {
        // Never steal candidate selection or cancellation from an input method.
        if hasMarkedText() { super.keyDown(with: event); return }
        switch event.keyCode {
        case 53: owner?.finishText(commit: false)
        case 36, 76:
            if event.modifierFlags.contains(.shift) { insertNewline(nil) }
            else { owner?.finishText() }
        default:
            if !performKeyEquivalent(with: event) { super.keyDown(with: event) }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if owner?.handleFontKey(event) == true { return true }
        let flags = event.modifierFlags.intersection([.command,.option,.control,.shift])
        guard flags == .command || flags == [.command,.shift] else { return false }
        if flags == .command, let style = TextStyle(rawValue: event.charactersIgnoringModifiers?.lowercased() ?? "") {
            if !event.isARepeat { owner?.toggleTextStyle(style) }
            return true
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "s": if let capture = owner?.superview as? SelectionView { capture.choose(.save) }
                  else { (window as? Pin)?.editAction(.save) }
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "x": cut(nil)
        case "v": pasteAsPlainText(nil)
        case "z": if flags.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
        default: return false
        }
        return true
    }
}

// A committed mark keeps its typeset glyphs, never its editor or undo manager.
// Using the same TextKit container avoids different line breaks on export.
final class AnnotationLayout: Equatable {
    let size: CGSize
    let width: CGFloat
    private let storage: NSTextStorage
    private let layout = NSLayoutManager()
    private let range: NSRange

    @MainActor init(_ mark: Mark, width: CGFloat) {
        self.width = width
        storage = NSTextStorage(string: mark.text, attributes: mark.attributes)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        range = layout.glyphRange(for: container)
        let used = layout.usedRect(for: container)
        size = CGSize(width: ceil(used.maxX), height: ceil(max(used.maxY, layout.extraLineFragmentRect.maxY)))
    }
    static func == (lhs: AnnotationLayout, rhs: AnnotationLayout) -> Bool {
        // Text, weight and color are already compared by Mark.
        lhs === rhs || (lhs.width == rhs.width && lhs.size == rhs.size)
    }
    @MainActor func draw(in g: CGContext, at point: CGPoint) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        g.translateBy(x: point.x, y: point.y + size.height)
        g.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
        layout.drawGlyphs(forGlyphRange: range, at: .zero)
    }
}
