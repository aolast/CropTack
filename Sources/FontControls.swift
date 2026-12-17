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

/// The text palette belongs to the existing toolbar, including on pinned images.
final class FontControls: NSView, ToolbarStyleControls {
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
