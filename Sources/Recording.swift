import AppKit
@preconcurrency import ScreenCaptureKit
import AVFoundation

struct RecordingArea: Sendable {
    let frame: CGRect
    let display: CGDirectDisplayID
    let screen: CGRect
    let scale: CGFloat

    @MainActor init?(_ frame: CGRect) {
        guard let owner = NSScreen.screens.first(where: { $0.frame.contains(frame) }),
            let id = owner.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
            min(frame.width, frame.height) * owner.backingScaleFactor >= 16
        else { return nil }
        self.init(frame: frame, display: id, screen: owner.frame, scale: owner.backingScaleFactor)
    }

    init(frame: CGRect, display: CGDirectDisplayID, screen: CGRect, scale: CGFloat) {
        self.frame = frame
        self.display = display
        self.screen = screen
        self.scale = scale
    }

    var source: CGRect {
        topDown(frame.offsetBy(dx: -screen.minX, dy: -screen.minY), height: screen.height)
    }

    func pixels(high: Bool) -> CGSize {
        let factor = min(scale, (high ? 2560 : 1920) / max(frame.width, frame.height))
        return CGSize(width: floor(frame.width * factor / 2) * 2, height: floor(frame.height * factor / 2) * 2)
    }

    func configuration(high: Bool, mouse: Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let size = pixels(high: high)
        config.sourceRect = source
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 3
        config.capturesAudio = false
        config.captureMicrophone = false
        config.showsCursor = mouse != 2
        config.showMouseClicks = mouse == 0
        return config
    }
}

final class RecordingStream: NSObject, SCRecordingOutputDelegate, SCStreamDelegate, @unchecked Sendable {
    enum Event: Sendable { case started, finished, failed(String), interrupted }
    private let pipe = AsyncStream<Event>.makeStream()
    var events: AsyncStream<Event> { pipe.stream }
    @MainActor private var stream: SCStream?
    @MainActor private(set) var output: SCRecordingOutput?

    @MainActor func start(filter: SCContentFilter, config: SCStreamConfiguration, url: URL) async throws {
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = url
        settings.videoCodecType = .h264
        settings.outputFileType = .mp4
        let writer = SCRecordingOutput(configuration: settings, delegate: self)
        let capture = SCStream(filter: filter, configuration: config, delegate: self)
        try capture.addRecordingOutput(writer)
        stream = capture
        output = writer
        try await capture.startCapture()
    }

    @MainActor func stop() async throws { try await stream?.stopCapture() }

    func recordingOutputDidStartRecording(_ output: SCRecordingOutput) { pipe.continuation.yield(.started) }
    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
        pipe.continuation.yield(.finished)
        pipe.continuation.finish()
    }
    func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
        pipe.continuation.yield(.failed(error.localizedDescription))
        pipe.continuation.finish()
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { pipe.continuation.yield(.interrupted) }
}

// Controls and the border are separate windows. Never exclude all of CropTack
// when the user wants to record a pin.
@MainActor
final class Recording: NSObject {
    static let preference = "experimentalRecording"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: preference) }
    enum Phase { case ready, countdown, starting, recording, finishing, ended }
    private(set) var phase = Phase.ready
    let area: RecordingArea
    private let panel = KeyPanel(.zero)
    private let border = KeyPanel(.zero)
    private let surface = FloatingSurface(radius: DesignTokens.Surface.panelRadius)
    private let mouse = NSPopUpButton()
    private let delay = NSPopUpButton()
    private let quality = NSPopUpButton()
    private let info = NSTextField(labelWithString: "")
    private let warning = NSTextField(labelWithString: L10n.movieWarning)
    private let button = NSButton()
    private let cancel = NSButton()
    private var stream: RecordingStream?
    private var clicks: RecordingClicks?
    private var file: MovieFile?
    private var preparation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var shortcut = false
    private let shortcuts: Shortcuts
    private let access: ScreenAccess
    private let contentFilter: @MainActor (CGDirectDisplayID, [CGWindowID]) async throws -> SCContentFilter
    var changed: () -> Void = {}
    var finished: (MovieFile?, CMTime?) -> Void = { _, _ in }
    var back: (() -> Void)?
    var isRunning: Bool { phase == .recording || phase == .starting || phase == .finishing }

    private static func displayFilter(_ id: CGDirectDisplayID, excluding ids: [CGWindowID]) async throws
        -> SCContentFilter
    {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw WindowSource.Failure.changed
        }
        return SCContentFilter(display: display, excludingWindows: content.windows.filter { ids.contains($0.windowID) })
    }

    init(
        _ area: RecordingArea, shortcuts: Shortcuts, access: ScreenAccess,
        contentFilter: @escaping @MainActor (CGDirectDisplayID, [CGWindowID]) async throws -> SCContentFilter =
            Recording.displayFilter
    ) {
        self.area = area
        self.shortcuts = shortcuts
        self.access = access
        self.contentFilter = contentFilter
        super.init()
        for window in [panel, border] {
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .statusBar
            window.isReleasedWhenClosed = false
        }
        border.hasShadow = false
        border.ignoresMouseEvents = true
        border.contentView?.wantsLayer = true
        border.contentView?.layer?.borderWidth = 2
        border.contentView?.layer?.borderColor = AppColor.accent.color.cgColor
        border.setFrame(area.frame.insetBy(dx: -2, dy: -2), display: true)
        panel.contentView = surface
        panel.title = L10n.movieTitle
        mouse.addItems(withTitles: [L10n.movieClicks, L10n.moviePointer, L10n.movieHidden])
        mouse.selectItem(at: min(2, max(0, UserDefaults.standard.integer(forKey: "movieMouse"))))
        delay.addItems(withTitles: [L10n.movieNow, L10n.movieDelay("3"), L10n.movieDelay("5")])
        quality.addItems(withTitles: [L10n.movieStandard, L10n.movieHigh])
        quality.selectItem(at: UserDefaults.standard.bool(forKey: "movieHigh") ? 1 : 0)
        quality.target = self
        quality.action = #selector(updateSize)
        for (control, title) in [(mouse, L10n.movieMouse), (delay, L10n.movieTimer), (quality, L10n.movieQuality)] {
            control.toolTip = title
            control.setAccessibilityLabel(title)
        }
        for b in [button, cancel] {
            b.target = self
            b.bezelStyle = .rounded
            b.action = #selector(press(_:))
        }
        button.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        info.font = DesignTokens.Font.digits
        warning.font = DesignTokens.Font.caption
        warning.textColor = .secondaryLabelColor
        for v: NSView in [info, warning, button, cancel, mouse, quality, delay] { surface.addSubview(v) }
    }

    private func place(_ size: CGSize) {
        let bounds = (panelScreen?.visibleFrame ?? area.screen).insetBy(dx: 6, dy: 6)
        let x = max(bounds.minX, min(area.frame.midX - size.width / 2, bounds.maxX - size.width))
        let gap = DesignTokens.Surface.anchorGap
        let below = area.frame.minY - gap - size.height
        let y = below >= bounds.minY ? below : min(bounds.maxY - size.height, area.frame.maxY + gap)
        panel.setFrame(CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size), display: true)
    }

    private var panelScreen: NSScreen? { NSScreen.screens.first { $0.frame == area.screen } }

    func show() {
        phase = .ready
        border.orderFrontRegardless()
        place(CGSize(width: 452, height: 118))
        for v in surface.controls { v.isHidden = false }
        warning.frame = CGRect(x: 15, y: 85, width: 422, height: 20)
        quality.isHidden = area.pixels(high: true) == area.pixels(high: false)
        mouse.frame = CGRect(x: 12, y: 49, width: quality.isHidden ? 210 : 148, height: 28)
        delay.frame =
            quality.isHidden
            ? CGRect(x: 230, y: 49, width: 210, height: 28)
            : CGRect(x: 164, y: 49, width: 112, height: 28)
        quality.frame = CGRect(x: 280, y: 49, width: 160, height: 28)
        info.frame = CGRect(x: 15, y: 15, width: 209, height: 20)
        cancel.frame = CGRect(x: 222, y: 9, width: 85, height: 32)
        button.frame = CGRect(x: 312, y: 9, width: 128, height: 32)
        button.title = L10n.movieStart
        cancel.title = L10n.cancel
        updateSize()
        panel.makeKeyAndOrderFront(nil)
        changed()
    }

    @objc private func updateSize() {
        let size = area.pixels(high: quality.indexOfSelectedItem == 1)
        info.stringValue = L10n.movieDimensions(String(Int(size.width)), String(Int(size.height)))
        button.isEnabled = min(size.width, size.height) >= 16
        if !button.isEnabled { info.stringValue = L10n.movieTooSmall }
    }

    @objc private func press(_ sender: NSButton) {
        if sender === button && phase == .ready {
            begin()
        } else if phase == .countdown {
            preparation?.cancel(); show()
        } else if phase == .ready {
            let restore = back; end(); restore?()
        } else {
            stop()
        }
    }

    private func authorized() async throws -> Bool {
        try Task.checkCancellation()
        let allowed = await access.check(forRecording: true)
        try Task.checkCancellation()
        guard allowed, Self.enabled else { end(); return false }
        return true
    }

    private func begin() {
        guard Self.enabled else { end(); return }
        phase = .countdown
        UserDefaults.standard.set(mouse.indexOfSelectedItem, forKey: "movieMouse")
        UserDefaults.standard.set(quality.indexOfSelectedItem == 1, forKey: "movieHigh")
        let seconds = [0, 3, 5][delay.indexOfSelectedItem]
        for v in [mouse, quality, delay] { v.isHidden = true }
        button.isHidden = true
        changed()
        preparation = Task { [weak self] in
            guard let self else { return }
            do {
                guard try await authorized() else { return }
                for n in (0..<seconds).reversed() {
                    info.stringValue = L10n.movieCountdown(String(n + 1))
                    try await Task.sleep(for: .seconds(1))
                }
                if seconds > 0 {
                    guard try await authorized() else { return }
                }
                try Task.checkCancellation()
                phase = .starting
                let ids = [panel, border].compactMap { CGWindowID(exactly: $0.windowNumber) }
                panel.orderOut(nil)
                border.orderOut(nil)
                changed()
                watchdog()
                let filter = try await contentFilter(area.display, ids)
                try Task.checkCancellation()
                guard let screen = RecordingArea(area.frame), screen.display == area.display,
                    screen.screen == area.screen,
                    screen.scale == area.scale, Self.enabled
                else { throw CancellationError() }
                let config = area.configuration(
                    high: quality.indexOfSelectedItem == 1, mouse: mouse.indexOfSelectedItem)
                if config.showMouseClicks {
                    let indicator = RecordingClicks(area.frame)
                    if indicator.install() {
                        clicks = indicator
                        config.showMouseClicks = false
                    }
                }
                let destination = try MovieFile()
                file = destination
                let capture = RecordingStream()
                stream = capture
                listener = Task { [weak self, events = capture.events] in
                    for await event in events {
                        guard let self, !Task.isCancelled else { return }
                        await handle(event)
                    }
                }
                try await capture.start(filter: filter, config: config, url: destination.url)
                if Task.isCancelled { try? await capture.stop() }
            } catch {
                guard !Task.isCancelled else { return }
                if ScreenAccess.classify(error) == .denied {
                    end()
                    access.captureFailed(error)
                } else {
                    end(error: L10n.movieError(error.localizedDescription))
                }
            }
        }
    }

    private func watchdog() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { self?.end(error: L10n.movieInterrupted) }
        }
    }

    private func handle(_ event: RecordingStream.Event) async {
        guard phase != .ended else { return }
        switch event {
        case .started:
            guard phase == .starting else { return }
            timeout?.cancel()
            phase = .recording
            clicks?.start()
            shortcut = shortcuts.installStop { [weak self] in self?.stop() }
            place(CGSize(width: shortcut ? 280 : 214, height: 46))
            warning.isHidden = true
            cancel.isHidden = true
            button.isHidden = false
            button.title = L10n.movieStop
            button.frame = CGRect(x: surface.bounds.width - 96, y: 7, width: 86, height: 32)
            info.frame = CGRect(x: 14, y: 13, width: surface.bounds.width - 110, height: 20)
            info.textColor = .systemRed
            border.contentView?.layer?.borderColor = NSColor.systemRed.cgColor
            border.orderFrontRegardless()
            if !panel.frame.intersects(area.frame) { panel.orderFrontRegardless() }
            let started = ProcessInfo.processInfo.systemUptime
            timer = Task { [weak self] in
                while !Task.isCancelled, let self {
                    let value = movieTime(floor(ProcessInfo.processInfo.systemUptime - started))
                    info.stringValue = shortcut ? L10n.movieStopKey(value) : value
                    if let space = try? file?.url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                        .volumeAvailableCapacity,
                        space < 128 * 1024 * 1024
                    {
                        stop(); return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            changed()
        case .interrupted:
            clicks?.stop()
            phase = .finishing
            watchdog()
            changed()
        case .failed(let description):
            end(error: L10n.movieError(description))
        case .finished:
            guard let file else { end(error: L10n.movieInterrupted); return }
            phase = .finishing
            watchdog()
            do { end(duration: try await file.duration()) } catch {
                end(error: L10n.movieError(error.localizedDescription))
            }
        }
    }

    func stop() {
        switch phase {
        case .recording:
            phase = .finishing
            clicks?.stop()
            timer?.cancel()
            panel.orderOut(nil)
            border.orderOut(nil)
            changed()
            watchdog()
            Task { [weak self, stream] in
                do { try await stream?.stop() } catch { self?.end(error: L10n.movieError(error.localizedDescription)) }
            }
        case .starting, .ready, .countdown: end()
        case .ended, .finishing: break
        }
    }

    private func end(duration: CMTime? = nil, error: String? = nil) {
        guard phase != .ended else { return }
        phase = .ended
        clicks?.stop()
        preparation?.cancel()
        listener?.cancel()
        timer?.cancel()
        timeout?.cancel()
        if shortcut { _ = shortcuts.installStop(nil) }
        if duration == nil, let stream { Task { try? await stream.stop() } }
        panel.close()
        border.close()
        let result = file
        file = nil
        stream = nil
        finished(duration == nil ? nil : result, duration)
        if let error { PinFeedback.notify(error, kind: .error) }
    }
}
