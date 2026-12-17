import AppKit

private final class OpenLinkButton: NSButton {
    private var hovering = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        image = FloatingSymbol.image("arrow.up.right", weight: .semibold)
        imagePosition = .imageOnly
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { resetHover() }
    func resetHover() { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled {
            let background = NSBezierPath(ovalIn: bounds)
            AppColor.accent.color.setFill()
            background.fill()
            if hovering || isHighlighted {
                let alpha = isHighlighted ? DesignTokens.Color.linkPressed : DesignTokens.Color.linkHover
                AppColor.accent.foreground.withAlphaComponent(alpha).setFill()
                background.fill()
            }
        }
        super.draw(dirtyRect)
    }
}

// Hover is passive. A click on the recognized link pins the editor so the
// pointer can cross other links and the gap between the two windows.
final class LinkStrip: NSPanel, NSTextFieldDelegate {
    private typealias Layout = DesignTokens.Link
    private static let addressFont = DesignTokens.Font.address
    private let icon = NSImageView()
    private let invalid = NSTextField(labelWithString: "")
    private let destination = NSTextField()
    private let action = OpenLinkButton()
    private let focus = CAShapeLayer()
    private var current = CGRect.null
    private var anchor = CGRect.null
    private(set) var selected = false
    override var canBecomeKey: Bool { selected }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let surface = FloatingSurface(radius: Layout.height / 2)
        contentView = surface
        icon.image = FloatingSymbol.image("link", size: DesignTokens.Symbol.small)
        icon.contentTintColor = .secondaryLabelColor
        surface.addSubview(icon)

        destination.isBordered = false
        destination.drawsBackground = false
        destination.focusRingType = .none
        destination.font = Self.addressFont
        destination.textColor = .labelColor
        destination.usesSingleLineMode = true
        destination.delegate = self
        surface.addSubview(destination)

        action.target = self
        action.action = #selector(openDestination)
        surface.addSubview(action)
        AppColor.accent.observe(self, #selector(refreshAccent))
    }

    @objc private func refreshAccent() {
        focus.strokeColor = AppColor.accent.color.cgColor
        focus.fillColor = AppColor.accent.color.withAlphaComponent(selected ? DesignTokens.Color.selected : DesignTokens.Color.linkPreview).cgColor
        updateAction()
        action.needsDisplay = true
    }

    func show(on pin: Pin, link: TextLink, select: Bool = false) {
        guard parent == nil || current != link.rect || selected != select || anchor != pin.frame else { return }
        current = link.rect
        selected = select
        ignoresMouseEvents = !select
        destination.isEditable = select
        destination.lineBreakMode = select ? .byClipping : .byTruncatingTail
        destination.cell?.isScrollable = select
        destination.stringValue = link.url.absoluteString
        destination.setAccessibilityLabel(L10n.linkAddress)
        action.setAccessibilityLabel(L10n.openWebsite)
        refreshAccent()
        if parent == nil { pin.picture.layer?.addSublayer(focus) }
        place(on: pin)
        if parent == nil {
            level = pin.level
            pin.addChildWindow(self, ordered: .above)
        }
        if select {
            makeKey()
            destination.selectText(nil)
            // A path or query may contain literal double hyphens and quotes.
            if let editor = destination.currentEditor() as? NSTextView {
                editor.isAutomaticDashSubstitutionEnabled = false
                editor.isAutomaticQuoteSubstitutionEnabled = false
                editor.isAutomaticTextReplacementEnabled = false
                editor.isAutomaticSpellingCorrectionEnabled = false
            }
        }
    }

    func place(on pin: Pin) {
        anchor = pin.frame
        let rect = current.insetBy(dx: -1, dy: -1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focus.path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
        focus.lineWidth = selected ? abs(pin.picture.convert(CGSize(width: 1.5, height: 1.5), from: nil).width) : 0
        CATransaction.commit()
        layoutBar(on: pin)
    }

    private func layoutBar(on pin: Pin) {
        let space = (pin.screen?.visibleFrame ?? pin.frame).insetBy(dx: 5, dy: 5)
        let textWidth = ceil((addressText as NSString).size(withAttributes: [.font: Self.addressFont]).width)
        let fieldStart = Layout.fieldInset
        let fieldEndInset = fieldStart
        let errorWidth = invalid.superview == nil ? 0 : ceil(invalid.fittingSize.width) + 28
        let width = min(space.width, Layout.maximumWidth,
                        max(Layout.minimumWidth, errorWidth, fieldStart + textWidth + 6 + fieldEndInset))
        let extra: CGFloat = errorWidth > 0 ? Layout.errorRow : 0
        let rowHeight = Layout.height
        let height = rowHeight + extra
        let x = min(space.maxX - width, max(space.minX, anchor.midX - width / 2))
        let below = anchor.minY - height - DesignTokens.Surface.anchorGap
        let above = anchor.maxY + DesignTokens.Surface.anchorGap
        let y: CGFloat
        if below >= space.minY { y = below }
        else if above + height <= space.maxY { y = above }
        else {
            let linkY = pin.picture.convert(current, to: nil).midY
            y = linkY < anchor.height / 2 ? space.maxY - height : space.minY
        }
        let target = CGRect(x: round(x), y: round(y), width: width, height: height)
        guard frame != target else { return }
        setFrame(target, display: false)
        invalid.frame = CGRect(x: 14, y: 6, width: width - 28, height: 16)
        let axis = extra + rowHeight / 2
        let side = DesignTokens.Symbol.side
        let disk = DesignTokens.Toolbar.disk
        icon.frame = CGRect(x: (rowHeight - side) / 2, y: axis - side / 2, width: side, height: side)
        let lineHeight = ceil(destination.fittingSize.height / 2) * 2
        destination.frame = CGRect(x: fieldStart, y: axis - lineHeight / 2,
                                   width: max(0, width - fieldStart - fieldEndInset), height: lineHeight)
        action.frame = CGRect(x: width - (rowHeight + disk) / 2, y: axis - disk / 2, width: disk, height: disk)
    }

    private var addressText: String {
        destination.currentEditor()?.string ?? destination.stringValue
    }

    private var address: URL? {
        TextLink.editedURL(addressText)
    }

    private func updateAction() {
        let valid = !selected || address != nil
        action.isEnabled = selected && valid
        action.contentTintColor = action.isEnabled ? AppColor.accent.foreground : .secondaryLabelColor
        action.toolTip = valid ? L10n.openWebsite : L10n.invalidLink
        destination.textColor = valid ? .labelColor : DesignTokens.Color.error
        if valid {
            invalid.removeFromSuperview()
        } else if invalid.superview == nil {
            invalid.stringValue = L10n.invalidLink
            invalid.font = DesignTokens.Font.error
            invalid.textColor = DesignTokens.Color.error
            invalid.alignment = .center
            contentView?.addSubview(invalid)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        updateAction()
        if let pin = parent as? Pin { layoutBar(on: pin) }
    }

    @objc private func openDestination() {
        guard selected, let pin = parent as? Pin, let url = address else { return }
        hide()
        pin.picture.openLink(url)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The menu-bar app has no standard Edit menu to route field shortcuts.
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let editor = destination.currentEditor() as? NSTextView, flags == .command || flags == [.command, .shift] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "x": editor.cut(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "z": if flags.contains(.shift) { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        let owner = parent
        hide()
        owner?.makeKey()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)), !textView.hasMarkedText() else { return false }
        cancelOperation(nil)
        return true
    }

    func hide() {
        guard let parent else { return }
        action.resetHover()
        if selected { destination.abortEditing() }
        selected = false
        focus.removeFromSuperlayer()
        parent.removeChildWindow(self)
        orderOut(nil)
    }
}
