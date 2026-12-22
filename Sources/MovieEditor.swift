import AppKit
@preconcurrency import AVKit
import UniformTypeIdentifiers

// A single pair of handles works for both trimming and removing a pause.
final class MovieTimeline: NSView {
    private var thumbs = [Int: NSImage]()
    private var generation: Task<Void, Never>?
    private var drag: (left: Bool, start: Double, end: Double, x: CGFloat)?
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

    func load(_ asset: AVAsset, duration: Double) {
        generation?.cancel()
        thumbs.removeAll()
        self.duration = duration
        start = 0
        end = duration
        needsDisplay = true
        let generator = AVAssetImageGenerator(asset: asset)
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
        let tint = AppColor.accent.color
        tint.setStroke()
        let line = NSBezierPath(rect: CGRect(x: x(start), y: bar.minY, width: x(end) - x(start), height: bar.height))
        line.lineWidth = 3
        line.stroke()
        for t in [start, end] {
            tint.setFill()
            NSBezierPath(
                roundedRect: CGRect(x: x(t) - 6, y: 2, width: 12, height: bounds.height - 4), xRadius: 5, yRadius: 5
            ).fill()
            NSColor.white.setFill()
            CGRect(x: x(t) - 1, y: bounds.midY - 7, width: 2, height: 14).fill()
        }
        NSColor.black.setFill()
        CGRect(x: x(time) - 1.5, y: 0, width: 3, height: bounds.height).fill()
        NSColor.white.setFill()
        CGRect(x: x(time) - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
    }

    func adjust(left: Bool, value: Double) {
        guard duration >= 0.1 else { return }
        focusedLeft = left
        if left { start = max(0, min(value, end - 0.1)) } else { end = min(duration, max(start + 0.1, value)) }
        seek(left ? start : max(start, end - 1 / 30))
        changed()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let px = convert(event.locationInWindow, from: nil).x
        let l = abs(px - x(start)), r = abs(px - x(end))
        if min(l, r) <= 9 { drag = (l < r, start, end, px) } else { scrub(px) }
    }
    private func scrub(_ px: CGFloat) {
        seek(max(0, min(duration, (px - strip.minX) / strip.width * duration)))
    }
    override func mouseDragged(with event: NSEvent) {
        let px = convert(event.locationInWindow, from: nil).x
        guard let drag else { scrub(px); return }
        let span = event.modifierFlags.contains(.option) ? min(10, duration) : duration
        adjust(left: drag.left, value: (drag.left ? drag.start : drag.end) + (px - drag.x) * span / strip.width)
    }
    override func mouseUp(with event: NSEvent) { drag = nil }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let drag {
            start = drag.start; end = drag.end
            self.drag = nil
            changed()
            needsDisplay = true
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
    var source: MovieFile?
    var dragging = false
    override func mouseDown(with event: NSEvent) {
        guard let url, isEnabled else { return }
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

@MainActor
final class MovieEditor: NSWindowController, NSWindowDelegate {
    let file: MovieFile
    let original: MovieEdits
    private(set) var edits: MovieEdits
    private var undo = [MovieEdits]()
    private var redo = [MovieEdits]()
    private var exported: (MovieEdits, URL)?
    private var pending = [UUID: MovieEdits]()
    private let player = AVPlayer()
    private let video = AVPlayerView()
    private var observer: Any?
    private var load: Task<Void, Never>?
    private let timeline = MovieTimeline()
    private let summary = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private let drag = MovieDrag()
    private let edit = NSButton()
    private let save = NSButton()
    private let again = NSButton()
    private let trim = NSButton()
    private let remove = NSButton()
    private let previous = NSButton()
    private let next = NSButton()
    private let begin = NSButton()
    private let finish = NSButton()
    private var editing = false
    private var ready = false
    private var changeControls: [NSView] { [timeline, label, trim, remove, previous, next, begin, finish] }
    var submit: (MovieExport) -> Void = { _ in }
    var closed: () -> Void = {}
    var retake: (() -> Void)?
    var saved: Bool { exported?.0 == edits || pending.values.contains(edits) }
    func contains(_ id: UUID) -> Bool { pending[id] != nil }

    init(file: MovieFile, original: MovieEdits, edits: MovieEdits) {
        self.file = file
        self.original = original
        self.edits = edits
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 590, height: 360),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = L10n.moviePreview
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.delegate = self
        panel.center()
        let root = panel.contentView!
        video.player = player
        video.controlsStyle = .inline
        for v in [video, summary, drag, edit, save, again] + changeControls { root.addSubview(v) }
        summary.font = DesignTokens.Font.digits
        label.font = DesignTokens.Font.digits
        timeline.toolTip = L10n.movieTimelineHelp
        timeline.setAccessibilityLabel(L10n.movieTimelineHelp)
        timeline.seek = { [weak self] in self?.seek($0) }
        timeline.changed = { [weak self] in self?.refreshSelection() }
        func setup(_ b: NSButton, _ name: String, _ action: Selector) {
            b.title = name
            b.bezelStyle = .rounded
            b.target = self
            b.action = action
        }
        setup(edit, L10n.movieEdit, #selector(toggle))
        setup(again, L10n.movieAgain, #selector(repeatArea))
        setup(save, L10n.movieSave, #selector(saveMovie))
        setup(trim, L10n.movieTrim, #selector(cut(_:)))
        setup(remove, L10n.movieDelete, #selector(cut(_:)))
        setup(previous, L10n.undo, #selector(history(_:)))
        setup(next, L10n.redo, #selector(history(_:)))
        setup(begin, L10n.movieIn, #selector(mark(_:)))
        setup(finish, L10n.movieOut, #selector(mark(_:)))
        for (b, key) in [(begin, "i"), (finish, "o"), (save, "s"), (previous, "z"), (next, "z")] {
            b.keyEquivalent = key
            b.keyEquivalentModifierMask =
                b === next ? [.command, .shift] : (b === begin || b === finish ? [] : [.command])
        }
        drag.title = L10n.movieDrag
        drag.bezelStyle = .rounded
        drag.source = file
        save.bezelColor = AppColor.accent.color
        layout()
        rebuild(at: 0)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) {
            [weak self] t in
            MainActor.assumeIsolated {
                if t.isNumeric { self?.timeline.time = t.seconds }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func layout() {
        let y: CGFloat = editing ? 136 : 0
        let top = window?.frame.maxY ?? 0
        window?.setContentSize(CGSize(width: 590, height: 360 + y))
        if let window { window.setFrameTopLeftPoint(CGPoint(x: window.frame.minX, y: top)) }
        video.frame = CGRect(x: 0, y: 52 + y, width: 590, height: 308)
        summary.frame = CGRect(x: 12, y: 16, width: 157, height: 20)
        for (b, x, w) in [(again, 169, 80), (drag, 249, 104), (edit, 353, 90), (save, 443, 138)] {
            b.frame = CGRect(x: x + 2, y: 9, width: w - 4, height: 32)
        }
        changeControls.forEach { $0.isHidden = !editing }
        timeline.frame = CGRect(x: 12, y: 123, width: 566, height: 58)
        label.frame = CGRect(x: 15, y: 96, width: 560, height: 20)
        for (b, x, w) in [
            (begin, 9, 86), (finish, 95, 86), (previous, 181, 74), (next, 255, 74), (trim, 329, 122),
            (remove, 451, 130),
        ] {
            b.frame = CGRect(x: x + 2, y: 58, width: w - 4, height: 32)
        }
        edit.title = editing ? L10n.done : L10n.movieEdit
        refresh()
    }

    @objc private func toggle() {
        editing.toggle()
        if editing, let asset = player.currentItem?.asset {
            timeline.load(asset, duration: edits.duration.seconds)
        } else {
            timeline.cancel()
        }
        layout()
    }
    @objc private func repeatArea() {
        guard Recording.enabled else { return }
        player.pause()
        window?.orderOut(nil)
        retake?()
    }

    func refresh() {
        let url = exported?.0 == edits ? exported?.1 : edits == original ? file.url : nil
        drag.url = url
        drag.isEnabled = url != nil
        drag.toolTip = url == nil ? L10n.movieExportFirst : L10n.movieDrag
        edit.isEnabled = ready
        again.isHidden = retake == nil || !Recording.enabled
        save.isEnabled = ready && !pending.values.contains(edits)
        save.title = edits == original ? L10n.movieSave : L10n.movieExport
        let size = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        summary.stringValue = L10n.movieSummary(
            movieTime(edits.duration.seconds),
            size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? L10n.movieEdited)
        refreshSelection()
    }
    private func refreshSelection() {
        guard editing else { return }
        label.stringValue = L10n.movieRange(
            movieTime(timeline.start), movieTime(timeline.end),
            movieTime(edits.duration.seconds - timeline.end + timeline.start))
        previous.isEnabled = ready && !undo.isEmpty
        next.isEnabled = ready && !redo.isEmpty
        begin.isEnabled = ready
        finish.isEnabled = ready
        trim.isEnabled = ready && edits.edited(from: timeline.start, to: timeline.end, keep: true) != nil
        remove.isEnabled = ready && edits.edited(from: timeline.start, to: timeline.end, keep: false) != nil
    }
    private func seek(_ value: Double) {
        guard ready else { return }
        player.pause()
        timeline.time = value
        let t = CMTime(seconds: value, preferredTimescale: 60000)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    private func rebuild(at time: Double) {
        player.pause()
        load?.cancel()
        ready = false
        refresh()
        let source = AVURLAsset(url: file.url)
        load = Task { [weak self] in
            do {
                guard let track = try await source.loadTracks(withMediaType: .video).first else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let sound = try await source.loadTracks(withMediaType: .audio).first
                guard let self, !Task.isCancelled else { return }
                let asset: AVAsset = try edits == original ? source : edits.composition(track: track, sound: sound)
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                if editing { timeline.load(asset, duration: edits.duration.seconds) }
                ready = true
                seek(time)
                refresh()
            } catch {
                guard !Task.isCancelled, let self else { return }
                summary.stringValue = L10n.movieInterrupted
                PinFeedback.notify(L10n.movieError(error.localizedDescription), kind: .error)
            }
        }
    }
    @objc private func mark(_ b: NSButton) {
        window?.makeFirstResponder(timeline)
        timeline.adjust(left: b === begin, value: timeline.time)
    }
    @objc private func cut(_ b: NSButton) {
        guard let result = edits.edited(from: timeline.start, to: timeline.end, keep: b === trim) else { return }
        undo.append(edits)
        redo.removeAll()
        edits = result
        rebuild(at: b === trim ? 0 : max(0, min(result.duration.seconds, timeline.start) - 1))
    }
    @objc private func history(_ b: NSButton) {
        if b === previous, let value = undo.popLast() {
            redo.append(edits); edits = value
        } else if b === next, let value = redo.popLast() {
            undo.append(edits); edits = value
        }
        rebuild(at: 0)
    }
    func present() {
        refresh()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    @objc func saveMovie() {
        guard let window, window.attachedSheet == nil, save.isEnabled else { return }
        player.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "CropTack-\(Int(Date().timeIntervalSince1970)).mp4"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                let job = try MovieExport(
                    file: file, original: original, edits: edits, destination: url, existing: MovieExport.identity(url))
                submitExport(job)
            } catch { PinFeedback.notify(L10n.movieError(error.localizedDescription), kind: .error) }
        }
    }
    func submitExport(_ job: MovieExport) {
        pending[job.id] = job.edits
        refresh()
        submit(job)
    }
    func completed(_ job: MovieExport, success: Bool) {
        pending[job.id] = nil
        if success { exported = (job.edits, job.destination) }
        refresh()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !drag.dragging, sender.attachedSheet == nil else { return false }
        if saved { return true }
        player.pause()
        let alert = NSAlert()
        alert.messageText = L10n.movieDiscardQuestion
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
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        player.pause()
        player.replaceCurrentItem(with: nil)
        closed()
    }
    func windowDidMiniaturize(_ notification: Notification) { player.pause() }
}
