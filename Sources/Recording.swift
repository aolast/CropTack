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

    func controlFrame(size: CGSize, visibleFrame: CGRect) -> CGRect {
        let gap = DesignTokens.Surface.anchorGap
        let bounds = visibleFrame.insetBy(dx: gap, dy: gap)
        let x = max(bounds.minX, min(frame.midX - size.width / 2, bounds.maxX - size.width)).rounded()
        let y = max(bounds.minY, min(frame.midY - size.height / 2, bounds.maxY - size.height)).rounded()
        let candidates = [
            CGPoint(x: x, y: floor(frame.minY - gap - size.height)),
            CGPoint(x: x, y: ceil(frame.maxY + gap)),
            CGPoint(x: ceil(frame.maxX + gap), y: y),
            CGPoint(x: floor(frame.minX - gap - size.width), y: y),
        ]
        for origin in candidates {
            let rect = CGRect(origin: origin, size: size)
            if bounds.contains(rect) { return rect }
        }
        return CGRect(x: x, y: bounds.maxY - size.height, width: size.width, height: size.height)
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


// Build both filters from the same snapshot. An application-level exclusion
// covers new pins and settings windows opened after the recording starts.
@MainActor
struct RecordingFilters {
    let excludingApp: SCContentFilter
    let includingApp: SCContentFilter

    func selected(_ include: Bool) -> SCContentFilter { include ? includingApp : excludingApp }

    static func display(_ id: CGDirectDisplayID, border: CGWindowID, marker: CGWindowID) async throws -> Self {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == id }),
            let frame = content.windows.first(where: { $0.windowID == border }),
            let app = frame.owningApplication, app.processID == getpid(),
            let ring = content.windows.first(where: { $0.windowID == marker }),
            ring.owningApplication?.processID == app.processID
        else { throw WindowSource.Failure.changed }
        return Self(
            excludingApp: SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [ring]),
            includingApp: SCContentFilter(display: display, excludingWindows: [frame]))
    }
}

@MainActor
final class Recording: NSObject {
    static let preference = "experimentalRecording"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: preference) }
    enum Phase { case ready, countdown, starting, recording, finishing, ended }
    private(set) var phase = Phase.ready
    let area: RecordingArea
    private let panel = KeyPanel(.zero)
    private let border = KeyPanel(.zero)
    private let bar = RecordingBar()
    private var highlight: NSSwitch { bar.highlight }
    private var button: CaptureButton { bar.action }
    private var cancel: CaptureButton { bar.cancel }
    private var quality: NSPopUpButton { bar.quality }
    private var delay: NSPopUpButton { bar.delay }
    private var info: NSTextField { bar.sizeLabel }
    private var audioChange: Task<Void, Never>?
    private var metering: Task<Void, Never>?
    private var systemClicks = false
    private var stream: RecordingStream?
    private lazy var clicks = RecordingClicks(area.frame, excluding: panel)
    private var filters: RecordingFilters?
    private var filterChange: Task<Void, Never>?
    private var file: MovieFile?
    private var preparation: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var shortcut = false
    private let shortcuts: Shortcuts
    private let access: ScreenAccess
    typealias FilterProvider = @MainActor (CGDirectDisplayID, CGWindowID, CGWindowID) async throws -> RecordingFilters
    private let makeFilters: FilterProvider
    var changed: () -> Void = {}
    var finished: (MovieFile?, CMTime?) -> Void = { _, _ in }
    var back: (() -> Void)?
    var isRunning: Bool { phase == .recording || phase == .starting || phase == .finishing }

    init(
        _ area: RecordingArea, shortcuts: Shortcuts, access: ScreenAccess,
        makeFilters: @escaping FilterProvider = RecordingFilters.display
    ) {
        self.area = area
        self.shortcuts = shortcuts
        self.access = access
        self.makeFilters = makeFilters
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
        panel.contentView = bar
        panel.title = L10n.movieTitle
        quality.target = self
        quality.action = #selector(updateSize)
        for b in [button, cancel] {
            b.target = self
            b.action = #selector(press(_:))
        }
        for b in [bar.mic, bar.speaker] {
            b.target = self
            b.action = #selector(toggleAudio(_:))
        }
        bar.cover.target = self
        bar.cover.action = #selector(toggleCover)
        bar.appWindows.target = self
        bar.appWindows.action = #selector(toggleAppWindows)
        highlight.target = self
        highlight.action = #selector(toggleHighlight)
    }

    private var configuration: SCStreamConfiguration {
        let config = area.configuration(high: quality.indexOfSelectedItem == 1,
            mouse: bar.pointer.indexOfSelectedItem == 0 ? 1 : 2)
        config.showMouseClicks = systemClicks
        config.capturesAudio = bar.speaker.highlightedTool
        config.captureMicrophone = bar.mic.highlightedTool
        config.queueDepth = 5
        return config
    }

    @objc private func toggleCover() {
        guard phase == .recording else { return }
        bar.cover.highlightedTool.toggle()
        let covered = bar.cover.highlightedTool
        bar.cover.primary = covered
        bar.cover.image = FloatingSymbol.image(covered ? "eye.slash" : "eye")
        bar.refresh()
        stream?.cover(covered)
    }

    @objc private func toggleAudio(_ sender: CaptureButton) {
        guard audioChange == nil, phase == .ready || phase == .recording else { return }
        let on = !sender.highlightedTool
        let microphone = sender === bar.mic
        bar.mic.isEnabled = false
        bar.speaker.isEnabled = false
        if phase == .ready { button.isEnabled = false }
        audioChange = Task { [weak self] in
            guard let self else { return }
            defer {
                audioChange = nil
                bar.mic.isEnabled = true
                bar.speaker.isEnabled = true
                if phase == .ready { updateSize() }
            }
            if microphone && on {
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                guard !Task.isCancelled else { return }
                guard allowed else {
                    PinFeedback.notify(L10n.movieMicDenied, kind: .error)
                    return
                }
            }
            guard !Task.isCancelled, phase == .ready || phase == .recording else { return }
            if let stream {
                let config = configuration
                if microphone { config.captureMicrophone = on } else { config.capturesAudio = on }
                do {
                    try await stream.update(config, source: microphone ? .microphone : .audio, on: on)
                } catch {
                    guard phase == .recording else { return }
                    if !on { stop() }
                    PinFeedback.notify(L10n.movieError(error.localizedDescription), kind: .error)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            sender.highlightedTool = on
            bar.refresh()
            updateMeter()
            changed()
        }
    }

    private func updateMeter() {
        metering?.cancel()
        bar.meter(0, 0)
        guard phase == .recording, let stream, bar.mic.highlightedTool || bar.speaker.highlightedTool else { return }
        metering = Task { [weak self] in
            var mic = 0, speaker = 0
            while !Task.isCancelled {
                let levels = await stream.levels()
                guard !Task.isCancelled, let self, phase == .recording else { return }
                mic = max(levels.0, mic - 1)
                speaker = max(levels.1, speaker - 1)
                if panel.isVisible { bar.meter(mic, speaker) }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private var panelScreen: NSScreen? { NSScreen.screens.first { $0.frame == area.screen } }

    var menuTitle: String {
        switch phase {
        case .recording: L10n.movieStopMenu
        case .finishing: L10n.movieFinishing
        default: L10n.movieCancel
        }
    }

    func addControls(to menu: NSMenu) {
        let stop = menu.addItem(withTitle: menuTitle, action: #selector(stop), keyEquivalent: shortcut ? "r" : "")
        stop.target = self
        stop.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
        stop.isEnabled = phase != .finishing
        if shortcut { stop.keyEquivalentModifierMask = [.control, .option, .command] }
        guard phase == .recording else { return }
        let effect = menu.addItem(withTitle: L10n.movieHighlight, action: #selector(toggleHighlight), keyEquivalent: "")
        effect.target = self
        effect.state = highlight.state
        effect.isEnabled = highlight.isEnabled
        effect.subtitle = systemClicks ? L10n.movieSystemClicks : L10n.movieFixedSettings
        let bar = menu.addItem(withTitle: L10n.movieControls, action: #selector(toggleControls), keyEquivalent: "")
        bar.target = self
        bar.state = panel.isVisible ? .on : .off
    }

    @objc private func toggleControls() {
        guard phase == .recording else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            positionControls(bar.barSize)
            panel.orderFrontRegardless()
        }
        changed()
    }

    @objc private func toggleAppWindows() {
        // Before starting, the switch itself holds this recording's selection.
        guard phase == .recording, let stream, let filters, filterChange == nil else { return }
        let include = bar.appWindows.state == .on
        bar.setWindowSwitchEnabled(false)
        filterChange = Task { [weak self] in
            defer {
                self?.filterChange = nil
                self?.bar.setWindowSwitchEnabled(true)
            }
            do {
                try Task.checkCancellation()
                try await stream.updateFilter(filters.selected(include))
            } catch {
                guard let self, !Task.isCancelled, phase == .recording else { return }
                // Never continue capturing with uncertain window exclusions.
                stop()
                PinFeedback.notify(L10n.movieAppWindowsFailed, kind: .error)
            }
        }
    }

    @objc private func toggleHighlight() {
        guard phase == .recording, !systemClicks else { return }
        if clicks.active {
            clicks.stop()
        } else if clicks.install() {
            clicks.start()
        } else {
            PinFeedback.notify(L10n.movieClicksUnavailable, kind: .error)
        }
        highlight.state = clicks.active ? .on : .off
        changed()
    }

    private func showControls() {
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        highlight.state = clicks.active || systemClicks ? .on : .off
        highlight.isEnabled = !systemClicks
        positionControls(bar.prepare(recording: true, canScale: false))
        refreshLanguage()
        updateMeter()
        panel.orderFrontRegardless()
    }

    func refreshLanguage() {
        guard phase == .recording else { return }
        panel.title = L10n.movieControlTitle
        highlight.setAccessibilityHelp(systemClicks ? L10n.movieSystemClicks : L10n.movieFixedSettings)
        bar.refresh()
        if panel.frame.size != bar.barSize { panel.setFrame(bar.frameForSize(in: panel), display: true) }
        bar.position()
    }

    private func positionControls(_ size: CGSize) {
        let frame = area.controlFrame(size: size, visibleFrame: panelScreen?.visibleFrame ?? area.screen)
        panel.setFrame(frame, display: true)
        bar.position()
    }

    func show() {
        phase = .ready
        border.orderFrontRegardless()
        positionControls(bar.prepare(recording: false, canScale: area.pixels(high: true) != area.pixels(high: false)))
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
        UserDefaults.standard.set(bar.pointer.indexOfSelectedItem == 0 ? 1 : 2, forKey: "movieMouse")
        UserDefaults.standard.set(highlight.state == .on, forKey: "movieHighlight")
        UserDefaults.standard.set(quality.indexOfSelectedItem == 1, forKey: "movieHigh")
        let seconds = [0, 3, 5][delay.indexOfSelectedItem]
        bar.countDown()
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
                changed()
                watchdog()
                guard let borderID = CGWindowID(exactly: border.windowNumber) else {
                    throw WindowSource.Failure.changed
                }
                let markerID = try clicks.prepareWindow()
                let choices = try await makeFilters(area.display, borderID, markerID)
                try Task.checkCancellation()
                filters = choices
                let filter = choices.selected(bar.appWindows.state == .on)
                clicks.stop()
                panel.orderOut(nil)
                border.orderOut(nil)
                guard let screen = RecordingArea(area.frame), screen.display == area.display,
                    screen.screen == area.screen,
                    screen.scale == area.scale, Self.enabled
                else { throw CancellationError() }
                systemClicks = highlight.state == .on && !clicks.install()
                let config = configuration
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
            if highlight.state == .on && !systemClicks { clicks.start() }
            shortcut = shortcuts.installStop { [weak self] in self?.stop() }
            showControls()
            border.contentView?.layer?.borderColor = NSColor.systemRed.cgColor
            border.orderFrontRegardless()
            let started = ProcessInfo.processInfo.systemUptime
            timer = Task { [weak self] in
                while !Task.isCancelled, let self {
                    stream?.flush()
                    bar.updateTimer(Int(ProcessInfo.processInfo.systemUptime - started))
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
            clicks.stop()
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

    @objc func stop() {
        switch phase {
        case .recording:
            phase = .finishing
            clicks.stop()
            timer?.cancel()
            audioChange?.cancel()
            filterChange?.cancel()
            metering?.cancel()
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
        clicks.stop()
        preparation?.cancel()
        audioChange?.cancel()
        filterChange?.cancel()
        metering?.cancel()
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
