import AppKit

/// Keep the last custom swatch when switching back to a linked color.
/// Only a resolved color is needed on the drawing path.
@MainActor
final class AppColor: NSObject {
    enum Mode: String {
        case system, original, theme, custom

        var title: String {
            switch self {
            case .system: L10n.followSystemColor
            case .original: L10n.originalDot
            case .theme: L10n.followTheme
            case .custom: L10n.customColor
            }
        }
    }

    enum Role: String { case themeColor, iconDotColor }
    static let accent = AppColor(.themeColor)
    static let dot = AppColor(.iconDotColor)
    private static let changed = Notification.Name("CropTackColorChanged")
    private let key: String
    let modes: [Mode]
    private(set) var mode: Mode
    private var custom: NSColor?

    var color: NSColor {
        switch mode {
        case .system: .controlAccentColor
        case .original: AppIcon.originalDot
        case .theme: Self.accent.color
        case .custom: custom!
        }
    }

    init(_ role: Role) {
        key = role.rawValue
        modes = role == .themeColor ? [.system, .custom] : [.original, .theme, .custom]
        let prefs = UserDefaults.standard
        let saved = prefs.string(forKey: key).flatMap(Mode.init(rawValue:))
        if let rgb = prefs.array(forKey: key + "RGB") as? [CGFloat], rgb.count == 3,
           rgb.allSatisfy({ (0...1).contains($0) }) {
            custom = NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        }
        if let saved, modes.contains(saved), saved != .custom || custom != nil { mode = saved }
        else { mode = modes[0] }
        super.init()
        if role == .themeColor {
            NotificationCenter.default.addObserver(self, selector: #selector(sourceChanged),
                name: NSColor.systemColorsDidChangeNotification, object: nil)
        } else {
            Self.accent.observe(self, #selector(sourceChanged))
        }
    }

    func observe(_ observer: NSObject, _ selector: Selector) {
        NotificationCenter.default.addObserver(observer, selector: selector, name: Self.changed, object: self)
    }

    @objc private func sourceChanged() {
        if mode == .theme || mode == .system { notify() }
    }

    func select(_ next: Mode, swatch: NSColor? = nil) {
        guard modes.contains(next) else { return }
        if next == .custom {
            guard let rgb = (swatch ?? custom ?? color).usingColorSpace(.sRGB) else { return }
            let values = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { min(1, max(0, $0)) }
            custom = NSColor(srgbRed: values[0], green: values[1], blue: values[2], alpha: 1)
            UserDefaults.standard.set(values, forKey: key + "RGB")
        }
        mode = next
        UserDefaults.standard.set(next.rawValue, forKey: key)
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    // The toolbar uses white symbols on dark material. Light custom fills
    // need a dark foreground even when the rest of the toolbar stays dark.
    var foreground: NSColor {
        guard mode == .custom, let custom else { return .white }
        return Self.contrastingText(on: custom)
    }

    static func contrastingText(on color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB) else { return .white }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.18 ? .black : .white
    }
}

final class AppearancePicker: NSControl {
    let choice: AppColor
    let popup = NSPopUpButton()
    let well = NSColorWell()

    init(_ choice: AppColor, label: String) {
        self.choice = choice
        super.init(frame: .zero)
        popup.addItems(withTitles: choice.modes.map(\.title))
        popup.frame = CGRect(x: 0, y: 0, width: 150, height: 30)
        popup.setAccessibilityLabel(label)
        popup.target = self
        popup.action = #selector(selectColorMode)
        addSubview(popup)
        well.colorWellStyle = .minimal
        well.supportsAlpha = false
        well.frame = CGRect(x: 160, y: 3, width: 42, height: 24)
        well.setAccessibilityLabel(label)
        well.toolTip = L10n.chooseColor
        well.setAccessibilityHelp(L10n.chooseColor)
        well.target = self
        well.action = #selector(chooseSwatch)
        addSubview(well)
        sizeToFit()
        choice.observe(self, #selector(refresh))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func sizeToFit() { setFrameSize(CGSize(width: well.frame.maxX, height: popup.frame.height)) }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { well.deactivate() }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc private func refresh() {
        popup.selectItem(withTitle: choice.mode.title)
        if well.color != choice.color { well.color = choice.color }
    }
    @objc private func selectColorMode() {
        let index = popup.indexOfSelectedItem
        guard choice.modes.indices.contains(index) else { return }
        well.deactivate()
        choice.select(choice.modes[index])
    }
    @objc private func chooseSwatch() { choice.select(.custom, swatch: well.color) }
}

// AppKit tints the template underneath, including when the menu is highlighted.
final class StatusDot: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        AppColor.dot.observe(self, #selector(refresh))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func refresh() { needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        AppColor.dot.color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
