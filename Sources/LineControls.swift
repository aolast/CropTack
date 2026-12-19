import AppKit

/// Give each glyph its own row, independent of AppKit's title and checkmark columns.
private final class LineChoiceButton: NSButton {
    private let selected: Bool

    init(image: NSImage, label: String, selected: Bool) {
        self.selected = selected
        super.init(frame: CGRect(x: 0, y: 0, width: DesignTokens.Toolbar.lineMenuWidth,
                                 height: DesignTokens.Toolbar.lineChoiceHeight))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        self.image = image
        contentTintColor = .labelColor
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilitySelected(selected)
        target = self
        action = #selector(selectChoice)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        if selected || enclosingMenuItem?.isHighlighted == true {
            let color = selected ? AppColor.accent.color.withAlphaComponent(DesignTokens.Color.selected)
                                 : NSColor.labelColor.withAlphaComponent(DesignTokens.Color.hover)
            color.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }

    @objc private func selectChoice() {
        guard let item = enclosingMenuItem, let menu = item.menu else { return }
        menu.cancelTracking()
        menu.performActionForItem(at: menu.index(of: item))
    }
}

/// Render the menu samples with the same geometry used for export.
final class LineControls: NSView, ToolbarStyleControls {
    static let icon: NSImage = {
        let image = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { _ in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.setLineWidth(1.7)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            g.move(to: CGPoint(x: 3, y: 13))
            g.addLine(to: CGPoint(x: 17, y: 13))
            g.addLines(between: [CGPoint(x: 13, y: 17), CGPoint(x: 17, y: 13), CGPoint(x: 13, y: 9)])
            g.move(to: CGPoint(x: 3, y: 5))
            g.addLine(to: CGPoint(x: 17, y: 5))
            g.strokePath()
            for x in [3, 17] {
                g.fillEllipse(in: CGRect(x: x - 2, y: 3, width: 4, height: 4))
            }
            return true
        }
        return FloatingSymbol.centered(image)
    }()

    enum Field: Int, CaseIterable {
        case route, pattern, start, end
        var title: String {
            switch self {
            case .route: L10n.pathType
            case .pattern: L10n.linePattern
            case .start: L10n.startTip
            case .end: L10n.endTip
            }
        }
        func choices(_ style: LineStyle) -> [(title: String, style: LineStyle)] {
            func variants<T>(_ key: WritableKeyPath<LineStyle, T>, _ values: [T], _ label: (T) -> String) -> [(String, LineStyle)] {
                values.map { value in
                    var updated = style
                    updated[keyPath: key] = value
                    return (label(value), updated)
                }
            }
            switch self {
            case .route: return variants(\.route, LineStyle.Route.allCases, { $0.title })
            case .pattern: return variants(\.pattern, LineStyle.Pattern.allCases, { $0.title })
            case .start, .end: return variants(self == .start ? \.start : \.end, LineStyle.Tip.allCases, { $0.title })
            }
        }

        // Each field displays only its own attribute. Share the calibrated glyph
        // between the toolbar and its menu, independent of the other three choices.
        @MainActor private static var glyphs = [Field: [LineStyle: NSImage]]()

        @MainActor func preview(_ style: LineStyle, dropdown: Bool = false) -> NSImage {
            var sample = LineStyle()
            switch self {
            case .route: sample.route = style.route
            case .pattern: sample.pattern = style.pattern
            case .start: sample.start = style.start
            case .end: sample.end = style.end
            }
            let glyph: NSImage
            if let cached = Self.glyphs[self]?[sample] {
                glyph = cached
            } else {
                glyph = FloatingSymbol.centered(drawSample(sample))
                Self.glyphs[self, default: [:]][sample] = glyph
            }
            return dropdown ? ToolbarMenuButton.preview(glyph) : glyph
        }

        private func drawSample(_ line: LineStyle) -> NSImage {
            NSImage(size: CGSize(width: 18, height: 16), flipped: false) { _ in
                guard let g = NSGraphicsContext.current?.cgContext else { return false }
                g.setStrokeColor(NSColor.black.cgColor)
                g.setFillColor(NSColor.black.cgColor)
                let points: [CGPoint]
                switch self {
                case .start, .end:
                    points = [CGPoint(x: 0, y: 8), CGPoint(x: 18, y: 8)]
                    let tip = self == .start ? line.start : line.end
                    // Filled markers lack the outer half of an outline stroke.
                    let width: CGFloat = tip == .filled || tip == .dot ? 1.9 : 1.6
                    LineGeometry(line, points: points, width: width).drawTipSample(in: g, center: CGPoint(x: 9, y: 8))
                    return true
                case .pattern:
                    // At 1.5 pt this span fits two whole dashes or five round dots.
                    points = [CGPoint(x: 1, y: 8), CGPoint(x: 17, y: 8)]
                case .route:
                    switch line.route {
                    case .straight:
                        points = [CGPoint(x: 2, y: 4), CGPoint(x: 16, y: 12)]
                    case .polyline:
                        points = [CGPoint(x: 2, y: 4), CGPoint(x: 6, y: 11),
                                  CGPoint(x: 12, y: 5), CGPoint(x: 16, y: 12)]
                    case .curve:
                        points = [CGPoint(x: 2, y: 4), CGPoint(x: 9, y: 20), CGPoint(x: 16, y: 4)]
                    }
                }
                LineGeometry(line, points: points, width: 1.5).draw(in: g)
                return true
            }
        }
    }

    private typealias Layout = DesignTokens.Toolbar
    static var controlsWidth: CGFloat {
        2 * Layout.optionPitch + CGFloat(Field.allCases.count) * (Layout.lineMenuWidth + Layout.gap) - Layout.gap
    }

    private weak var canvas: Canvas?
    private var displayed: LineStyle?
    private var modes = [CaptureButton]()
    private var buttons = [NSButton]()
    var finishSize: (() -> Void)?

    init() {
        super.init(frame: .zero)
        for (i, tool) in [Tool.line, .arrow].enumerated() {
            let button = CaptureButton(tool.icon, tool.title)
            button.placeOption(at: i)
            button.tag = tool.rawValue
            button.target = self
            button.action = #selector(changeMode(_:))
            modes.append(button)
            addSubview(button)
        }
        var x = CGFloat(modes.count) * Layout.optionPitch
        for field in Field.allCases {
            let b = ToolbarMenuButton(field.title, x: x, width: DesignTokens.Toolbar.lineMenuWidth)
            x = b.frame.maxX + DesignTokens.Toolbar.gap
            b.tag = field.rawValue
            b.target = self
            b.action = #selector(open(_:))
            buttons.append(b)
            addSubview(b)
        }
        setFrameSize(CGSize(width: x - DesignTokens.Toolbar.gap, height: DesignTokens.Toolbar.optionHeight))
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(_ canvas: Canvas) {
        self.canvas = canvas
        for button in modes {
            button.highlightedTool = button.tag == canvas.styleTool.rawValue
        }
        let style = canvas.lineStyle
        guard displayed != style else { return }
        displayed = style
        for (field, b) in zip(Field.allCases, buttons) {
            b.image = field.preview(style, dropdown: true)
            b.setAccessibilityValue(field.choices(style).first { $0.style == style }?.title)
        }
    }

    func menu(for field: Field) -> NSMenu {
        let menu = NSMenu(title: field.title)
        guard let style = canvas?.lineStyle else { return menu }
        menu.showsStateColumn = false
        for choice in field.choices(style) {
            let item = menu.addItem(withTitle: "", action: #selector(choose(_:)), keyEquivalent: "")
            let selected = style == choice.style
            item.view = LineChoiceButton(image: field.preview(choice.style), label: choice.title, selected: selected)
            item.toolTip = choice.title
            item.setAccessibilityLabel(choice.title)
            item.setAccessibilitySelected(selected)
            item.target = self
            item.representedObject = choice.style
        }
        return menu
    }

    @objc private func changeMode(_ sender: NSButton) {
        guard let tool = Tool(rawValue: sender.tag) else { return }
        finishSize?()
        canvas?.changeLineTool(tool)
    }

    @objc private func open(_ sender: NSButton) {
        guard let field = Field(rawValue: sender.tag) else { return }
        finishSize?()
        menu(for: field).popUp(positioning: nil, at: .zero, in: sender)
    }
    @objc private func choose(_ sender: NSMenuItem) {
        if let style = sender.representedObject as? LineStyle { canvas?.changeLineStyle(style) }
    }
}
