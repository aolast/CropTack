import AppKit

// Keep the image and its controls in separate layers. The reticles never
// enter exported pixels and the action strip can extend beyond a tiny pin.
final class ScanLens: NSView {
    // Passive hints disappearing and returning from an interactive scan have
    // different effects on the underlying capture toolbar.
    enum Outcome { case discarded, dismissed, committed }

    private weak var host: NSView?
    private var job: Task<Void, Never>?
    var isScanning: Bool { job != nil }
    private let board: NSPasteboard
    private var pixels = CGSize.zero
    private var strip: ScanStrip?
    private var badges = [NSButton]()
    private var failed = false
    private var retrySource: (@MainActor () async throws -> CGImage?)?
    private(set) var active: Bool
    private(set) var codes = [ScannedCode]()
    private(set) var index = 0
    var finished: ((Outcome) -> Void)?
    var activated: (() -> Void)?
    var imageFrame: CGRect { didSet { if imageFrame != oldValue { updateGeometry() } } }
    var selected: ScannedCode? { codes.indices.contains(index) ? codes[index] : nil }
    static let accent = NSColor(srgbRed: 1, green: 0.83, blue: 0.12, alpha: 1)

    init(host: NSView, area: CGRect, automatic: Bool, board: NSPasteboard = .general) {
        self.host = host
        self.board = board
        active = !automatic
        imageFrame = CGRect(origin: .zero, size: area.size)
        super.init(frame: area)
        if !automatic { attach() }
    }
    private func attach() {
        wantsLayer = true
        layer?.masksToBounds = true
        host?.addSubview(self, positioned: .above, relativeTo: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var sourceImage: CGImage?
    func showSource(_ image: CGImage) { sourceImage = image; needsDisplay = true }

    func start(_ source: @escaping @MainActor () async throws -> CGImage?) {
        let auto = !active
        failed = false
        if !auto { retrySource = source }
        job = Task(priority: auto ? .utility : .userInitiated) { [weak self] in
            do {
                if auto { try await Task.sleep(for: AutomaticScan.delay) }
                guard let image = try await source() else { throw CancellationError() }
                try Task.checkCancellation()
                let result = try await BarcodeReader.shared.scan(image, automatic: auto)
                guard !Task.isCancelled, let self else { return }
                pixels = CGSize(width: image.width, height: image.height)
                codes = result
                if !result.isEmpty { retrySource = nil }
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed = true
            }
            guard let self else { return }
            job = nil
            if auto && codes.isEmpty { finish(.discarded); return }
            if auto { attach() }
            if let visible = codes.indices.first(where: { bounds.intersects(box($0)) }) { index = visible }
            refreshLanguage()
            if active { reveal() }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.16
                layer?.add(fade, forKey: "focus")
            }
        }
        if active { refreshStrip() }
    }

    func retry() {
        guard active, !isScanning, codes.isEmpty, let retrySource else { return }
        start(retrySource)
    }

    func dismiss() { finish(active ? .dismissed : .discarded) }

    func finish(_ outcome: Outcome) {
        job?.cancel()
        job = nil
        strip?.detach()
        strip = nil
        removeFromSuperview()
        let callback = finished
        finished = nil
        activated = nil
        retrySource = nil
        sourceImage = nil
        callback?(outcome)
    }

    func box(_ i: Int) -> CGRect {
        let r = topDown(codes[i].bounds, height: pixels.height)
        return r.applying(
            CGAffineTransform(scaleX: imageFrame.width / pixels.width, y: imageFrame.height / pixels.height)
        )
        .offsetBy(dx: imageFrame.minX, dy: imageFrame.minY)
    }

    func refreshLanguage() {
        if badges.count != codes.count { buildBadges() }
        for (i, code) in codes.enumerated() {
            badges[i].setAccessibilityLabel(L10n.codeChoice(String(i + 1), String(codes.count), code.kind, code.value))
        }
        refreshStrip()
    }

    private func buildBadges() {
        badges.forEach { $0.removeFromSuperview() }
        badges = codes.enumerated().map { i, code in
            let b = NSButton()
            b.tag = i
            b.target = self
            b.action = #selector(pick(_:))
            b.isBordered = false
            b.image = NSImage(
                systemSymbolName: code.qr ? "qrcode.viewfinder" : "barcode.viewfinder",
                accessibilityDescription: code.kind)
            b.symbolConfiguration = .init(pointSize: 14, weight: .bold)
            b.imagePosition = .imageOnly
            b.contentTintColor = .black
            b.wantsLayer = true
            b.layer?.backgroundColor = Self.accent.cgColor
            b.layer?.cornerRadius = 13
            b.layer?.shadowOpacity = 0.32
            b.layer?.shadowRadius = 3
            b.layer?.shadowOffset = .init(width: 0, height: -1)
            b.toolTip = code.value
            addSubview(b)
            return b
        }
    }

    func refreshStrip() {
        if active {
            if strip == nil { strip = ScanStrip(self) }
            let status = isScanning ? L10n.scanningCodes : failed ? L10n.scanFailed : L10n.noCodes
            strip?.configure(status: status)
        }
        updateGeometry()
    }

    private func updateGeometry() {
        for (i, button) in badges.enumerated() {
            let r = box(i)
            button.isHidden = !bounds.intersects(r) || (active && i == index)
            let outside = r.maxX + 35 < bounds.maxX
            let x = max(0, min(bounds.width - 26, outside ? r.maxX + 9 : r.maxX - 26))
            let y = max(0, min(bounds.height - 26, outside ? r.maxY - 22 : r.maxY + 8))
            button.frame = CGRect(x: x.rounded(), y: y.rounded(), width: 26, height: 26)
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        guard let strip, let window else { return }
        var target = selected == nil ? bounds : box(index).intersection(bounds)
        if target.isNull { target = bounds }
        strip.place(
            on: window, near: window.convertToScreen(convert(target, to: nil)),
            avoiding: codes.indices.filter { $0 != index }.map { window.convertToScreen(convert(box($0), to: nil)) })
    }

    override func draw(_ dirtyRect: NSRect) {
        if let sourceImage { NSGraphicsContext.current?.cgContext.draw(sourceImage, in: bounds) }
        guard active, selected != nil else { return }
        let shade = NSBezierPath(rect: bounds)
        shade.windingRule = .evenOdd
        for i in codes.indices {
            let r = box(i).insetBy(dx: -6, dy: -6)
            shade.appendRoundedRect(r, xRadius: 8, yRadius: 8)
        }
        NSColor.black.withAlphaComponent(0.28).setFill()
        shade.fill()
        for i in codes.indices {
            let r = box(i).insetBy(dx: -6, dy: -6).intersection(bounds.insetBy(dx: 3, dy: 3))
            guard !r.isNull, min(r.width, r.height) > 10 else { continue }
            let size = min(21, min(r.width, r.height) * 0.28)
            let path = NSBezierPath()
            for sx: CGFloat in [-1, 1] {
                for sy: CGFloat in [-1, 1] {
                    let x = sx > 0 ? r.minX : r.maxX, y = sy > 0 ? r.minY : r.maxY
                    path.move(to: CGPoint(x: x + sx * size, y: y))
                    path.appendArc(
                        from: CGPoint(x: x, y: y), to: CGPoint(x: x, y: y + sy * size), radius: min(8, size * 0.75))
                    path.line(to: CGPoint(x: x, y: y + sy * size))
                }
            }
            path.lineCapStyle = .round
            path.lineWidth = i == index ? 5 : 3.5
            NSColor.black.withAlphaComponent(0.28).setStroke()
            path.stroke()
            path.lineWidth -= 2
            (i == index ? Self.accent : NSColor.white).setStroke()
            path.stroke()
        }
    }

    override func resetCursorRects() {
        for b in badges where !b.isHidden { addCursorRect(b.frame, cursor: .pointingHand) }
        if active {
            for i in codes.indices where i != index && box(i).intersects(bounds) {
                addCursorRect(box(i).intersection(bounds), cursor: .pointingHand)
            }
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let host = superview else { return nil }
        let p = convert(point, from: host)
        guard bounds.contains(p) else { return nil }
        for b in badges where !b.isHidden && b.frame.contains(p) { return b }
        return active ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = codes.indices.first(where: { box($0).insetBy(dx: -5, dy: -5).contains(p) }) {
            select(i)
        } else {
            dismiss()
        }
    }
    override func rightMouseDown(with event: NSEvent) { dismiss() }
    @objc private func pick(_ sender: NSButton) { select(sender.tag) }

    func activateResults() -> Bool {
        guard selected != nil else { return false }
        select(index)
        return true
    }

    func select(_ i: Int) {
        guard codes.indices.contains(i) else { return }
        index = i
        if !active {
            active = true
            activated?()
        }
        refreshStrip()
        reveal()
    }

    private func reveal() {
        guard selected != nil, let pin = window as? Pin else { return }
        let r = box(index)
        if !bounds.contains(r) {
            pin.picture.scrollToVisible(convert(r.insetBy(dx: -14, dy: -14), to: pin.picture))
        }
    }
    func step(_ offset: Int) {
        if !codes.isEmpty { select((index + offset + codes.count) % codes.count) }
    }
    func copy(all: Bool = false) {
        guard let selected else { return }
        var seen = Set<String>()
        let value =
            all ? codes.map(\.value).filter { seen.insert($0).inserted }.joined(separator: "\n") : selected.value
        board.clearContents()
        board.setString(value, forType: .string)
        finish(.committed)
    }
    func open() {
        guard let url = selected?.website else { return }
        finish(.committed)
        NSWorkspace.shared.open(url)
    }
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if flags == .command, event.keyCode == 11 {
            if active { dismiss(); return true }
            return activateResults()
        }
        guard active else { return false }
        switch event.keyCode {
        case 53: dismiss()
        case 48: step(flags.contains(.shift) ? -1 : 1)
        case 123, 126: step(-1)
        case 124, 125: step(1)
        case 36, 76: copy()
        case 8 where flags == .command || flags == [.command, .shift]:
            if !copySelectedText(flags) { copy(all: flags.contains(.shift)) }
        default: return false
        }
        return true
    }

    private func copySelectedText(_ flags: NSEvent.ModifierFlags) -> Bool {
        guard flags == .command, let text = strip?.selectedText else { return false }
        board.clearContents()
        board.setString(text, forType: .string)
        return true
    }
}
