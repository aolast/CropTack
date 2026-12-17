import AppKit

private final class PixelSizeField: NSTextField {
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        selectText(nil)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        (superview as? PixelControls)?.presets?() ?? super.menu(for: event)
    }
}

/// Keep the keyboard targets available even while the unit covers the arrows.
private final class StepArrow: NSButton {
    private(set) var pressGroup: UUID?
    override func mouseDown(with event: NSEvent) {
        pressGroup = UUID()
        defer { pressGroup = nil }
        super.mouseDown(with: event)
    }
    var revealed = false { didSet { if revealed != oldValue { needsDisplay = true } } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        (superview as? PixelControls)?.showArrows(focused: true)
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        (superview as? PixelControls)?.showArrows(focused: false)
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard revealed else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let sign: CGFloat = (isFlipped ? -1 : 1) * (tag > 0 ? 1 : -1)
        let path = NSBezierPath()
        path.lineWidth = 1.3
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.move(to: CGPoint(x: center.x - 3, y: center.y - 1.5 * sign))
        path.line(to: CGPoint(x: center.x, y: center.y + 1.5 * sign))
        path.line(to: CGPoint(x: center.x + 3, y: center.y - 1.5 * sign))
        (isEnabled ? (isHighlighted ? AppColor.accent.color : NSColor.labelColor) : .disabledControlTextColor).setStroke()
        path.stroke()
    }
}

private extension PixelField {
    var labels: (name: String, help: String, decrease: String, increase: String) {
        switch self {
        case .stroke: return (L10n.stroke, L10n.scrollStroke, L10n.strokeSmaller, L10n.strokeLarger)
        case .brush: return (L10n.brushSize, L10n.scrollBrush, L10n.brushSmaller, L10n.brushLarger)
        case .font: return (L10n.textSize, L10n.textSizeHint, L10n.textSmaller, L10n.textLarger)
        case .opacity: return (L10n.penOpacity, String.localizedStringWithFormat(L10n.scrollOpacity), L10n.opacityLower, L10n.opacityHigher)
        case .mark, .number:
            let name: String
            switch self {
            case .mark(.diameter): name = L10n.diameter
            case .mark(.mosaic): name = L10n.mosaicSize
            case .mark(.blur): name = L10n.blurSize
            default: name = L10n.badgeIndex
            }
            let help = self == .number ? L10n.badgeIndexHint : (self == .mark(.diameter) ? L10n.badgeSizeHint : L10n.effectSizeHint)
            return (name, help, L10n.decreaseProperty(name), L10n.increaseProperty(name))
        }
    }

    @MainActor var icon: NSImage? {
        switch self {
        case .mark(.diameter): OptionSymbols.diameter
        case .mark(.blur): OptionSymbols.blur
        case .mark(.mosaic): OptionSymbols.effect(.mosaic)
        case .number: FloatingSymbol.image("number")
        case .brush: FloatingSymbol.image("arrow.left.and.right")
        default: nil
        }
    }
}

final class PixelControls: NSView, NSTextFieldDelegate {
    private typealias Layout = DesignTokens.Toolbar
    private let size = PixelSizeField()
    private let unit = NSTextField(labelWithString: "")
    private let smaller = StepArrow()
    private let larger = StepArrow()
    private let glyph = NSImageView()
    private weak var canvas: Canvas?
    private(set) var field: PixelField
    private var editingSize: Bool { size.currentEditor() != nil }
    private var hovering = false
    private var arrowFocused = false
    private var box = CGRect.zero
    private var lastText = ""
    var presets: (() -> NSMenu)?

    init(_ field: PixelField = .stroke) {
        self.field = field
        super.init(frame: CGRect(x: 0, y: 0, width: Layout.valueWidth, height: Layout.optionHeight))
        glyph.frame = CGRect(x: 0, y: 3, width: 20, height: 20)
        glyph.contentTintColor = .secondaryLabelColor
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        size.alignment = .center
        size.isBordered = false
        size.drawsBackground = false
        size.usesSingleLineMode = true
        size.delegate = self
        addSubview(size)
        unit.font = .systemFont(ofSize: 11)
        unit.textColor = .secondaryLabelColor
        unit.alignment = .center
        unit.setAccessibilityElement(false)
        addSubview(unit)
        for button in [smaller, larger] {
            button.isBordered = false
            button.title = ""
            button.tag = button === larger ? 1 : -1
            button.isContinuous = true
            button.target = self
            button.action = #selector(resize(_:))
            addSubview(button)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        updateLabels()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovering = true; showArrows() }
    override func mouseExited(with event: NSEvent) { hovering = false; showArrows() }
    override func viewDidHide() {
        super.viewDidHide()
        hovering = false
        showArrows()
    }
    fileprivate func showArrows(focused: Bool? = nil) {
        if let focused { arrowFocused = focused }
        let show = hovering || arrowFocused
        smaller.revealed = show
        larger.revealed = show
        unit.isHidden = show || field == .number
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.textBackgroundColor.withAlphaComponent(0.86).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.13).setStroke()
        path.stroke()
        if larger.revealed {
            NSColor.separatorColor.setFill()
            NSRect(x: larger.frame.minX, y: 3, width: 0.5, height: bounds.height - 6).fill()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === larger || hit === smaller { return hit }
        return box.contains(convert(point, from: superview)) ? size : self
    }
    override func menu(for event: NSEvent) -> NSMenu? { presets?() ?? super.menu(for: event) }

    private func updateLabels() {
        let labels = field.labels
        size.toolTip = labels.help
        size.setAccessibilityHelp(labels.help)
        size.setAccessibilityLabel(labels.name)
        glyph.image = field.icon
        glyph.isHidden = glyph.image == nil
        glyph.toolTip = labels.name
        smaller.toolTip = labels.decrease
        larger.toolTip = labels.increase
        smaller.setAccessibilityLabel(labels.decrease)
        larger.setAccessibilityLabel(labels.increase)
        unit.stringValue = field == .opacity ? String.localizedStringWithFormat(L10n.percentUnit) :
            (field == .number ? "" : L10n.pixelAbbreviation)
        lastText = ""
        showArrows()
    }

    // Measure the visible run together. The arrow column overlays the unit without reflow.
    private func positionText() {
        let text = size.stringValue
        guard text != lastText || box.isEmpty else { return }
        lastText = text
        let digits = (text as NSString).size(withAttributes: [.font: size.font!]).width
        let suffix = (unit.stringValue as NSString).size(withAttributes: [.font: unit.font!]).width
        let gap: CGFloat = suffix == 0 ? 0 : 3
        let minimum: CGFloat = field == .number ? 64 : Layout.valueWidth
        let width = max(minimum, ceil(digits) + Layout.stepWidth + 8)
        let left: CGFloat = glyph.isHidden ? 0 : 24
        box = CGRect(x: left, y: 0, width: width, height: Layout.optionHeight)
        if frame.width != box.maxX { setFrameSize(CGSize(width: box.maxX, height: box.height)) }
        let center = field == .number ? box.midX - Layout.stepWidth/2 : box.midX
        let inputCenter = center - (suffix + gap)/2
        let inputWidth = 2 * min(inputCenter - left, box.maxX - Layout.stepWidth - inputCenter)
        let y = ((box.height - size.fittingSize.height) / 2).rounded(.down)
        size.frame = CGRect(x: inputCenter - inputWidth/2, y: y, width: inputWidth, height: size.fittingSize.height)
        let baseline = size.frame.maxY - size.firstBaselineOffsetFromTop
        let unitY = baseline + unit.firstBaselineOffsetFromTop - size.frame.height
        unit.frame = CGRect(x: center + (digits + gap - suffix)/2 - 2, y: unitY,
                            width: suffix + 4, height: size.frame.height)
        for button in [smaller, larger] {
            let h = box.height / 2
            button.frame = CGRect(x: box.maxX - Layout.stepWidth, y: button === larger ? h : 0,
                                  width: Layout.stepWidth, height: h)
        }
        needsDisplay = true
    }

    private func current(_ canvas: Canvas) -> Int {
        switch field {
        case .opacity: Int((canvas.opacity * 100).rounded())
        case .font: canvas.textFont.size
        case .stroke, .brush: Int(canvas.pixelWidth.rounded())
        case .mark(let property): property.displayValue(for: canvas.stroke)
        case .number: Int(canvas.selectedMark?.text ?? "") ?? 1
        }
    }

    func sync(_ canvas: Canvas, as next: PixelField? = nil) {
        self.canvas = canvas
        if let next, field != next {
            size.abortEditing()
            field = next
            updateLabels()
        }
        let value = current(canvas)
        smaller.isEnabled = value > field.steps.range.lowerBound
        larger.isEnabled = value < field.steps.range.upperBound
        if !editingSize {
            if size.stringValue != String(value) { size.integerValue = value }
            positionText()
        }
        switch field {
        case .opacity: size.setAccessibilityValue(L10n.markOpacity(String(value)))
        case .number: size.setAccessibilityValue(String(value))
        default: size.setAccessibilityValue(L10n.pixels(String(value)))
        }
    }

    @objc private func resize(_ button: StepArrow) {
        finishSize()
        adjust(ticks: button.tag, fast: NSEvent.modifierFlags.contains(.shift), group: button.pressGroup ?? UUID())
    }

    func adjust(ticks: Int, fast: Bool, group: UUID) {
        guard let canvas, !editingSize else { return }
        let next = field.steps.adjusted(current(canvas), ticks: ticks, fast: fast && field != .number)
        apply(next, to: canvas, group: group)
    }

    private func setSize(_ value: Int?) {
        size.textColor = .labelColor
        guard let canvas else { return }
        guard let value, field.steps.range.contains(value), value != current(canvas) else {
            size.integerValue = current(canvas)
            positionText()
            return
        }
        apply(value, to: canvas, group: UUID())
    }

    private func apply(_ value: Int, to canvas: Canvas, group: UUID) {
        guard canvas.canAdjustStyle, value != current(canvas) else { return }
        switch field {
        case .font where canvas.isTextStyle: canvas.textFont.size = value
        case .opacity where canvas.styleTool == .pen: canvas.opacity = CGFloat(value)/100
        case .brush where canvas.sizeField == .brush, .stroke where canvas.sizeField == .stroke:
            canvas.pixelWidth = CGFloat(value)
        case .mark(let property) where canvas.styleTool.markSize == property:
            canvas.stroke = property.width(for: CGFloat(value))
        case .number:
            canvas.renumber(value, group: group)
            return
        default: return
        }
        canvas.restyle(restoreFocus: false, group: group)
        if !canvas.hasSelection || canvas.input != nil { sync(canvas) }
    }
    func finishSize(cancel: Bool = false) {
        guard let editor = size.currentEditor() else { return }
        let value = Int(editor.string.trimmingCharacters(in: .whitespacesAndNewlines))
        size.abortEditing()
        setSize(cancel ? nil : value)
        guard let canvas, let window = canvas.window else { return }
        window.makeKey()
        window.makeFirstResponder(canvas.input ?? (canvas.superview as? SelectionView) ?? canvas)
    }

    func controlTextDidChange(_ obj: Notification) {
        let value = Int(size.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        let valid = value.map(field.steps.range.contains) == true
        size.textColor = valid ? .labelColor : .systemOrange
        if valid && size.stringValue.count <= 3 { positionText() }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        setSize(Int(size.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): finishSize(cancel: true)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertBacktab(_:)): finishSize()
        default: return false
        }
        return true
    }
}
