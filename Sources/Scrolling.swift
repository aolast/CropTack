import AppKit

@MainActor
final class Scrolling: NSObject, NSWindowDelegate {
    private let source: WindowSource
    private let stitcher = Stitcher()
    private let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: DesignTokens.Surface.scrollWidth, height: DesignTokens.Surface.scrollHeight),
                                styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: L10n.scrollHeading)
    private let preview = NSImageView()
    private let position = NSView()
    private var statusText: () -> String = { L10n.scrolling }
    private let status = NSTextField(wrappingLabelWithString: "")
    private let size = NSTextField(labelWithString: "")
    private let completion: (CGImage, CGRect) -> Void
    private var loop: Task<Void, Never>?
    private var expanded = false
    private var revision = 0
    private var segmentNumber = 1
    private var segmentFolder: URL?
    private lazy var expandButton = button(L10n.previewMore, #selector(togglePreview))
    private var paused = false
    private var ended = false
    private var saving = false
    private var unavailable = false
    private var limited = false
    private var height = 0
    private var canUndo = false
    private lazy var pauseButton = button(L10n.pause, #selector(togglePause))
    private lazy var undoButton = button(L10n.backStep, #selector(undo))
    private lazy var pinButton = button(L10n.pinResult, #selector(pin))
    private lazy var copyButton = button(L10n.copyResult, #selector(copyResult))
    private lazy var saveButton = button(L10n.save, #selector(save))
    private lazy var nextButton = button(L10n.nextPart, #selector(next))
    var closed: (() -> Void)?

    init(_ source: WindowSource, completion: @escaping (CGImage, CGRect) -> Void) {
        self.source = source
        self.completion = completion
        super.init()
    }

    private func button(_ name: String, _ action: Selector) -> FloatingButton {
        FloatingButton(name, target: self, action: action)
    }
    @objc private func refreshAccent() {
        position.layer?.backgroundColor = AppColor.accent.color.cgColor
    }
    func begin() {
        pinButton.primary = true
        panel.delegate = self
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        heading.font = DesignTokens.Font.heading
        heading.alignment = .center
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = FloatingSurface(radius: DesignTokens.Surface.panelRadius)
        panel.title = L10n.longCapture
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        preview.imageScaling = .scaleProportionallyUpOrDown
        status.alignment = .center
        status.font = DesignTokens.Font.caption
        size.alignment = .center
        size.font = DesignTokens.Font.size
        position.wantsLayer = true
        position.layer?.cornerRadius = 2
        let controls: [NSView] = [heading, preview, size, status, position, pinButton, copyButton,
                                  saveButton, nextButton, pauseButton, undoButton, expandButton]
        for view in controls {
            panel.contentView?.addSubview(view)
        }
        AppColor.accent.observe(self, #selector(refreshAccent))
        refreshAccent()
        layoutPanel(initial: true)
        panel.orderFrontRegardless()
        resume()
    }

    static func placement(size: CGSize, around area: CGRect, in space: CGRect) -> CGRect {
        let candidates = [
            CGPoint(x: area.maxX + 10, y: area.maxY - size.height),
            CGPoint(x: area.minX - size.width - 10, y: area.maxY - size.height),
            CGPoint(x: area.maxX - size.width, y: area.minY - size.height - 10),
            CGPoint(x: area.maxX - size.width, y: area.maxY + 10)
        ]
        return candidates.map {
            CGRect(x: max(space.minX, min(space.maxX-size.width, $0.x)),
                   y: max(space.minY, min(space.maxY-size.height, $0.y)), width: size.width, height: size.height)
        }.min { a, b in
            let first = a.intersection(area), second = b.intersection(area)
            return first.width * first.height < second.width * second.height
        }!
    }

    private func layoutPanel(initial: Bool = false) {
        let space = NSScreen.screens.first { $0.frame.intersects(source.area) }?.visibleFrame ?? source.area
        let maxHeight = panel.contentRect(forFrameRect: space).height
        let h: CGFloat = expanded ? min(DesignTokens.Surface.scrollMaximum, maxHeight) : DesignTokens.Surface.scrollHeight
        let sizeRect = CGRect(x: 0, y: 0, width: DesignTokens.Surface.scrollWidth, height: h)
        let panelSize = panel.frameRect(forContentRect: sizeRect).size
        var target = Self.placement(size: panelSize, around: source.area, in: space)
        if !initial {
            let prior = CGRect(x: panel.frame.minX, y: panel.frame.maxY-panelSize.height,
                               width: panelSize.width, height: panelSize.height)
            if space.contains(prior) && !prior.intersects(source.area) { target = prior }
        }
        panel.setFrame(target, display: false)
        preview.isHidden = !expanded
        position.isHidden = !expanded || preview.image == nil
        nextButton.isHidden = !expanded
        // Leave room for the longer localized Save PNG title.
        let buttonHeight = DesignTokens.Surface.scrollButton
        pinButton.frame = CGRect(x: 10, y: 8, width: 72, height: buttonHeight)
        copyButton.frame = CGRect(x: 88, y: 8, width: 72, height: buttonHeight)
        saveButton.frame = CGRect(x: 166, y: 8, width: 98, height: buttonHeight)
        pauseButton.frame = CGRect(x: 10, y: 36, width: 124, height: buttonHeight)
        undoButton.frame = CGRect(x: 140, y: 36, width: 124, height: buttonHeight)
        expandButton.frame = CGRect(x: 10, y: 64, width: 254, height: buttonHeight)
        nextButton.frame = CGRect(x: 10, y: 92, width: 254, height: buttonHeight)
        heading.frame = CGRect(x: 70, y: h - 25, width: 134, height: 18)
        let y: CGFloat = expanded ? 122 : 94
        status.frame = CGRect(x: 12, y: y, width: 250, height: expanded ? 52 : 32)
        size.frame = CGRect(x: 12, y: status.frame.maxY, width: 250, height: 19)
        preview.frame = CGRect(x: 16, y: 196, width: 242, height: max(1, h-232))
        refresh()
    }

    @objc private func togglePreview() { setExpanded(!expanded) }
    private func setExpanded(_ value: Bool) {
        guard expanded != value, !ended else { return }
        expanded = value
        layoutPanel()
        if !expanded { preview.image = nil; return }
        let revision = revision
        Task { [weak self, stitcher] in
            let result = await stitcher.previewState()
            guard let self, !ended, expanded, revision == self.revision else { return }
            show(result)
        }
    }

    private func updateSize() {
        size.stringValue = L10n.pixelSize(String(Int((source.area.width * source.scale).rounded())), String(height))
    }
    func refreshLanguage() {
        panel.title = L10n.longCapture
        heading.stringValue = L10n.scrollHeading
        undoButton.title = L10n.backStep
        pinButton.title = L10n.pinResult
        copyButton.title = L10n.copyResult
        saveButton.title = L10n.save
        nextButton.title = L10n.nextPart
        status.stringValue = statusText()
        if height > 0 { updateSize() }
        refresh()
    }
    private func refresh() {
        expandButton.title = expanded ? L10n.previewLess : L10n.previewMore
        expandButton.isEnabled = !saving
        status.stringValue = paused ? statusText() : (expanded ? L10n.scrolling : L10n.compactScroll)
        pauseButton.title = paused ? L10n.resume : L10n.pause
        pauseButton.isEnabled = !unavailable && !saving && !limited && height > 0
        undoButton.isEnabled = !saving && canUndo
        let promoteNext = limited && !nextButton.isHidden && !unavailable
        if nextButton.primary != promoteNext { nextButton.primary = promoteNext }
        if pinButton.primary != !promoteNext { pinButton.primary = !promoteNext }
        nextButton.isEnabled = !saving && height > 0 && !unavailable
        for b in [pinButton, copyButton, saveButton] { b.isEnabled = !saving && height > 0 }
    }
    private func show(_ result: Stitcher.Update) {
        guard !ended else { return }
        if result.status == .joined { revision += 1 }
        if result.height != height {
            height = result.height
            updateSize()
        }
        canUndo = result.canUndo
        if expanded, let image = result.preview {
            preview.image = NSImage(cgImage: image, size: .zero)
            updateSize()
        }
        if height > 0, result.status == .joined || result.status == .revisited,
           let image = preview.image {
            position.isHidden = false
            let box = preview.frame
            let track = min(box.height, box.width * image.size.height / image.size.width)
            let ratio = track / CGFloat(height)
            let top = box.midY + track / 2 - CGFloat(result.viewport.lowerBound) * ratio
            let length = max(4, CGFloat(result.viewport.count) * ratio)
            position.frame = CGRect(x: box.maxX + 3, y: max(box.midY - track / 2, top - length),
                                    width: 4, height: length)
        }
        switch result.status {
        case .joined, .revisited, .unchanged: break
        case .uncertain: setExpanded(true); pause(L10n.mismatch)
        case .changed: unavailable = true; pause(L10n.stopped)
        case .limit: limited = true; pause(L10n.limit)
        }
        refresh()
    }
    private func resume() {
        guard !ended && !saving && !unavailable else { return }
        paused = false
        statusText = { L10n.scrolling }
        status.stringValue = statusText()
        refresh()
        let previous = loop
        loop = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            while !Task.isCancelled && !paused && !ended {
                do {
                    let frame = try await source.take()
                    try Task.checkCancellation()
                    let requested = expanded
                    let result = await stitcher.add(frame, preview: requested)
                    if expanded && !requested && (result.status == .joined || result.status == .revisited) {
                        show(await stitcher.previewState())
                    } else if !ended { show(result) }
                    try await Task.sleep(for: .milliseconds(115))
                } catch {
                    if !Task.isCancelled {
                        unavailable = true
                        pause(L10n.stopped)
                    }
                    return
                }
            }
        }
    }
    private func pause(_ note: @autoclosure @escaping () -> String) {
        paused = true
        loop?.cancel()
        statusText = note
        if unavailable || limited { setExpanded(true) }
        status.stringValue = statusText()
        refresh()
    }
    @objc private func togglePause() { if paused { resume() } else { pause(L10n.paused) } }
    @objc private func undo() {
        pause(L10n.paused)
        saving = true
        refresh()
        Task { [self] in
            await loop?.value
            let result = await stitcher.undo()
            saving = false
            limited = false
            show(result)
        }
    }
    @objc private func pin() { finish(.pin) }
    @objc private func copyResult() { finish(.copy) }
    @objc private func save() { finish(.save) }
    @objc private func next() { finish(.segment) }
    private enum Output { case pin, copy, save, segment }
    private func finish(_ output: Output) {
        guard !saving, !ended else { return }
        saving = true
        pause(L10n.paused)
        Task { [self] in
            await loop?.value
            guard !ended else { return }
            guard let image = await stitcher.composite() else {
                saving = false
                pause(L10n.renderError)
                return
            }
            guard !ended else { return }
            switch output {
            case .pin:
                let area = source.area
                let height = CGFloat(image.height) * area.width / CGFloat(image.width)
                stop()
                completion(image, CGRect(x: area.minX, y: area.maxY-height, width: area.width, height: height))
            case .copy:
                stop()
                copyImage(image)
            case .save:
                PNG.save(image, on: panel) { [weak self] saved in
                    guard let self, !ended else { return }
                    if saved { stop() } else { saving = false; refresh() }
                }
            case .segment:
                saveSegment(image)
            }
        }
    }

    private func saveSegment(_ image: CGImage) {
        guard let folder = segmentFolder else {
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.canCreateDirectories = true
            picker.message = L10n.segmentFolder
            picker.beginSheetModal(for: panel) { [weak self] answer in
                guard let self, !ended else { return }
                guard answer == .OK, let url = picker.url else { saving = false; refresh(); return }
                segmentFolder = url
                saveSegment(image)
            }
            return
        }
        Task { [self, segmentNumber] in
            do {
                let number = try await Task.detached(priority: .userInitiated) {
                    try PNG.writeSegment(image, folder: folder, startingAt: segmentNumber)
                }.value
                self.segmentNumber = number + 1
                completeSegment(saved: true)
            } catch {
                guard !ended else { return }
                segmentFolder = nil
                PNG.recover(image, error: error, on: panel) { [weak self] in self?.completeSegment(saved: $0) }
            }
        }
    }

    private func completeSegment(saved: Bool) {
        guard !ended else { return }
        guard saved else { saving = false; refresh(); return }
        Task { [self] in
            let result = await stitcher.reset()
            saving = false
            limited = false
            show(result)
            resume()
        }
    }
    func windowWillClose(_ notification: Notification) { end() }
    private func end() {
        guard !ended else { return }
        ended = true
        loop?.cancel()
        loop = nil
        closed?()
        closed = nil
    }
    func displayChanged() {
        unavailable = true
        pause(L10n.stopped)
    }
    func stop() {
        if ended { return }
        panel.close()
        end()
    }
}
