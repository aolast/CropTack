import AppKit
import CoreText

// Cache only family identifiers and labels. No font files, menu items or
// document references are kept beyond the lifetime of the editor.
@MainActor
private final class FontCatalog {
    static let shared = FontCatalog()
    private var families: [String]?
    private var titles: [String: String] = [:]

    private init() {
        _ = NotificationCenter.default.addObserver(forName: NSFont.fontSetChangedNotification,
                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.families = nil
                self?.titles.removeAll()
            }
        }
    }

    var available: [String] {
        if let families { return families }
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? NSFontManager.shared.availableFontFamilies
        families = names
        return names
    }

    func displayName(_ name: String) -> String {
        // The app's language can differ from the system font panel's.
        switch name {
        case "PingFang SC": return L10n.fontPingFang
        case "Songti SC": return L10n.fontSongti
        case "Kaiti SC": return L10n.fontKaiti
        default:
            if let title = titles[name] { return title }
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
            let title = CTFontDescriptorCopyLocalizedAttribute(descriptor, kCTFontFamilyNameAttribute, nil) as? String ?? name
            titles[name] = title
            return title
        }
    }
}

private final class FamilyCell: NSButtonCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        super.drawInterior(withFrame: frame.insetBy(dx: 6, dy: 0), in: view)
    }
}

private final class PixelSizeField: NSTextField {
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        selectText(nil)
    }
}

/// The text palette belongs to the existing toolbar, including on pinned images.
final class FontControls: NSView {
    private let family = NSButton()
    var finishSize: (() -> Void)?
    private var styles = [CaptureButton]()
    private weak var canvas: Canvas?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 178, height: 26))
        family.frame = CGRect(x: 0, y: 1, width: 86, height: 24)
        family.cell = FamilyCell(textCell: "")
        family.isBordered = false
        family.contentTintColor = .labelColor
        family.wantsLayer = true
        family.layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.18).cgColor
        family.layer?.cornerRadius = 10
        family.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        family.imagePosition = .imageTrailing
        family.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        family.lineBreakMode = .byTruncatingTail
        family.font = DesignTokens.Font.hint
        family.toolTip = L10n.textFamily
        family.setAccessibilityLabel(L10n.textFamily)
        family.target = self
        family.action = #selector(openMenu)
        addSubview(family)
        for (i, style) in TextStyle.allCases.enumerated() {
            let (icon, title) = style.presentation
            let button = CaptureButton(icon, title, pointSize: DesignTokens.Symbol.small)
            button.frame = CGRect(x: 92 + 30*i, y: 0, width: 26, height: 26)
            button.target = self
            button.action = #selector(toggleStyle(_:))
            button.tag = i
            addSubview(button)
            styles.append(button)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(_ canvas: Canvas) {
        self.canvas = canvas
        let font = canvas.textFont
        for (style, button) in zip(TextStyle.allCases, styles) {
            button.highlightedTool = font.styles.contains(style)
            button.setAccessibilityValue(button.highlightedTool)
        }
        let label = font.family.map { FontCatalog.shared.displayName($0) } ?? L10n.systemFont
        if family.title != label {
            family.title = label
            family.toolTip = label
            family.setAccessibilityValue(label)
        }
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: L10n.textFamily)
        func add(_ name: String?) {
            let title = name.map { FontCatalog.shared.displayName($0) } ?? L10n.systemFont
            let item = menu.addItem(withTitle: title, action: #selector(selectFont(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            item.state = canvas?.textFont.family == name ? .on : .off
        }
        add(nil)
        let available = FontCatalog.shared.available
        let common = ["PingFang SC", "Songti SC", "Kaiti SC", "Helvetica Neue", "Menlo"]
        for name in common where available.contains(name) { add(name) }
        menu.addItem(.separator())
        for name in available where !common.contains(name) { add(name) }
        return menu
    }

    @objc private func toggleStyle(_ sender: CaptureButton) {
        finishSize?()
        canvas?.toggleTextStyle(TextStyle.allCases[sender.tag])
    }

    @objc private func openMenu() {
        finishSize?()
        let menu = makeMenu()
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: .zero, in: family)
    }

    @objc private func selectFont(_ item: NSMenuItem) {
        guard let canvas, canvas.isTextStyle else { return }
        let name = item.representedObject as? String
        guard name != canvas.textFont.family else { return }
        canvas.textFont.family = name
        canvas.restyle(restoreFocus: false)
        sync(canvas)
    }
}

/// Compact numeric editor shared by source-pixel sizes and pen opacity.
final class PixelControls: NSView, NSTextFieldDelegate {
    private enum Field {
        case stroke, brush, font, opacity

        var range: ClosedRange<Int> {
            switch self {
            case .stroke: 1...32
            case .brush: 1...256
            case .font: AnnotationFont.sizes
            case .opacity: 1...100
            }
        }

        var labels: (name: String, help: String, decrease: String, increase: String) {
            switch self {
            case .stroke: (L10n.stroke, L10n.scrollStroke, L10n.strokeSmaller, L10n.strokeLarger)
            case .brush: (L10n.brushSize, L10n.scrollBrush, L10n.brushSmaller, L10n.brushLarger)
            case .font: (L10n.textSize, L10n.textSizeHint, L10n.textSmaller, L10n.textLarger)
            case .opacity: (L10n.penOpacity, String.localizedStringWithFormat(L10n.scrollOpacity), L10n.opacityLower, L10n.opacityHigher)
            }
        }
    }

    private let size = PixelSizeField()
    private let smaller = CaptureButton("chevron.down", L10n.strokeSmaller, pointSize: 10)
    private let larger = CaptureButton("chevron.up", L10n.strokeLarger, pointSize: 10)
    private weak var canvas: Canvas?
    private var field: Field
    private var editingSize: Bool { size.currentEditor() != nil }

    init(opacity: Bool = false) {
        field = opacity ? .opacity : .stroke
        let height = DesignTokens.Toolbar.optionHeight
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: height))
        for (i, button) in [smaller, larger].enumerated() {
            button.frame = CGRect(x: 58, y: CGFloat(i)*height/2, width: 22, height: height/2)
            button.imageScaling = .scaleNone
            button.isContinuous = true
            button.target = self
            button.action = #selector(resize(_:))
            addSubview(button)
        }
        size.frame = CGRect(x: 0, y: 2, width: 40, height: 22)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        size.alignment = .center
        size.bezelStyle = .roundedBezel
        size.usesSingleLineMode = true
        size.delegate = self
        addSubview(size)
        let unit = NSTextField(labelWithString: opacity ? String.localizedStringWithFormat(L10n.percentUnit) : L10n.pixelAbbreviation)
        unit.font = .systemFont(ofSize: 11)
        unit.textColor = .secondaryLabelColor
        unit.alignment = .center
        unit.frame = CGRect(x: 41, y: 6, width: 18, height: 15)
        addSubview(unit)
        updateLabels()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func updateLabels() {
        let labels = field.labels
        size.toolTip = labels.help
        size.setAccessibilityHelp(labels.help)
        size.setAccessibilityLabel(labels.name)
        smaller.toolTip = labels.decrease
        larger.toolTip = labels.increase
        smaller.setAccessibilityLabel(labels.decrease)
        larger.setAccessibilityLabel(labels.increase)
    }

    private func current(_ canvas: Canvas) -> Int {
        switch field {
        case .opacity: Int((canvas.opacity * 100).rounded())
        case .font: canvas.textFont.size
        case .stroke, .brush: Int(canvas.pixelWidth.rounded())
        }
    }

    func sync(_ canvas: Canvas) {
        self.canvas = canvas
        if field != .opacity {
            let next: Field = canvas.isTextStyle ? .font : (canvas.usesBrush ? .brush : .stroke)
            if field != next { field = next; updateLabels() }
        }
        let value = current(canvas)
        smaller.isEnabled = value > field.range.lowerBound
        larger.isEnabled = value < field.range.upperBound
        if !editingSize { size.integerValue = value }
        size.setAccessibilityValue(field == .opacity ? L10n.markOpacity(String(value)) : L10n.pixels(String(value)))
    }

    @objc private func resize(_ button: CaptureButton) {
        finishSize()
        let step = NSEvent.modifierFlags.contains(.shift) ? 5 : 1
        adjust(by: button === larger ? step : -step, group: UUID())
    }

    func adjust(by steps: Int, group: UUID) {
        guard let canvas, !editingSize else { return }
        let proposed = current(canvas) + steps
        setSize(min(field.range.upperBound, max(field.range.lowerBound, proposed)), group: group)
    }

    private func setSize(_ value: Int?, group: UUID = UUID()) {
        size.textColor = .labelColor
        guard let canvas, canvas.canAdjustStyle else { return }
        guard let value, field.range.contains(value), value != current(canvas) else {
            size.integerValue = current(canvas)
            return
        }
        switch field {
        case .font where canvas.isTextStyle: canvas.textFont.size = value
        case .opacity where canvas.styleTool == .pen: canvas.opacity = CGFloat(value)/100
        case .brush where canvas.usesBrush, .stroke where canvas.hasStroke && !canvas.usesBrush:
            canvas.pixelWidth = CGFloat(value)
        default: return
        }
        canvas.restyle(restoreFocus: false, group: group)
        if !canvas.hasSelection || canvas.input != nil { sync(canvas) }
    }

    func finishSize(cancel: Bool = false) {
        guard let editor = size.currentEditor() else { return }
        let value = Int(editor.string.trimmingCharacters(in: .whitespacesAndNewlines))
        size.abortEditing()
        setSize(cancel ? nil : value)
        guard let canvas, let window = canvas.window else { return }
        window.makeKey()
        window.makeFirstResponder(canvas.input ?? (canvas.superview as? SelectionView) ?? canvas)
    }

    func controlTextDidChange(_ obj: Notification) {
        let value = Int(size.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        size.textColor = value.map(field.range.contains) == true ? .labelColor : .systemOrange
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        setSize(Int(size.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): finishSize(cancel: true)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertBacktab(_:)): finishSize()
        default: return false
        }
        return true
    }
}
