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

@MainActor
protocol ToolbarStyleControls: NSView {
    var finishSize: (() -> Void)? { get set }
    func sync(_ canvas: Canvas)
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
    private lazy var colors = AnnotationPalette()
    var sampleScreenColor: (@escaping @MainActor @Sendable (NSColor?) -> Void) -> Void = { apply in
        NSColorSampler().show { color in MainActor.assumeIsolated { apply(color) } }
    }
    private var shapeButtons = [CaptureButton]()
    private let lineButton = CaptureButton(image: LineControls.icon, L10n.lineAndArrow)
    private let effectButton: CaptureButton
    private var effects = [CaptureButton]()
    private lazy var region = CaptureButton("rectangle.dashed", L10n.blockBrush)
    private lazy var shapeMenu = CaptureButton("rectangle", L10n.shapeTool)
    private var tipButtons = [CaptureButton]()
    private var paint = [CaptureButton]()
    private lazy var badges = BadgeControls()
    private lazy var pixels = PixelControls()
    private lazy var opacity = PixelControls(.opacity)
    private lazy var propertyField = PixelControls(.mark(.diameter))
    private lazy var numberField = PixelControls(.number)
    private lazy var parameters = [pixels, opacity, propertyField, numberField]
    private lazy var fontControls = FontControls()
    private lazy var lineControls = LineControls()
    private var activeStyles: (any ToolbarStyleControls)?
    private var paletteAxis: CGFloat = 0
    private var paletteWidth: CGFloat = 1
    private var optionsX: CGFloat { colors.frame.maxX + Layout.optionGap }
    private var availableWidth: CGFloat { bounds.width - 2 * Layout.paletteInset }
    private var wheel = ParameterWheel()
    private var wheelSelection = IndexSet()
    private var wheelTool: Tool?

    // A pin commits to the existing image. A capture creates a new pin or copies.
    private(set) var recordButton: CaptureButton?
    var record: (() -> Void)?
    @objc private func recordSelection() { record?() }

    init(defaultAction: CaptureAction? = nil, recording: Bool = false, preferRecording: Bool = false) {
        forPin = defaultAction == nil
        let effect: Tool = UserDefaults.standard.bool(forKey: "preferBlur") ? .blur : .mosaic
        effectButton = CaptureButton(image: OptionSymbols.effect(effect), L10n.effectTool)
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
        if recording && !forPin {
            let button = CaptureButton("record.circle", L10n.movieTool, primary: preferRecording)
            button.setFrameSize(CGSize(width: Self.buttonSize, height: Self.buttonSize))
            button.action = #selector(recordSelection)
            recordButton = button
            actions.append(button)
        }
        for action in commands {
            let (title, symbol) = action.presentation
            let b = CaptureButton(symbol, title, primary: !preferRecording && action == defaultAction)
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
        colors.choose = { [weak self] in self?.setColor($0) }
        colors.sample = { [weak self] in self?.sampleColor() }
        palette.addSubview(colors)
        for field in parameters { palette.addSubview(field) }
        propertyField.presets = { [weak self] in self?.propertyMenu() ?? NSMenu() }
        numberField.presets = { [weak self] in self?.propertyMenu(numbers: true) ?? NSMenu() }
        badges.change = { [weak self] style in
            guard let self, let canvas, canvas.styleTool == .number, canvas.canAdjustStyle else { return }
            finishSize()
            canvas.badge = style
            applyStyle(canvas)
        }
        palette.addSubview(badges)
    }

    private func options(_ items: [(NSImage?, String)], at x: CGFloat, action: Selector) -> [CaptureButton] {
        items.enumerated().map { index, item in
            let button = CaptureButton(image: item.0, item.1)
            button.placeOption(at: index, from: x)
            button.tag = index
            button.target = self
            button.action = action
            palette.addSubview(button)
            return button
        }
    }

    private func select(_ buttons: [CaptureButton], _ selected: Int?) {
        for button in buttons {
            button.isHidden = selected == nil
            button.highlightedTool = button.tag == selected
        }
    }

    private func syncShapeControls(_ canvas: Canvas) {
        let visible = canvas.styleTool == .shape
        if visible && shapeButtons.isEmpty {
            shapeButtons = options(ShapeStyle.Kind.allCases.map { (FloatingSymbol.image($0.icon), $0.title) },
                                   at: optionsX, action: #selector(changeShape(_:)))
            paint = options([(nil, L10n.shapeOutline), (nil, L10n.shapeFill)],
                            at: shapeButtons.last!.frame.maxX + 12, action: #selector(changePaint(_:)))
        }
        let compact = visible && colors.menuOnly
        if visible {
            for button in shapeButtons { button.placeOption(at: button.tag, from: optionsX) }
            if compact { shapeMenu.placeOption(x: optionsX) }
        }
        if compact && shapeMenu.superview == nil {
            shapeMenu.target = self
            shapeMenu.action = #selector(showShapeMenu)
            palette.addSubview(shapeMenu)
        }
        shapeMenu.isHidden = !compact
        if compact {
            shapeMenu.image = shapeButtons[canvas.shape.kind.rawValue].image
            shapeMenu.setAccessibilityValue(canvas.shape.kind.title)
        }
        select(shapeButtons, visible && !compact ? canvas.shape.kind.rawValue : nil)
        select(paint, visible ? (canvas.shape.filled ? 1 : 0) : nil)
        if visible {
            let x = (compact ? shapeMenu : shapeButtons.last!).frame.maxX + 12
            for button in paint {
                button.placeOption(at: button.tag, from: x)
                button.image = OptionSymbols.paint(canvas.shape.kind, filled: button.tag == 1)
            }
        }
    }

    private func showEffect(_ effect: Tool) {
        guard effectButton.tag != effect.rawValue else { return }
        effectButton.tag = effect.rawValue
        effectButton.image = OptionSymbols.effect(effect)
    }

    private func syncBrushControls(_ canvas: Canvas) {
        let kind = canvas.styleTool
        let shape = canvas.effectBrush.shape
        if kind.isEffect && effects.isEmpty {
            effects = options(Tool.effects.map { (OptionSymbols.effect($0), $0.title) },
                              at: 0, action: #selector(changeEffect(_:)))
            region.placeOption(x: effects.last!.frame.maxX + 12)
            region.target = self
            region.action = #selector(chooseRectangle)
            palette.addSubview(region)
        }
        select(effects, Tool.effects.firstIndex(of: kind))
        region.isHidden = !kind.isEffect
        region.highlightedTool = shape == .rectangle
        if kind.isEffect { showEffect(kind) }
        let visible = kind == .pen || kind.isEffect
        if visible && tipButtons.isEmpty {
            tipButtons = options(PenTip.allCases.map { (FloatingSymbol.image($0.icon), $0.title) },
                                 at: optionsX, action: #selector(chooseTip(_:)))
        }
        guard visible else { select(tipButtons, nil); return }
        let x = kind.isEffect ? region.frame.minX + Layout.optionPitch : optionsX
        let tip = kind.isEffect ? (shape == .round ? PenTip.round : .square) : canvas.penTip
        for button in tipButtons {
            button.placeOption(at: button.tag, from: x)
            button.isHidden = false
            button.highlightedTool = button.tag == tip.rawValue && (!kind.isEffect || shape != .rectangle)
        }
    }

    @objc private func chooseRectangle() {
        finishSize()
        canvas?.changeEffectBrush(.rectangle)
    }
    @objc private func chooseTip(_ sender: CaptureButton) {
        guard let canvas, canvas.canAdjustStyle, let tip = PenTip(rawValue: sender.tag) else { return }
        finishSize()
        if canvas.styleTool.isEffect {
            canvas.changeEffectBrush(tip == .round ? .round : .square)
        } else if canvas.styleTool == .pen {
            canvas.penTip = tip
            applyStyle(canvas)
        }
    }

    @objc private func changeEffect(_ sender: CaptureButton) {
        guard let canvas, Tool.effects.indices.contains(sender.tag) else { return }
        let effect = Tool.effects[sender.tag]
        finishSize()
        canvas.changeEffect(effect)
        guard canvas.styleTool == effect else { return }
        UserDefaults.standard.set(effect == .blur, forKey: "preferBlur")
    }

    private func layoutPalette() {
        let width = paletteWidth
        // Never squeeze a circular swatch or highlight into an ellipse.
        let visible = max(1, min(width, availableWidth))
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
        let selection = canvas?.selection ?? []
        let style = canvas?.styleTool
        if self.canvas !== canvas || wheelSelection != selection || wheelTool != style {
            wheel = ParameterWheel()
            wheelSelection = selection
            wheelTool = style
        }
        self.canvas = canvas
        deleteButton.isEnabled = canvas?.hasSelection == true
        frameButton.highlightedTool = (canvas?.model.state.frame ?? .none) != .none
        value.isHidden = style != .picker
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
        }
        let kind = style ?? .select
        palette.isHidden = [.select, .crop, .picker].contains(kind)
        if let canvas, !palette.isHidden { syncPalette(canvas, kind: kind) }
        return hadOptions != showsOptions
    }

    // Create expensive font and line controls on first use and reuse them across tool switches.
    private func syncStyles(_ canvas: Canvas, kind: Tool) {
        let controls: (any ToolbarStyleControls)? = switch kind {
        case .text: fontControls
        case .line, .arrow: lineControls
        default: nil
        }
        if activeStyles !== controls {
            activeStyles?.isHidden = true
            activeStyles = controls
            controls?.isHidden = false
        }
        guard let controls else { return }
        if controls.superview == nil {
            controls.finishSize = { [weak self] in self?.finishSize() }
            palette.addSubview(controls)
        }
        controls.setFrameOrigin(CGPoint(x: optionsX, y: 0))
        controls.sync(canvas)
    }

    private func syncPalette(_ canvas: Canvas, kind: Tool) {
        if palette.superview == nil { buildPalette() }
        // Reserve the widest style group across tools. Switching tools must not
        // resize shared controls or move the color picker in and out of a menu.
        colors.isHidden = kind.isEffect
        if !kind.isEffect {
            let reserve = LineControls.controlsWidth + Layout.gap + Layout.valueWidth
            let space = availableWidth - reserve - Layout.optionGap
            colors.sync(canvas.color, available: kind == .number ? 0 : space)
        }
        badges.isHidden = kind != .number
        if !badges.isHidden {
            badges.setFrameOrigin(CGPoint(x: optionsX, y: 0))
            badges.sync(canvas, compact: bounds.width < 450)
        }
        syncBrushControls(canvas)
        syncShapeControls(canvas)
        syncStyles(canvas, kind: kind)
        syncParameters(canvas, kind: kind)

        // Every row starts at x = 0. Hidden controls must not reserve trailing space.
        paletteWidth = palette.subviews.reduce(CGFloat(1)) { $1.isHidden ? $0 : max($0, $1.frame.maxX) }
        if palette.superview == nil { addSubview(palette) }
        palette.setAccessibilityLabel(kind.title)
        if bounds.width > 12 { layoutPalette() }
    }

    private func syncParameters(_ canvas: Canvas, kind: Tool) {
        var x = optionsX
        if let activeStyles { x = activeStyles.frame.maxX + Layout.gap }
        if kind == .shape, let last = paint.last { x = last.frame.maxX + 10 }
        if (kind == .pen || kind.isEffect), let last = tipButtons.last { x = last.frame.maxX + 10 }
        if kind == .number { x = badges.frame.maxX + 10 }

        func place(_ control: PixelControls, _ field: PixelField?) {
            control.isHidden = field == nil
            guard let field else { return }
            control.sync(canvas, as: field)
            control.setFrameOrigin(CGPoint(x: x, y: 0))
            x = control.frame.maxX + 10
        }
        place(pixels, canvas.sizeField)
        place(opacity, kind == .pen ? .opacity : nil)
        place(propertyField, kind.markSize.map(PixelField.mark))
        place(numberField, canvas.selectedMark?.tool == .number ? .number : nil)
    }

    func propertyMenu(numbers: Bool = false) -> NSMenu {
        let menu = NSMenu()
        guard let canvas, let property = canvas.styleTool.markSize else { return menu }
        let current = numbers ? Int(canvas.selectedMark?.text ?? "") ?? 1 : property.displayValue(for: canvas.stroke)
        let values = numbers ? Array(1...20) + [max(1, current-1), current+1] : property.presets
        for value in Set(values + [current]).sorted() {
            let title = numbers ? L10n.badgeNumber(String(value)) : property.title(value)
            let item = menu.addItem(withTitle: title, action: #selector(applyProperty(_:)), keyEquivalent: "")
            item.tag = value
            item.representedObject = numbers
            item.target = self
            item.state = value == current ? .on : .off
        }
        return menu
    }

    @objc private func applyProperty(_ item: NSMenuItem) {
        guard let canvas else { return }
        if item.representedObject as? Bool == true { canvas.renumber(item.tag); return }
        guard let property = canvas.styleTool.markSize else { return }
        canvas.stroke = property.width(for: CGFloat(item.tag))
        applyStyle(canvas)
    }

    func showHex(_ hex: String) { value.stringValue = hex }

    private func finishSize(cancel: Bool = false) {
        guard !palette.isHidden else { return }
        for field in parameters where !field.isHidden { field.finishSize(cancel: cancel) }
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
            item.image = style.preview
            item.state = (canvas?.model.state.frame ?? .none) == style ? .on : .off
        }
        menu.popUp(positioning: nil, at: .zero, in: frameButton)
    }
    @objc private func changeFrame(_ sender: NSMenuItem) {
        if let style = ImageFrame(rawValue: sender.tag) { frameStyle?(style) }
    }
    @objc private func showShapeMenu() {
        finishSize()
        let menu = NSMenu()
        for kind in ShapeStyle.Kind.allCases {
            let item = menu.addItem(withTitle: kind.title, action: #selector(chooseShape(_:)), keyEquivalent: "")
            item.target = self
            item.tag = kind.rawValue
            item.image = shapeButtons[item.tag].image
            item.state = kind == canvas?.shape.kind ? .on : .off
        }
        menu.popUp(positioning: nil, at: .zero, in: shapeMenu)
    }
    @objc private func chooseShape(_ item: NSMenuItem) { changeShape(shapeButtons[item.tag]) }
    @objc private func changeShape(_ button: CaptureButton) {
        guard let canvas, let kind = ShapeStyle.Kind(rawValue: button.tag) else { return }
        finishSize()
        canvas.changeShape(kind)
    }
    @objc private func changePaint(_ button: CaptureButton) {
        guard let canvas else { return }
        let filled = button.tag == 1
        finishSize()
        canvas.shape.filled = filled
        applyStyle(canvas)
    }
    private func sampleColor() {
        finishSize()
        sampleScreenColor { [weak self, weak canvas] color in
            guard let self, let canvas, canvas === self.canvas, let color else { return }
            self.setColor(color)
        }
    }
    private func setColor(_ color: NSColor) {
        guard let canvas else { return }
        finishSize()
        canvas.color = color
        applyStyle(canvas)
    }
    private func applyStyle(_ canvas: Canvas, restoreFocus: Bool = true, group: UUID = UUID()) {
        // Each click starts a new undo group. A wheel gesture reuses its group.
        canvas.restyle(restoreFocus: restoreFocus, group: group)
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

    private func target(at location: CGPoint) -> PixelField? {
        guard !palette.isHidden else { return nil }
        let p = palette.convert(location, from: nil)
        return parameters.first { !$0.isHidden && $0.frame.contains(p) }?.field
    }

    private func consumeWheel(_ event: NSEvent, over field: PixelField?, canvasPoint: CGPoint? = nil) -> WheelMotion? {
        switch wheel.consume(event, over: field, on: canvasPoint == nil ? .toolbar : .canvas) {
        case .browse(let motion): return motion
        case .ignore: break
        case .adjust(let target, let ticks, let group):
            let control = parameters.first { !$0.isHidden && $0.field == target }
            control?.adjust(ticks: ticks, fast: event.modifierFlags.contains(.shift), group: group)
            if let canvasPoint, let canvas, canvas.window?.isVisible == true { canvas.markCursor(at: canvasPoint)?.set() }
        }
        return nil
    }

    // Both editors route canvas scrolls here before normal pin zoom or scrolling.
    func handlePenWheel(_ event: NSEvent) -> Bool {
        guard let canvas, canvas.tool == .pen, let window = canvas.window,
              !event.modifierFlags.contains(.option) else { return false }
        let location = event.window == nil ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        let point = canvas.convert(location, from: nil)
        guard canvas.visibleRect.contains(point), canvas.model.state.crop.contains(point) else { return false }
        let opacity = !event.modifierFlags.intersection([.command, .control]).isEmpty
        return consumeWheel(event, over: opacity ? .opacity : .brush, canvasPoint: point) == nil || opacity
    }

    override func scrollWheel(with event: NSEvent) {
        let location = event.window == nil ? window?.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        let parameter = location.flatMap { target(at: $0) }
        guard let motion = consumeWheel(event, over: parameter) else { return }
        settle?.cancel()
        settle = nil
        let delta = motion.delta
        let x = viewport.bounds.minX
        if motion.precise {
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
        let widthChanged = bounds.width != rowWidth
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
        if widthChanged, let canvas, !palette.isHidden {
            syncPalette(canvas, kind: canvas.styleTool)
        }
        else { layoutPalette() }
        value.frame = CGRect(x: 0, y: paletteAxis - 9, width: rowWidth, height: 18)
        isHidden = false
        return target
    }
}
