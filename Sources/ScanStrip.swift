import AppKit

private final class ScanButtonCell: NSButtonCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        let padding: CGFloat = title.isEmpty ? 0 : 9
        super.drawInterior(withFrame: frame.insetBy(dx: padding, dy: 0), in: view)
    }
}

final class ScanStrip: NSPanel {
    private weak var lens: ScanLens?
    private typealias Layout = DesignTokens.Surface
    private let surface = FloatingSurface(radius: Layout.scanHeight / 2)
    private var expanded = false
    private var text: NSTextView?
    override var canBecomeKey: Bool { expanded }
    var selectedText: String? {
        guard let text, text.selectedRange().length > 0 else { return nil }
        return (text.string as NSString).substring(with: text.selectedRange())
    }

    init(_ lens: ScanLens) {
        self.lens = lens
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = surface
    }

    func configure(status: String) {
        guard let lens else { return }
        surface.controls.forEach { $0.removeFromSuperview() }
        surface.toolTip = nil
        text = nil
        var x: CGFloat = 4
        func button(_ symbol: String, _ label: String, _ action: Selector, title: String = "", primary: Bool = false) {
            let b = NSButton()
            b.cell = ScanButtonCell(textCell: title)
            b.target = self
            b.action = action
            b.setButtonType(.momentaryChange)
            b.isBordered = false
            b.font = DesignTokens.Font.scanAction
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            b.imagePosition = title.isEmpty ? .imageOnly : .imageLeft
            b.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
            b.contentTintColor = primary ? .black : .labelColor
            b.lineBreakMode = .byTruncatingTail
            b.toolTip = label
            b.setAccessibilityLabel(label)
            let width: CGFloat = title.isEmpty ? Layout.scanTarget : min(primary ? 232 : 315, b.fittingSize.width + Layout.scanTarget)
            if primary {
                b.wantsLayer = true
                b.layer?.cornerRadius = Layout.scanTarget / 2
                b.layer?.backgroundColor = ScanLens.accent.cgColor
            }
            b.frame = CGRect(x: x, y: (Layout.scanHeight - Layout.scanTarget) / 2,
                             width: width, height: Layout.scanTarget)
            x += width + 2
            surface.addSubview(b)
        }
        if let code = lens.selected {
            let host = code.website?.host
            let preview = String(code.value.prefix(60)).components(separatedBy: .newlines).joined(separator: " ")
            button(
                host == nil ? "doc.on.doc" : "arrow.up.right",
                host == nil ? L10n.copyCode : L10n.openWebsite, #selector(primary),
                title: host ?? preview, primary: true)
            if host != nil { button("doc.on.doc", L10n.copyCode, #selector(copyValue)) }
            button(expanded ? "chevron.down" : "ellipsis", expanded ? L10n.hideCode : L10n.showCode, #selector(details))
            if lens.codes.count > 1 {
                button(
                    "chevron.right", L10n.nextCode, #selector(nextCode),
                    title: L10n.codeIndex(String(lens.index + 1), String(lens.codes.count)))
                button("square.on.square", L10n.copyCodes, #selector(copyEveryCode))
            }
        } else {
            let message = NSTextField(labelWithString: status)
            message.font = DesignTokens.Font.notice
            message.sizeToFit()
            message.setFrameOrigin(CGPoint(x: 13, y: floor((Layout.scanHeight - message.frame.height) / 2)))
            surface.addSubview(message)
            x = message.frame.maxX + 8
            if !lens.isScanning {
                button("arrow.clockwise", L10n.retry, #selector(retry), title: L10n.retry, primary: true)
            }
            surface.toolTip = L10n.scanHint
        }
        button("xmark", L10n.close, #selector(dismissLens))
        let width = max(expanded ? 300 : 0, x + 2)
        for control in surface.controls { control.frame.origin.x += floor((width - x - 2) / 2) }
        var height = Layout.scanHeight
        if expanded, let code = lens.selected {
            let scroll = NSTextView.scrollableTextView()
            let font = DesignTokens.Font.body
            let bounds = (code.value as NSString).boundingRect(
                with: CGSize(width: width - 40, height: 112), options: .usesLineFragmentOrigin,
                attributes: [.font: font])
            let body = min(112, max(22, ceil(bounds.height) + 4))
            scroll.frame = CGRect(x: 12, y: Layout.scanHeight + 6, width: width - 24, height: body)
            height = scroll.frame.maxY + 10
            scroll.drawsBackground = false
            scroll.autohidesScrollers = true
            let field = scroll.documentView as! NSTextView
            field.drawsBackground = false
            field.textColor = .labelColor
            field.isEditable = false
            field.isSelectable = true
            field.isRichText = false
            field.font = font
            field.string = code.value
            field.setAccessibilityLabel(code.kind)
            text = field
            surface.addSubview(scroll)
        }
        setContentSize(NSSize(width: width, height: height))
        invalidateShadow()
    }

    func place(on owner: NSWindow, near box: CGRect, avoiding others: [CGRect]) {
        let area = (owner.screen?.visibleFrame ?? owner.frame).insetBy(dx: 6, dy: 6)
        let x = min(area.maxX - frame.width, max(area.minX, box.midX - frame.width / 2)).rounded()
        let positions = [box.minY - 18 - frame.height, box.maxY + 18].map { y in
            CGRect(
                x: x, y: min(area.maxY - frame.height, max(area.minY, y)).rounded(), width: frame.width,
                height: frame.height)
        }
        let rect =
            positions.first(where: { r in !box.intersects(r) && !others.contains(where: { r.intersects($0) }) })
            ?? positions.first(where: { !$0.intersects(box) }) ?? positions[0]
        setFrameOrigin(rect.origin)
        if parent == nil {
            level = owner.level
            owner.addChildWindow(self, ordered: .above)
        }
    }
    func detach() {
        parent?.removeChildWindow(self)
        close()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 0 && event.modifierFlags.contains(.command) { text?.selectAll(nil); return true }
        return lens?.handle(event) == true || super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) { lens?.dismiss() }
    @objc private func retry() { lens?.retry() }
    @objc private func nextCode() { lens?.step(1) }
    @objc private func primary() {
        if lens?.selected?.website != nil { lens?.open() } else { lens?.copy() }
    }
    @objc private func copyValue() { lens?.copy() }
    @objc private func copyEveryCode() { lens?.copy(all: true) }
    @objc private func dismissLens() { lens?.dismiss() }
    @objc private func details() {
        expanded.toggle()
        if !expanded { parent?.makeKey() }
        lens?.refreshStrip()
    }
}
