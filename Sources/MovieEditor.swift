import AppKit
@preconcurrency import AVKit
import UniformTypeIdentifiers

// A single pair of handles works for both trimming and removing a pause.
final class MovieTimeline: NSView {
    private var thumbs = [Int: NSImage]()
    private var generation: Task<Void, Never>?
    private var drag: (left: Bool?, start: Double, end: Double, head: Double, x: CGFloat)?
    var dragging: Bool { drag != nil }
    var previewDeletion = false { didSet { if previewDeletion != oldValue { needsDisplay = true } } }
    var full: Bool { start == 0 && end == duration }
    var enabled = false
    private(set) var duration = 0.0
    private(set) var start = 0.0
    private(set) var end = 0.0
    var time = 0.0 { didSet { needsDisplay = true } }
    var seek: (Double) -> Void = { _ in }
    var changed: () -> Void = {}
    private var strip: CGRect { bounds.insetBy(dx: 9, dy: 4) }
    private func x(_ t: Double) -> CGFloat { strip.minX + strip.width * t / max(duration, 0.001) }
    private var focusedLeft = true
    override var acceptsFirstResponder: Bool { true }

    func reset(_ draft: MovieDraft) {
        cancel()
        duration = draft.edits.duration.seconds
        start = draft.selection.lowerBound
        end = draft.selection.upperBound
        time = draft.head
        focusedLeft = true
        drag = nil
        needsDisplay = true
    }

    func load(_ asset: AVAsset) {
        generation?.cancel()
        thumbs.removeAll()
        let duration = self.duration
        needsDisplay = true
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 90)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        generation = Task { [weak self] in
            for i in 0..<12 {
                let t = CMTime(seconds: (Double(i) + 0.5) * duration / 12, preferredTimescale: 60000)
                guard !Task.isCancelled else { return }
                let image = try? await generator.image(at: t).image
                guard !Task.isCancelled else { return }
                if let image {
                    self?.thumbs[i] = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
                }
                self?.needsDisplay = true
            }
        }
    }
    func cancel() { generation?.cancel(); generation = nil; thumbs.removeAll() }

    override func draw(_ dirtyRect: NSRect) {
        let bar = strip
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bar, xRadius: 5, yRadius: 5).addClip()
        NSColor.controlBackgroundColor.setFill()
        bar.fill()
        for (i, image) in thumbs {
            let tile = CGRect(
                x: bar.minX + bar.width * CGFloat(i) / 12, y: bar.minY, width: bar.width / 12, height: bar.height)
            let size = image.size
            let f = max(tile.width / size.width, tile.height / size.height)
            let source = CGRect(
                x: (size.width - tile.width / f) / 2, y: (size.height - tile.height / f) / 2,
                width: tile.width / f, height: tile.height / f)
            image.draw(in: tile, from: source, operation: .copy, fraction: 1)
        }
        NSColor.black.withAlphaComponent(0.55).setFill()
        CGRect(x: bar.minX, y: bar.minY, width: x(start) - bar.minX, height: bar.height).fill()
        CGRect(x: x(end), y: bar.minY, width: bar.maxX - x(end), height: bar.height).fill()
        if previewDeletion {
            DesignTokens.Color.error.withAlphaComponent(0.38).setFill()
            CGRect(x: x(start), y: bar.minY, width: x(end) - x(start), height: bar.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let tint = previewDeletion ? DesignTokens.Color.error : AppColor.accent.color
        tint.setStroke()
        let line = NSBezierPath(rect: CGRect(x: x(start), y: bar.minY, width: x(end) - x(start), height: bar.height))
        line.lineWidth = 2
        line.stroke()
        for t in [start, end] {
            tint.setFill()
            NSBezierPath(
                roundedRect: CGRect(x: x(t) - 6, y: 2, width: 12, height: bounds.height - 4), xRadius: 5, yRadius: 5
            ).fill()
            (previewDeletion ? NSColor.white : AppColor.accent.foreground).setFill()
            CGRect(x: x(t) - 1, y: bounds.midY - 7, width: 2, height: 14).fill()
        }
        // Leave the grip visible when the playhead is parked on a handle.
        guard min(abs(x(time) - x(start)), abs(x(time) - x(end))) > 5 else { return }
        NSColor.black.setFill()
        CGRect(x: x(time) - 1.5, y: 0, width: 3, height: bounds.height).fill()
        NSColor.white.setFill()
        CGRect(x: x(time) - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
    }

    func adjust(left: Bool, value: Double) {
        guard enabled, duration >= 0.1, value.isFinite else { return }
        focusedLeft = left
        if left { start = max(0, min(value, end - 0.1)) } else { end = min(duration, max(start + 0.1, value)) }
        seek(left ? start : end)
        changed()
        needsDisplay = true
    }

    func selectEntireVideo() {
        start = 0
        end = duration
        changed()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        window?.makeFirstResponder(self)
        let px = convert(event.locationInWindow, from: nil).x
        let l = abs(px - x(start)), r = abs(px - x(end))
        let side: Bool? = min(l, r) <= 9 ? l < r : nil
        drag = (side, start, end, time, px)
        if let side { focusedLeft = side } else { scrub(px) }
    }
    private func scrub(_ px: CGFloat) {
        seek(max(0, min(duration, (px - strip.minX) / strip.width * duration)))
    }
    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let px = convert(event.locationInWindow, from: nil).x
        guard let left = drag.left else { scrub(px); return }
        let span = event.modifierFlags.contains(.option) ? min(10, duration) : duration
        adjust(left: left, value: (left ? drag.start : drag.end) + (px - drag.x) * span / strip.width)
    }
    override func mouseUp(with event: NSEvent) { drag = nil }
    override func cancelOperation(_ sender: Any?) {
        guard let drag else { return }
        start = drag.start
        end = drag.end
        self.drag = nil
        seek(drag.head)
        changed()
        needsDisplay = true
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, dragging {
            cancelOperation(nil)
        } else if event.keyCode == 123 || event.keyCode == 124 {
            let delta = (event.keyCode == 123 ? -1.0 : 1) * (event.modifierFlags.contains(.shift) ? 1 : 0.1)
            adjust(left: focusedLeft, value: (focusedLeft ? start : end) + delta)
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class MovieDrag: NSButton, NSDraggingSource {
    var url: URL?
    var dragging = false
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        guard let url, isEnabled else { return }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            PinFeedback.notify(L10n.movieMissing, kind: .error)
            return
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        item.setDraggingFrame(CGRect(origin: .zero, size: CGSize(width: 40, height: 40)), contents: icon)
        dragging = true
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        dragging = false
    }
}

private final class MoviePanel: NSPanel {
    var shortcut: (NSEvent) -> Bool = { _ in false }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, shortcut(event) { return }
        super.sendEvent(event)
    }
}

@MainActor
final class MovieEditor: NSWindowController, NSWindowDelegate {
    let file: MovieFile
    let original: MovieEdits
    private(set) var edits: MovieEdits
    private var undo = [MovieDraft]()
    private var redo = [MovieDraft]()
    private var exported = [(MovieEdits, URL)]()
    private var pending = [UUID: MovieEdits]()
    private let player = AVPlayer()
    private let video = AVPlayerView()
    private var observer: Any?
    private var load: Task<Void, Never>?
    private let play = CaptureButton("play.fill", L10n.moviePlay)
    private let scrubber = NSSlider()
    private let position = NSTextField(labelWithString: "")
    private let length = NSTextField(labelWithString: "")
    private let timeline = MovieTimeline()
    private let summary = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private let drag = MovieDrag()
    private lazy var save = FloatingButton(L10n.movieSave, target: self, action: #selector(saveMovie))
    private let all = NSButton()
    private let previous = CaptureButton("arrow.uturn.backward", L10n.undo)
    private let next = CaptureButton("arrow.uturn.forward", L10n.redo)
    private let remove = CaptureButton("trash", L10n.movieDelete)
    private let more = CaptureButton("ellipsis", L10n.movieMore)
    private var ready = false
    private var playing = false
    private var hoveringDelete = false
    var submit: (MovieExport) -> Void = { _ in }
    var closed: () -> Void = {}
    var retake: (() -> Void)?
    private(set) var output: MovieEdits?
    var saved: Bool {
        (edits == original && (file.savedOriginal != nil || file.savingOriginal))
            || exported.contains { $0.0 == edits } || pending.values.contains(edits)
    }
    var draft: MovieDraft {
        MovieDraft(edits, selection: timeline.start...timeline.end, head: timeline.time)
    }
    func contains(_ id: UUID) -> Bool { pending[id] != nil }

    init(file: MovieFile, original: MovieEdits, draft: MovieDraft) {
        self.file = file
        self.original = original
        self.edits = draft.edits
        let panel = MoviePanel(
            contentRect: CGRect(x: 0, y: 0, width: 590, height: 464),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.delegate = self
        panel.shortcut = { [weak self] in self?.handle($0) ?? false }
        panel.center()
        let root = panel.contentView!
        video.player = player
        video.controlsStyle = .none
        video.frame = CGRect(x: 0, y: 156, width: 590, height: 308)
        root.addSubview(video)

        let transport = FloatingSurface(frame: CGRect(x: 97, y: 168, width: 396, height: 36),
                                        radius: 18, withinWindow: true)
        root.addSubview(transport)
        for view in [play, position, scrubber, length] { transport.addSubview(view) }
        play.frame = CGRect(x: 4, y: 3, width: 30, height: 30)
        play.target = self
        play.action = #selector(togglePlayback)
        position.frame = CGRect(x: 36, y: 9, width: 70, height: 18)
        length.frame = CGRect(x: 314, y: 9, width: 72, height: 18)
        for field in [position, length] {
            field.font = DesignTokens.Font.digits
            field.alignment = .center
        }
        scrubber.frame = CGRect(x: 110, y: 7, width: 200, height: 22)
        scrubber.isContinuous = true
        scrubber.target = self
        scrubber.action = #selector(scrub)

        let bar = FloatingSurface(frame: CGRect(x: 8, y: 8, width: 574, height: 140),
                                  radius: DesignTokens.Surface.panelRadius, withinWindow: true)
        root.addSubview(bar)
        for view in [timeline, label, all, drag, summary, save] { bar.addSubview(view) }
        timeline.frame = CGRect(x: 5, y: 76, width: 564, height: 56)
        timeline.seek = { [weak self] in self?.seek($0) }
        timeline.changed = { [weak self] in self?.refreshSelection() }
        timeline.setAccessibilityElement(true)
        timeline.setAccessibilityRole(.group)
        panel.initialFirstResponder = timeline
        label.font = DesignTokens.Font.digits
        all.isBordered = false
        all.font = DesignTokens.Font.hint
        all.target = self
        all.action = #selector(selectEntireVideo)
        drag.frame = CGRect(x: 438, y: 47, width: 124, height: 25)
        drag.isBordered = false
        drag.font = DesignTokens.Font.hint
        drag.image = FloatingSymbol.image("doc", size: DesignTokens.Symbol.small)
        drag.imagePosition = .imageLeading
        drag.contentTintColor = .secondaryLabelColor

        let tools = [previous, next, remove, more]
        let actions = [#selector(history(_:)), #selector(history(_:)), #selector(deleteSelection), #selector(showMore)]
        for (index, button) in tools.enumerated() {
            button.target = self
            button.action = actions[index]
            let side = DesignTokens.Toolbar.target
            button.frame = CGRect(x: 10 + CGFloat(index) * DesignTokens.Toolbar.pitch, y: 8, width: side, height: side)
            bar.addSubview(button)
        }
        remove.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                               owner: self, userInfo: nil))
        let separator = NSBox(frame: CGRect(x: 14, y: 42, width: 546, height: 1))
        separator.boxType = .separator
        bar.addSubview(separator)
        summary.font = DesignTokens.Font.digits
        summary.textColor = .secondaryLabelColor
        summary.alignment = .right
        save.primary = true
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        previous.keyEquivalent = "z"
        previous.keyEquivalentModifierMask = .command
        next.keyEquivalent = "z"
        next.keyEquivalentModifierMask = [.command, .shift]
        rebuild(draft)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) {
            [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.playing, t.isNumeric else { return }
                self.updateHead(t.seconds)
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if timeline.dragging {
            if event.keyCode == 53 { timeline.cancelOperation(nil) }
            return true
        }
        guard ready else { return false }
        if flags == .command, key == "a" { selectEntireVideo(); return true }
        if flags == .command, key == "s" { saveMovie(); return true }
        if key == "z", flags == .command || flags == [.command, .shift] {
            history(flags.contains(.shift) ? next : previous)
            return true
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 51, 117:
            if !event.isARepeat && remove.isEnabled { deleteSelection() }
        case 49:
            if window?.firstResponder is NSButton { return false }
            if !event.isARepeat { togglePlayback() }
        default:
            guard key == "i" || key == "o" else { return false }
            window?.makeFirstResponder(timeline)
            timeline.adjust(left: key == "i", value: timeline.time)
        }
        return true
    }

    private func updateHead(_ value: Double) {
        timeline.time = value
        scrubber.doubleValue = value
        position.stringValue = movieTime(value, precise: true)
    }

    private func showPlaybackState() {
        play.image = FloatingSymbol.image(playing ? "pause.fill" : "play.fill")
        play.setLabel(playing ? L10n.moviePause : L10n.moviePlay)
    }

    private func pause() {
        player.pause()
        guard playing else { return }
        player.currentItem?.forwardPlaybackEndTime = .invalid
        playing = false
        showPlaybackState()
    }

    @objc private func togglePlayback() {
        guard ready, let item = player.currentItem else { return }
        if playing { pause(); return }
        if timeline.time < timeline.start || timeline.time >= timeline.end - 0.00001 {
            seek(timeline.start)
        }
        item.forwardPlaybackEndTime = timeline.full ? .invalid : CMTime(seconds: timeline.end, preferredTimescale: 60000)
        playing = true
        showPlaybackState()
        player.play()
    }

    @objc private func playbackEnded(_ note: Notification) {
        guard playing, note.object as? AVPlayerItem === player.currentItem else { return }
        pause()
        updateHead(timeline.end)
    }

    @objc private func scrub() { seek(scrubber.doubleValue) }

    private func seek(_ value: Double) {
        guard ready else { return }
        pause()
        updateHead(value)
        let t = CMTime(seconds: value, preferredTimescale: 60000)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    @objc private func selectEntireVideo() {
        pause()
        timeline.selectEntireVideo()
        window?.makeFirstResponder(timeline)
    }

    override func mouseEntered(with event: NSEvent) { hoveringDelete = true; previewDeletion() }
    override func mouseExited(with event: NSEvent) { hoveringDelete = false; previewDeletion() }

    private func previewDeletion() {
        let deleting = hoveringDelete && remove.isEnabled
        timeline.previewDeletion = deleting
        let start = movieTime(timeline.start, precise: true)
        let end = movieTime(timeline.end, precise: true)
        let range = timeline.full ? L10n.movieFullRange(start, end) : L10n.movieRange(start, end)
        timeline.setAccessibilityValue(range)
        label.stringValue = deleting
            ? L10n.movieAfterDelete(movieTime(timeline.duration - timeline.end + timeline.start, precise: true)) : range
        label.textColor = deleting ? DesignTokens.Color.error : .labelColor
        label.frame = CGRect(x: 15, y: 50, width: min(320, ceil(label.intrinsicContentSize.width)), height: 18)
        all.frame = CGRect(x: label.frame.maxX + 6, y: 48, width: ceil(all.intrinsicContentSize.width) + 8, height: 24)
        remove.contentTintColor = deleting ? DesignTokens.Color.error : .labelColor
    }

    func refresh() {
        window?.title = file.savingOriginal ? L10n.movieSavingOriginal
            : file.savedOriginal?.lastPathComponent ?? L10n.movieAutoSaveFailed
        timeline.toolTip = L10n.movieTimelineHelp
        timeline.setAccessibilityLabel(L10n.movieTimelineHelp)
        scrubber.setAccessibilityLabel(L10n.moviePlayhead)
        previous.setLabel(L10n.undo)
        next.setLabel(L10n.redo)
        remove.setLabel(L10n.movieDelete)
        more.setLabel(L10n.movieMore)
        all.title = L10n.movieSelectAll
        all.contentTintColor = AppColor.accent.color
        all.toolTip = L10n.movieSelectAllHelp
        showPlaybackState()
        refreshSelection()
    }

    private func refreshSelection() {
        output = timeline.full ? edits : edits.edited(from: timeline.start, to: timeline.end, keep: true)
        let url = exported.last { $0.0 == output }?.1 ?? (output == original ? file.savedOriginal : nil)
        drag.url = url
        drag.isHidden = url == nil
        if let url {
            drag.title = L10n.movieDrag(url.pathExtension.uppercased())
            let width = ceil(drag.intrinsicContentSize.width)
            drag.frame = CGRect(x: 558 - width, y: 47, width: width, height: 25)
            drag.toolTip = url.path
            drag.setAccessibilityLabel(drag.title)
        }
        timeline.enabled = ready
        play.isEnabled = ready
        scrubber.isEnabled = ready
        all.isHidden = timeline.full
        all.isEnabled = ready
        previous.isEnabled = ready && !undo.isEmpty
        next.isEnabled = ready && !redo.isEmpty
        remove.isEnabled = ready && !timeline.full &&
            edits.edited(from: timeline.start, to: timeline.end, keep: false) != nil
        more.isEnabled = ready && (!timeline.full || url != nil || (retake != nil && Recording.enabled))
        previewDeletion()
        save.isEnabled = ready && !file.savingOriginal && output != nil && !pending.values.contains(where: { $0 == output })
        save.title = !timeline.full ? L10n.movieExportSelection : edits != original ? L10n.movieExport
            : file.savedOriginal != nil || file.savingOriginal ? L10n.movieSaveCopy : L10n.movieSave
        save.toolTip = save.title
        let width = max(96, ceil(save.intrinsicContentSize.width) + 24)
        save.frame = CGRect(x: 562 - width, y: 10, width: width, height: DesignTokens.Toolbar.disk)
        summary.frame = CGRect(x: save.frame.minX - 190, y: 14, width: 178, height: 18)
        let format = output == original ? file.url.pathExtension.uppercased() : "MP4"
        summary.stringValue = L10n.movieSummary(format, movieTime(timeline.end - timeline.start, precise: true))
    }

    func actionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ selector: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
        }
        add(L10n.movieTrim, #selector(trimSelection), enabled: !timeline.full && output != nil)
        if drag.url != nil { add(L10n.movieReveal, #selector(reveal)) }
        if retake != nil && Recording.enabled { add(L10n.movieAgain, #selector(repeatArea)) }
        return menu
    }

    @objc private func showMore() {
        pause()
        actionsMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }
    @objc private func reveal() {
        if let url = drag.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    @objc private func repeatArea() {
        guard Recording.enabled, let retake else { return }
        pause()
        window?.orderOut(nil)
        retake()
    }

    private func rebuild(_ state: MovieDraft) {
        pause()
        load?.cancel()
        ready = false
        edits = state.edits
        timeline.reset(state)
        length.stringValue = movieTime(timeline.duration, precise: true)
        scrubber.maxValue = timeline.duration
        updateHead(state.head)
        refresh()
        let source = AVURLAsset(url: file.url)
        load = Task { [weak self] in
            do {
                guard let track = try await source.loadTracks(withMediaType: .video).first else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let sound = try await source.loadTracks(withMediaType: .audio).first
                let transform = try await track.load(.preferredTransform)
                guard let self, !Task.isCancelled else { return }
                let asset: AVAsset = try edits == original ? source
                    : edits.composition(track: track, sound: sound, transform: transform)
                NotificationCenter.default.removeObserver(self, name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
                let item = AVPlayerItem(asset: asset)
                NotificationCenter.default.addObserver(self, selector: #selector(playbackEnded(_:)),
                    name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
                player.replaceCurrentItem(with: item)
                timeline.load(asset)
                ready = true
                seek(state.head)
                refresh()
            } catch {
                guard !Task.isCancelled, let self else { return }
                summary.stringValue = L10n.movieInterrupted
                PinFeedback.notify(L10n.movieError(error.localizedDescription), kind: .error)
            }
        }
    }
    @objc private func trimSelection() { cut(keep: true) }
    @objc private func deleteSelection() { cut(keep: false) }
    private func cut(keep: Bool) {
        guard ready, !timeline.full,
              let result = edits.edited(from: timeline.start, to: timeline.end, keep: keep) else { return }
        undo.append(draft)
        redo.removeAll()
        let head = keep ? 0 : max(0, min(result.duration.seconds, timeline.start) - 1)
        rebuild(MovieDraft(result, head: head))
        window?.makeFirstResponder(timeline)
    }
    @objc private func history(_ button: NSButton) {
        guard ready else { return }
        if button === previous, let value = undo.popLast() {
            redo.append(draft)
            rebuild(value)
        } else if button === next, let value = redo.popLast() {
            undo.append(draft)
            rebuild(value)
        }
        window?.makeFirstResponder(timeline)
    }

    func present() {
        refresh()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    @objc func saveMovie() {
        guard let window, window.attachedSheet == nil, save.isEnabled, let output else { return }
        pause()
        let panel = NSSavePanel()
        let folder = MovieSaveFolder()
        let directory = folder.initialDirectory
        panel.directoryURL = directory
        if directory != folder.preferred { panel.message = L10n.movieFolderUnavailable }
        let source = file.savedOriginal ?? file.url
        let copyMOV = output == original && source.pathExtension.lowercased() == "mov"
        panel.allowedContentTypes = [copyMOV ? .quickTimeMovie : .mpeg4Movie]
        let stem = source.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = copyMOV ? L10n.movieMOVCopyName(stem)
            : output != original ? L10n.movieEditedName(stem)
            : file.savedOriginal != nil ? L10n.movieCopyName(stem) : source.lastPathComponent
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard url.standardizedFileURL != source.standardizedFileURL else {
                PinFeedback.notify(L10n.movieChooseNewName, kind: .error)
                return
            }
            do {
                let job = try MovieExport(
                    file: file, original: original, edits: output, destination: url, existing: MovieExport.identity(url))
                submitExport(job)
            } catch { PinFeedback.notify(L10n.movieError(error.localizedDescription), kind: .error) }
        }
    }
    func submitExport(_ job: MovieExport) {
        var job = job
        job.draft = draft
        pending[job.id] = job.edits
        refresh()
        submit(job)
    }
    func completed(_ job: MovieExport, success: Bool) {
        pending[job.id] = nil
        if success {
            exported.removeAll { $0.0 == job.edits || $0.1 == job.destination }
            exported.append((job.edits, job.destination))
            if job.edits == original && file.savedOriginal == nil { file.savedOriginal = job.destination }
        }
        refresh()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !drag.dragging, sender.attachedSheet == nil else { return false }
        if saved { return true }
        pause()
        let alert = NSAlert()
        alert.messageText = file.savedOriginal != nil || file.savingOriginal
            ? L10n.movieDiscardEdits : L10n.movieDiscardQuestion
        alert.addButton(withTitle: L10n.cancel)
        alert.addButton(withTitle: L10n.movieDiscard)
        alert.beginSheetModal(for: sender) { response in
            if response == .alertSecondButtonReturn { sender.close() }
        }
        return false
    }
    func windowWillClose(_ notification: Notification) {
        load?.cancel()
        timeline.cancel()
        NotificationCenter.default.removeObserver(self, name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        pause()
        player.replaceCurrentItem(with: nil)
        closed()
    }
    func windowDidMiniaturize(_ notification: Notification) { pause() }
}
