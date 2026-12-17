import AppKit

/// A compact color swatch, five silhouettes and a live alphabet sample.
final class BadgeControls: NSView {
    private typealias Layout = DesignTokens.Toolbar
    private let color = NSButton()
    private let format = ToolbarMenuButton(L10n.badgeFormat, x: 0, width: 40)
    private let compactShape = CaptureButton("1.circle.fill", L10n.number)
    private var shapes = [CaptureButton]()
    private var style = BadgeStyle()
    var pickColor: ((NSButton) -> Void)?
    var change: ((BadgeStyle) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        color.title = ""
        color.isBordered = false
        color.wantsLayer = true
        color.layer?.cornerRadius = 10
        color.layer?.borderWidth = 1
        color.layer?.borderColor = NSColor.gray.withAlphaComponent(0.45).cgColor
        color.frame = CGRect(x: 0, y: 3, width: 20, height: 20)
        color.setAccessibilityLabel(L10n.color)
        color.target = self
        color.action = #selector(showColors)
        addSubview(color)
        for shape in BadgeStyle.Shape.allCases {
            let button = CaptureButton(image: shape.icon, shape.title)
            button.tag = shape.rawValue
            button.placeOption(x: Layout.shapePitch * CGFloat(shape.rawValue + 1))
            button.target = self
            button.action = #selector(changeShape(_:))
            shapes.append(button)
            addSubview(button)
        }
        compactShape.placeOption(x: Layout.shapePitch)
        compactShape.target = self
        compactShape.action = #selector(showShapes)
        addSubview(compactShape)
        format.imagePosition = .noImage
        format.font = .systemFont(ofSize: 13, weight: .semibold)
        format.target = self
        format.action = #selector(showFormats)
        addSubview(format)
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(_ canvas: Canvas, compact: Bool) {
        color.layer?.backgroundColor = canvas.color.cgColor
        color.toolTip = canvas.color.accessibilityName
        color.setAccessibilityValue(color.toolTip)
        style = canvas.badge
        for button in shapes {
            button.isHidden = compact
            button.highlightedTool = button.tag == style.shape.rawValue
        }
        compactShape.isHidden = !compact
        compactShape.image = shapes[style.shape.rawValue].image
        compactShape.setLabel(style.shape.title)
        format.title = style.format.label("1")
        format.setAccessibilityValue(style.format.title)
        format.setFrameOrigin(CGPoint(x: Layout.shapePitch * CGFloat(compact ? 2 : shapes.count + 1) + 4, y: 1))
        setFrameSize(CGSize(width: format.frame.maxX, height: Layout.optionHeight))
    }

    @objc private func showColors() { pickColor?(color) }
    @objc private func showShapes() {
        let menu = NSMenu()
        for shape in BadgeStyle.Shape.allCases {
            let item = menu.addItem(withTitle: shape.title, action: #selector(changeShape(_:)), keyEquivalent: "")
            item.target = self
            item.tag = shape.rawValue
            item.image = shapes[item.tag].image
            item.state = shape == style.shape ? .on : .off
        }
        menu.popUp(positioning: nil, at: .zero, in: compactShape)
    }
    @objc private func changeShape(_ sender: NSObject) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSButton)?.tag
        guard let tag, let shape = BadgeStyle.Shape(rawValue: tag) else { return }
        var next = style
        next.shape = shape
        change?(next)
    }
    func formatMenu() -> NSMenu {
        let menu = NSMenu()
        for option in BadgeStyle.Format.allCases {
            let title = L10n.badgeFormatSample(option.label("1"), option.title)
            let item = menu.addItem(withTitle: title, action: #selector(changeFormat(_:)), keyEquivalent: "")
            item.target = self
            item.tag = option.rawValue
            item.state = option == style.format ? .on : .off
        }
        return menu
    }
    @objc private func showFormats() { formatMenu().popUp(positioning: nil, at: .zero, in: format) }
    @objc private func changeFormat(_ item: NSMenuItem) {
        guard let option = BadgeStyle.Format(rawValue: item.tag) else { return }
        var next = style
        next.format = option
        change?(next)
    }
}
