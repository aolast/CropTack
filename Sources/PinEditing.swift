import AppKit

// Only the inline numeric field needs keyboard access. Tool buttons leave
// the insertion point and keyboard shortcuts in the parent pin.
private final class EditingStrip: KeyPanel {
    override var canBecomeKey: Bool {
        guard let canvas = (parent as? Pin)?.editing?.canvas else { return false }
        return canvas.sizeField != nil || canvas.styleTool.markSize != nil
    }
    override func resignKey() {
        if (firstResponder as? NSTextView)?.isFieldEditor == true { makeFirstResponder(nil) }
        super.resignKey()
    }
}

/// Replaces only the document of the pin's existing scroll view. Its logical
/// points stay independent of both the canvas pixels and viewport magnification.
final class PinEditing: NSView {
    let canvas: Canvas
    let initialFrame: CGRect
    let initialOrigin: CGPoint
    let initialScale: CGFloat
    private let pixelSize: CGFloat
    private(set) var imageSize: CGSize
    private(set) var tools = CaptureTools()
    private let strip = EditingStrip(.zero)

    init(pin: Pin, model: Markup, origin: CGPoint, scale: CGFloat) {
        initialFrame = pin.frame
        initialOrigin = origin
        initialScale = scale
        imageSize = pin.picture.imageSize
        pixelSize = imageSize.width / CGFloat(pin.bitmap.width)
        canvas = Canvas(model)
        if !model.state.marks.isEmpty { canvas.tool = .select }
        super.init(frame: pin.picture.frame)
        bounds = pin.picture.bounds
        addSubview(canvas)
        layoutCanvas()
        strip.becomesKeyOnlyIfNeeded = true
        strip.isOpaque = false
        strip.backgroundColor = .clear
        strip.collectionBehavior = pin.collectionBehavior
        strip.level = pin.level
        strip.contentView?.addSubview(tools)
        configure(pin)
        position(on: pin)
        pin.addChildWindow(strip, ordered: .above)
    }
    required init?(coder: NSCoder) { fatalError() }

    func refreshLanguage(on pin: Pin) {
        tools.removeFromSuperview()
        tools = CaptureTools()
        strip.contentView?.addSubview(tools)
        configure(pin)
        position(on: pin)
    }

    private func configure(_ pin: Pin) {
        tools.drawTool = { [weak canvas] in canvas?.tool = $0 }
        tools.frameStyle = { [weak canvas] in canvas?.setFrameStyle($0) }
        tools.finish = { [weak pin] in pin?.applyEditing() }
        tools.zoom = { [weak pin] in pin?.editZoom($0) }
        tools.choose = { [weak pin] in pin?.editAction($0) }
        canvas.pickedColor = { [weak tools] in tools?.showHex($0) }
        tools.sync(canvas)
    }

    func updateGeometry() -> Bool {
        let output = canvas.model.state.output
        guard canvas.bounds != output else { return false }
        imageSize = CGSize(width: output.width * pixelSize, height: output.height * pixelSize)
        return true
    }

    func layoutCanvas() {
        canvas.frame = bounds
        canvas.bounds = canvas.model.state.output
        if canvas.usesBrush { canvas.window?.invalidateCursorRects(for: canvas) }
        canvas.needsDisplay = true
    }

    // Reserve space only on tall images. A child HUD contains controls alone,
    // never another copy of the image.
    func position(on pin: Pin) {
        guard let area = (pin.screen ?? NSScreen.main)?.visibleFrame else { return }
        let target = tools.place(near: pin.frame, within: area)
        if strip.frame != target { strip.setFrame(target, display: true, animate: false) }
    }

    func detach() {
        canvas.changed = nil
        strip.parent?.removeChildWindow(strip)
        strip.close()
    }
}
