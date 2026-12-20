import AppKit

class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
    init(_ frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        animationBehavior = .none
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
    }
}

final class SelectionView: NSView {
    let snapshot: CGImage
    let finish: (SelectionView, CGRect?) -> Void
    private var start: CGPoint?
    private(set) var selection = CGRect.zero
    private var aids: SelectionAids!
    private var sizePanel: SizeEditor?
    private var fixed = false
    private var grip: (Int,Int)?
    private var initialRect = CGRect.zero
    private var trace = CurveTrace()
    private var circles = CircleDetector()
    private var points = [CGPoint]()
    var cropOutline: [CGPoint] { rounded ? points : [] }
    private var limit: CGRect { localWindow.isNull ? bounds : localWindow }
    private func snap(_ p: CGPoint) -> CGPoint {
        CGPoint(x:(p.x*scale).rounded()/scale,y:(p.y*scale).rounded()/scale)
    }
    private let conciseHints = UserDefaults.standard.bool(forKey: "conciseHints")
    private let shade = CAShapeLayer()
    private let outline = CAShapeLayer()

    init(_ frame: CGRect, image: CGImage, finish: @escaping (SelectionView, CGRect?) -> Void) {
        self.snapshot = image
        self.finish = finish
        super.init(frame: CGRect(origin: .zero, size: frame.size))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        wantsLayer = true
        let background = CALayer()
        background.frame = bounds
        let scale = CGFloat(image.width) / bounds.width
        background.contentsScale = scale
        background.contentsGravity = .resize
        background.contents = image
        layer?.addSublayer(background)
        let style = CapturePreferences.load()
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(style.shade).cgColor
        shade.path = CGPath(rect: bounds, transform: nil)
        outline.strokeColor = AppColor.accent.color.cgColor
        outline.fillColor = nil
        outline.lineWidth = style.border
        for shape in [shade, outline] {
            shape.frame = bounds
            shape.contentsScale = scale
            layer?.addSublayer(shape)
        }
        let overlay = CALayer()
        overlay.frame = bounds
        layer?.addSublayer(overlay)
        aids = SelectionAids(image:image, bounds:bounds, host:overlay, style:style)
        AppColor.accent.observe(self, #selector(refreshAccent))
        addTrackingArea(NSTrackingArea(rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate], owner: self))
    }
    @objc private func refreshAccent() {
        outline.strokeColor = AppColor.accent.color.cgColor
        aids.refreshAccent()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var mode = CaptureMode.area
    private var candidates = [TargetWindow]()
    private(set) var target: TargetWindow?
    private var localWindow = CGRect.null
    private var precise = false
    private var waiting = false
    private var scale: CGFloat { CGFloat(snapshot.width) / bounds.width }
    private let hint = SelectionLabel(digits: false)
    private var displayedSize = CGSize.zero
    private let dimensions = SelectionLabel(digits: true)

    private var smart = false
    private var regions: RegionMap?
    private var contours: Contours?
    private var picker = ElementPicker()
    private var detectControls = false
    private var axTask: Task<Void, Never>?
    private var axPoint: CGPoint?
    private var axPID: pid_t?
    private var axFrames = [CGRect]()
    private var rounded = false
    private var detectedRadius: CGFloat = 0
    var cropRadius: CGFloat { rounded ? detectedRadius : 0 }
    private var hoverTask: Task<Void, Never>?
    private var hoverPoint: CGPoint?
    private var mapReady = false
    private var smartClick = false
    private var pendingClick: (CGPoint, NSEvent)?
    private var fallback: CaptureAction = .pin
    private(set) var action: CaptureAction = .pin
    private var tools: CaptureTools?
    var record: ((CGRect) -> Void)?
    var preferRecording = false
    private var recordable: Bool {
        record != nil && canvas == nil && loadingWindow == nil && cropOutline.isEmpty && cropRadius == 0 && mode != .scroll
    }
    private func requestRecording() {
        guard waiting, recordable, let window, !selection.isEmpty else {
            hint.stringValue = L10n.movieRectangle
            positionHint(important: true)
            return
        }
        record?(window.convertToScreen(selection))
    }
    private(set) var lens: ScanLens?
    private var canvas: Canvas?
    private var loadingWindow: Task<Void,Never>?
    var markedDocument: Markup? {
        guard let canvas else { return nil }
        let state = canvas.model.state
        guard !state.marks.isEmpty || state.frame != .none ||
                state.crop.size != CGSize(width: canvas.model.original.width, height: canvas.model.original.height)
        else { return nil }
        return canvas.model
    }
    static func showsToolbar(_ mode: CaptureMode, preferences: UserDefaults = .standard) -> Bool {
        mode != .scroll && !preferences.bool(forKey:"disableCaptureTools")
    }

    // MARK: - Session setup and teardown

    func configure(_ mode: CaptureMode, candidates: [TargetWindow], precise: Bool,
                   smart: Bool = false, fallback: CaptureAction = .pin,
                   controls: Bool = false, rounded: Bool = false) {
        stopScan()
        stopDrawing()
        self.rounded = rounded
        waiting = false
        fixed = false
        localWindow = .null
        selection = .zero
        start = nil
        grip = nil
        points = []
        tools?.isHidden = true
        self.detectControls = controls && smart && AXIsProcessTrusted()
        self.smart = smart
        self.fallback = fallback
        self.action = fallback
        self.mode = mode
        self.candidates = candidates
        self.precise = precise
        if hint.superview == nil {
            addSubview(hint)
            addSubview(dimensions)
        }
        dimensions.isHidden = true
        dimensions.toolTip = L10n.editSize
        updateHint()
        hover(window?.mouseLocationOutsideOfEventStream ?? .zero)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let sizePanel { return sizePanel.hitTest(point) ?? self }
        if lens?.active != true, let tools, !tools.isHidden, let hit = tools.hitTest(point) { return hit }
        if let hit = lens?.hitTest(point) { return hit }
        if lens?.active == true { return self }
        if let canvas, canvas.frame.contains(point) { return canvas.hitTest(point) ?? canvas }
        return bounds.contains(point) ? self : nil
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelDetection() }
        super.viewWillMove(toWindow: newWindow)
    }
    func cancelDetection() {
        stopScan()
        loadingWindow?.cancel()
        loadingWindow = nil
        resetAccess()
        hoverTask?.cancel()
        hoverTask = nil
        pendingClick = nil
        hoverPoint = nil
    }
    func renderFailed() {
        hint.stringValue = L10n.renderError
        positionHint(important: true)
    }
    func choose(_ action: CaptureAction) {
        guard loadingWindow == nil || action == .cancel else { return }
        canvas?.finishEditing(commit: action != .cancel)
        self.action = action
        finish(self, action == .cancel ? nil : selection)
    }

    func liveRegion(in frame: CGRect) -> LiveRegion? {
        guard mode == .area, cropOutline.isEmpty, cropRadius == 0 else { return nil }
        // Our own windows are omitted from the window picker. Don't silently
        // attach a screenshot of another pin to the app underneath it.
        if !UserDefaults.standard.bool(forKey: "excludePins"),
           NSApp.windows.contains(where: { $0.isVisible && !($0.contentView is SelectionView)
               && !($0 is PinShadow) && $0.frame.intersects(frame) }) { return nil }
        return LiveRegion(area: frame, candidates: candidates)
    }

    // MARK: - Inline barcode scanning

    private func stopScan() {
        lens?.finish(.discarded)
    }

    private func focusScan() {
        tools?.isHidden = true
        hint.isHidden = true
        dimensions.isHidden = true
        outline.isHidden = true
        aids.update(nil,selection:selection,adjusting:false,showHandles:false)
        window?.makeFirstResponder(self)
    }

    // Explicit scans, annotations and the final export share pixel rounding and masks.
    func selectionCrop(_ rect: CGRect) -> CaptureCrop? {
        extractCrop(snapshot, rect: rect, size: bounds.size, radius: cropRadius, outline: cropOutline)
    }

    private func scanCodes(automatic:Bool) {
        guard waiting, mode != .scroll, !selection.isEmpty else { return }
        if !automatic, lens?.activateResults() == true { return }
        stopScan()
        let view = ScanLens(host:self,area:previewRect,automatic:automatic)
        lens = view
        view.activated = { [weak self] in self?.focusScan() }
        view.finished = { [weak self] outcome in
            guard let self else { return }
            lens = nil
            switch outcome {
            case .discarded: return
            case .committed: finish(self, nil); return
            case .dismissed: break
            }
            outline.isHidden = false
            drawSelection()
            aids.update(nil,selection:selection,adjusting:false,showHandles:!fixed && canvas == nil)
            showTools(suggest:false)
            updateHint()
            window?.makeFirstResponder(self)
        }
        if !automatic { focusScan() }
        view.start { [weak self,weak view] in
            guard let self else { return nil }
            if let canvas { return canvas.model.render() }
            if let target, let window {
                let source = try await WindowSource(target,area:window.convertToScreen(selection))
                try Task.checkCancellation()
                let image = try await source.take()
                try Task.checkCancellation()
                view?.showSource(image)
                return image
            }
            if automatic {
                let pixels = topDown(selection,height:bounds.height).applying(CGAffineTransform(scaleX:scale,y:scale))
                return snapshot.cropping(to:pixels.integral)
            }
            return selectionCrop(selection)?.image
        }
    }

    // MARK: - Confirmation and hints

    private func confirm(_ event: NSEvent) {
        guard selection.width >= 3, selection.height >= 3 else { return }
        if precise || fixed || event.modifierFlags.contains(.shift) {
            waiting = true
            aids.update(nil,selection:selection,adjusting:false,showHandles:!fixed)
            showTools()
            updateHint()
            updatePointer(at: event.locationInWindow)
        } else { choose(fallback) }
    }
    private func updateHint() {
        if loadingWindow != nil { hint.stringValue = L10n.preparingWindow }
        else if let canvas {
            if canvas.input != nil { hint.stringValue = L10n.textEntryHint }
            else if canvas.tool == .select { hint.stringValue = L10n.pointerHint }
            else if !canvas.hasSelection && canvas.usesBrush { hint.stringValue = L10n.straightStrokeHint }
            else if canvas.tool == .number { hint.stringValue = L10n.numberHint }
            else if canvas.tool == .crop || (canvas.tool.isEffect && !canvas.hasSelection) { hint.stringValue = L10n.squareHint }
            else if canvas.drawingShape == .rectangle || canvas.drawingShape == .ellipse { hint.stringValue = L10n.boxHint }
            else if canvas.isTextStyle { hint.stringValue = L10n.textBoxHint }
            else if canvas.drawingShape == .polygon { hint.stringValue = L10n.polygonHint }
            else if canvas.drawingShape == .freeform { hint.stringValue = L10n.freeformHint }
            else if canvas.pathRoute == .polyline && !canvas.hasSelection { hint.stringValue = L10n.polylineHint }
            else if canvas.pathRoute == .curve && canvas.hasSelection { hint.stringValue = L10n.curveHint }
            else if canvas.pathRoute != nil && !canvas.hasSelection { hint.stringValue = L10n.linePlacementHint }
            else if let mark = canvas.selectedMark {
                hint.stringValue = mark.hasEndpoints ? L10n.endpointHint : L10n.markHint
            } else { hint.stringValue = L10n.inlineHelp }
        }
        else if preferRecording { hint.stringValue = L10n.movieChoose }
        else if fixed { hint.stringValue = L10n.fixedHelp }
        else if !points.isEmpty && mode == .area { hint.stringValue = rounded ? L10n.shapeHelp : L10n.outlineHelp }
        else if !waiting && detectedRadius > 0 && mode == .area {
            hint.stringValue = rounded ? L10n.roundHelp : L10n.rectHelp
        } else if waiting { hint.stringValue = mode == .scroll ? L10n.fineHelp : L10n.preciseHelp }
        else if mode == .scroll { hint.stringValue = localWindow.isNull ? L10n.scrollChoose : L10n.scrollArea }
        else { hint.stringValue = mode == .window ? L10n.windowHelp : (smart ? L10n.smartHelp : L10n.quickHelp) }
        positionHint(important: loadingWindow != nil)
    }

    private func positionHint(important: Bool = false) {
        guard sizePanel == nil else { return }
        if conciseHints && !important && mode == .area && !fixed && loadingWindow == nil &&
            points.isEmpty && detectedRadius == 0 && canvas?.placingPoints != true && canvas?.input == nil {
            hint.isHidden = true
            return
        }
        let bar = tools.flatMap { $0.isHidden ? nil : $0.frame.insetBy(dx: -6, dy: -6) } ?? .zero
        let top = bounds.maxY - hint.frame.height
        let selected = previewRect
        var fallback: CGRect?
        let x = floor(bounds.midX - hint.frame.width / 2)
        for y in [CGFloat(40), top - 40, 8, top - 8] {
            let candidate = CGRect(origin: CGPoint(x: x, y: y), size: hint.frame.size)
            if candidate.intersects(bar) ||
                (!dimensions.isHidden && candidate.intersects(dimensions.frame)) { continue }
            if candidate.intersects(selected) {
                if fallback == nil { fallback = candidate }
                continue
            }
            if hint.frame != candidate { hint.frame = candidate }
            hint.isHidden = false
            return
        }
        if let fallback, important || !waiting || mode == .scroll {
            hint.frame = fallback
            hint.isHidden = false
        } else {
            hint.isHidden = true
        }
    }

    // MARK: - Hover and element detection

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        updatePointer(at: event.locationInWindow)
        hover(event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
        updatePointer(at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        updatePointer(at: event.locationInWindow, moving: true)
    }

    // AppKit may request a cursor update after a move or release. Use the same
    // hit test as mouseDown, without restarting hover detection on those events.
    private func updatePointer(at p: CGPoint, moving: Bool = false) {
        guard sizePanel == nil else { return }
        if let canvas, canvas.drawingBrush || canvas.drawingCursorPoint != nil {
            canvas.markCursor(at: canvas.convert(p, from: self))?.set()
            return
        }
        if let grip {
            handleCursor(grip, dragging: true).set()
            return
        }
        if start != nil { NSCursor.crosshair.set(); return }
        if let hit = lens?.hitTest(p) {
            (hit is NSButton ? NSCursor.pointingHand : .arrow).set()
            return
        }
        if lens?.active == true { NSCursor.arrow.set(); return }
        if let tools, !tools.isHidden, tools.frame.contains(p) {
            NSCursor.arrow.set()
            return
        }
        if let canvas, let cursor = canvas.markCursor(at: canvas.convert(p, from: self)) {
            cursor.set()
            return
        }
        if canvas != nil || loadingWindow != nil {
            (previewRect.contains(p) && canvas?.tool != .select ? NSCursor.crosshair : .arrow).set()
            return
        }
        if mode == .area && !dimensions.isHidden && dimensions.frame.contains(p) {
            if moving { aids.update(nil, selection:selection, adjusting:false, showHandles:waiting && !fixed) }
            NSCursor.pointingHand.set()
            return
        }
        if waiting {
            let edge = handle(at: p)
            if moving {
                let near = edge.map { $0 != (0, 0) } ?? false
                aids.update(near ? p : nil, selection:selection, adjusting:near, showHandles:!fixed)
            }
            (edge.map { handleCursor($0, dragging: false) } ?? .crosshair).set()
        } else {
            NSCursor.crosshair.set()
            guard moving else { return }
            if mode == .area || !localWindow.isNull {
                aids.update(p,selection:selection,adjusting:false,showHandles:false)
            }
            hover(p)
        }
    }
    override func mouseExited(with event: NSEvent) {
        aids.update(nil,selection:selection,adjusting:false,showHandles:waiting && !fixed)
    }
    private func prepareRegions() {
        guard hoverTask == nil, !mapReady else { return }
        // One immutable snapshot per screen. A move only changes the pending point.
        hoverTask = Task.detached(priority: .userInitiated) { [weak self, snapshot] in
            guard !Task.isCancelled else { return }
            let map = RegionMap(snapshot)
            guard !Task.isCancelled else { return }
            let shapes = map.map(Contours.init)
            await self?.installRegions(map, shapes)
        }
    }
    private func installRegions(_ map: RegionMap?, _ shapes: Contours?) {
        guard !Task.isCancelled else { return }
        hoverTask = nil
        regions = map
        contours = shapes
        mapReady = true
        guard mode == .area, smart, start == nil, !waiting else { return }
        if let (point, event) = pendingClick {
            pendingClick = nil
            hover(point)
            confirm(event)
        } else if let hoverPoint { hover(hoverPoint) }
    }
    private func hover(_ point: CGPoint) {
        guard start == nil, !waiting, sizePanel == nil, pendingClick == nil, localWindow.isNull,
              let window, mode != .area || smart else { return }
        hoverPoint = point
        let global = window.convertPoint(toScreen: point)
        let candidate = bounds.contains(point) ? candidates.first {
            (!$0.isDock || mode == .area) && $0.frame.contains(global)
        } : nil
        let area = candidate.map { window.convertFromScreen($0.frame).intersection(bounds) } ?? .zero
        target = mode == .area ? nil : candidate
        guard mode == .area && bounds.contains(point) else {
            picker.reset()
            applyBox(ElementBox(rect: area))
            return
        }
        guard mapReady else { prepareRegions(); return }
        if detectControls { requestControls(at: point, global: global, pid: candidate?.pid) }
        let pane = area.isEmpty || candidate?.isDock == true ? area :
            regions?.panel(at: point, in: area, bounds: bounds) ?? area
        let circle = regions.flatMap { circles.find($0, at: point, bounds: bounds) }
        var shapes = contours?.boxes(at: point, bounds: bounds) ?? []
        if circle == nil, let map = regions, !shapes.contains(where: { $0.rect.width < 100 && $0.rect.height < 100 && $0.radius > 0 }),
           let curve = trace.find(map, at: point, bounds: bounds) {
            shapes.removeAll { $0.rect.approximately(curve.rect, tolerance: 4) && $0.radius == 0 }
            shapes.insert(curve,at:0)
        }
        let box = picker.resolve(at: point, bounds: bounds, window: area, pane: pane,
                                 shapes: shapes,
                                 accessible: axFrames, image: snapshot, circle: circle)
        applyBox(box ?? ElementBox(rect: .zero))
    }

    private func resetAccess() {
        axTask?.cancel()
        axTask = nil
        axFrames = []
        axPoint = nil
        axPID = nil
    }
    private func requestControls(at point: CGPoint, global: CGPoint, pid: pid_t?) {
        if axPID != pid { resetAccess() }
        guard let pid, let height = NSScreen.screens.first?.frame.height else { return }
        if let axPoint, abs(axPoint.x-point.x) < 4 && abs(axPoint.y-point.y) < 4 { return }
        axPID = pid
        axPoint = point
        axTask?.cancel()
        let position = CGPoint(x: global.x, y: height-global.y)
        axTask = Task { [weak self] in
            // Coalesce remote AX requests only. Pixel matching stays synchronous.
            do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
            let frames = await ElementAccess.shared.frames(pid: pid, point: position)
            guard !Task.isCancelled, let self, let window, mode == .area,
                  let latest = hoverPoint, start == nil, !waiting else { return }
            axFrames = frames.map { window.convertFromScreen(topDown($0, height: height)) }
            hover(latest)
        }
    }
    private func applyBox(_ box: ElementBox) {
        guard selection != box.rect || detectedRadius != box.radius || points != box.outline else { return }
        let changed = (detectedRadius > 0) != (box.radius > 0) || points.isEmpty != box.outline.isEmpty
        points = box.outline
        detectedRadius = box.radius
        selection = box.rect
        if changed { updateHint() }
        drawSelection()
    }
    override func scrollWheel(with event: NSEvent) {
        if sizePanel == nil, lens?.active != true, tools?.handlePenWheel(event) == true { return }
        guard smart, mode == .area, start == nil, !waiting, sizePanel == nil, pendingClick == nil,
              event.momentumPhase.isEmpty else { return }
        if event.phase == .began || event.phase == .cancelled { picker.beginGesture() }
        let motion = WheelMotion(event)
        guard !motion.horizontal, event.phase != .cancelled else { return }
        let point = event.locationInWindow
        hover(point)
        picker.step(motion.delta, precise: motion.precise, at: point)
        if let box = picker.current { applyBox(box) }
    }

    // MARK: - Dragging and resizing

    private func handle(at p: CGPoint) -> (Int,Int)? {
        guard waiting, !selection.isEmpty, selection.insetBy(dx:-6,dy:-6).contains(p) else { return nil }
        if fixed { return (0,0) }
        func side(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> Int {
            if min(abs(v-a),abs(v-b)) > 6 { return 0 }
            return abs(v-a) < abs(v-b) ? -1 : 1
        }
        return (side(p.x,selection.minX,selection.maxX),side(p.y,selection.minY,selection.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        if lens?.active == true { lens?.dismiss(); return }
        stopScan()
        if sizePanel != nil { closeSize(); return }
        if canvas != nil || loadingWindow != nil { return }
        let p = event.locationInWindow
        if mode == .area, !dimensions.isHidden, dimensions.frame.contains(p) { requestSize(useSelection:true); return }
        if let handle = handle(at:p) {
            grip = handle
            handleCursor(handle, dragging: true).set()
            initialRect = selection
            start = snap(p)
            tools?.isHidden = true
            if mode != .scroll { target = nil }
            return
        }
        if fixed { return }
        if mode != .area && localWindow.isNull {
            waiting = false
            tools?.isHidden = true
            hover(p)
            return
        }
        guard limit.contains(p) else { return }
        pendingClick = nil
        smartClick = smart && !waiting && mode == .area
        waiting = false
        tools?.isHidden = true
        updateHint()
        start = snap(p)
        NSCursor.crosshair.set()
        aids.update(p,selection:.zero,adjusting:true,showHandles:false)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = snap(event.locationInWindow)
        let box = limit
        if let (x,y) = grip {
            let dx = end.x-start.x, dy = end.y-start.y, a = initialRect
            if x == 0 && y == 0 {
                selection.origin = CGPoint(x:max(box.minX,min(a.minX+dx,box.maxX-a.width)),
                                           y:max(box.minY,min(a.minY+dy,box.maxY-a.height)))
            } else {
                let minSide = min(3, a.width, a.height)
                let left = x < 0 ? max(box.minX,min(a.maxX-minSide,a.minX+dx)) : a.minX
                let right = x > 0 ? min(box.maxX,max(a.minX+minSide,a.maxX+dx)) : a.maxX
                let bottom = y < 0 ? max(box.minY,min(a.maxY-minSide,a.minY+dy)) : a.minY
                let top = y > 0 ? min(box.maxY,max(a.minY+minSide,a.maxY+dy)) : a.maxY
                selection = CGRect(x:left,y:bottom,width:right-left,height:top-bottom)
            }
        } else {
            if detectedRadius > 0 || !points.isEmpty { detectedRadius = 0; points = []; updateHint() }
            picker.reset()
            selection = CGRect(x:start.x,y:start.y,width:end.x-start.x,height:end.y-start.y)
                .standardized.intersection(box)
        }
        drawSelection()
        aids.update(end,selection:selection,adjusting:true,showHandles:grip != nil && !fixed)
    }

    // MARK: - Selection dimensions

    private func dismissSizeEditor() {
        sizePanel?.removeFromSuperview()
        sizePanel = nil
        window?.makeFirstResponder(self)
        dimensions.isHidden = selection.isEmpty
    }

    private func closeSize() {
        dismissSizeEditor()
        updateHint()
        if waiting {
            aids.update(nil, selection: selection, adjusting: false, showHandles: !fixed)
            showTools()
        }
        if let window { updatePointer(at: window.mouseLocationOutsideOfEventStream) }
    }

    func requestSize(useSelection: Bool = false) {
        guard mode == .area, start == nil, sizePanel == nil, canvas == nil, loadingWindow == nil else { return }
        stopScan()
        let inline = (waiting || useSelection) && !selection.isEmpty
        let maximum = CGSize(width: snapshot.width, height: snapshot.height)
        let prefs = UserDefaults.standard
        let size: CGSize
        if inline {
            size = CGSize(width: (selection.width * scale).rounded(), height: (selection.height * scale).rounded())
        } else {
            let w = prefs.integer(forKey: "fixedWidth"), h = prefs.integer(forKey: "fixedHeight")
            size = CGSize(width: min(snapshot.width, w > 0 ? w : 800), height: min(snapshot.height, h > 0 ? h : 600))
        }
        let editor = SizeEditor(size: size, maximum: maximum, scale: scale, inline: inline, locked: !inline || fixed)
        editor.place(at: dimensions.frame, selection: selection, within: bounds)
        editor.cancel = { [weak self] in self?.closeSize() }
        let center = inline ? CGPoint(x: selection.midX, y: selection.midY) : nil
        editor.submit = { [weak self, weak editor] value in
            guard let self, let editor else { return }
            prefs.set(Int(value.width), forKey: "fixedWidth")
            prefs.set(Int(value.height), forKey: "fixedHeight")
            dismissSizeEditor()
            placeSize(value, centeredAt: center, locked: editor.locksSize)
        }
        tools?.isHidden = true
        aids.update(nil, selection: selection, adjusting: false, showHandles: false)
        dimensions.isHidden = true
        hint.isHidden = true
        addSubview(editor)
        sizePanel = editor
        editor.focus()
    }

    func placeSize(_ pixels: CGSize, centeredAt point: CGPoint? = nil, locked: Bool = true) {
        guard mode == .area, pixels.width >= 1, pixels.height >= 1,
              pixels.width <= CGFloat(snapshot.width), pixels.height <= CGFloat(snapshot.height) else { return }
        let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        let center = point ?? (waiting ? CGPoint(x: selection.midX, y: selection.midY) : CGPoint(x: bounds.midX, y: bounds.midY))
        let origin = snap(CGPoint(x: max(0, min(bounds.width - size.width, center.x - size.width / 2)),
                                  y: max(0, min(bounds.height - size.height, center.y - size.height / 2))))
        let next = CGRect(origin: origin, size: size)
        if next != selection { points = []; detectedRadius = 0 }
        selection = next
        fixed = locked
        waiting = true
        target = nil
        updateHint()
        drawSelection()
        aids.update(nil, selection: selection, adjusting: false, showHandles: !fixed)
        showTools()
        if let window { updatePointer(at: window.mouseLocationOutsideOfEventStream) }
    }

    // MARK: - Toolbar and inline annotations

    func refreshLanguage() {
        lens?.refreshLanguage()
        dimensions.toolTip = L10n.editSize
        displayedSize = .zero
        let showing = tools?.isHidden == false
        tools?.removeFromSuperview()
        tools = nil
        if lens?.active == true { return }
        drawSelection()
        updateHint()
        if showing { showTools(suggest: false) }
    }

    private func showTools(suggest:Bool = true) {
        guard mode != .scroll else { return }
        let pixels = CGSize(width: selection.width * scale, height: selection.height * scale)
        if suggest, !preferRecording, target == nil, canvas == nil, cropOutline.isEmpty, cropRadius == 0,
           AutomaticScan.allows(pixels) {
            scanCodes(automatic: true)
        } else { stopScan() }
        if tools == nil {
            let bar = CaptureTools(defaultAction:fallback, recording: record != nil, preferRecording: preferRecording)
            bar.record = { [weak self] in self?.requestRecording() }
            bar.choose = { [weak self] in self?.choose($0) }
            bar.drawTool = { [weak self] in self?.activateTool($0) }
            bar.frameStyle = { [weak self] style in
                if let canvas = self?.canvas { canvas.setFrameStyle(style) }
                else if style != .none { self?.activateTool(.select, frameStyle: style) }
            }
            tools = bar
            addSubview(bar)
        }
        tools?.sync(canvas)
        tools?.recordButton?.isEnabled = recordable
        tools?.recordButton?.toolTip = recordable ? L10n.movieTool : L10n.movieRectangle
        positionTools()
    }

    private func positionTools() {
        guard let tools else { return }
        tools.place(near: previewRect, within: bounds)
        // Keep the dimension label next to the selection even when both
        // controls have to sit on the same side near a screen edge.
        if tools.frame.intersects(dimensions.frame) {
            let above = dimensions.frame.minY >= previewRect.maxY
            let y = above ? dimensions.frame.maxY + 5 : dimensions.frame.minY - 5 - tools.frame.height
            if y >= 5 && y + tools.frame.height <= bounds.maxY - 5 {
                tools.frame.origin.y = y
            } else {
                let top = tools.frame.maxY + 5
                dimensions.frame.origin.y = top + dimensions.frame.height <= bounds.maxY ? top : max(0, tools.frame.minY - dimensions.frame.height - 5)
            }
        }
        positionHint()
    }

    private func stopDrawing() {
        loadingWindow?.cancel()
        loadingWindow = nil
        canvas?.removeFromSuperview()
        canvas = nil
    }

    private func activateTool(_ tool: Tool, frameStyle: ImageFrame = .none) {
        guard waiting, let tools, loadingWindow == nil else { return }
        stopScan()
        if let canvas {
            canvas.finishEditing()
            if canvas.tool == tool && markedDocument == nil {
                stopDrawing()
                aids.update(nil,selection:selection,adjusting:false,showHandles:!fixed)
            } else { canvas.tool = tool }
            showTools()
            updateHint()
            return
        }
        if let target, let window {
            // Edit the real target, including occluded pixels. Keep the same
            // image for export so dynamic content can't move under an annotation.
            let area = window.convertToScreen(selection)
            loadingWindow = Task { [weak self] in
                do {
                    let source = try await WindowSource(target,area:area)
                    try Task.checkCancellation()
                    let image = try await source.take()
                    guard !Task.isCancelled, let self else { return }
                    loadingWindow = nil
                    installCanvas(Markup(image),tool:tool,overlay:false,frameStyle:frameStyle)
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    loadingWindow = nil
                    hint.stringValue = L10n.lostWindow
                    positionHint(important: true)
                    NSSound.beep()
                }
            }
            updateHint()
        } else if let crop = selectionCrop(selection) {
            installCanvas(Markup(crop.image,mask:crop.mask),tool:tool,overlay:true,frameStyle:frameStyle)
        } else { NSSound.beep() }
        window?.makeFirstResponder(self)
        tools.isHidden = false
    }

    // The capture region stays fixed for repeat capture. Only the preview
    // changes shape when the user crops or adds a decorative frame.
    var previewRect: CGRect { canvas?.frame ?? selection }

    private func installCanvas(_ model: Markup, tool: Tool, overlay: Bool, frameStyle: ImageFrame) {
        let view = Canvas(model)
        view.overlay = overlay
        view.tool = tool
        view.frame = selection
        view.bounds = model.state.crop
        view.wantsLayer = true
        canvas = view
        addSubview(view, positioned: .below, relativeTo: dimensions)
        view.pickedColor = { [weak self] in self?.tools?.showHex($0) }
        var typing = false, selectionTool: Tool?, route: LineStyle.Route?, shape: ShapeStyle.Kind?
        var lastTool: Tool?, brush = false
        view.changed = { [weak self, weak view] in
            guard let self, let view else { return }
            if typing != (view.input != nil) || selectionTool != view.selectedMark?.tool ||
                route != view.pathRoute || shape != view.drawingShape || lastTool != view.tool || brush != view.usesBrush {
                lastTool = view.tool
                brush = view.usesBrush
                shape = view.drawingShape
                route = view.pathRoute
                typing = view.input != nil
                selectionTool = view.selectedMark?.tool
                updateHint()
            }
            let output = view.model.state.output
            let resized = view.bounds != output
            if resized {
                let dx = selection.width / CGFloat(model.original.width)
                let dy = selection.height / CGFloat(model.original.height)
                let fit = min(1, bounds.width / (output.width * dx), bounds.height / (output.height * dy))
                let w = output.width * dx * fit, h = output.height * dy * fit
                let x = max(0, min(bounds.width - w, selection.minX + output.minX * dx))
                let y = max(0, min(bounds.height - h, selection.minY + output.minY * dy))
                view.overlay = overlay && view.model.state.frame == .none
                view.frame = CGRect(x: x, y: y, width: w, height: h)
                view.bounds = output
                drawSelection()
            }
            if tools?.sync(view) == true || resized {
                positionTools()
            }
        }
        view.setFrameStyle(frameStyle)
        aids.update(nil,selection:selection,adjusting:false,showHandles:false)
        updateHint()
        showTools()
    }

    // MARK: - Selection geometry and overlays

    private func drawSelection() {
        let path = CGMutablePath()
        path.addRect(bounds)
        // Keep the locked window visible while waiting for a manual drag.
        let selection = previewRect
        let highlighted = selection.isEmpty ? localWindow : selection
        let r = min(cropRadius, min(selection.width,selection.height)/2)
        let box = selection == self.selection ? ElementBox(rect: selection, radius: r, outline: cropOutline)
            : ElementBox(rect: selection, radius: 0, outline: [])
        let shape = selection.isEmpty ? nil : box.path(in: selection)
        if let shape { path.addPath(shape) }
        else if !highlighted.isEmpty { path.addRect(highlighted) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.path = path
        outline.path = shape
        CATransaction.commit()
        dimensions.isHidden = selection.isEmpty
        if !selection.isEmpty {
            let pixels = canvas?.model.state.output.size ?? CGSize(width:(selection.width*scale).rounded(),height:(selection.height*scale).rounded())
            if displayedSize != pixels {
                displayedSize = pixels
                dimensions.stringValue = L10n.pixelSize(String(Int(pixels.width)), String(Int(pixels.height)))
            }
            let w = dimensions.frame.width
            let above = selection.maxY + 7
            let below = selection.minY - 7 - dimensions.frame.height
            let y = above + SizeEditor.inlineHeight <= bounds.maxY || below < SizeEditor.inlineHeight - dimensions.frame.height
                ? min(bounds.maxY - dimensions.frame.height, above) : below
            dimensions.setFrameOrigin(CGPoint(x: min(selection.minX, bounds.maxX - w), y: y))
        }
        positionHint()
    }
    override func mouseUp(with event: NSEvent) {
        if sizePanel != nil || canvas != nil || loadingWindow != nil { return }
        if grip != nil {
            mouseDragged(with:event)
            grip = nil
            start = nil
            aids.update(nil,selection:selection,adjusting:false,showHandles:!fixed)
            showTools()
            updatePointer(at: event.locationInWindow)
            return
        }
        if fixed { return }
        aids.update(nil,selection:selection,adjusting:false,showHandles:false)
        if localWindow.isNull && mode != .area {
            guard target != nil, !selection.isEmpty else { return }
            if mode == .window { confirm(event); return }
            localWindow = selection
            selection = .zero
            drawSelection()
            updateHint()
            return
        }
        guard let origin = start else { return }
        let end = event.locationInWindow
        if smartClick && abs(end.x - origin.x) < 3 && abs(end.y - origin.y) < 3 {
            start = nil
            // A click can arrive without a preceding move or before the map is ready.
            hover(origin)
            if !mapReady, hoverTask != nil {
                pendingClick = (origin, event)
                return
            }
        } else {
            mouseDragged(with: event)
            start = nil
            aids.update(nil,selection:selection,adjusting:false,showHandles:false)
        }
        confirm(event)
    }
    override func rightMouseDown(with event: NSEvent) {
        if lens?.active == true { lens?.dismiss() }
        else if let canvas, canvas.placingPoints { canvas.rightMouseDown(with: event) }
        else { cancelOperation(nil) }
    }
    override func cancelOperation(_ sender: Any?) {
        if sizePanel != nil { closeSize(); return }
        cancelDetection()
        finish(self, nil)
    }

    // MARK: - Keyboard interaction

    override func flagsChanged(with event: NSEvent) {
        canvas?.updateModifiers(event.modifierFlags)
        super.flagsChanged(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if canvas?.handleGestureKey(event) != true { super.keyUp(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if canvas?.handleGestureKey(event) == true { return }
        if lens?.handle(event) == true || lens?.active == true { return }
        if sizePanel != nil { if event.keyCode == 53 { closeSize() }; return }
        if canvas?.handlePathKey(event) == true { return }
        if event.keyCode == 53 {
            if loadingWindow != nil || (canvas != nil && markedDocument == nil) {
                stopDrawing()
                aids.update(nil,selection:selection,adjusting:false,showHandles:!fixed)
                updateHint()
                showTools()
            } else { cancelOperation(nil) }
            return
        }
        if loadingWindow != nil { return }
        if let canvas {
            if canvas.handleMarkKey(event) { return }
            if event.modifierFlags.contains(.command), event.keyCode == 6 {
                canvas.history(redo:event.modifierFlags.contains(.shift))
                return
            }
            if event.keyCode == 51 || event.keyCode == 117 { canvas.removeMark(); return }
            guard event.modifierFlags.contains(.command) || event.keyCode == 36 || event.keyCode == 76 else { return }
        }
        if event.keyCode == 3, mode == .area, !event.isARepeat { requestSize(); return }
        if event.keyCode == 5, !event.isARepeat {
            aids.enabled.toggle()
            aids.update(aids.enabled ? event.locationInWindow : nil, selection:selection, adjusting:start != nil, showHandles:waiting && !fixed)
            return
        }
        if event.keyCode == 15, !event.modifierFlags.contains(.command), mode == .area,
           detectedRadius > 0 || !points.isEmpty, !event.isARepeat, start == nil {
            stopScan()
            rounded.toggle()
            tools?.recordButton?.isEnabled = recordable
            tools?.recordButton?.toolTip = recordable ? L10n.movieTool : L10n.movieRectangle
            updateHint()
            drawSelection()
            return
        }
        if event.keyCode == 49 && mode != .scroll && !event.isARepeat {
            stopScan()
            pendingClick = nil
            tools?.isHidden = true
            hoverPoint = nil
            resetAccess()
            picker.reset()
            detectedRadius = 0
            points = []
            fixed = false
            grip = nil
            aids.update(nil,selection:.zero,adjusting:false,showHandles:false)
            mode = mode == .area ? .window : .area
            start = nil
            waiting = false
            selection = .zero
            target = nil
            updateHint()
            drawSelection()
            NSCursor.crosshair.set()
            hover(window?.mouseLocationOutsideOfEventStream ?? .zero)
            return
        }
        // Only a completed selection in fine-tuning mode accepts keyboard edits.
        guard waiting, start == nil else { return }
        if mode != .scroll && event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "r" where record != nil: requestRecording(); return
            case "b":
                canvas?.finishEditing()
                scanCodes(automatic: false)
                return
            case "c": choose(.copy); return
            case "s": choose(.save); return
            case "e":
                if canvas == nil { activateTool(.preferredLine) }
                else { canvas?.tool = .select }
                return
            default: break
            }
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if preferRecording && canvas == nil { requestRecording(); return }
            if !selection.isEmpty { choose(action) }
            return
        }
        let dx: CGFloat = event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : 0
        let dy: CGFloat = event.keyCode == 125 ? -1 : event.keyCode == 126 ? 1 : 0
        guard dx != 0 || dy != 0 else { return }
        let step = CGFloat(event.modifierFlags.contains(.control) ? 10 : 1) / scale
        var r = selection
        let lower = event.modifierFlags.contains(.option) && !fixed
        if lower {
            r.origin.x += dx*step; r.origin.y += dy*step
            r.size.width -= dx*step; r.size.height -= dy*step
        } else if event.modifierFlags.contains(.shift) && !fixed {
            r.size.width += dx*step; r.size.height += dy*step
        } else { r = r.offsetBy(dx:dx*step,dy:dy*step) }
        if limit.contains(r), r.width >= min(3, selection.width), r.height >= min(3, selection.height) {
            target = mode == .scroll ? target : nil
            selection = r
            drawSelection()
            let point = lower ? r.origin : CGPoint(x:r.maxX,y:r.maxY)
            aids.update(point,selection:r,adjusting:true,showHandles:!fixed)
            showTools()
            if let window { updatePointer(at: window.mouseLocationOutsideOfEventStream) }
        }
    }
}
