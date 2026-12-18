import AppKit

final class PinView: NSView {
    // Keep the source coordinate space stable across fractional zoom cycles.
    let imageSize: CGSize
    private enum Gesture {
        // Keep the original mouseDown only while the button is held.
        case pending(CGPoint, CGPoint, NSEvent?)
        case select(TextLayout.Position)
        case link(TextLayout.Position, TextLink, CGPoint, direct: Bool)
        case export(String?)
    }
    private(set) var selectedRects = [CGRect]()
    private var gesture: Gesture?
    private let highlight = CAShapeLayer()
    private let picture = CALayer()
    private var tableHint: TableHint?
    private var corrections = [[CGRect]:String]()
    private var textTracking: NSTrackingArea?
    private var linkStrip: LinkStrip?
    private(set) var layoutText: TextLayout? {
        didSet {
            hideLinks()
            linkStrip = nil
            tableHint = nil
            corrections.removeAll()
            if hasInteractiveText != (textTracking != nil) {
                if let textTracking { removeTrackingArea(textTracking) }
                textTracking = nil
                if hasInteractiveText {
                    let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
                        .mouseEnteredAndExited, .mouseMoved], owner: self)
                    addTrackingArea(area)
                    textTracking = area
                }
                window?.acceptsMouseMovedEvents = hasInteractiveText
            }
            window?.invalidateCursorRects(for: self)
            refreshLinks()
        }
    }
    var hasInteractiveText: Bool { layoutText?.links.isEmpty == false || (window as? Pin)?.tables.isEmpty == false }
    private(set) var selectedText = ""
    private var recognizing = true
    var hasPendingDrag: Bool {
        if case let .pending(a, b, _) = gesture { return a != b }
        return false
    }
    var onNewGesture: (() -> Void)?
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(image: CGImage, size: CGSize) {
        imageSize = size
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        picture.actions = ["contents": NSNull()]
        picture.frame = bounds
        picture.contents = image
        layer?.addSublayer(picture)
        highlight.frame = bounds
        AppColor.accent.observe(self, #selector(refreshAccent))
        refreshAccent()
        highlight.actions = ["path": NSNull()]
        layer?.addSublayer(highlight)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func refreshAccent() {
        highlight.fillColor = AppColor.accent.color.withAlphaComponent(0.36).cgColor
    }
    private var liveDisplay: LiveDisplay?
    var liveImage: CGImage? { liveDisplay?.snapshot() }
    func displayFrame(_ frame: LiveFrame) {
        if liveDisplay == nil { liveDisplay = LiveDisplay() }
        liveDisplay?.show(frame, on: picture)
    }
    func freeze(_ image: CGImage) {
        picture.contents = image
        liveDisplay?.detach()
        liveDisplay = nil
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        hideLinks()
        if hasInteractiveText { window?.acceptsMouseMovedEvents = false }
        super.viewWillMove(toWindow: newWindow)
        if hasInteractiveText { newWindow?.acceptsMouseMovedEvents = true }
    }

    // Single vector image, centered on the grab point. The white outline
    // keeps the black glyph legible on dark screenshots.
    private static let moveCursor: NSCursor = {
        let image = NSImage(size: CGSize(width: 22, height: 22), flipped: false) { _ in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            g.translateBy(x: 11, y: 11)
            g.setLineJoin(.round)
            g.setLineCap(.round)
            for (width, gray) in [(3.4, 1.0), (1.6, 0.0)] {
                g.setLineWidth(width)
                g.setStrokeColor(gray: gray, alpha: 1)
                for _ in 0..<4 {
                    g.move(to: .zero)
                    g.addLine(to: CGPoint(x: 0, y: 9))
                    g.move(to: CGPoint(x: -3, y: 6))
                    g.addLine(to: CGPoint(x: 0, y: 9))
                    g.addLine(to: CGPoint(x: 3, y: 6))
                    g.rotate(by: .pi / 2)
                }
                g.strokePath()
            }
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 11, y: 11))
    }()

    // Reserve a rim in screen points, even when the document is zoomed
    // or scrolled. On thumbnails keep most of each axis available to OCR.
    private var textInterior: CGRect {
        let visible = visibleRect
        guard (window as? Pin)?.locked == false else { return visible }
        let rim = convert(CGSize(width: 5, height: 5), from: nil)
        return visible.insetBy(dx: min(abs(rim.width), visible.width * 0.1),
                               dy: min(abs(rim.height), visible.height * 0.1))
    }

    override func resetCursorRects() {
        let visible = visibleRect
        let interior = textInterior
        if (window as? Pin)?.locked == false {
            addCursorRect(visible, cursor: Self.moveCursor)
            if NSEvent.modifierFlags.contains(.option) { return }
            if recognizing {
                addCursorRect(interior, cursor: .arrow)
                return
            }
        }
        for line in layoutText?.lines ?? [] {
            let area = line.hitArea.intersection(interior)
            if !area.isEmpty { addCursorRect(area, cursor: .iBeam) }
        }
        for link in layoutText?.links ?? [] {
            let area = link.rect.intersection(interior)
            if !area.isEmpty { addCursorRect(area, cursor: .pointingHand) }
        }
    }

    func link(at point: CGPoint) -> TextLink? {
        guard textInterior.contains(point) else { return nil }
        return layoutText?.links.first { $0.rect.contains(point) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        if linkStrip?.selected != true { linkStrip?.hide() }
        tableHint?.leave()
    }
    override func mouseMoved(with event: NSEvent) {
        updateLinks(at: event.locationInWindow, flags: event.modifierFlags)
    }

    func hideLinks() { linkStrip?.hide(); tableHint?.detach() }

    func cancelLinkSelection() -> Bool {
        guard linkStrip?.selected == true else { return false }
        hideLinks()
        return true
    }

    private func showLink(_ link: TextLink, on pin: Pin, select: Bool = false) {
        if linkStrip == nil { linkStrip = LinkStrip() }
        linkStrip?.show(on: pin, link: link, select: select)
    }

    // OCR may finish under a stationary pointer. Avoid showing a strip for
    // a pin covered by another window at that location.
    func refreshLinks() {
        guard hasInteractiveText, let window, window.isVisible else { return }
        if let strip = linkStrip, strip.selected, let pin = window as? Pin {
            strip.place(on: pin)
            return
        }
        let mouse = NSEvent.mouseLocation
        guard window.frame.contains(mouse),
              NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { hideLinks(); return }
        updateLinks(at: window.convertPoint(fromScreen: mouse), flags: NSEvent.modifierFlags)
    }

    private func updateLinks(at location: CGPoint, flags: NSEvent.ModifierFlags) {
        guard linkStrip?.selected != true else { return }
        guard gesture == nil, let pin = window as? Pin, pin.isVisible, !pin.ignoresMouseEvents,
              !pin.reviewing, pin.lens?.active != true, !flags.contains(.option), !flags.contains(.shift)
        else { hideLinks(); return }
        let point = convert(location, from:nil)
        if let link = link(at:point) {
            tableHint?.detach()
            showLink(link,on:pin)
        } else {
            linkStrip?.hide()
            if selectedText.isEmpty, let i = pin.tables.firstIndex(where: { $0.bounds.contains(point) }) {
                if tableHint == nil { tableHint = TableHint() }
                tableHint?.preview(i,on:pin)
            } else if tableHint?.parent != nil { tableHint?.leave() }
        }
    }

    func resetReading() {
        if let pin = window as? Pin {
            pin.endReview()
            pin.tables = []
        }
        recognizing = true
        gesture = nil
        layoutText = nil
        show("", [])
    }
    func finishReading(_ layout: TextLayout?, tables: [TextTable]? = nil) {
        if let pin = window as? Pin {
            pin.endReview()
            pin.tables = tables ?? layout.map(TextTable.detect) ?? []
        }
        recognizing = false
        layoutText = layout
        // Text selection can finish after release. Never start a window move then.
        if case let .pending(start, end, down) = gesture {
            gesture = nil
            if let anchor = layout?.position(at: start) {
                if down != nil { gesture = .select(anchor) }
                extend(from: anchor, to: end)
            } else if let down {
                beginMove(down)
            }
        }
    }

    private func beginMove(_ down: NSEvent) {
        // WindowServer owns motion until release and may consume mouseUp.
        // Never combine its movement with app-side frame updates.
        gesture = nil
        hideLinks()
        guard let pin = window as? Pin, !pin.locked else { return }
        pin.performDrag(with: down)
    }

    private func isCommandClick(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
    }

    override func mouseDown(with event: NSEvent) {
        tableHint?.detach()
        _ = cancelLinkSelection()
        onNewGesture?()
        if window?.isKeyWindow != true { window?.makeKeyAndOrderFront(nil) }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.shift) {
            gesture = .export(nil)
            return
        }
        // Decide at mouse-down. Crossing the rim later must not turn an
        // active text selection into a window drag (or vice versa).
        if event.modifierFlags.contains(.option) || !textInterior.contains(point) {
            beginMove(event)
            return
        }
        let anchor = layoutText?.position(at: point)
        let link = link(at: point)
        let direct = link != nil && isCommandClick(event)
        if !direct, anchor != nil, selectedRects.contains(where: { $0.contains(point) }) {
            gesture = .export(selectedText)
            return
        }
        if !direct && !selectedRects.isEmpty { show("", []) }
        if let anchor, let link {
            gesture = .link(anchor, link, event.locationInWindow, direct: direct)
        } else if let anchor {
            gesture = .select(anchor)
        } else if recognizing {
            gesture = .pending(point, point, event)
        } else {
            beginMove(event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if event.type == .leftMouseDragged { hideLinks() }
        switch gesture {
        case let .pending(start, _, down):
            gesture = .pending(start, convert(event.locationInWindow, from: nil), down)
        case let .link(anchor, _, _, _), let .select(anchor):
            // Dragging back over the original link must not reactivate it.
            gesture = .select(anchor)
            autoscroll(with: event)
            extend(from: anchor, to: convert(event.locationInWindow, from: nil))
        case let .export(text):
            gesture = nil
            dragOut(event, text: text)
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case let .pending(start, _, _) = gesture {
            gesture = .pending(start, convert(event.locationInWindow, from: nil), nil)
            return
        }
        if case .export = gesture { show("", []) }
        if case let .link(anchor, link, start, direct) = gesture {
            let end = event.locationInWindow
            let point = convert(end, from: nil)
            gesture = nil
            if let pin = window as? Pin, hypot(end.x - start.x, end.y - start.y) < 3,
               textInterior.contains(point), link.rect.contains(point) {
                if direct && isCommandClick(event) {
                    hideLinks()
                    openLink(link.url)
                } else if !direct {
                    showLink(link, on: pin, select: true)
                }
                return
            } else {
                extend(from: anchor, to: point)
            }
        }
        if case .select = gesture { mouseDragged(with: event) }
        gesture = nil
        if hasInteractiveText { updateLinks(at: event.locationInWindow, flags: event.modifierFlags) }
    }

    private func extend(from anchor: TextLayout.Position, to point: CGPoint) {
        guard let layoutText, let end = layoutText.position(at: point, clamp: true) else { return }
        let selection = layoutText.selection(from: anchor, to: end)
        show(selection.text, selection.rects)
    }

    func selectText() {
        guard let layoutText else { return }
        show(layoutText.all, layoutText.lines.map(\.rect))
    }

    var allText: String? {
        guard let layoutText else { return nil }
        if corrections.isEmpty { return layoutText.all }
        return corrections[layoutText.lines.map(\.rect)] ?? layoutText.all
    }

    func clearSelection() { show("",[]) }
    func correctSelection(_ value: String) {
        guard !selectedRects.isEmpty else { return }
        corrections[selectedRects] = value
        selectedText = value
    }

    private func show(_ text: String, _ rects: [CGRect]) {
        selectedText = corrections.isEmpty ? text : corrections[rects] ?? text
        selectedRects = rects
        let path = CGMutablePath()
        for rect in rects { path.addRect(rect) }
        highlight.path = path
    }
}
