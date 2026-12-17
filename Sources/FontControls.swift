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
        family.contentTintColor = .white
        family.wantsLayer = true
        family.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        family.layer?.cornerRadius = 6
        family.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        family.imagePosition = .imageTrailing
        family.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        family.lineBreakMode = .byTruncatingTail
        family.font = .systemFont(ofSize: 12, weight: .medium)
        family.toolTip = L10n.textFamily
        family.setAccessibilityLabel(L10n.textFamily)
        family.target = self
        family.action = #selector(openMenu)
        addSubview(family)
        for (i, style) in TextStyle.allCases.enumerated() {
            let (icon, title) = style.presentation
            let button = CaptureButton(icon, title)
            button.frame = CGRect(x: 92 + 30*i, y: 0, width: 26, height: 26)
            button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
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

/// Both font size and stroke width use source pixels, including on zoomed pins.
final class PixelControls: NSView, NSTextFieldDelegate {
    static let strokeRange = 1...32
    private let size = PixelSizeField()
    private let smaller = CaptureButton("minus", L10n.strokeSmaller)
    private let larger = CaptureButton("plus", L10n.strokeLarger)
    private weak var canvas: Canvas?
    private var isFont = false
    private var range: ClosedRange<Int> { isFont ? AnnotationFont.sizes : Self.strokeRange }
    var editingSize: Bool { size.currentEditor() != nil }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 116, height: 26))
        for (i, button) in [smaller, larger].enumerated() {
            button.frame = CGRect(x: 90*i, y: 0, width: 26, height: 26)
            button.isContinuous = true
            button.target = self
            button.action = #selector(resize(_:))
            addSubview(button)
        }
        size.frame = CGRect(x: 28, y: 2, width: 40, height: 22)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        size.alignment = .center
        size.bezelStyle = .roundedBezel
        size.usesSingleLineMode = true
        size.toolTip = L10n.scrollStroke
        size.setAccessibilityHelp(L10n.scrollStroke)
        size.setAccessibilityLabel(L10n.stroke)
        size.delegate = self
        addSubview(size)
        let unit = NSTextField(labelWithString: L10n.pixelAbbreviation)
        unit.font = .systemFont(ofSize: 11)
        unit.textColor = .secondaryLabelColor
        unit.frame = CGRect(x: 71, y: 6, width: 18, height: 15)
        addSubview(unit)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func current(_ canvas: Canvas) -> Int {
        isFont ? canvas.textFont.size : Int(canvas.stroke.rounded())
    }

    func sync(_ canvas: Canvas) {
        self.canvas = canvas
        if isFont != canvas.isTextStyle {
            isFont = canvas.isTextStyle
            size.toolTip = isFont ? L10n.textSizeHint : L10n.scrollStroke
            size.setAccessibilityHelp(size.toolTip)
            size.setAccessibilityLabel(isFont ? L10n.textSize : L10n.stroke)
            smaller.toolTip = isFont ? L10n.textSmaller : L10n.strokeSmaller
            larger.toolTip = isFont ? L10n.textLarger : L10n.strokeLarger
            smaller.setAccessibilityLabel(smaller.toolTip)
            larger.setAccessibilityLabel(larger.toolTip)
        }
        let pixels = current(canvas)
        smaller.isEnabled = pixels > range.lowerBound
        larger.isEnabled = pixels < range.upperBound
        if !editingSize { size.integerValue = pixels }
        size.setAccessibilityValue(L10n.pixels(String(pixels)))
    }

    @objc private func resize(_ button: CaptureButton) {
        finishSize()
        guard let canvas else { return }
        let step = NSEvent.modifierFlags.contains(.shift) ? 5 : 1
        let sizes = range
        let proposed = current(canvas) + (button === larger ? step : -step)
        setSize(min(sizes.upperBound, max(sizes.lowerBound, proposed)))
    }

    private func setSize(_ value: Int?) {
        size.textColor = .labelColor
        guard let canvas, canvas.isTextStyle == isFont, isFont || canvas.hasStroke else { return }
        guard let value, range.contains(value), value != current(canvas) else {
            size.integerValue = current(canvas)
            return
        }
        if isFont { canvas.textFont.size = value }
        else { canvas.stroke = CGFloat(value) }
        canvas.restyle(restoreFocus: false)
        sync(canvas)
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
        size.textColor = value.map(range.contains) == true ? .labelColor : .systemOrange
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
