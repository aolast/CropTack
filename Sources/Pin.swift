import AppKit

class Pin: KeyPanel {
    private var still: CGImage
    var bitmap: CGImage { picture.liveImage ?? still }
    private(set) var picture: PinView
    private let scroll = NSScrollView()
    private var document: Markup?
    var outputMask: CGPath? { document?.outputMask }
    private(set) var editing: PinEditing?
    var displayedDocument: NSView {
        if let editing { return editing }
        return picture
    }
    var locked = false {
        didSet {
            isMovable = !locked
            invalidateCursorRects(for: picture)
        }
    }
    private var engine: Engine
    private var columnMode = false
    private var ignoreIcons = !UserDefaults.standard.bool(forKey: "includeIcons")
    private(set) var lift: PinShadow?
    private var shadowScheduled = false
    private(set) var glow = !UserDefaults.standard.bool(forKey: "disableGlow")
    var tables = [TextTable]()
    private(set) var gridEditor: TableEditor?
    private(set) var proof: ProofStrip?
    private var assistant: ProofAssistant? { proof?.assistant ?? gridEditor?.strip.assistant }
    var reviewing: Bool { gridEditor != nil || proof != nil }
    private var rawLayout: TextLayout?
    private var scale: CGFloat = 1
    private var feedback: PinFeedback?
    private(set) var lens: ScanLens?
    var originalFrame: CGRect {
        let size = picture.imageSize
        return CGRect(x: frame.minX, y: frame.maxY-size.height, width: size.width, height: size.height)
    }

    private var state: () -> String = { L10n.reading }
    private let board: NSPasteboard
    private var deferredCopy: Int?
    private var job: Task<Void, Never>?
    private var liveRegion: LiveRegion?
    private var liveTask: Task<Void, Never>?
    private(set) var watching = false
    var onClose: ((Pin) -> Void)?
    var onSolo: ((Pin) -> Void)?
    var isSolo = false

    init(image: CGImage, frame: CGRect, board: NSPasteboard = .general, engine: Engine = .preferred,
         postpone: Bool = false, document: Markup? = nil, live: LiveRegion? = nil) {
        self.document = document
        liveRegion = document == nil ? live : nil
        self.board = board
        self.engine = engine
        still = image
        picture = PinView(image: image, size: frame.size)
        // A long document scrolls inside the screen-sized viewport. Avoid allocating
        // a window backing store the height of the whole document at startup.
        let top = CGPoint(x: frame.midX, y: frame.maxY - 1)
        let display = NSScreen.screens.first { $0.frame.contains(top) } ?? NSScreen.main
        let limit = display?.visibleFrame.size ?? frame.size
        let h = min(frame.height, limit.height)
        super.init(CGRect(x: frame.minX, y: frame.maxY - h, width: min(frame.width, limit.width), height: h))
        // Other KeyPanels stay stationary. Only explicitly approved pin gestures move.
        isMovableByWindowBackground = false
        isMovable = true
        level = .floating
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        scroll.borderType = .noBorder
        scroll.focusRingType = .none
        scroll.drawsBackground = false
        scroll.allowsMagnification = false
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 5
        // Overlay scrollers can flash even when the overflow is only rounding
        // during zoom. The clip view can still scroll without either control.
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        contentView = scroll
        scroll.wantsLayer = true
        NotificationCenter.default.addObserver(self,selector:#selector(viewportChanged),
            name:NSView.boundsDidChangeNotification,object:scroll.contentView)
        AppColor.accent.observe(self, #selector(refreshAccent))
        scroll.contentView.postsBoundsChangedNotifications = true
        installPicture(postpone: postpone)
    }

    // MARK: - Window presentation

    var hasOpaqueImage: Bool {
        if let editing { return editing.canvas.model.hasOpaqueBackground }
        return document?.hasOpaqueBackground ?? [.none,.noneSkipLast,.noneSkipFirst].contains(still.alphaInfo)
    }

    // Submit the image first. Coalesce order/key changes, including pins
    // immediately hidden or closed. Reuse the child when focus changes.
    private func syncShadow() {
        guard glow, isVisible else { removeLift(); return }
        if let lift {
            lift.update(self)
        } else if !shadowScheduled {
            shadowScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                shadowScheduled = false
                guard glow, isVisible, lift == nil else { return }
                lift = PinShadow(self)
            }
        }
    }

    @objc private func viewportChanged() {
        if !zooming { positionLens(); picture.refreshLinks(); positionReview() }
        guard !hasOpaqueImage, !zooming else { return }
        lift?.update(self)
    }
    private var zooming = false

    private func removeLift() {
        guard let lift else { return }
        removeChildWindow(lift)
        lift.close()
        self.lift = nil
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out { endReview(); lens?.dismiss(); picture.hideLinks() }
        super.order(place,relativeTo:otherWin)
        syncLiveStream()
        syncShadow()
    }
    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        syncLiveStream()
        syncShadow()
    }
    override var alphaValue: CGFloat {
        didSet { lift?.alphaValue = alphaValue }
    }
    override func becomeKey() { super.becomeKey(); syncShadow() }
    override func resignKey() { super.resignKey(); syncShadow() }

    @objc private func refreshAccent() { lift?.update(self) }

    func refreshShadowStrength() { lift?.refreshStrength() }
    func refreshAppearance() {
        glow = !UserDefaults.standard.bool(forKey: "disableGlow")
        syncShadow()
    }
    func refreshFiltering() {
        ignoreIcons = !UserDefaults.standard.bool(forKey: "includeIcons")
        if rawLayout != nil { applyText() }
    }
    @objc func toggleGlow() { glow.toggle(); syncShadow() }
    @objc func toggleIcons() { ignoreIcons.toggle(); applyText() }

    // MARK: - Live viewing

    @objc func toggleLive() {
        guard liveRegion != nil, editing == nil else { return }
        watching.toggle()
        if watching {
            lens?.dismiss()
            job?.cancel()
            job = nil
            deferredCopy = nil
            rawLayout = nil
            picture.resetReading()
            picture.finishReading(nil)
            // An unchanged edit session may have retained the original pixels for redo.
            document = nil
        }
        syncLiveStream()
        if !watching {
            if requiresManualReading { state = { L10n.longRead } }
            else { read() }
        }
    }

    private func syncLiveStream() {
        guard watching, isVisible, let liveRegion else {
            guard liveTask != nil else { return }
            liveTask?.cancel()
            liveTask = nil
            still = bitmap
            picture.freeze(still)
            return
        }
        guard liveTask == nil else { return }
        liveTask = Task { [weak self] in
            var first = true
            try? await liveRegion.watch { [weak self] frame in
                guard let self, !Task.isCancelled else { return }
                picture.displayFrame(frame)
                if first {
                    first = false
                    if !UserDefaults.standard.bool(forKey: "disableLiveHUD") {
                        showHUD(L10n.liveStarted, symbol: "play.rectangle")
                    }
                }
            }
            // A failed start and a lost stream both preserve the last frame.
            guard let self, !Task.isCancelled else { return }
            toggleLive()
            PinFeedback.notify(L10n.liveStopped, kind: .error, near: self)
        }
    }

    // MARK: - Text recognition and selection

    private func applyText() {
        guard let layout = rawLayout?.filteringIcons(ignoreIcons) else { return }
        picture.resetReading()
        picture.finishReading(columnMode ? layout.columns() : layout)
    }
    @objc func copyTable() {
        guard let table = tables.first else { PinFeedback.notify(L10n.tableMissing, kind: .info, near: self); return }
        copyGrid(table.cells, format: .tsv)
    }

    func copyGrid(_ cells: [[String]], format: TableOutput) {
        let text = format.render(cells)
        copyText(text)
        if format == .tsv {
            board.setString(text, forType: .init("public.utf8-tab-separated-values-text"))
        } else if format == .csv {
            board.setString(text, forType: .init("public.comma-separated-values-text"))
        }
    }

    private func prepareReview() {
        picture.hideLinks()
        lens?.dismiss()
        deferredCopy = nil
        endReview()
    }

    func endReview() {
        gridEditor?.detach()
        gridEditor = nil
        proof?.detach()
        proof = nil
    }

    @objc func reviewText() {
        guard !watching, editing == nil, picture.layoutText?.lines.isEmpty == false else { return }
        prepareReview()
        if picture.selectedText.isEmpty { picture.selectText() }
        proof = ProofStrip()
        proof?.start(on:self)
    }

    @objc func reviewTable() { startGrid(tables.isEmpty ? nil : 0) }
    @objc func pickTable() { startGrid(nil) }
    func startGrid(_ index: Int?) {
        guard !watching, editing == nil, picture.layoutText?.lines.isEmpty == false else { return }
        prepareReview()
        picture.clearSelection()
        gridEditor = TableEditor(pin:self,index:index)
    }

    private func positionReview() {
        gridEditor?.viewport()
        proof?.show(on:self)
    }

    private var requiresManualReading: Bool { bitmap.height > 4000 }

    private func installPicture(postpone: Bool = false) {
        scroll.documentView = picture
        setZoom(scale)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, picture.bounds.height - scroll.documentVisibleRect.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        makeFirstResponder(picture)
        picture.onNewGesture = { [weak self] in
            self?.deferredCopy = nil
            self?.lens?.dismiss()
        }
        if requiresManualReading {
            picture.finishReading(nil)
            state = { L10n.longRead }
        } else if !postpone { read() }
    }

    func read(dense: Bool = false, visible: Bool = false) {
        job?.cancel()
        deferredCopy = nil
        rawLayout = nil
        picture.resetReading()
        state = { L10n.reading }
        let imageBounds = CGRect(origin:.zero,size:picture.imageSize)
        let area = visible ? picture.visibleRect.intersection(imageBounds) : imageBounds
        let engine = engine
        guard !area.isEmpty, let image = visible ? extract(bitmap, rect: area, size: picture.imageSize) : bitmap else {
            picture.finishReading(nil)
            state = { L10n.readFailed }
            return
        }
        let size = area.size
        suggestCodes()
        job = Task { [weak self] in
            do {
                var layout: TextLayout
                var fallback = false
                do {
                    if dense || image.height > 2400 {
                        layout = try await Reader.shared.strips(image, size: size, engine: engine, dense: dense)
                    } else { layout = try await Reader.shared.recognize(image, size: size, engine: engine) }
                } catch where engine != .vision && !Task.isCancelled {
                    fallback = true
                    layout = try await Reader.shared.strips(image, size: size, engine: .vision, dense: dense)
                }
                guard !Task.isCancelled else { return }
                if visible {
                    layout = TextLayout(lines: layout.fragments.map { $0.translated(dx: area.minX, dy: area.minY) })
                }
                self?.rawLayout = layout
                layout = layout.filteringIcons(self?.ignoreIcons ?? true)
                if self?.columnMode == true { layout = layout.columns() }
                // Large page layouts may have thousands of fragments. Do not
                // run alignment searches on the main thread while dragging.
                let grids = layout.fragments.count > 100 ? await TextTable.detectPage(layout) : TextTable.detect(layout)
                guard !Task.isCancelled else { return }
                self?.picture.finishReading(layout,tables:grids)
                if let self, deferredCopy == board.changeCount, !picture.selectedText.isEmpty {
                    copyText(picture.selectedText)
                }
                self?.state = { [weak self, fallback] in
                    let empty = self?.picture.layoutText?.lines.isEmpty != false
                    let name = fallback ? L10n.fallback : engine.name
                    let source = visible ? L10n.visibleText(name) : name
                    return empty ? L10n.noText(source) : L10n.selectText(source, TextAreaModifier.current.symbol)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.picture.finishReading(nil)
                self?.state = { L10n.readFailed }
            }
        }
    }

    // MARK: - Window lifetime and events

    private func showFeedback(_ value: CGFloat, opacity: Bool = false) {
        guard !UserDefaults.standard.bool(forKey: "disableHUD") else { return }
        let percent = Double(value).formatted(.percent.precision(.fractionLength(0)))
        showHUD(opacity ? L10n.alphaHUD(percent) : L10n.zoomHUD(percent),
                symbol: opacity ? "circle.lefthalf.filled" : "plus.magnifyingglass",
                duration: UserDefaults.standard.bool(forKey: "longHUD")
                    ? DesignTokens.Feedback.longHUDSeconds : DesignTokens.Feedback.hudSeconds)
    }

    func showHUD(_ text: String, symbol: String, duration: TimeInterval = DesignTokens.Feedback.hudSeconds) {
        guard isVisible else { return }
        if feedback == nil { feedback = PinFeedback() }
        feedback?.show(text, on: self, symbol: symbol, duration: duration)
    }

    override func close() {
        endReview()
        picture.hideLinks()
        watching = false
        syncLiveStream()
        lens?.dismiss()
        feedback?.hide()
        feedback = nil
        job?.cancel()
        job = nil
        editing?.detach()
        editing = nil
        removeLift()
        super.close()
        onClose?(self)
        onClose = nil
    }

    override func sendEvent(_ event: NSEvent) {
        if let assistant {
            if event.type == .leftMouseDown || event.type == .rightMouseDown { assistant.dismiss(); return }
            if event.type == .keyDown { _ = handleReviewKey(event); return }
            if event.type == .scrollWheel || event.type == .magnify { return }
        }
        if reviewing {
            switch event.type {
            case .rightMouseDown:
                if gridEditor != nil { return }
                endReview()
            case .leftMouseDown:
                if proof != nil { endReview() }
                if event.clickCount >= 2 { return }
            case .keyDown:
                if handleReviewKey(event) { return }
            default: break
            }
        }
        switch event.type {
        case .scrollWheel:
            if editing?.tools.handlePenWheel(event) == true { return }
            if editing != nil, !event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command),
               scroll.documentVisibleRect.height < displayedDocument.bounds.height - 0.5 {
                scroll.scrollWheel(with: event)
                return
            }
            if !handleWheel(event) { scroll.scrollWheel(with:event) }
            return
        case .magnify:
            zoomAroundPointer(1 + event.magnification, at: event.locationInWindow)
            return
        case .flagsChanged where editing != nil:
            editing?.canvas.updateModifiers(event.modifierFlags)
        case .flagsChanged where picture.hasInteractiveText || [54, 55, 59, 62].contains(event.keyCode) ||
            !event.modifierFlags.isDisjoint(with: [.command, .control]) || (!locked && [58, 61].contains(event.keyCode)):
            invalidateCursorRects(for: picture)
            picture.refreshLinks()
        case .leftMouseDown where event.clickCount == 2 && editing == nil && lens?.active != true:
            close()
            return
        case .rightMouseDown:
            if let canvas = editing?.canvas, canvas.placingPoints { canvas.rightMouseDown(with: event); return }
            if editing != nil { super.sendEvent(event); return }
            if lens?.active == true { lens?.dismiss(); return }
            picture.hideLinks()
            showMenu(event)
            return
        case .keyUp:
            if editing?.canvas.handleGestureKey(event) == true { return }
        case .keyDown:
            if editing?.canvas.handleGestureKey(event) == true { return }
            if let input = editing?.canvas.input, firstResponder === input {
                input.keyDown(with: event)
                return
            }
            if editing?.canvas.handlePathKey(event) == true { return }
            if lens?.handle(event) == true { return }
            if event.keyCode == 53 {
                if picture.cancelAreaSelection() { deferredCopy = nil; return }
                if picture.cancelLinkSelection() { return }
                if editing != nil { cancelEditing() } else { close() }
                return
            }
            if let editing {
                switch event.keyCode {
                case 36, 76: applyEditing(); return
                case 51, 117: editing.canvas.removeMark(); return
                default: break
                }
            }
            if handleShortcut(event) { return }
        default: break
        }
        super.sendEvent(event)
    }

    private func handleWheel(_ event: NSEvent) -> Bool {
        let opacity = event.modifierFlags.contains(.control)
        // Keep horizontal and Option scrolling available for oversized documents.
        if !opacity && (event.modifierFlags.contains(.option) ||
                        abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)) { return false }
        // A trackpad's inertial tail must not keep resizing after fingers lift.
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return true }
        let delta = event.scrollingDeltaY * (event.isDirectionInvertedFromDevice ? -1 : 1)
        let steps: CGFloat = event.hasPreciseScrollingDeltas
            ? min(3, max(-3, delta / 28))
            : (delta > 0 ? 1 : -1)
        if opacity {
            alphaValue = min(1, max(0.1, alphaValue + steps * 0.05))
            showFeedback(alphaValue, opacity: true)
        } else {
            zoomAroundPointer(pow(1.1, steps), at: event.locationInWindow)
        }
        return true
    }

    private func zoomAroundPointer(_ multiplier: CGFloat, at point: CGPoint) {
        let next = min(scroll.maxMagnification, max(scroll.minMagnification, scale * multiplier))
        guard abs(next - scale) > 0.000001 else { return }
        setZoom(next, anchor: point)
    }

    private func handleReviewKey(_ event: NSEvent) -> Bool {
        if let assistant {
            if event.keyCode == 53 { assistant.dismiss() }
            else { assistant.makeKey() }
            return true
        }
        if event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command,
           [36,76].contains(event.keyCode) {
            proof?.proofread()
            gridEditor?.strip.proofread()
            return true
        }
        if event.keyCode == 53, proof != nil { endReview(); return true }
        if gridEditor?.handle(event) == true { return true }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.modifierFlags.contains(.command) && key == "w" { endReview(); return true }
        return !event.modifierFlags.contains(.command) || !["+", "=", "-", "0"].contains(key ?? "")
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let editing {
            if editing.canvas.handleMarkKey(event) { return true }
            if event.keyCode == 6, flags == .command || flags == [.command, .shift] {
                editing.canvas.history(redo: flags.contains(.shift))
                return true
            }
            guard flags == .command else { return false }
            switch event.charactersIgnoringModifiers {
            case "s": editAction(.save)
            case "c": editAction(.copy)
            case "e": if !event.isARepeat { applyEditing() }
            case "w": cancelEditing()
            case "+", "=": editZoom(1.25)
            case "-": editZoom(0.8)
            case "0": editZoom(0)
            default: return false
            }
            return true
        }
        if !watching, flags == [.command,.shift], event.keyCode == 17 { reviewTable(); return true }
        if !watching, flags == [.command,.shift], event.keyCode == 14 { reviewText(); return true }
        if flags == [.command, .shift], event.keyCode == 8 { copyTable(); return true }
        guard flags == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case "s": save()
        case "e": edit()
        case "+", "=": setZoom(scale * 1.25)
        case "-": setZoom(scale / 1.25)
        case "0": setZoom(1)
        case "b": scanCodes()
        case "c": copySelection()
        case "a": picture.selectText()
        case "w": close()
        default: return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let input = editing?.canvas.input, firstResponder === input {
            return input.performKeyEquivalent(with: event)
        }
        if reviewing && handleReviewKey(event) { return true }
        return lens?.handle(event) == true || handleShortcut(event) || super.performKeyEquivalent(with: event)
    }

    // MARK: - Context menu

    private func showMenu(_ event: NSEvent) {
        NSMenu.popUpContextMenu(pinMenu(), with: event, for: picture)
    }

    func pinMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func add(_ name: String, _ action: Selector?, _ key: String = "", enabled: Bool = true,
                 icon: String? = nil, to parent: NSMenu? = nil) -> NSMenuItem {
            let item = (parent ?? menu).addItem(withTitle: name, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = enabled
            if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
            return item
        }
        func group(_ title: String, _ icon: String) -> NSMenu {
            let sub = NSMenu()
            sub.autoenablesItems = false
            add(title, nil, icon: icon).submenu = sub
            return sub
        }
        if let liveRegion {
            let name = NSRunningApplication(processIdentifier: liveRegion.target.pid)?.localizedName
            let start = name.map { L10n.watchWindow($0) } ?? L10n.watchLive
            add(watching ? L10n.freezeLive : start, #selector(toggleLive), icon: watching ? "pause.circle" : "play.circle")
        }
        let selected = !picture.selectedText.isEmpty
        if !watching { add(state(), nil, enabled: false) }
        add(L10n.copyImage, #selector(copyBitmap), selected ? "" : "c", icon: "photo")
        if watching {
            add(L10n.save, #selector(save), "s", icon: "square.and.arrow.down")
        } else {
            if selected { add(L10n.copySelection, #selector(copySelection), "c", icon: "text.cursor") }
            add(L10n.copyAll, #selector(copyAll), enabled: picture.layoutText?.lines.isEmpty == false, icon: "text.alignleft")
            let readable = picture.layoutText?.lines.isEmpty == false
            add(selected ? L10n.textReviewSelection : L10n.textReview, #selector(reviewText), "e", enabled:readable,
                icon:"text.cursor").keyEquivalentModifierMask = [.command,.shift]
            let grid = tables.first
            let label = grid.map { L10n.tableLabel(String($0.cells.count), String($0.cells[0].count)) } ?? L10n.copyTable
            let copy = add(label, #selector(copyTable), "c", enabled: grid != nil, icon: "tablecells")
            copy.keyEquivalentModifierMask = [.command, .shift]
            copy.toolTip = grid == nil ? L10n.tableMissing : L10n.tableHint
            add(L10n.reviewTable, #selector(reviewTable), "t", enabled:readable,
                icon:"tablecells").keyEquivalentModifierMask = [.command,.shift]
            add(L10n.pickGrid, #selector(pickTable), enabled:readable, icon:"viewfinder")
            menu.addItem(.separator())
            add(L10n.edit, #selector(edit), "e", icon: "pencil.tip")
            add(L10n.save, #selector(save), "s", icon: "square.and.arrow.down")
            add(L10n.scanCodes, #selector(scanCodes), "b", icon: "qrcode.viewfinder")
            let text = group(L10n.ocrActions, "text.viewfinder")
            if !picture.visibleRect.insetBy(dx:-0.001,dy:-0.001).contains(picture.bounds) {
                add(L10n.readVisible, #selector(readVisible), to: text)
            }
            add(L10n.reread, #selector(reread), to: text)
            add(L10n.detailed, #selector(detail), to: text)
            text.addItem(.separator())
            add(L10n.columns, #selector(columns), enabled: rawLayout != nil, to: text).state = columnMode ? .on : .off
            add(L10n.ignoreIcons, #selector(toggleIcons), enabled: rawLayout != nil, to: text).state = ignoreIcons ? .on : .off
        }
        let look = group(L10n.pinAppearance, "rectangle.on.rectangle")
        add(L10n.pinGlow, #selector(toggleGlow), to: look).state = glow ? .on : .off
        add(L10n.larger, #selector(zoomIn), "+", to: look)
        add(L10n.smaller, #selector(zoomOut), "-", to: look)
        add(L10n.original, #selector(resetZoom), "0", to: look)
        look.addItem(.separator())
        let opacities = NSMenu()
        for percent in [100, 85, 70, 50, 30, 10] {
            let item = add((Double(percent)/100).formatted(.percent), #selector(opacity(_:)), to: opacities)
            item.tag = percent
            item.state = Int((alphaValue * 100).rounded()) == percent ? .on : .off
        }
        add(L10n.opacityValue(Double(alphaValue).formatted(.percent.precision(.fractionLength(0)))), nil, to: look).submenu = opacities
        add(L10n.wheelHint, nil, enabled: false, to: look)
        menu.addItem(.separator())
        add(L10n.stayAbove, #selector(toggleLevel), icon: "pin").state = level == .floating ? .on : .off
        if onSolo != nil { add(isSolo ? L10n.endSolo : L10n.soloPin, #selector(toggleSolo), icon: "square.on.square") }
        add(L10n.lock, #selector(toggleLock), icon: "lock").state = locked ? .on : .off
        add(L10n.pass, #selector(pass), icon: "cursorarrow")
        add(L10n.closePin, #selector(dismiss), "w", icon: "xmark")
        return menu
    }

    @objc func toggleLevel() { level = level == .floating ? .normal : .floating; lift?.level = level }
    @objc private func toggleSolo() { onSolo?(self) }
    @objc private func toggleLock() { locked.toggle() }
    @objc private func pass() { ignoresMouseEvents = true; if isKeyWindow { resignKey() } }
    @objc private func opacity(_ item: NSMenuItem) { alphaValue = CGFloat(item.tag) / 100; showFeedback(alphaValue, opacity: true) }
    @objc private func zoomIn() { setZoom(scale * 1.25) }
    @objc private func zoomOut() { setZoom(scale / 1.25) }
    @objc private func resetZoom() { setZoom(1) }

    // MARK: - Inline barcode scanning

    @objc private func scanCodes() {
        if watching { toggleLive() }
        if lens?.activateResults() == true { return }
        showCodes(automatic:false)
    }
    func refreshScanPreference() {
        if UserDefaults.standard.bool(forKey: "disableAutoScan") {
            if lens?.active == false { lens?.dismiss() }
        } else if isVisible && !watching && editing == nil && picture.selectedText.isEmpty {
            suggestCodes()
        }
    }
    private func suggestCodes() {
        guard !reviewing, lens == nil, !ignoresMouseEvents, !requiresManualReading,
              AutomaticScan.allows(CGSize(width: bitmap.width, height: bitmap.height)) else { return }
        showCodes(automatic:true)
    }
    private func positionLens() {
        guard let lens else { return }
        lens.frame = scroll.bounds
        let rect = picture.convert(picture.bounds,to:scroll)
        lens.imageFrame = scroll.isFlipped ? topDown(rect,height:scroll.bounds.height) : rect
    }
    private func showCodes(automatic:Bool) {
        lens?.dismiss()
        let view = ScanLens(host:scroll,area:scroll.bounds,automatic:automatic,board:board)
        lens = view
        positionLens()
        if !automatic { picture.hideLinks() }
        view.activated = { [weak self] in self?.picture.hideLinks() }
        view.finished = { [weak self] outcome in
            self?.lens = nil
            if outcome == .dismissed { self?.picture.refreshLinks() }
        }
        view.start { [weak self] in
            guard let self, !automatic || (isVisible && picture.selectedText.isEmpty && !ignoresMouseEvents) else { return nil }
            return bitmap
        }
    }
    @objc private func save() { PNG.save(bitmap, on: self) }
    @objc private func readVisible() { engine = .preferred; read(visible: true) }
    @objc private func reread() { engine = .preferred; read() }
    @objc private func detail() { engine = .preferred; read(dense: true) }
    @objc private func columns() {
        columnMode.toggle()
        applyText()
    }

    // MARK: - Zoom and scrolling

    func setZoom(_ factor: CGFloat, anchor: CGPoint? = nil) {
        let size = editing?.imageSize ?? picture.imageSize
        let view = displayedDocument
        let previousScale = scale
        let focus = anchor.map { view.convert($0, from: nil) }
        let screenPoint = anchor.map { convertPoint(toScreen: $0) }
        scale = min(scroll.maxMagnification, max(scroll.minMagnification, factor))
        var r = frame
        let limit = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? r
        let scaled = CGSize(width:max(1,round(size.width * scale)), height:max(1,round(size.height * scale)))
        let w = min(limit.width, scaled.width)
        let reserve = editing == nil ? 0 : CaptureTools.pinClearance
        let h = min(max(1, limit.height - reserve), scaled.height)
        if let focus, let screenPoint, !locked {
            r.origin.x = round(screenPoint.x - focus.x * scale)
            r.origin.y = round(screenPoint.y - focus.y * scale)
        } else if !locked {
            r.origin.y = r.maxY - h
        }
        r.size = CGSize(width: w, height: h)
        if !locked && (anchor != nil || scale != 1 || size.height > limit.height || size.width > limit.width) {
            r.origin.x = max(limit.minX, min(r.minX, limit.maxX - w))
            r.origin.y = max(limit.minY, min(r.minY, limit.maxY - h))
        }
        // Keep the pin in place whenever the strip can fit on either side.
        if editing != nil, !locked, r.minY - limit.minY < reserve, limit.maxY - r.maxY < reserve {
            r.origin.y = limit.minY + reserve
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        zooming = true
        setFrame(r, display: false, animate: false)
        scroll.layoutSubtreeIfNeeded()
        if scroll.magnification != scale {
            scroll.setMagnification(scale, centeredAt: focus ?? CGPoint(x: view.visibleRect.midX, y: view.visibleRect.midY))
        }
        // Match the rounded window on fitting axes. Otherwise the fractional
        // document can leave a transparent pixel along its top and right edges.
        // Keep the bitmap, selection and contour in the same source coordinates.
        let clip = scroll.contentView
        let fitsX = w == scaled.width, fitsY = h == scaled.height
        let documentSize = CGSize(width:fitsX ? w/scale : size.width, height:fitsY ? h/scale : size.height)
        if view.frame.size != documentSize || view.bounds.size != size {
            view.setFrameSize(documentSize)
            view.bounds = CGRect(origin:.zero,size:size)
        }
        editing?.layoutCanvas()
        editing?.position(on: self)
        var proposed = clip.bounds
        if let focus, let screenPoint, !fitsX || !fitsY {
            let current = view.convert(convertPoint(fromScreen: screenPoint), from: nil)
            proposed = proposed.offsetBy(dx: focus.x - current.x, dy: focus.y - current.y)
        }
        if fitsX { proposed.origin.x = 0 }
        if fitsY { proposed.origin.y = 0 }
        if proposed.origin != clip.bounds.origin {
            clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
            scroll.reflectScrolledClipView(clip)
        }
        zooming = false
        positionLens()
        picture.refreshLinks()
        positionReview()
        syncShadow()
        if previousScale != scale && lens?.active != true { showFeedback(scale) }
    }

    // MARK: - Editing and export

    @objc func edit() {
        endReview()
        if watching { toggleLive() }
        if editing != nil { applyEditing(); return }
        lens?.dismiss()
        feedback?.hide()
        deferredCopy = nil
        makeKeyAndOrderFront(nil)
        let session = PinEditing(pin: self, model: document ?? Markup(bitmap),
                                 origin: scroll.contentView.bounds.origin, scale: scale)
        editing = session
        session.canvas.board = board
        session.canvas.changed = { [weak self] in
            guard let self, let editing else { return }
            let resized = editing.tools.sync(editing.canvas)
            if editing.updateGeometry() { setZoom(scale) }
            else if resized { editing.position(on: self) }
        }
        scroll.documentView = session
        setZoom(scale)
        restoreViewport(session.initialOrigin, top: session.initialFrame.height - frame.height)
        makeFirstResponder(session.canvas)
    }

    private func restoreViewport(_ origin: CGPoint, top: CGFloat = 0) {
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin = origin
        proposed.origin.y += top / scale
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func editZoom(_ multiplier: CGFloat) {
        guard let editing else { return }
        guard multiplier == 0 else { setZoom(scale * multiplier); return }
        let size = editing.imageSize
        let area = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? frame
        let space = CaptureTools.pinClearance
        let fit = min(1, area.width / size.width, (area.height - space) / size.height)
        scroll.minMagnification = min(0.05, fit)
        setZoom(fit)
    }

    func editAction(_ action: CaptureAction) {
        guard let editing else { return }
        if action == .cancel { cancelEditing(); return }
        guard action == .copy || action == .save else { return }
        editing.canvas.finishEditing()
        guard let image = editing.canvas.model.render() else { PinFeedback.notify(L10n.renderError, kind: .error, near: self); return }
        if action == .copy { copyImage(image, to: board) } else { PNG.save(image, on: self) }
    }

    func cancelEditing() {
        guard let session = editing else { return }
        session.detach()
        editing = nil
        scroll.minMagnification = 0.05
        scroll.documentView = picture
        setFrame(session.initialFrame, display: false)
        setZoom(session.initialScale)
        restoreViewport(session.initialOrigin)
        makeFirstResponder(picture)
    }

    func applyEditing() {
        guard let session = editing else { return }
        session.canvas.finishEditing()
        let model = session.canvas.model
        // Keep the cached OCR and bitmap for an unchanged draft, including
        // undo back to the starting point. Retain any new redo history.
        if model.state == (document ?? Markup(bitmap)).state {
            document = model
            cancelEditing()
            return
        }
        guard let image = model.render() else { PinFeedback.notify(L10n.renderError, kind: .error, near: self); return }
        let origin = scroll.contentView.bounds.origin
        let height = frame.height
        session.detach()
        editing = nil
        replace(model, image)
        restoreViewport(origin, top: height - frame.height)
    }

    func replace(_ model: Markup, _ image: CGImage) {
        liveRegion = nil
        lens?.dismiss()
        job?.cancel()
        deferredCopy = nil
        rawLayout = nil
        let ratio = picture.imageSize.width / CGFloat(bitmap.width)
        still = image
        document = model
        endReview()
        tables = []
        picture = PinView(image: image, size: CGSize(width: CGFloat(image.width)*ratio, height: CGFloat(image.height)*ratio))
        installPicture()
    }

    @objc private func dismiss() { close() }
    @objc private func copyBitmap() { copyImage(bitmap, to: board) }
    @objc private func copyAll() { if let text = picture.allText { copyText(text) } }
    @objc private func copySelection() {
        if picture.hasPendingDrag {
            deferredCopy = board.changeCount
            return
        }
        let text = picture.selectedText
        if text.isEmpty { copyBitmap() } else { copyText(text) }
    }
    func copyText(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

// Only restore windows that were visible on entry. An unrelated hidden pin
// or a pin closed while in solo mode must not be resurrected.
@MainActor
final class SoloPins {
    private weak var shown: Pin?
    private var hidden = [Pin]()
    var active: Bool { shown != nil }
    func toggle(_ pin: Pin, among pins: [Pin]) {
        let leave = shown === pin
        restore()
        guard !leave else { return }
        shown = pin
        pin.isSolo = true
        hidden = pins.filter { $0 !== pin && $0.isVisible }
        for other in hidden { other.orderOut(nil) }
    }
    func closing(_ pin: Pin) {
        if pin === shown { restore() }
        else { hidden.removeAll { $0 === pin } }
    }
    func restore() {
        shown?.isSolo = false
        for p in hidden { p.orderFrontRegardless() }
        hidden.removeAll()
        shown = nil
    }
}
