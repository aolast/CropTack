import AppKit

/// Give each glyph its own row, independent of AppKit's title and checkmark columns.
private final class LineChoiceButton: NSButton {
    private let selected: Bool

    init(image: NSImage, label: String, selected: Bool) {
        self.selected = selected
        super.init(frame: CGRect(x: 0, y: 0, width: max(44, image.size.width + 16), height: 28))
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
            let color = selected ? AppColor.accent.color.withAlphaComponent(0.38)
                                 : NSColor.labelColor.withAlphaComponent(0.1)
            color.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 8, yRadius: 8).fill()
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
        var isTip: Bool { self == .start || self == .end }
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

        func preview(_ style: LineStyle, dropdown: Bool = false) -> NSImage {
            var sample = LineStyle()
            switch self {
            case .route: sample.route = style.route
            case .pattern: sample.pattern = style.pattern
            case .start: sample.start = style.start
            case .end: sample.end = style.end
            }
            let line = sample
            let width: CGFloat = isTip ? 18 : (dropdown ? 26 : 32)
            let size = CGSize(width: width + (dropdown ? 12 : 0), height: 18)
            let image = NSImage(size: size, flipped: false) { _ in
                guard let g = NSGraphicsContext.current?.cgContext else { return false }
                g.setStrokeColor(NSColor.black.cgColor)
                g.setFillColor(NSColor.black.cgColor)
                if self.isTip {
                    let points = [CGPoint(x: 0, y: 9), CGPoint(x: 24, y: 9)]
                    LineGeometry(line, points: points, width: 2.3).drawTipSample(in: g, center: CGPoint(x: 9, y: 9))
                } else if self == .pattern {
                    // Leave room for complete dashes and the final round dot.
                    let length: CGFloat = dropdown ? 17 : 28.1
                    let x = (width - length) / 2
                    let points = [CGPoint(x: x, y: 9), CGPoint(x: width - x, y: 9)]
                    LineGeometry(line, points: points, width: 1.6).draw(in: g)
                } else {
                    let points: [CGPoint]
                    switch line.route {
                    case .straight:
                        points = [CGPoint(x: 4, y: 3), CGPoint(x: width - 4, y: 15)]
                    case .polyline:
                        points = [CGPoint(x: 3, y: 3), CGPoint(x: width * 0.36, y: 13),
                                  CGPoint(x: width * 0.64, y: 5), CGPoint(x: width - 3, y: 15)]
                    case .curve:
                        points = [CGPoint(x: 3, y: 4), CGPoint(x: width/2, y: 24), CGPoint(x: width - 3, y: 4)]
                    }
                    LineGeometry(line, points: points, width: 1.65).draw(in: g)
                }
                if dropdown {
                    g.setLineWidth(1.3)
                    g.setLineCap(.round)
                    g.setLineJoin(.round)
                    g.addLines(between: [CGPoint(x: width+3, y: 10), CGPoint(x: width+6, y: 7), CGPoint(x: width+9, y: 10)])
                    g.strokePath()
                }
                return true
            }
            image.isTemplate = true
            return image
        }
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
            button.frame = CGRect(x: i * 28, y: 0, width: 26, height: 26)
            button.tag = tool.rawValue
            button.target = self
            button.action = #selector(changeMode(_:))
            modes.append(button)
            addSubview(button)
        }
        var x: CGFloat = 58
        for field in Field.allCases {
            let b = NSButton()
            b.frame = CGRect(x: x, y: 1, width: field.isTip ? 34 : 42, height: 24)
            x = b.frame.maxX + 4
            b.tag = field.rawValue
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = 10
            b.layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.18).cgColor
            b.contentTintColor = .labelColor
            b.title = ""
            b.imagePosition = .imageOnly
            b.toolTip = field.title
            b.setAccessibilityLabel(field.title)
            b.target = self
            b.action = #selector(open(_:))
            buttons.append(b)
            addSubview(b)
        }
        setFrameSize(CGSize(width: x - 4, height: 26))
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(_ canvas: Canvas) {
        self.canvas = canvas
        for button in modes {
            button.highlightedTool = button.tag == canvas.styleTool.rawValue
            button.setAccessibilityValue(button.highlightedTool)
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
