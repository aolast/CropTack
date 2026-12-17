import AppKit

final class PinView: NSView {
    // Keep the source coordinate space stable across fractional zoom cycles.
    let imageSize: CGSize
    private enum Gesture {
        // Keep the original mouseDown only while the button is held.
        case pending(CGPoint, CGPoint, NSEvent?)
        case select(TextLayout.Position)
        case link(TextLayout.Position, TextLink, CGPoint)
        case export(String?)
    }
    private var selectedRects = [CGRect]()
    private var gesture: Gesture?
    private let highlight = CAShapeLayer()
    private var linkTracking: NSTrackingArea?
    private var linkStrip: LinkStrip?
    private(set) var layoutText: TextLayout? {
        didSet {
            linkStrip?.hide()
            linkStrip = nil
            if hasLinks != (linkTracking != nil) {
                if let linkTracking { removeTrackingArea(linkTracking) }
                linkTracking = nil
                if hasLinks {
                    let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect,
                        .mouseEnteredAndExited, .mouseMoved], owner: self)
                    addTrackingArea(area)
                    linkTracking = area
                }
                window?.acceptsMouseMovedEvents = hasLinks
            }
            window?.invalidateCursorRects(for: self)
            refreshLinks()
        }
    }
    var hasLinks: Bool { layoutText?.links.isEmpty == false }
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
        let picture = CALayer()
        picture.frame = bounds
        picture.contents = image
        layer?.addSublayer(picture)
        highlight.frame = bounds
        highlight.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.36).cgColor
        highlight.actions = ["path": NSNull()]
        layer?.addSublayer(highlight)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        hideLinks()
        if hasLinks { window?.acceptsMouseMovedEvents = false }
        super.viewWillMove(toWindow: newWindow)
        if hasLinks { newWindow?.acceptsMouseMovedEvents = true }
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
        guard opensLinks(NSEvent.modifierFlags) else { return }
        for link in layoutText?.links ?? [] {
            let area = link.rect.intersection(interior)
            if !area.isEmpty { addCursorRect(area, cursor: .pointingHand) }
        }
    }

    private func opensLinks(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .control, .option, .shift]) == .command
    }

    private func link(at point: CGPoint) -> TextLink? {
        layoutText?.links.first { $0.rect.contains(point) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hideLinks() }
    override func mouseMoved(with event: NSEvent) {
        updateLinks(at: event.locationInWindow, flags: event.modifierFlags)
    }

    func hideLinks() { linkStrip?.hide() }

    // OCR may finish under a stationary pointer. Avoid showing a strip for
    // a pin covered by another window at that location.
    func refreshLinks() {
        guard hasLinks, let window, window.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        guard window.frame.contains(mouse),
              NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { hideLinks(); return }
        updateLinks(at: window.convertPoint(fromScreen: mouse), flags: NSEvent.modifierFlags)
    }

    private func updateLinks(at location: CGPoint, flags: NSEvent.ModifierFlags) {
        guard gesture == nil, let pin = window as? Pin, pin.isVisible, !pin.ignoresMouseEvents,
              pin.lens?.active != true, let links = layoutText?.links, !links.isEmpty,
              !flags.contains(.option), !flags.contains(.shift)
        else { hideLinks(); return }
        let point = convert(location, from: nil)
        guard visibleRect.contains(point) else { hideLinks(); return }
        let index = textInterior.contains(point) ? links.firstIndex { $0.rect.contains(point) } : nil
        if linkStrip == nil { linkStrip = LinkStrip(links: links) }
        linkStrip?.show(on: pin, links: links, index: index, command: opensLinks(flags), pointer: location)
    }

    func resetReading() {
        recognizing = true
        gesture = nil
        layoutText = nil
        show("", [])
    }
    func finishReading(_ layout: TextLayout?) {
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

    override func mouseDown(with event: NSEvent) {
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
        if let anchor, opensLinks(event.modifierFlags), let link = link(at: point) {
            gesture = .link(anchor, link, event.locationInWindow)
            return
        }
        if anchor != nil, selectedRects.contains(where: { $0.contains(point) }) {
            gesture = .export(selectedText)
            return
        }
        if !selectedRects.isEmpty { show("", []) }
        if let anchor {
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
        case let .link(anchor, _, _), let .select(anchor):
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
        defer {
            if hasLinks { updateLinks(at: event.locationInWindow, flags: event.modifierFlags) }
        }
        if case let .pending(start, _, _) = gesture {
            gesture = .pending(start, convert(event.locationInWindow, from: nil), nil)
            return
        }
        if case .export = gesture { show("", []) }
        if case let .link(anchor, link, start) = gesture {
            let end = event.locationInWindow
            let point = convert(end, from: nil)
            gesture = nil
            if opensLinks(event.modifierFlags), hypot(end.x - start.x, end.y - start.y) < 3,
               textInterior.contains(point), link.rect.contains(point) {
                openLink(link.url)
            } else {
                extend(from: anchor, to: point)
            }
            return
        }
        if case .select = gesture { mouseDragged(with: event) }
        gesture = nil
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

    private func show(_ text: String, _ rects: [CGRect]) {
        selectedText = text
        selectedRects = rects
        let path = CGMutablePath()
        for rect in rects { path.addRect(rect) }
        highlight.path = path
    }
}
