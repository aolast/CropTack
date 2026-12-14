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

private final class FontSizeField: NSTextField {
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        selectText(nil)
    }
}

/// The text palette belongs to the existing toolbar, including on pinned images.
final class FontControls: NSView, NSTextFieldDelegate {
    private let family = NSButton()
    private let size = FontSizeField()
    private let smaller = CaptureButton("minus", L10n.textSmaller)
    private let larger = CaptureButton("plus", L10n.textLarger)
    private weak var canvas: Canvas?

    init() {
        super.init(frame: CGRect(x: 232, y: 0, width: 236, height: 26))
        family.frame = CGRect(x: 0, y: 1, width: 124, height: 24)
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
        for (i, button) in [smaller, larger].enumerated() {
            button.frame = CGRect(x: 126 + 84*i, y: 0, width: 26, height: 26)
            button.isContinuous = true
            button.target = self
            button.action = #selector(resizeText(_:))
            addSubview(button)
        }
        size.frame = CGRect(x: 152, y: 2, width: 39, height: 22)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        size.alignment = .center
        size.bezelStyle = .roundedBezel
        size.usesSingleLineMode = true
        size.toolTip = L10n.textSizeHint
        size.setAccessibilityHelp(L10n.textSizeHint)
        size.setAccessibilityLabel(L10n.textSize)
        size.delegate = self
        addSubview(size)
        let unit = NSTextField(labelWithString: L10n.pixelAbbreviation)
        unit.font = .systemFont(ofSize: 11)
        unit.textColor = .secondaryLabelColor
        unit.frame = CGRect(x: 192, y: 6, width: 18, height: 15)
        addSubview(unit)
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(_ canvas: Canvas) {
        self.canvas = canvas
        let font = canvas.textFont
        let label = font.family.map { FontCatalog.shared.displayName($0) } ?? L10n.systemFont
        if family.title != label {
            family.title = label
            family.setAccessibilityValue(label)
        }
        smaller.isEnabled = font.size > AnnotationFont.sizes.lowerBound
        larger.isEnabled = font.size < AnnotationFont.sizes.upperBound
        if size.currentEditor() == nil { size.integerValue = font.size }
    }

    func isSizeControl(at point: CGPoint) -> Bool {
        !isHidden && point.x >= smaller.frame.minX && bounds.contains(point)
    }
    var editingSize: Bool { size.currentEditor() != nil }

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

    @objc private func openMenu() {
        finishSize()
        let menu = makeMenu()
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: .zero, in: family)
    }

    @objc private func selectFont(_ item: NSMenuItem) {
        guard let canvas, canvas.isTextStyle else { return }
        let name = item.representedObject as? String
        guard name != canvas.textFont.family else { return }
        canvas.textFont.family = name
        apply(canvas)
    }

    private func apply(_ canvas: Canvas) {
        canvas.restyle(restoreFocus: false)
        sync(canvas)
    }

    @objc private func resizeText(_ button: CaptureButton) {
        finishSize()
        guard let canvas, canvas.isTextStyle else { return }
        let step = NSEvent.modifierFlags.contains(.shift) ? 5 : 1
        let sizes = AnnotationFont.sizes
        let proposed = canvas.textFont.size + (button === larger ? step : -step)
        setSize(min(sizes.upperBound, max(sizes.lowerBound, proposed)))
    }

    private func setSize(_ value: Int?) {
        size.textColor = .labelColor
        guard let canvas, canvas.isTextStyle else { return }
        guard let value, AnnotationFont.sizes.contains(value), value != canvas.textFont.size else {
            size.integerValue = canvas.textFont.size
            return
        }
        canvas.textFont.size = value
        apply(canvas)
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
        size.textColor = value.map(AnnotationFont.sizes.contains) == true ? .labelColor : .systemOrange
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
