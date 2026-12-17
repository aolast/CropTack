import AppKit

enum CaptureAction: Int, CaseIterable {
    case copy, save, pin, cancel
    // Keep each command's symbol and localized title together. Raw values
    // are only used for AppKit button tags, never to index parallel arrays.
    var presentation: (title: String, symbol: String) {
        switch self {
        case .copy: (L10n.copyResult, "doc.on.doc")
        case .save: (L10n.save, "square.and.arrow.down")
        case .pin: (L10n.pinResult, "pin.fill")
        case .cancel: (L10n.cancel, "xmark")
        }
    }
    var title: String { presentation.title }
}

final class CaptureButton: NSButton {
    let primary: Bool
    var highlightedTool = false { didSet { if oldValue != highlightedTool { updateFill() } } }
    private var hovering = false
    var highlightFrame: CGRect {
        let side = min(DesignTokens.Toolbar.disk, bounds.width, bounds.height)
        return CGRect(x: bounds.midX - side/2, y: bounds.midY - side/2, width: side, height: side)
    }
    @objc private func updateFill() {
        contentTintColor = primary ? AppColor.accent.foreground : .labelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Keep the larger, rectangular hit target independent of the visible disk.
        let disk = NSBezierPath(ovalIn: highlightFrame)
        if primary || highlightedTool {
            let accent = AppColor.accent.color
            (primary ? accent : accent.withAlphaComponent(DesignTokens.Color.selected)).setFill()
            disk.fill()
        }
        if isEnabled && (hovering || isHighlighted) {
            let alpha = isHighlighted ? DesignTokens.Color.pressed : DesignTokens.Color.hover
            (contentTintColor ?? .labelColor).withAlphaComponent(alpha).setFill()
            disk.fill()
        }
        super.draw(dirtyRect)
    }

    convenience init(_ symbol: String, _ label: String, primary: Bool = false,
                     pointSize: CGFloat = DesignTokens.Symbol.standard) {
        self.init(image: FloatingSymbol.image(symbol, size: pointSize), label, primary: primary)
    }

    init(image: NSImage?, _ label: String, primary: Bool = false) {
        self.primary = primary
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        isBordered = false
        wantsLayer = true
        clipsToBounds = true
        self.image = image
        title = ""
        // AppKit resets the image position when the title changes.
        imagePosition = .imageOnly
        contentTintColor = .labelColor
        toolTip = label
        setAccessibilityLabel(label)
        AppColor.accent.observe(self, #selector(updateFill))
        updateFill()
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true; updateFill() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateFill() }
}

final class CaptureTools: FloatingSurface {
    var choose: ((CaptureAction) -> Void)?
    var drawTool: ((Tool) -> Void)?
    var frameStyle: ((ImageFrame) -> Void)?
    var finish: (() -> Void)?
    var zoom: ((CGFloat) -> Void)?
    private weak var canvas: Canvas?
    private let frameButton = CaptureButton("macwindow", L10n.frameMenu)
    private let deleteButton = CaptureButton("trash", L10n.deleteMark)
    private let custom = NSColorWell()
    private let value = NSTextField(labelWithString: "")
    private let forPin: Bool
    private typealias Layout = DesignTokens.Toolbar
    private static let buttonSize = Layout.target
    private static let rowInset = Layout.inset
    private static let optionsHeight = Layout.optionRow
    private static let rowHeight = Layout.height
    static let pinClearance = rowHeight + optionsHeight + 19

    // One clipped row. Scrolling only changes the viewport origin, never the
    // palette, output buttons, canvas, or the pin's own scroll position.
    private let viewport = NSView()
    private let previous = CaptureButton("chevron.left", L10n.previousTools, pointSize: DesignTokens.Symbol.chevron)
    private let next = CaptureButton("chevron.right", L10n.nextTools, pointSize: DesignTokens.Symbol.chevron)
    private let buttonGap = Layout.gap
    private let pitch = Layout.pitch
    private var contentWidth: CGFloat = 0
    private var selectedTool: Tool?
    private var pendingReveal: CaptureButton?
    private var settle: Task<Void, Never>?

    private var drawing = [CaptureButton]()
    private var fixedGroups = [(separator: NSBox, buttons: [CaptureButton])]()
    private let undo = CaptureButton("arrow.uturn.backward", L10n.undo)
    private let redo = CaptureButton("arrow.uturn.forward", L10n.redo)
    private let palette = NSView()
    private var swatches = [NSButton]()
    private lazy var sampleButton = CaptureButton("eyedropper", L10n.sampleColor)
    var sampleScreenColor: (@escaping @MainActor @Sendable (NSColor?) -> Void) -> Void = { apply in
        NSColorSampler().show { color in MainActor.assumeIsolated { apply(color) } }
    }
    private var shapeButtons = [CaptureButton]()
    private let lineButton = CaptureButton(image: LineControls.icon, L10n.lineAndArrow)
    private let effectButton: CaptureButton
    private var effectPicker: NSSegmentedControl?
    private var brushPicker: NSSegmentedControl?
    private var tipButtons = [CaptureButton]()
    private lazy var paint = NSSegmentedControl(labels: [L10n.shapeOutline, L10n.shapeFill],
                                                trackingMode: .selectOne, target: self, action: #selector(changePaint))
    private lazy var pixels = PixelControls()
    private lazy var opacity = PixelControls(opacity: true)
    private var fontControls: FontControls?
    private var lineControls: LineControls?
    private var propertyButton: NSButton?
    private var numberButton: NSButton?
    private var paletteAxis: CGFloat = 0
    private var paletteWidth: CGFloat = 1
    private var optionsX: CGFloat { sampleButton.frame.maxX + 8 }
    private var wheel = ParameterWheel()
    private var penWheel = ParameterWheel()
    private let colors: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .white, .black,
    ]

    // A pin commits to the existing image. A capture creates a new pin or copies.
    init(defaultAction: CaptureAction? = nil) {
        forPin = defaultAction == nil
        let effect: Tool = UserDefaults.standard.bool(forKey: "preferBlur") ? .blur : .mosaic
        effectButton = CaptureButton(effect.icon, L10n.effectTool)
        super.init(radius: Self.rowHeight / 2, withinWindow: defaultAction != nil)
        viewport.wantsLayer = true
        viewport.clipsToBounds = true
        addSubview(viewport)
        for b in [previous, next] {
            b.setFrameSize(CGSize(width: Self.buttonSize, height: Self.buttonSize))
            b.target = self
            b.action = #selector(page(_:))
            addSubview(b)
        }
        let line = Tool.preferredLine
        for tool in Tool.allCases {
            if (tool.isEffect && tool != effect) || (tool.isLine && tool != line) { continue }
            let b: CaptureButton
            if tool.isLine { b = lineButton }
            else if tool.isEffect { b = effectButton }
            else { b = CaptureButton(tool.icon, tool.title) }
            let help: String? = switch tool {
            case .select: L10n.selectHelp
            case .pen: L10n.penHelp
            case .number: L10n.numberHint
            case .crop: L10n.cropHelp
            case .shape: L10n.shapeHelpTip
            case .mosaic, .blur: L10n.effectHelp
            default: nil
            }
            if let help {
                b.toolTip = help
                b.setAccessibilityHelp(help)
            }
            b.tag = tool.rawValue
            b.action = #selector(toolPressed(_:))
            drawing.append(b)
        }
        for b in [undo, redo] {
            b.setFrameSize(CGSize(width: Self.buttonSize, height: Self.buttonSize))
            b.action = #selector(historyPressed(_:))
            b.isEnabled = false
        }
        var edits = [deleteButton, frameButton]
        deleteButton.action = #selector(removeMark)
        frameButton.action = #selector(frameMenu)
        if defaultAction == nil {
            for (icon, label, tag) in [("minus.magnifyingglass", L10n.smaller, -1),
                                       ("plus.magnifyingglass", L10n.larger, 1),
                                       ("arrow.down.right.and.arrow.up.left", L10n.fit, 0)] {
                let b = CaptureButton(icon, label)
                b.tag = tag
                b.action = #selector(zoomPressed(_:))
                edits.append(b)
            }
        }
        for b in drawing + edits {
            b.target = self
            b.frame = CGRect(x: contentWidth + buttonGap / 2, y: 0, width: Self.buttonSize, height: Self.buttonSize)
            viewport.addSubview(b)
            contentWidth += pitch
        }
        let commands: [CaptureAction] = forPin ? [.cancel, .save, .copy] : [.cancel, .save, .copy, .pin]
        var actions = [CaptureButton]()
        for action in commands {
            let (title, symbol) = action.presentation
            let b = CaptureButton(symbol, title, primary: action == defaultAction)
            let width = action == .copy || action == .pin ? Layout.wideTarget : Self.buttonSize
            b.setFrameSize(CGSize(width: width, height: Self.buttonSize))
            b.tag = action.rawValue
            b.action = #selector(press(_:))
            actions.append(b)
        }
        if defaultAction == nil {
            let b = CaptureButton("checkmark", L10n.done, primary: true)
            b.setFrameSize(CGSize(width: Layout.wideTarget, height: Self.buttonSize))
            b.action = #selector(done)
            actions.append(b)
        }
        for group in [[undo, redo], actions] {
            let line = NSBox()
            line.boxType = .separator
            fixedGroups.append((line, group))
            addSubview(line)
            for button in group {
                button.target = self
                addSubview(button)
            }
        }
        palette.isHidden = true
        value.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        value.alignment = .center
        value.isHidden = true
        addSubview(value)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func buildPalette() {
        custom.colorWellStyle = .minimal
        custom.frame = CGRect(x: 189, y: 2, width: 22, height: 22)
        custom.toolTip = L10n.color
        custom.setAccessibilityLabel(L10n.color)
        custom.target = self
        custom.action = #selector(customColor)
        palette.addSubview(custom)
        sampleButton.frame = CGRect(x: custom.frame.maxX + 3, y: 0, width: Layout.optionHeight, height: Layout.optionHeight)
        sampleButton.target = self
        sampleButton.action = #selector(sampleColor)
        palette.addSubview(sampleButton)
        palette.addSubview(pixels)
        palette.addSubview(opacity)
        for (i, color) in colors.enumerated() {
            let b = NSButton()
            b.title = ""
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = Layout.swatch / 2
            b.layer?.borderWidth = 1
            b.target = self
            b.action = #selector(stylePressed(_:))
            b.tag = i
            b.frame = CGRect(x: CGFloat(i) * Layout.swatchPitch, y: (Layout.optionHeight - Layout.swatch) / 2,
                             width: Layout.swatch, height: Layout.swatch)
            b.layer?.backgroundColor = color.cgColor
            b.toolTip = color.accessibilityName
            swatches.append(b)
            b.setAccessibilityLabel(b.toolTip)
            palette.addSubview(b)
        }
    }
    private func buildShapeControls() {
        for kind in ShapeStyle.Kind.allCases {
            let button = CaptureButton(kind.icon, kind.title)
            button.frame = CGRect(x: optionsX + Layout.shapePitch * CGFloat(kind.rawValue), y: 0, width: 28, height: Layout.optionHeight)
            button.tag = kind.rawValue
            button.target = self
            button.action = #selector(changeShape(_:))
            shapeButtons.append(button)
            palette.addSubview(button)
        }
        paint.controlSize = .small
        paint.frame = CGRect(x: optionsX + Layout.shapePitch * CGFloat(shapeButtons.count) + 4, y: 1, width: 104, height: 24)
        paint.setAccessibilityLabel(L10n.shapeTool)
        palette.addSubview(paint)
    }

    private func showEffect(_ effect: Tool) {
        guard effectButton.tag != effect.rawValue else { return }
        effectButton.tag = effect.rawValue
        effectButton.image = FloatingSymbol.image(effect.icon)
    }

    private func syncEffectPicker(_ kind: Tool, shape: EffectBrush.Shape) {
        guard let index = Tool.effects.firstIndex(of: kind) else {
            effectPicker?.isHidden = true
            brushPicker?.isHidden = true
            return
        }
        if effectPicker == nil {
            let picker = NSSegmentedControl(labels: Tool.effects.map(\.title), trackingMode: .selectOne,
                                            target: self, action: #selector(changeEffect(_:)))
            picker.controlSize = .small
            picker.frame = CGRect(x: 0, y: 1, width: 130, height: 24)
            picker.setAccessibilityLabel(L10n.effectTool)
            palette.addSubview(picker)
            effectPicker = picker
            let brush = NSSegmentedControl(labels: EffectBrush.Shape.allCases.map(\.title), trackingMode: .selectOne,
                                           target: self, action: #selector(changeBrush(_:)))
            brush.controlSize = .small
            brush.frame = CGRect(x: picker.frame.maxX + 8, y: 1, width: 154, height: 24)
            brush.setAccessibilityLabel(L10n.effectBrush)
            palette.addSubview(brush)
            brushPicker = brush
        }
        effectPicker?.isHidden = false
        effectPicker?.selectedSegment = index
        brushPicker?.isHidden = false
        brushPicker?.selectedSegment = shape.rawValue
    }

    @objc private func changeBrush(_ picker: NSSegmentedControl) {
        guard let shape = EffectBrush.Shape(rawValue: picker.selectedSegment) else { return }
        finishSize()
        canvas?.changeEffectBrush(shape)
    }

    private func syncPenControls(_ canvas: Canvas) {
        let kind = canvas.styleTool
        if kind == .pen && tipButtons.isEmpty {
            for (i, tip) in PenTip.allCases.enumerated() {
                let button = CaptureButton(tip.icon, tip.title)
                button.frame = CGRect(x: optionsX + CGFloat(i) * Layout.shapePitch, y: 0,
                                      width: Layout.optionHeight, height: Layout.optionHeight)
                button.tag = tip.rawValue
                button.target = self
                button.action = #selector(choosePenTip(_:))
                palette.addSubview(button)
                tipButtons.append(button)
            }
        }
        for button in tipButtons {
            button.isHidden = kind != .pen
            button.highlightedTool = canvas.penTip.rawValue == button.tag
            button.setAccessibilityValue(button.highlightedTool)
        }
    }

    @objc private func choosePenTip(_ sender: CaptureButton) {
        guard let canvas, canvas.styleTool == .pen, canvas.canAdjustStyle else { return }
        finishSize()
        guard let tip = PenTip(rawValue: sender.tag) else { return }
        canvas.penTip = tip
        applyStyle(canvas)
    }

    @objc private func changeEffect(_ picker: NSSegmentedControl) {
        guard let canvas, Tool.effects.indices.contains(picker.selectedSegment) else { return }
        let effect = Tool.effects[picker.selectedSegment]
        finishSize()
        canvas.changeEffect(effect)
        guard canvas.styleTool == effect else { syncEffectPicker(canvas.styleTool, shape: canvas.effectBrush.shape); return }
        showEffect(effect)
        UserDefaults.standard.set(effect == .blur, forKey: "preferBlur")
    }

    private func layoutPalette() {
        let width = paletteWidth
        // Never squeeze a circular swatch or highlight into an ellipse.
        let visible = min(width, bounds.width - 18)
        let height = Layout.optionHeight * visible / width
        let target = CGRect(x: (bounds.width - visible) / 2, y: paletteAxis - height / 2,
                            width: visible, height: height)
        if palette.frame != target { palette.frame = target }
        let size = CGSize(width: width, height: Layout.optionHeight)
        if palette.bounds.size != size { palette.bounds.size = size }
    }

    private var showsOptions: Bool { !palette.isHidden || !value.isHidden }

    @discardableResult
    func sync(_ canvas: Canvas?) -> Bool {
        let hadOptions = showsOptions
        self.canvas = canvas
        deleteButton.isEnabled = canvas?.hasSelection == true
        frameButton.highlightedTool = (canvas?.model.state.frame ?? .none) != .none
        value.isHidden = canvas?.styleTool != .picker
        if !value.isHidden && value.stringValue.isEmpty { value.stringValue = L10n.picker }
        undo.isEnabled = canvas?.placingPoints == true || canvas?.model.canUndo == true
        redo.isEnabled = canvas?.canRedo == true
        if selectedTool != canvas?.tool {
            selectedTool = canvas?.tool
            if let selectedTool, selectedTool.isEffect { showEffect(selectedTool) }
            if let selectedTool, selectedTool.isLine { lineButton.tag = selectedTool.rawValue }
            pendingReveal = drawing.first { $0.tag == selectedTool?.rawValue }
            revealSelection()
        }
        for b in drawing {
            b.highlightedTool = canvas?.tool.rawValue == b.tag
            b.setAccessibilityValue(b.highlightedTool)
        }
        let kind = canvas?.styleTool ?? .select
        palette.isHidden = [.select, .crop, .picker].contains(kind)
        if let canvas, !palette.isHidden {
            if palette.superview == nil { buildPalette() }
            let effect = kind.isEffect
            syncEffectPicker(kind, shape: canvas.effectBrush.shape)
            syncPenControls(canvas)
            let hasProperty = effect || kind == .number
            if kind == .text {
                if fontControls == nil {
                    let controls = FontControls()
                    controls.setFrameOrigin(CGPoint(x: optionsX, y: 0))
                    controls.finishSize = { [weak self] in self?.finishSize() }
                    palette.addSubview(controls)
                    fontControls = controls
                }
                fontControls?.sync(canvas)
            }
            fontControls?.isHidden = kind != .text
            propertyButton?.isHidden = !hasProperty
            numberButton?.isHidden = kind != .number || !canvas.hasSelection
            custom.isHidden = effect
            sampleButton.isHidden = effect
            for b in swatches { b.isHidden = effect }
            var pixelX = optionsX
            if kind == .shape {
                if shapeButtons.isEmpty { buildShapeControls() }
                for button in shapeButtons {
                    button.isHidden = false
                    button.highlightedTool = button.tag == canvas.shape.kind.rawValue
                    button.setAccessibilityValue(button.highlightedTool)
                }
                paint.isHidden = false
                paint.selectedSegment = canvas.shape.filled ? 1 : 0
                pixelX = paint.frame.maxX + 8
            } else if !shapeButtons.isEmpty && !paint.isHidden {
                for button in shapeButtons { button.isHidden = true }
                paint.isHidden = true
            }
            if kind.isLine {
                if lineControls == nil {
                    let controls = LineControls()
                    controls.setFrameOrigin(CGPoint(x: optionsX, y: 0))
                    controls.finishSize = { [weak self] in self?.finishSize() }
                    palette.addSubview(controls)
                    lineControls = controls
                }
                if let lineControls {
                    lineControls.sync(canvas)
                    pixelX = lineControls.frame.maxX + 4
                }
            }
            lineControls?.isHidden = !kind.isLine
            if kind == .text, let fontControls { pixelX = fontControls.frame.maxX + 4 }
            if kind == .pen, let last = tipButtons.last { pixelX = last.frame.maxX + 6 }
            if effect, let brushPicker { pixelX = brushPicker.frame.maxX + 8 }
            pixels.isHidden = !canvas.hasStroke && kind != .text
            if !pixels.isHidden {
                pixels.setFrameOrigin(CGPoint(x: pixelX, y: 0))
                pixels.sync(canvas)
                pixelX = pixels.frame.maxX + 6
            }
            opacity.isHidden = kind != .pen
            if !opacity.isHidden {
                opacity.setFrameOrigin(CGPoint(x: pixelX + 4, y: 0))
                opacity.sync(canvas)
            }
            if hasProperty {
                let label = propertyTitle(kind, value: propertyValue(canvas))
                propertyButton = optionButton(propertyButton, x: pixelX, width: effect ? 142 : 124,
                                              title: label, action: #selector(showProperty))
                if kind == .number, let mark = canvas.selectedMark, let propertyButton {
                    numberButton = optionButton(numberButton, x: propertyButton.frame.maxX + 6, width: 104,
                                                title: L10n.badgeNumber(mark.text), action: #selector(showNumbers))
                }
            }
            // Every row starts at x = 0. Hidden controls must not reserve trailing space.
            paletteWidth = palette.subviews.reduce(CGFloat(1)) { $1.isHidden ? $0 : max($0, $1.frame.maxX) }
            if palette.superview == nil { addSubview(palette) }
            palette.setAccessibilityLabel(kind.title)
            if bounds.width > 12 { layoutPalette() }
            if custom.color != canvas.color { custom.color = canvas.color }
            for (i, b) in swatches.enumerated() { ring(b, colors[i] == canvas.color) }
        }
        return hadOptions != showsOptions
    }
    private func optionButton(_ existing: NSButton?, x: CGFloat, width: CGFloat, title: String, action: Selector) -> NSButton {
        let button = existing ?? NSButton()
        if existing == nil {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
            button.imagePosition = .imageTrailing
            button.symbolConfiguration = .init(pointSize: 9, weight: .medium)
            button.target = self
            button.action = action
            button.toolTip = action == #selector(showNumbers) ? L10n.scrollNumber : L10n.scrollParameter
            button.setAccessibilityHelp(button.toolTip)
            palette.addSubview(button)
        }
        button.frame = CGRect(x: x, y: 0, width: width, height: Layout.optionHeight)
        button.title = title
        button.setAccessibilityLabel(title)
        button.isHidden = false
        return button
    }

    private func propertyValue(_ canvas: Canvas) -> Int {
        switch canvas.styleTool {
        case .number: Int((canvas.stroke * 10).rounded())
        default: Int((canvas.stroke * 4).rounded())
        }
    }

    private func propertyTitle(_ tool: Tool, value: Int) -> String {
        switch tool {
        case .number: L10n.badgeSize(String(value))
        case .blur: L10n.blurRadius(String(value))
        default: L10n.blockSize(String(value))
        }
    }

    func propertyMenu(numbers: Bool = false) -> NSMenu {
        let menu = NSMenu()
        guard let canvas, canvas.styleTool.isEffect || canvas.styleTool == .number else { return menu }
        let kind = canvas.styleTool
        let current = numbers ? Int(canvas.selectedMark?.text ?? "") ?? 1 : propertyValue(canvas)
        var values: [Int]
        if numbers { values = Array(1...20) + [max(1,current-1), current+1] }
        else { values = [2, 3, 5, 8, 12].map { $0 * (kind == .number ? 10 : 4) } }
        for value in Set(values + [current]).sorted() {
            let title = numbers ? L10n.badgeNumber(String(value)) : propertyTitle(kind, value: value)
            let item = menu.addItem(withTitle: title, action: #selector(applyProperty(_:)), keyEquivalent: "")
            item.tag = value
            item.representedObject = numbers
            item.target = self
            item.state = value == current ? .on : .off
        }
        return menu
    }

    @objc private func showNumbers() { propertyMenu(numbers: true).popUp(positioning: nil, at: .zero, in: numberButton) }
    @objc private func showProperty() { propertyMenu().popUp(positioning: nil, at: .zero, in: propertyButton) }
    @objc private func applyProperty(_ item: NSMenuItem) {
        guard let canvas else { return }
        if item.representedObject as? Bool == true { canvas.renumber(item.tag); return }
        applyValue(item.tag, to: canvas)
        canvas.restyle(group: UUID())
        sync(canvas)
    }

    private func applyValue(_ value: Int, to canvas: Canvas) {
        switch canvas.styleTool {
        case .number: canvas.stroke = CGFloat(value)/10
        case .mosaic, .blur: canvas.stroke = CGFloat(value)/4
        default: break
        }
    }

    private func ring(_ b: NSButton, _ selected: Bool) {
        b.layer?.borderColor = NSColor.labelColor.withAlphaComponent(selected ? 1 : 0.22).cgColor
        b.layer?.borderWidth = selected ? 2 : 1
        b.setAccessibilityValue(selected)
    }

    func showHex(_ hex: String) { value.stringValue = hex }

    private func finishSize(cancel: Bool = false) {
        guard !palette.isHidden else { return }
        pixels.finishSize(cancel: cancel)
        opacity.finishSize(cancel: cancel)
    }

    @objc private func done() { finishSize(); finish?() }
    @objc private func removeMark() { finishSize(cancel: true); canvas?.removeMark() }
    @objc private func zoomPressed(_ button: NSButton) {
        finishSize()
        zoom?(button.tag == 0 ? 0 : (button.tag > 0 ? 1.25 : 0.8))
    }
    @objc private func frameMenu() {
        finishSize()
        let menu = NSMenu()
        for style in ImageFrame.allCases {
            let item = menu.addItem(withTitle: style.title, action: #selector(changeFrame(_:)), keyEquivalent: "")
            item.target = self
            item.tag = style.rawValue
            item.image = NSImage(systemSymbolName: style.icon, accessibilityDescription: style.title)
            item.state = (canvas?.model.state.frame ?? .none) == style ? .on : .off
        }
        menu.popUp(positioning: nil, at: .zero, in: frameButton)
    }
    @objc private func changeFrame(_ sender: NSMenuItem) {
        if let style = ImageFrame(rawValue: sender.tag) { frameStyle?(style) }
    }
    @objc private func changeShape(_ button: CaptureButton) {
        guard let canvas, let kind = ShapeStyle.Kind(rawValue: button.tag) else { return }
        finishSize()
        canvas.changeShape(kind)
    }
    @objc private func changePaint() {
        guard let canvas else { return }
        let filled = paint.selectedSegment == 1
        finishSize()
        canvas.shape.filled = filled
        applyStyle(canvas)
    }
    @objc private func sampleColor() {
        finishSize()
        sampleScreenColor { [weak self, weak canvas] color in
            guard let self, let canvas, canvas === self.canvas, let color else { return }
            self.setColor(color)
        }
    }
    @objc private func customColor() { setColor(custom.color) }
    @objc private func stylePressed(_ button: NSButton) { setColor(colors[button.tag]) }
    private func setColor(_ color: NSColor) {
        guard let canvas else { return }
        finishSize()
        canvas.color = color
        applyStyle(canvas)
    }
    private func applyStyle(_ canvas: Canvas) {
        // A click is one undo step. Restore its selection and controls on undo.
        canvas.restyle(group: UUID())
        if !canvas.hasSelection || canvas.input != nil { sync(canvas) }
    }
    @objc private func toolPressed(_ button: NSButton) {
        finishSize()
        if let tool = Tool(rawValue: button.tag) { drawTool?(tool) }
    }
    @objc private func historyPressed(_ button: NSButton) {
        finishSize()
        canvas?.history(redo: button === redo)
    }
    @objc private func press(_ button: NSButton) {
        if let action = CaptureAction(rawValue: button.tag) {
            finishSize(cancel: action == .cancel)
            choose?(action)
        }
    }

    private func scrollTools(to proposed: CGFloat) {
        let limit = max(0, contentWidth - viewport.bounds.width)
        let x = min(limit, max(0, proposed))
        if x != viewport.bounds.minX { viewport.setBoundsOrigin(CGPoint(x: x, y: 0)) }
        if previous.isEnabled != (x > 0) { previous.isEnabled = x > 0 }
        if next.isEnabled != (x < limit) { next.isEnabled = x < limit }
    }

    private func alignTools() {
        scrollTools(to: (viewport.bounds.minX / pitch).rounded() * pitch)
    }

    private func revealSelection() {
        guard let b = pendingReveal, viewport.bounds.width > 0 else { return }
        pendingReveal = nil
        if b.frame.minX < viewport.bounds.minX { scrollTools(to: b.frame.minX - buttonGap / 2) }
        else if b.frame.maxX > viewport.bounds.maxX { scrollTools(to: b.frame.maxX + buttonGap / 2 - viewport.bounds.width) }
    }

    @objc private func page(_ sender: CaptureButton) {
        let bounds = viewport.bounds
        let start = (bounds.minX / pitch).rounded() * pitch
        scrollTools(to: start + (sender === next ? bounds.width : -bounds.width))
    }

    private func target(at location: CGPoint) -> ParameterWheel.Target? {
        guard !palette.isHidden, let canvas else { return nil }
        let p = palette.convert(location, from: nil)
        guard palette.bounds.contains(p) else { return nil }
        if !pixels.isHidden, pixels.frame.contains(p) { return canvas.isTextStyle ? .font : .stroke }
        if !opacity.isHidden, opacity.frame.contains(p) { return .opacity }
        if let numberButton, !numberButton.isHidden, numberButton.frame.contains(p) { return .number }
        guard let propertyButton, !propertyButton.isHidden, propertyButton.frame.contains(p) else { return nil }
        switch canvas.styleTool {
        case .number: return .diameter
        case .mosaic: return .mosaic
        case .blur: return .blur
        default: return nil
        }
    }

    private func adjust(_ parameter: ParameterWheel.Target, ticks: Int, fast: Bool, group: UUID) {
        guard let canvas, canvas.canAdjustStyle else { return }
        let steps = ticks * (fast ? 5 : 1)
        func next(_ current: Int, _ limits: ClosedRange<Int>, step: Int = 1) -> Int {
            let proposed = current + steps * step
            // Resized badges can already exceed the preset range. Avoid snapping them down.
            return min(max(current, limits.upperBound), max(min(current, limits.lowerBound), proposed))
        }
        switch parameter {
        case .font, .stroke:
            pixels.adjust(by: steps, group: group)
            return
        case .opacity:
            opacity.adjust(by: steps, group: group)
            return
        case .number:
            guard let mark = canvas.selectedMark, let value = Int(mark.text) else { return }
            canvas.renumber(max(1, value + ticks), group: group)
            return
        case .diameter, .mosaic, .blur:
            let current = propertyValue(canvas)
            let value = next(current, parameter == .diameter ? 10...256 : 2...80, step: 2)
            guard value != current else { return }
            applyValue(value, to: canvas)
        }
        canvas.restyle(restoreFocus: false, group: group)
        if !canvas.hasSelection || canvas.input != nil { sync(canvas) }
    }

    // Both editors route canvas scrolls here before normal pin zoom or scrolling.
    func handlePenWheel(_ event: NSEvent) -> Bool {
        guard let canvas, canvas.tool == .pen, let window = canvas.window,
              !event.modifierFlags.contains(.option) else { return false }
        let location = event.window == nil ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        let point = canvas.convert(location, from: nil)
        guard canvas.visibleRect.contains(point), canvas.model.state.crop.contains(point) else { return false }
        let opacity = !event.modifierFlags.intersection([.command, .control]).isEmpty
        switch penWheel.consume(event, over: opacity ? .opacity : .stroke) {
        case .browse: return opacity
        case .ignore: break
        case .adjust(let target, let ticks, let group):
            adjust(target, ticks: ticks, fast: event.modifierFlags.contains(.shift), group: group)
            if window.isVisible { canvas.markCursor(at: point)?.set() }
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        let location = event.window == nil ? window?.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        let parameter = location.flatMap { target(at: $0) }
        switch wheel.consume(event, over: parameter) {
        case .ignore: return
        case .adjust(let target, let ticks, let group):
            adjust(target, ticks: ticks, fast: event.modifierFlags.contains(.shift), group: group)
            return
        case .browse: break
        }
        settle?.cancel()
        settle = nil
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        let x = viewport.bounds.minX
        if event.hasPreciseScrollingDeltas {
            scrollTools(to: x - delta)
            if event.momentumPhase == .ended || event.phase == .cancelled {
                alignTools()
            } else if event.phase == .ended {
                // Finger lift can precede momentum. Avoid a jump between the two.
                settle = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    self?.alignTools()
                }
            }
        } else if delta != 0 {
            scrollTools(to: ((x / pitch).rounded() - (delta > 0 ? 1 : -1)) * pitch)
        }
    }

    @discardableResult
    func place(near r: CGRect, within area: CGRect) -> CGRect {
        // Give arrows, tools, history and output actions one common grid.
        // Separators occupy the gap halfway between two centers.
        let fixedCount = fixedGroups.reduce(2) { $0 + $1.buttons.count }
        let inset = (Self.rowHeight - pitch) / 2
        let capacity = Int(floor((area.width - 10 - 2 * inset) / pitch))
        let slots = CGFloat(max(1, min(9, capacity - fixedCount)))
        let rowWidth = 2 * inset + (CGFloat(fixedCount) + slots) * pitch
        let extra: CGFloat = showsOptions ? Self.optionsHeight : 0
        let height = Self.rowHeight + extra
        let below = r.minY - area.minY >= height + 10 || (area.maxY - r.maxY < height + 10 && r.minY - area.minY >= area.maxY - r.maxY)
        let preferredX = (r.midX - rowWidth / 2).rounded()
        let x = max(area.minX + 5, min(preferredX, area.maxX - rowWidth - 5))
        let y = below ? r.minY - height - Layout.selectionGap : r.maxY + Layout.selectionGap
        let target = CGRect(x: x, y: max(area.minY + 5, min(y, area.maxY - height - 5)), width: rowWidth, height: height)
        frame = forPin ? CGRect(origin: .zero, size: target.size) : target
        let base = Self.rowInset + (below ? extra : 0)
        var left = inset
        func placeButton(_ button: NSButton) {
            button.setFrameOrigin(CGPoint(x: left + (pitch - button.frame.width) / 2, y: base))
            left += pitch
        }
        placeButton(previous)
        viewport.frame = CGRect(x: left, y: base, width: slots * pitch, height: Self.buttonSize)
        scrollTools(to: viewport.bounds.minX)
        revealSelection()
        left += viewport.frame.width
        placeButton(next)
        for (line, group) in fixedGroups {
            line.frame = CGRect(x: left - 1, y: base + 7, width: 2, height: 16)
            for b in group { placeButton(b) }
        }
        let optionCenter = Self.rowInset + Layout.optionHeight / 2
        paletteAxis = below ? optionCenter : height - optionCenter
        layoutPalette()
        value.frame = CGRect(x: 0, y: paletteAxis - 9, width: rowWidth, height: 18)
        isHidden = false
        return target
    }
}
