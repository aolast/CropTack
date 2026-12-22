import AppKit

/// Nonactivating panels keep their own accent and hover feedback even when inactive.
class FloatingActionButton: NSButton {
    var primary: Bool { didSet { if primary != oldValue { refresh() } } }
    var primaryColor: NSColor? { didSet { refresh() } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(frame: CGRect, primary: Bool) {
        self.primary = primary
        super.init(frame: frame)
        isBordered = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        AppColor.accent.observe(self, #selector(refresh))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
    @objc private func refresh() {
        contentTintColor = primary ? (primaryColor == nil ? AppColor.accent.foreground : .white) : .labelColor
        needsDisplay = true
    }

    fileprivate func drawInteraction(in path: NSBezierPath, hover: CGFloat) {
        guard isEnabled && (hovering || isHighlighted) else { return }
        let alpha = isHighlighted ? DesignTokens.Color.pressed : hover
        (contentTintColor ?? .labelColor).withAlphaComponent(alpha).setFill()
        path.fill()
    }
}

final class FloatingButton: FloatingActionButton {
    init(_ title: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero, primary: false)
        self.title = title
        self.target = target
        self.action = action
        font = DesignTokens.Font.hint
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let pill = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill = primary ? AppColor.accent.color : NSColor.labelColor.withAlphaComponent(DesignTokens.Color.secondaryFill)
        (isEnabled ? fill : fill.withAlphaComponent(DesignTokens.Color.disabledFill)).setFill()
        pill.fill()
        drawInteraction(in: pill, hover: DesignTokens.Color.secondaryFill)
        super.draw(dirtyRect)
    }
}

final class CaptureButton: FloatingActionButton {
    var highlightedTool = false {
        didSet {
            setAccessibilityValue(highlightedTool)
            if oldValue != highlightedTool { needsDisplay = true }
        }
    }
    var highlightFrame: CGRect {
        let side = min(DesignTokens.Toolbar.disk, bounds.width, bounds.height)
        return CGRect(x: bounds.midX - side/2, y: bounds.midY - side/2, width: side, height: side)
    }
    override func draw(_ dirtyRect: NSRect) {
        // Keep the larger, rectangular hit target independent of the visible disk.
        let disk = NSBezierPath(ovalIn: highlightFrame)
        if primary || highlightedTool {
            let accent = primaryColor ?? AppColor.accent.color
            (primary ? accent : accent.withAlphaComponent(DesignTokens.Color.selected)).setFill()
            disk.fill()
        }
        drawInteraction(in: disk, hover: DesignTokens.Color.hover)
        super.draw(dirtyRect)
    }

    convenience init(_ symbol: String, _ label: String, primary: Bool = false,
                     pointSize: CGFloat = DesignTokens.Symbol.standard) {
        self.init(image: FloatingSymbol.image(symbol, size: pointSize), label, primary: primary)
    }

    init(image: NSImage?, _ label: String, primary: Bool = false) {
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28), primary: primary)
        wantsLayer = true
        clipsToBounds = true
        self.image = image
        title = ""
        // AppKit resets the image position when the title changes.
        imagePosition = .imageOnly
        setLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func placeOption(x: CGFloat, width: CGFloat = DesignTokens.Toolbar.optionHeight) {
        frame = CGRect(x: x, y: 0, width: width, height: DesignTokens.Toolbar.optionHeight)
    }

    func placeOption(at index: Int, from origin: CGFloat = 0) {
        placeOption(x: origin + CGFloat(index) * DesignTokens.Toolbar.optionPitch)
    }

    func setLabel(_ label: String) {
        toolTip = label
        setAccessibilityLabel(label)
    }
}

/// Compact dropdowns for font families and line previews share the same surface.
final class ToolbarMenuButton: NSButton {
    static let chevron: NSImage = {
        let image = NSImage(size: CGSize(width: 8, height: 6), flipped: false) { _ in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.setStrokeColor(NSColor.black.cgColor)
            g.setLineWidth(1.2)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            g.addLines(between: [CGPoint(x: 1.5, y: 4), CGPoint(x: 4, y: 1.5), CGPoint(x: 6.5, y: 4)])
            g.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }()

    static func preview(_ glyph: NSImage) -> NSImage {
        let indicator = chevron
        let size = CGSize(width: glyph.size.width + indicator.size.width, height: glyph.size.height)
        let image = NSImage(size: size, flipped: false) { rect in
            glyph.draw(in: CGRect(origin: .zero, size: glyph.size))
            let origin = CGPoint(x: glyph.size.width, y: rect.midY - indicator.size.height / 2)
            indicator.draw(in: CGRect(origin: origin, size: indicator.size))
            return true
        }
        image.isTemplate = true
        return image
    }

    init(_ label: String, x: CGFloat, width: CGFloat, cell: NSButtonCell? = nil) {
        let height = DesignTokens.Toolbar.menuHeight
        super.init(frame: CGRect(x: x, y: (DesignTokens.Toolbar.optionHeight - height) / 2, width: width, height: height))
        if let cell { self.cell = cell }
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.18).cgColor
        contentTintColor = .labelColor
        title = ""
        imagePosition = .imageOnly
        toolTip = label
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }
}
