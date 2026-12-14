import AppKit

enum CaptureAction: Int, CaseIterable {
    case copy, save, pin, cancel, scan
    // Keep each command's symbol and localized title together. Raw values
    // are only used for AppKit button tags, never to index parallel arrays.
    var presentation: (title: String, symbol: String) {
        switch self {
        case .copy: (L10n.copyResult, "doc.on.doc")
        case .save: (L10n.save, "square.and.arrow.down")
        case .pin: (L10n.pinResult, "pin.fill")
        case .cancel: (L10n.cancel, "xmark")
        case .scan: (L10n.scanCodes, "qrcode.viewfinder")
        }
    }
    var title: String { presentation.title }
}

final class CaptureButton: NSButton {
    var primary = false
    var highlightedTool = false { didSet { updateFill() } }
    private var hovering = false
    private func updateFill() {
        let color: NSColor =
            primary
            ? .controlAccentColor
            : highlightedTool
                ? .controlAccentColor.withAlphaComponent(0.52) : NSColor.white.withAlphaComponent(hovering ? 0.18 : 0)
        layer?.backgroundColor = color.cgColor
        layer?.borderWidth = hovering && isEnabled ? 1 : 0
        layer?.borderColor = NSColor.white.withAlphaComponent(0.4).cgColor
    }

    init(_ symbol: String, _ label: String, primary: Bool = false) {
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 29))
        self.primary = primary
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        title = ""
        // AppKit resets the image position when the title changes.
        imagePosition = .imageOnly
        contentTintColor = .white
        toolTip = label
        setAccessibilityLabel(label)
        updateFill()
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true; updateFill() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateFill() }
}

final class CaptureTools: NSVisualEffectView {
    var choose: ((CaptureAction) -> Void)?
    var drawTool: ((Tool) -> Void)?
    var frameStyle: ((ImageFrame) -> Void)?
    var finish: (() -> Void)?
    var zoom: ((CGFloat) -> Void)?
    private weak var canvas: Canvas?
    private let frameButton = CaptureButton("macwindow", L10n.frameMenu)
    private let deleteButton = CaptureButton("trash", L10n.deleteMark)
    private let custom = NSColorWell()
    private var edits = [CaptureButton]()
    private let value = NSTextField(labelWithString: "")
    private let forPin: Bool
    static let pinClearance: CGFloat = 92

    // One clipped row. Scrolling only changes the viewport origin, never the
    // palette, output buttons, canvas, or the pin's own scroll position.
    private let viewport = NSView()
    private let previous = CaptureButton("chevron.left", L10n.previousTools)
    private let next = CaptureButton("chevron.right", L10n.nextTools)
    private let pitch: CGFloat = 30
    private var contentWidth: CGFloat = 0
    private var selectedTool: Tool?
    private var pendingReveal: CaptureButton?
    private var settle: Task<Void, Never>?

    private var drawing = [CaptureButton]()
    private var actions = [CaptureButton]()
    private let undo = CaptureButton("arrow.uturn.backward", L10n.undo)
    private let redo = CaptureButton("arrow.uturn.forward", L10n.redo)
    private let palette = NSView()
    private var swatches = [NSButton]()
    private var weights = [NSButton]()
    private var fontControls: FontControls?
    private var propertyButton: NSButton?
    private var numberButton: NSButton?
    private var paletteWidth: CGFloat = 353
    private lazy var strokeValue = NSTextField(labelWithString: "")
    private var wheel = ParameterWheel()
    private let colors: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .white, .black,
    ]
    private let widths: [CGFloat] = [2, 3, 5, 8, 12]
    private let separators = (0..<2).map { _ in NSBox() }

    // A pin commits to the existing image. A capture creates a new pin or copies.
    init(defaultAction: CaptureAction? = nil) {
        forPin = defaultAction == nil
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = defaultAction == nil ? .behindWindow : .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        viewport.wantsLayer = true
        viewport.clipsToBounds = true
        addSubview(viewport)
        for b in [previous, next] {
            b.setFrameSize(CGSize(width: 24, height: 29))
            b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            b.target = self
            b.action = #selector(page(_:))
            addSubview(b)
        }
        for tool in Tool.allCases {
            let b = CaptureButton(tool.icon, tool.title)
            b.tag = tool.rawValue
            b.action = #selector(toolPressed(_:))
            drawing.append(b)
        }
        for b in [undo, redo] {
            b.action = #selector(historyPressed(_:))
            b.isEnabled = false
        }
        edits = [undo, redo, deleteButton, frameButton]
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
            b.setFrameOrigin(CGPoint(x: contentWidth + 1, y: 0))
            viewport.addSubview(b)
            contentWidth += pitch
        }
        let commands: [CaptureAction] = defaultAction == nil
            ? [.cancel, .save, .copy] : [.cancel, .scan, .save, .copy, .pin]
        for action in commands {
            let (title, symbol) = action.presentation
            let b = CaptureButton(symbol, title, primary: action == defaultAction)
            if action == .copy || action == .pin { b.setFrameSize(CGSize(width: 34, height: 29)) }
            b.tag = action.rawValue
            b.target = self
            b.action = #selector(press(_:))
            actions.append(b)
            addSubview(b)
        }
        if defaultAction == nil {
            let b = CaptureButton("checkmark", L10n.done, primary: true)
            b.setFrameSize(CGSize(width: 34, height: 29))
            b.target = self
            b.action = #selector(done)
            actions.append(b)
            addSubview(b)
        }
        for line in separators { line.boxType = .separator; addSubview(line) }
        palette.isHidden = true
        addSubview(palette)
        value.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        value.alignment = .center
        value.isHidden = true
        addSubview(value)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func buildPalette() {
        custom.colorWellStyle = .minimal
        custom.frame = CGRect(x: 198, y: 1, width: 24, height: 24)
        custom.toolTip = L10n.color
        custom.setAccessibilityLabel(L10n.color)
        custom.target = self
        custom.action = #selector(customColor)
        palette.addSubview(custom)
        strokeValue.frame = CGRect(x: 359, y: 4, width: 69, height: 18)
        strokeValue.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        strokeValue.alignment = .center
        strokeValue.toolTip = L10n.scrollStroke
        strokeValue.setAccessibilityHelp(L10n.scrollStroke)
        palette.addSubview(strokeValue)
        for i in 0..<(colors.count + widths.count) {
            let b = NSButton()
            b.title = ""
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 9
            b.layer?.borderWidth = 1
            b.target = self
            b.action = #selector(stylePressed(_:))
            b.tag = i
            b.frame = CGRect(x: i * 25 + (i >= colors.count ? 35 : 0), y: 4, width: 18, height: 18)
            if i < colors.count {
                b.layer?.backgroundColor = colors[i].cgColor
                b.toolTip = colors[i].accessibilityName
                swatches.append(b)
            } else {
                let size = widths[i - colors.count]
                let dot = CALayer()
                dot.backgroundColor = NSColor.white.cgColor
                dot.frame = CGRect(x: 9 - size / 2, y: 9 - size / 2, width: size, height: size)
                dot.cornerRadius = size / 2
                b.layer?.addSublayer(dot)
                b.toolTip = L10n.pixels(String(Int(size)))
                b.setAccessibilityHelp(L10n.scrollStroke)
                weights.append(b)
            }
            b.setAccessibilityLabel(b.toolTip)
            palette.addSubview(b)
        }
    }
    private func layoutPalette() {
        let width = paletteWidth
        let visible = min(width, bounds.width - 12)
        let target = CGRect(x: floor((bounds.width - visible) / 2), y: palette.frame.minY, width: visible, height: 26)
        if palette.frame != target { palette.frame = target }
        if palette.bounds.width != width { palette.bounds.size.width = width }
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
        undo.isEnabled = canvas?.model.canUndo == true
        redo.isEnabled = canvas?.model.canRedo == true
        if selectedTool != canvas?.tool {
            selectedTool = canvas?.tool
            pendingReveal = drawing.first { $0.tag == selectedTool?.rawValue }
            revealSelection()
        }
        for b in drawing {
            b.highlightedTool = canvas?.tool.rawValue == b.tag
            b.setAccessibilityValue(b.highlightedTool)
        }
        let kind = canvas?.styleTool ?? .select
        palette.isHidden = [.select, .crop, .picker, .redact].contains(kind)
        if let canvas, !palette.isHidden {
            if swatches.isEmpty { buildPalette() }
            let effect = kind == .mosaic || kind == .blur
            let hasProperty = effect || kind == .highlight || kind == .number
            if kind == .text {
                if fontControls == nil {
                    let controls = FontControls()
                    palette.addSubview(controls)
                    fontControls = controls
                }
                fontControls?.sync(canvas)
            }
            fontControls?.isHidden = kind != .text
            propertyButton?.isHidden = !hasProperty
            numberButton?.isHidden = kind != .number || !canvas.hasSelection
            custom.isHidden = effect
            for b in swatches { b.isHidden = effect }
            strokeValue.isHidden = kind == .text || hasProperty
            for b in weights { b.isHidden = strokeValue.isHidden }
            if !strokeValue.isHidden { strokeValue.stringValue = L10n.pixels(String(Int(canvas.stroke.rounded()))) }
            paletteWidth = kind == .text ? (fontControls?.frame.maxX ?? 468) : strokeValue.frame.maxX
            if hasProperty {
                let x: CGFloat = effect ? 0 : 232
                let label = propertyTitle(kind, value: propertyValue(canvas))
                propertyButton = optionButton(propertyButton, x: x, width: effect ? 184 : 140,
                                              title: label, action: #selector(showProperty))
                paletteWidth = x + (effect ? 184 : 140)
                if kind == .number, let mark = canvas.selectedMark {
                    numberButton = optionButton(numberButton, x: paletteWidth + 6, width: 104,
                                                title: L10n.badgeNumber(mark.text), action: #selector(showNumbers))
                    paletteWidth += 110
                }
            }
            palette.setAccessibilityLabel(kind == .text || hasProperty ? kind.title : L10n.stroke)
            if bounds.width > 12 { layoutPalette() }
            if custom.color != canvas.color { custom.color = canvas.color }
            for (i, b) in swatches.enumerated() { ring(b, colors[i] == canvas.color) }
            for (i, b) in weights.enumerated() { ring(b, widths[i] == canvas.stroke) }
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
        button.frame = CGRect(x: x, y: 0, width: width, height: 26)
        button.title = title
        button.setAccessibilityLabel(title)
        button.isHidden = false
        return button
    }

    private func propertyValue(_ canvas: Canvas) -> Int {
        switch canvas.styleTool {
        case .highlight: Int((canvas.opacity * 100).rounded())
        case .number: Int((canvas.stroke * 10).rounded())
        default: Int((canvas.stroke * 4).rounded())
        }
    }

    private func propertyTitle(_ tool: Tool, value: Int) -> String {
        switch tool {
        case .highlight: L10n.markOpacity(String(value))
        case .number: L10n.badgeSize(String(value))
        case .blur: L10n.blurRadius(String(value))
        default: L10n.blockSize(String(value))
        }
    }

    func propertyMenu(numbers: Bool = false) -> NSMenu {
        let menu = NSMenu()
        guard let canvas else { return menu }
        let kind = canvas.styleTool
        let current = numbers ? Int(canvas.selectedMark?.text ?? "") ?? 1 : propertyValue(canvas)
        var values: [Int]
        if numbers { values = Array(1...20) + [max(1,current-1), current+1] }
        else if kind == .highlight { values = [10, 20, 32, 45, 60, 75, 90] }
        else { values = widths.map { Int($0) * (kind == .number ? 10 : 4) } }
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
        canvas.restyle()
        sync(canvas)
    }

    private func applyValue(_ value: Int, to canvas: Canvas) {
        switch canvas.styleTool {
        case .highlight: canvas.opacity = CGFloat(value)/100
        case .number: canvas.stroke = CGFloat(value)/10
        case .mosaic, .blur: canvas.stroke = CGFloat(value)/4
        default: break
        }
    }

    private func ring(_ b: NSButton, _ selected: Bool) {
        b.layer?.borderColor = NSColor.white.withAlphaComponent(selected ? 1 : 0.22).cgColor
        b.layer?.borderWidth = selected ? 2 : 1
        b.setAccessibilityValue(selected)
    }

    func showHex(_ hex: String) { value.stringValue = hex }

    @objc private func done() { fontControls?.finishSize(); finish?() }
    @objc private func removeMark() { fontControls?.finishSize(cancel: true); canvas?.removeMark() }
    @objc private func zoomPressed(_ button: NSButton) {
        fontControls?.finishSize()
        zoom?(button.tag == 0 ? 0 : (button.tag > 0 ? 1.25 : 0.8))
    }
    @objc private func frameMenu() {
        fontControls?.finishSize()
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
    @objc private func customColor() { style(custom.color, nil) }
    private func style(_ color: NSColor?, _ width: CGFloat?) {
        guard let canvas else { return }
        fontControls?.finishSize()
        if let color { canvas.color = color }
        if let width { canvas.stroke = width }
        canvas.restyle()
        sync(canvas)
    }
    @objc private func stylePressed(_ button: NSButton) {
        if button.tag < colors.count {
            style(colors[button.tag], nil)
        } else {
            style(nil, widths[button.tag - colors.count])
        }
    }
    @objc private func toolPressed(_ button: NSButton) {
        fontControls?.finishSize()
        if let tool = Tool(rawValue: button.tag) { drawTool?(tool) }
    }
    @objc private func historyPressed(_ button: NSButton) {
        fontControls?.finishSize()
        canvas?.history(redo: button === redo)
    }
    @objc private func press(_ button: NSButton) {
        if let action = CaptureAction(rawValue: button.tag) {
            fontControls?.finishSize(cancel: action == .cancel)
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
        if b.frame.minX < viewport.bounds.minX { scrollTools(to: b.frame.minX - 1) }
        else if b.frame.maxX > viewport.bounds.maxX { scrollTools(to: b.frame.maxX + 1 - viewport.bounds.width) }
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
        if !strokeValue.isHidden, let first = weights.first, p.x >= first.frame.minX - 4 { return .stroke }
        if let controls = fontControls, controls.isSizeControl(at: controls.convert(p, from: palette)) { return .font }
        if let numberButton, !numberButton.isHidden, numberButton.frame.contains(p) { return .number }
        guard let propertyButton, !propertyButton.isHidden, propertyButton.frame.contains(p) else { return nil }
        switch canvas.styleTool {
        case .number: return .diameter
        case .highlight: return .opacity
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
        case .font:
            guard fontControls?.editingSize != true else { return }
            let value = next(canvas.textFont.size, AnnotationFont.sizes)
            guard value != canvas.textFont.size else { return }
            canvas.textFont.size = value
        case .stroke:
            let value = CGFloat(next(Int(canvas.stroke.rounded()), 1...32))
            guard value != canvas.stroke else { return }
            canvas.stroke = value
        case .number:
            guard let mark = canvas.selectedMark, let value = Int(mark.text) else { return }
            canvas.renumber(max(1, value + ticks), group: group)
            return
        case .diameter, .opacity, .mosaic, .blur:
            let current = propertyValue(canvas)
            let value: Int
            switch parameter {
            case .diameter: value = next(current, 10...256, step: 2)
            case .opacity: value = next(current, 1...100)
            default: value = next(current, 2...80, step: 2)
            }
            guard value != current else { return }
            applyValue(value, to: canvas)
        }
        canvas.restyle(restoreFocus: false, group: group)
        if !canvas.hasSelection || canvas.input != nil { sync(canvas) }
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
        let actionWidth = actions.reduce(CGFloat(0)) { $0 + $1.frame.width + 2 }
        let fixedWidth = 12 + previous.frame.width + next.frame.width + actionWidth + 20
        let slots = max(1, min(forPin ? 11 : 9, floor((area.width - 10 - fixedWidth) / pitch)))
        let rowWidth = fixedWidth + slots * pitch
        let extra: CGFloat = showsOptions ? 30 : 0
        let height: CGFloat = 43 + extra
        let below = r.minY - area.minY >= height + 10 || (area.maxY - r.maxY < height + 10 && r.minY - area.minY >= area.maxY - r.maxY)
        let preferredX = forPin && r.width < rowWidth ? floor(r.midX - rowWidth / 2) : r.maxX - rowWidth
        let x = max(area.minX + 5, min(preferredX, area.maxX - rowWidth - 5))
        let y = below ? r.minY - height - 9 : r.maxY + 9
        let target = CGRect(x: x, y: max(area.minY + 5, min(y, area.maxY - height - 5)), width: rowWidth, height: height)
        frame = forPin ? CGRect(origin: .zero, size: target.size) : target
        let base: CGFloat = 7 + (below ? extra : 0)
        previous.setFrameOrigin(CGPoint(x: 7, y: base))
        viewport.frame = CGRect(x: previous.frame.maxX, y: base, width: slots * pitch, height: 29)
        scrollTools(to: viewport.bounds.minX)
        revealSelection()
        next.setFrameOrigin(CGPoint(x: viewport.frame.maxX, y: base))
        var left = next.frame.maxX
        for (i, group) in [actions.dropLast(2), actions.suffix(2)].enumerated() {
            separators[i].frame = CGRect(x: left + 3, y: base + 5, width: 2, height: 19)
            left += 10
            for b in group {
                b.setFrameOrigin(CGPoint(x: left, y: base))
                left += b.frame.width + 2
            }
        }
        palette.frame.origin.y = below ? 5 : height - 31
        layoutPalette()
        value.frame = palette.frame.insetBy(dx: 0, dy: 4)
        isHidden = false
        return target
    }
}
