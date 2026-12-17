import AppKit

// Keep one material per surface. Buttons, fields and the palette remain ordinary
// siblings above the background, with their own hit testing and keyboard focus.
class FloatingSurface: NSView {
    private let background: NSView

    init(frame: CGRect = .zero, radius: CGFloat, withinWindow: Bool = false) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            background = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = withinWindow ? .withinWindow : .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            background = effect
        }
        super.init(frame: frame)
        wantsLayer = true
        background.frame = bounds
        background.autoresizingMask = [.width, .height]
        addSubview(background)
    }

    required init?(coder: NSCoder) { fatalError() }

    var controls: [NSView] { subviews.filter { $0 !== background } }
}

final class SelectionLabel: FloatingSurface {
    private let text = NSTextField(labelWithString: "")
    private let padding: CGFloat

    init(digits: Bool) {
        let height: CGFloat = digits ? DesignTokens.Surface.dimensionHeight : DesignTokens.Surface.hintHeight
        padding = digits ? DesignTokens.Surface.dimensionPadding : DesignTokens.Surface.hintPadding
        super.init(frame: CGRect(x: 0, y: 0, width: height, height: height),
                   radius: height / 2, withinWindow: true)
        text.font = digits ? DesignTokens.Font.digits : DesignTokens.Font.hint
        text.alignment = .center
        text.lineBreakMode = .byTruncatingTail
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }

    var stringValue: String {
        get { text.stringValue }
        set {
            guard newValue != text.stringValue else { return }
            text.stringValue = newValue
            let size = text.fittingSize
            let available = (superview?.bounds.width ?? .greatestFiniteMagnitude) - 12
            let width = max(padding * 2, min(available, ceil(size.width) + padding * 2))
            if bounds.width != width { setFrameSize(CGSize(width: width, height: bounds.height)) }
            let target = CGRect(x: padding, y: floor((bounds.height - size.height) / 2),
                                width: width - padding * 2, height: size.height)
            if text.frame != target { text.frame = target }
        }
    }
}

// Nonactivating panels need an identifiable primary action even while inactive.
final class FloatingButton: NSButton {
    var primary = false { didSet { refresh() } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ title: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        font = DesignTokens.Font.hint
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
        contentTintColor = primary ? AppColor.accent.foreground : .labelColor
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let pill = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let fill = primary ? AppColor.accent.color : NSColor.labelColor.withAlphaComponent(DesignTokens.Color.secondaryFill)
        (isEnabled ? fill : fill.withAlphaComponent(DesignTokens.Color.disabledFill)).setFill()
        pill.fill()
        if isEnabled && (hovering || isHighlighted) {
            contentTintColor?.withAlphaComponent(isHighlighted ? DesignTokens.Color.pressed : DesignTokens.Color.secondaryFill).setFill()
            pill.fill()
        }
        super.draw(dirtyRect)
    }
}

// SF Symbols have different typographic baselines. Use a square template so
// image-only buttons and image views share the same visual axis.
@MainActor
enum FloatingSymbol {
    private static let side = DesignTokens.Symbol.side
    private struct Key: Hashable {
        let name: String
        let size: CGFloat
        let weight: CGFloat
    }
    private static var templates: [Key: NSImage] = [:]

    static func image(_ name: String, size: CGFloat = DesignTokens.Symbol.standard,
                      weight: NSFont.Weight = .medium) -> NSImage? {
        let key = Key(name: name, size: size, weight: weight.rawValue)
        if let image = templates[key] { return image }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return nil }
        let image = centered(symbol)
        templates[key] = image
        return image
    }

    static func centered(_ symbol: NSImage) -> NSImage {
        let extent = symbol.size
        let scale = min(1, (side - 1) / max(extent.width, extent.height))
        let width = extent.width * scale, height = extent.height * scale
        let rect = CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height)
        let offset = opticalOffset(symbol, in: rect)
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { _ in
            symbol.draw(in: rect.offsetBy(dx: offset.x, dy: offset.y))
            return true
        }
        image.isTemplate = true
        return image
    }

    // Measure once at 2x. Only the offset is used for drawing, so the template
    // retains the original vector artwork at every display scale.
    private static func opticalOffset(_ symbol: NSImage, in rect: CGRect) -> CGPoint {
        let scale = DesignTokens.Symbol.sampleScale
        let pixels = Int(side * scale)
        guard let g = rgbaContext(pixels, pixels), let data = g.data else { return .zero }
        g.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
        symbol.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()

        var ink = CGRect.null
        var total = 0, sumX = 0, sumY = 0
        for y in 0..<g.height {
            let row = data.advanced(by: y * g.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<g.width {
                let alpha = Int(row[4 * x + 3])
                guard alpha > 0 else { continue }
                total += alpha
                sumX += alpha * x
                sumY += alpha * y
                if alpha >= 64 { ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        guard !ink.isNull, total > 0 else { return .zero }
        // Balance the silhouette and the ink centroid. Using only the latter
        // pulls the long, thin tip of a pin or eyedropper too close to the rim.
        func shift(_ mid: CGFloat, _ sum: Int) -> CGFloat {
            let centroid = CGFloat(sum) / CGFloat(total) + 0.5
            // Ignore tiny antialiasing differences between symmetric strokes
            // (e.g. plus and minus) and move by whole Retina pixels.
            let center = abs(centroid - mid) < 0.1 ? mid : (mid + centroid) / 2
            return (CGFloat(pixels) / 2 - center).rounded() / scale
        }
        // Bitmap rows run downwards, whereas the template draws upwards.
        return CGPoint(x: shift(ink.midX, sumX), y: -shift(ink.midY, sumY))
    }
}
