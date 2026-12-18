import AppKit

/// The preview uses a synthetic image and the same layers as the capture overlay.
private final class CapturePreview: NSView {
    private let image: CGImage

    override init(frame: CGRect) {
        let g = rgbaContext(Int(frame.width)*2, Int(frame.height)*2)!
        g.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
        g.setFillColor(gray: 0.98, alpha: 1)
        g.fill(CGRect(origin: .zero, size: frame.size))
        for row in 0..<8 {
            let dark = row >= 4
            let y = CGFloat(row * 28 + 2)
            NSColor(white: dark ? 0.16 : 0.98, alpha: 1).setFill()
            CGRect(x: 0, y: y, width: frame.width, height: 30).fill()
            let ink = NSColor(white: dark ? 0.93 : 0.16, alpha: 1)
            for column in 0..<4 {
                let number = (row+1)*124 + column*17
                (String(number) as NSString).draw(at: CGPoint(x: 8+column*69, y: Int(y)+7),
                    withAttributes: [.foregroundColor: ink, .font: DesignTokens.Font.digits])
            }
            ink.withAlphaComponent(0.16).setFill()
            CGRect(x: 0, y: y, width: frame.width, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        image = g.makeImage()!
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.Surface.settingsRadius
        layer?.masksToBounds = true
        layer?.contents = image
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.guidePreview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ style: CapturePreferences) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.sublayers = nil
        let selection = CGRect(x: 16, y: 22, width: 222, height: 176)
        let shade = CAShapeLayer()
        let path = CGMutablePath()
        path.addRects([bounds, selection])
        shade.path = path
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(style.shade).cgColor
        layer.addSublayer(shade)
        let border = CAShapeLayer()
        border.path = CGPath(rect: selection, transform: nil)
        border.strokeColor = AppColor.accent.color.cgColor
        border.fillColor = nil
        border.lineWidth = style.border
        layer.addSublayer(border)
        let aids = SelectionAids(image: image, bounds: bounds, host: layer, style: style)
        aids.enabled = true
        aids.update(CGPoint(x: 78, y: 44), selection: selection, adjusting: true, showHandles: true)
    }
}

final class CapturePreferencesEditor: NSView {
    private typealias Style = CapturePreferences
    private let defaults: UserDefaults
    private var draft: CapturePreferences
    private let preview = CapturePreview(frame: CGRect(x: 0, y: 50, width: 284, height: 228))
    private var toggles: [(NSButton, WritableKeyPath<Style, Bool>)] = []
    private var choices: [(NSPopUpButton, WritableKeyPath<Style, CGFloat>, [CGFloat])] = []
    var close: (() -> Void)?

    init(frame: CGRect, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        draft = .load(defaults)
        super.init(frame: frame)
        addSubview(preview)
        let stack = NSStackView()
        stack.frame = CGRect(x: 4, y: 291, width: frame.width-8, height: 30)
        stack.distribution = .equalSpacing
        addSubview(stack)
        func toggle(_ title: String, _ key: WritableKeyPath<Style, Bool>) {
            let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(changeElement(_:)))
            stack.addArrangedSubview(button)
            toggles.append((button, key))
        }
        toggle(L10n.showCrosshair, \.crosshair)
        toggle(L10n.showThirds, \.thirds)
        toggle(L10n.showLoupe, \.magnifier)

        func choice(_ title: String, _ key: WritableKeyPath<Style, CGFloat>, _ values: [CGFloat],
                    _ titles: [String]? = nil) {
            let y = 248 - choices.count * 38
            let label = NSTextField(labelWithString: title)
            label.font = DesignTokens.Font.setting
            label.frame = CGRect(x: 298, y: y+3, width: 158, height: 20)
            addSubview(label)
            let menu = NSPopUpButton(frame: CGRect(x: 456, y: y, width: 108, height: 28))
            menu.addItems(withTitles: titles ?? values.map { L10n.guidePoints(Double($0).formatted()) })
            menu.setAccessibilityLabel(title)
            menu.target = self
            menu.action = #selector(changeStyle(_:))
            addSubview(menu)
            choices.append((menu, key, values))
        }
        choice(L10n.guideWidth, \.width, Style.widths)
        choice(L10n.guideOpacity, \.opacity, Style.opacities, Style.opacities.map { Double($0).formatted(.percent) })
        choice(L10n.maskOpacity, \.shade, Style.shades, Style.shades.map { Double($0).formatted(.percent) })
        choice(L10n.selectionBorder, \.border, Style.borders)
        choice(L10n.loupeSize, \.cell, Style.cells, [L10n.loupeSmall, L10n.loupeStandard, L10n.loupeLarge])
        let note = NSTextField(wrappingLabelWithString: L10n.guidePreviewHint)
        note.font = DesignTokens.Font.caption
        note.textColor = .secondaryLabelColor
        note.frame = CGRect(x: 298, y: 44, width: 266, height: 50)
        addSubview(note)

        let reset = NSButton(title: L10n.resetGuides, target: self, action: #selector(restore))
        let cancel = NSButton(title: L10n.cancel, target: self, action: #selector(discard))
        let done = NSButton(title: L10n.done, target: self, action: #selector(save))
        reset.frame = CGRect(x: 0, y: 0, width: 188, height: 32)
        cancel.frame = CGRect(x: 336, y: 0, width: 108, height: 32)
        done.frame = CGRect(x: 452, y: 0, width: 112, height: 32)
        cancel.keyEquivalent = "\u{1b}"
        done.keyEquivalent = "\r"
        for button in [reset, cancel, done] { addSubview(button) }
        AppColor.accent.observe(self, #selector(refresh))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func refresh() {
        let selected = toggles.filter { draft[keyPath: $0.1] }.count
        for (button, key) in toggles {
            button.state = draft[keyPath: key] ? .on : .off
            button.isEnabled = selected > 1 || !draft[keyPath: key]
            button.toolTip = button.isEnabled ? nil : L10n.lastGuideHint
        }
        for (menu, key, values) in choices {
            if let index = values.firstIndex(of: draft[keyPath: key]) { menu.selectItem(at: index) }
            if key == \.cell { menu.isEnabled = draft.magnifier }
            if key == \.width || key == \.opacity { menu.isEnabled = draft.crosshair || draft.thirds }
        }
        preview.show(draft)
    }

    @objc private func changeElement(_ sender: NSButton) {
        guard let (_, key) = toggles.first(where: { $0.0 === sender }) else { return }
        draft[keyPath: key] = sender.state == .on
        refresh()
    }
    @objc private func changeStyle(_ sender: NSPopUpButton) {
        guard let (_, key, values) = choices.first(where: { $0.0 === sender }) else { return }
        draft[keyPath: key] = values[sender.indexOfSelectedItem]
        refresh()
    }
    @objc private func restore() { draft = Style(); refresh() }
    @objc private func discard() { close?() }
    @objc private func save() { draft.save(defaults); close?() }
}
