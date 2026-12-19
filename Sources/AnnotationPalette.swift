import AppKit

/// The full row, compact row and badge menu all edit the same annotation color.
final class AnnotationPalette: NSView {
    private typealias Layout = DesignTokens.Toolbar
    private static let presets: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .white, .black,
    ]
    private let custom = NSColorWell()
    private let current = NSButton()
    private let sampler = CaptureButton("eyedropper", L10n.sampleColor)
    private var swatches = [NSButton]()
    private let fullWidth: CGFloat
    private var displayed: NSColor?
    var menuOnly: Bool { sampler.isHidden }
    var choose: ((NSColor) -> Void)?
    var sample: (() -> Void)?

    init() {
        let last = CGFloat(Self.presets.count - 1) * Layout.swatchPitch + Layout.swatch
        let wellX = last + Layout.swatchPitch - Layout.swatch - Layout.inset
        fullWidth = wellX + Layout.colorWell + Layout.inset + Layout.optionHeight
        super.init(frame: CGRect(x: 0, y: 0, width: fullWidth, height: Layout.optionHeight))
        for (i, color) in Self.presets.enumerated() {
            let button = NSButton()
            configure(button, x: CGFloat(i) * Layout.swatchPitch, side: Layout.swatch,
                      label: color.accessibilityName, action: #selector(pick(_:)))
            button.tag = i
            button.layer?.backgroundColor = color.cgColor
            swatches.append(button)
        }
        configure(current, x: (Layout.optionHeight - Layout.currentColor) / 2, side: Layout.currentColor,
                  label: L10n.color, action: #selector(showMenu))
        current.layer?.borderColor = NSColor.gray.withAlphaComponent(0.45).cgColor
        current.layer?.borderWidth = 1
        custom.colorWellStyle = .minimal
        custom.frame = CGRect(x: wellX, y: (Layout.optionHeight - Layout.colorWell) / 2,
                              width: Layout.colorWell, height: Layout.colorWell)
        custom.toolTip = L10n.color
        custom.setAccessibilityLabel(L10n.color)
        custom.target = self
        custom.action = #selector(pickCustom)
        addSubview(custom)
        sampler.target = self
        sampler.action = #selector(sampleColor)
        addSubview(sampler)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { custom.deactivate() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func configure(_ button: NSButton, x: CGFloat, side: CGFloat, label: String, action: Selector) {
        button.title = ""
        button.isBordered = false
        button.frame = CGRect(x: x, y: (Layout.optionHeight - side) / 2, width: side, height: side)
        button.wantsLayer = true
        button.layer?.cornerRadius = side / 2
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        addSubview(button)
    }

    /// Reserve the same space for every tool's controls before deciding how many colors fit.
    func sync(_ color: NSColor, available: CGFloat) {
        let expanded = available >= fullWidth
        let showSampler = available >= Layout.optionPitch + Layout.optionHeight
        let width = expanded ? fullWidth : (showSampler ? Layout.optionPitch + Layout.optionHeight : Layout.optionHeight)
        guard displayed != color || frame.width != width else { return }
        displayed = color
        for (button, preset) in zip(swatches, Self.presets) {
            button.isHidden = !expanded
            guard expanded else { continue }
            let selected = preset == color
            button.layer?.borderColor = NSColor.labelColor.withAlphaComponent(selected ? 1 : 0.22).cgColor
            button.layer?.borderWidth = selected ? 2 : 1
            button.setAccessibilityValue(selected)
        }
        custom.isHidden = !expanded
        if custom.color != color { custom.color = color }
        current.isHidden = expanded
        if !expanded {
            current.layer?.backgroundColor = color.cgColor
            current.toolTip = color.accessibilityName
            current.setAccessibilityValue(current.toolTip)
        }
        sampler.isHidden = !showSampler
        sampler.placeOption(x: expanded ? fullWidth - Layout.optionHeight : Layout.optionPitch)
        if frame.width != width { setFrameSize(CGSize(width: width, height: Layout.optionHeight)) }
    }

    func colorMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, color) in Self.presets.enumerated() {
            let item = menu.addItem(withTitle: color.accessibilityName, action: #selector(pick(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = color == displayed ? .on : .off
            item.image = NSImage(size: CGSize(width: Layout.swatch, height: Layout.swatch), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.color, action: #selector(openWell), keyEquivalent: "").target = self
        menu.addItem(withTitle: L10n.sampleColor, action: #selector(sampleColor), keyEquivalent: "").target = self
        return menu
    }

    @objc private func showMenu() { colorMenu().popUp(positioning: nil, at: .zero, in: current) }
    @objc private func openWell() { custom.activate(true) }
    @objc private func pickCustom() { choose?(custom.color) }
    @objc private func sampleColor() { sample?() }
    @objc private func pick(_ sender: NSObject) {
        guard let tag = (sender as? NSButton)?.tag ?? (sender as? NSMenuItem)?.tag,
              Self.presets.indices.contains(tag) else { return }
        choose?(Self.presets[tag])
    }
}
