import AppKit

// A passive child of the pin. Only the picture handles clicks, including
// when a full-screen pin leaves no room outside the image.
final class LinkStrip: NSPanel {
    private let destination = NSTextField(labelWithString: "")
    private let action = NSTextField(labelWithString: "")
    private let marks = CAShapeLayer()
    private let focus = CAShapeLayer()
    private var current: Int?
    private var ready = false
    private var anchor = CGRect.null

    init(links: [TextLink]) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let surface = contentView!
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 10
        surface.layer?.backgroundColor = NSColor(white: 0.10, alpha: 0.96).cgColor
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        let icon = NSImageView(frame: CGRect(x: 12, y: 9, width: 16, height: 16))
        icon.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
        icon.contentTintColor = .white
        surface.addSubview(icon)
        destination.font = .systemFont(ofSize: 12)
        destination.textColor = NSColor(white: 0.88, alpha: 1)
        destination.usesSingleLineMode = true
        destination.lineBreakMode = .byTruncatingTail
        action.font = .systemFont(ofSize: 13, weight: .semibold)
        action.textColor = .white
        surface.addSubview(destination)
        surface.addSubview(action)

        let path = CGMutablePath()
        for link in links {
            path.addRoundedRect(in: link.rect.insetBy(dx: -1, dy: -1), cornerWidth: 3, cornerHeight: 3)
        }
        marks.path = path
        marks.fillColor = NSColor.systemBlue.withAlphaComponent(0.16).cgColor
        focus.fillColor = NSColor.systemBlue.withAlphaComponent(0.16).cgColor
        focus.strokeColor = NSColor.systemBlue.cgColor
    }

    func show(on pin: Pin, links: [TextLink], index: Int?, command: Bool, pointer: CGPoint) {
        let armed = index != nil && command
        // Movement inside a link or between non-link characters needs no redraw.
        guard parent == nil || index != current || armed != ready || anchor != pin.frame
                || frame.contains(CGPoint(x: anchor.minX + pointer.x, y: anchor.minY + pointer.y)) else { return }
        current = index
        ready = armed
        anchor = pin.frame
        if parent == nil {
            pin.picture.layer?.addSublayer(marks)
            pin.picture.layer?.addSublayer(focus)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let index {
            let link = links[index]
            destination.stringValue = link.url.absoluteString
            let rect = link.rect.insetBy(dx: -1, dy: -1)
            let path = CGMutablePath()
            if armed {
                path.addRoundedRect(in: rect, cornerWidth: 3, cornerHeight: 3)
            } else {
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            }
            focus.path = path
            focus.lineWidth = abs(pin.picture.convert(CGSize(width: 1.5, height: 1.5), from: nil).width)
        } else {
            destination.stringValue = L10n.textLinkCount(links.count.formatted())
            focus.path = nil
        }
        CATransaction.commit()
        action.stringValue = armed ? L10n.textLinkOpen : L10n.textLinkHint

        let space = (pin.screen?.visibleFrame ?? pin.frame).insetBy(dx: 5, dy: 5)
        // Leave room for the field editor's insets and keep short previews
        // steady as the pointer switches between the count and destinations.
        let shortcut = ceil(action.intrinsicContentSize.width) + 4
        let preview = min(460, ceil(destination.intrinsicContentSize.width) + 12)
        let width = min(space.width, max(min(380, anchor.width), 64 + shortcut + preview))
        let height: CGFloat = 34
        let x = min(space.maxX - width, max(space.minX, anchor.midX - width / 2))
        let below = anchor.minY - height - 8
        let above = anchor.maxY + 8
        let y: CGFloat
        if below >= space.minY { y = below }
        else if above + height <= space.maxY { y = above }
        else { y = pointer.y < anchor.height / 2 ? space.maxY - height : space.minY }
        setFrame(CGRect(x: round(x), y: round(y), width: width, height: height), display: false)
        destination.frame = CGRect(x: 34, y: 9, width: max(0, width - shortcut - 64), height: 16)
        action.frame = CGRect(x: width - shortcut - 13, y: 8, width: shortcut, height: 18)
        if parent == nil {
            level = pin.level
            pin.addChildWindow(self, ordered: .above)
        }
    }

    func hide() {
        guard let parent else { return }
        marks.removeFromSuperlayer()
        focus.removeFromSuperlayer()
        parent.removeChildWindow(self)
        orderOut(nil)
    }
}
