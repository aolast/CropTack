import AppKit
@preconcurrency import ScreenCaptureKit
import os

enum CaptureMode { case area, window, scroll }

// ScreenCaptureKit may never call back, even after cancellation. A task group
// would still wait for that child on exit. Give each call its own result stream
// so finishing it releases the caller and discards any late image or error.
@MainActor
private final class CaptureRequest {
    struct Timeout: Error {}
    private var stop: (() -> Void)?

    func cancel() { stop?() }

    func wait<T: Sendable>(_ timeout: Duration, for operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let (stream, result) = AsyncThrowingStream<T, Error>.makeStream()
        let worker = Task {
            do {
                try Task.checkCancellation()
                result.yield(try await operation())
                result.finish()
            } catch { result.finish(throwing: error) }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            result.finish(throwing: Timeout())
        }
        stop = {
            worker.cancel()
            result.finish(throwing: CancellationError())
        }
        defer {
            stop = nil
            timer.cancel()
            worker.cancel()
        }
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        return value
    }
}

@MainActor
final class Capture {
    var onRecord: ((CGRect) -> Void)?
    private var panels: [KeyPanel] = []
    private var request: CaptureRequest?
    private let timeout: Duration
    private let screenshot: @MainActor (CGRect, CGFloat) async throws -> CGImage
    private let onTimeout: () -> Void
    typealias Completion = (CGImage, CGRect, Markup?, LiveRegion?) -> Void
    private(set) var last: CaptureRegion?
    private var session: Scrolling?
    private var generation = 0
    func refreshLanguage() {
        session?.refreshLanguage()
        panels.forEach { ($0.contentView as? SelectionView)?.refreshLanguage() }
    }
    var active: Bool { request != nil || !panels.isEmpty || session != nil }
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "CropTack", category: "Capture")

    init(timeout: Duration = .seconds(5),
         screenshot: @escaping @MainActor (CGRect, CGFloat) async throws -> CGImage = Capture.snapshot,
         onTimeout: @escaping () -> Void = { PinFeedback.notify(L10n.captureTimeout) }) {
        self.timeout = timeout
        self.screenshot = screenshot
        self.onTimeout = onTimeout
    }

    private static func snapshot(_ rect: CGRect, scale: CGFloat) async throws -> CGImage {
        if UserDefaults.standard.bool(forKey: "excludePins"),
            let screen = NSScreen.screens.first(where: {
                topDown($0.frame, height: NSScreen.screens[0].frame.height) == rect
            }),
            let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        {
            let list = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            guard let display = list.displays.first(where: { $0.displayID == displayID }) else {
                throw WindowSource.Failure.changed
            }
            let own = list.windows.filter {
                $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
            }
            let filter = SCContentFilter(display: display, excludingWindows: own)
            let config = SCStreamConfiguration()
            config.width = Int(rect.width * scale)
            config.height = Int(rect.height * scale)
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        if #available(macOS 26.0, *) {
            let config = SCScreenshotConfiguration()
            config.width = Int((rect.width * scale).rounded())
            config.height = Int((rect.height * scale).rounded())
            config.showsCursor = false
            config.displayIntent = .local
            config.dynamicRange = .sdr
            let output = try await SCScreenshotManager.captureScreenshot(rect: rect, configuration: config)
            if let image = output.sdrImage { return image }
            try Task.checkCancellation()
        }
        return try await SCScreenshotManager.captureImage(in: rect)
    }

    func displayChanged() {
        if let session { session.displayChanged() } else { cancel() }
    }

    func cancel() {
        generation += 1
        request?.cancel()
        request = nil
        session?.stop()
        for panel in panels {
            (panel.contentView as? SelectionView)?.cancelDetection()
            panel.close()
        }
        panels.removeAll()
    }

    private func failed(_ error: Error, access: ScreenAccess) {
        cancel()
        if error is CaptureRequest.Timeout {
            log.error("Screen capture timed out. Discarding the pending request.")
            onTimeout()
        } else if !(error is CancellationError) {
            access.captureFailed(error)
        }
    }

    func begin(
        pin: Bool, access: ScreenAccess, mode: CaptureMode = .area, repeatLast: Bool = false,
        toolbar: Bool = false, fixed: Bool = false, started: CFTimeInterval = CACurrentMediaTime(), recording: Bool = false,
        restoreArea: CGRect? = nil,
        completion: @escaping Completion
    ) async {
        guard !active, let main = NSScreen.screens.first else { return }
        // A quick retry must not capture the previous timeout notice.
        PinFeedback.dismissNotice()
        let request = CaptureRequest()
        self.request = request
        defer { if self.request === request { self.request = nil } }
        let token = generation
        let screens = NSScreen.screens
        let frames = screens.map { $0.frame }
        func take(_ screen: NSScreen) async throws -> CGImage {
            let rect = topDown(screen.frame, height: main.frame.height)
            let scale = screen.backingScaleFactor
            return try await request.wait(timeout) { [screenshot] in try await screenshot(rect, scale) }
        }
        do {
            if repeatLast {
                guard let last, let screen = screens.first(where: { $0.frame.contains(last.frame) }) else {
                    PinFeedback.notify(L10n.noRegion) { [weak self] in
                        Task { await self?.begin(pin: pin, access: access, completion: completion) }
                    }
                    return
                }
                let snap = try await take(screen)
                guard token == generation, let part = last.crop(snap, in: screen.frame) else { return }
                completion(part.image, last.frame, part.document, nil)
                return
            }
            let smart = !UserDefaults.standard.bool(forKey: "disableSmart")
            let candidates = TargetWindow.list(height: main.frame.height, includeDock: smart && mode != .scroll)
            // Take all snapshots before showing any masks.
            for (index, frame) in frames.enumerated() {
                let scale = screens[index].backingScaleFactor
                let image = try await take(screens[index])
                guard token == generation else { return }
                let panel = KeyPanel(frame)
                panel.level = .screenSaver
                panel.hasShadow = false
                let view = SelectionView(frame, image: image) { [weak self] view, rect in
                    guard let self, generation == token else { return }
                    finishSelection(view, rect: rect, mode: mode, access: access, completion: completion)
                }
                panel.contentView = view
                if mode != .scroll, onRecord != nil {
                    view.preferRecording = recording
                    view.record = { [weak self] area in
                        guard let self, generation == token, let onRecord else { return }
                        cancel()
                        onRecord(area)
                    }
                }
                panel.setFrame(frame, display: false, animate: false)
                panel.acceptsMouseMovedEvents = true
                let visible = screens[index].visibleFrame
                let targets = candidates.compactMap { $0.onDisplay(frame, visible: visible) }
                view.configure(
                    mode, candidates: targets, precise: recording || toolbar || SelectionView.showsToolbar(mode),
                    smart: smart, fallback: pin ? .pin : .copy,
                    controls: mode != .scroll && UserDefaults.standard.bool(forKey: "detectControls"),
                    rounded: !recording && UserDefaults.standard.bool(forKey: "roundCrop"))
                panel.makeFirstResponder(view)
                if let area = restoreArea, frame.contains(area) {
                    view.placeSize(CGSize(width: area.width * scale, height: area.height * scale),
                                   centeredAt: CGPoint(x: area.midX-frame.minX, y: area.midY-frame.minY), locked:false)
                }
                panel.displayIfNeeded()
                log.notice(
                    "Selection panel \(Int(panel.frame.width))x\(Int(panel.frame.height)) at \(scale)x, snapshot \(image.width)x\(image.height)"
                )
                panels.append(panel)
            }
            guard frames == NSScreen.screens.map({ $0.frame }), panels.count == frames.count else {
                cancel()
                return
            }
            // All windows have their final backing size before the first visible frame.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for panel in panels { panel.orderFrontRegardless() }
            let activePanel = panels.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? panels.first
            activePanel?.makeKey()
            if fixed { (activePanel?.contentView as? SelectionView)?.requestSize() }
            CATransaction.commit()
            CATransaction.flush()
            let ms = (CACurrentMediaTime() - started) * 1000
            log.notice("Capture to overlay submission ms \(ms, privacy: .public)")
        } catch {
            if generation == token { failed(error, access: access) }
        }
    }

    private func finishSelection(
        _ view: SelectionView, rect: CGRect?, mode: CaptureMode,
        access: ScreenAccess, completion: @escaping Completion
    ) {
        guard let rect else { cancel(); return }
        let frame = view.window?.convertToScreen(rect) ?? rect
        let region = CaptureRegion(frame, radius: view.cropRadius, outline: view.cropOutline)
        let image: CGImage
        let document: Markup?

        // An annotated window is frozen when editing starts. Never grab a
        // second frame underneath the user's edits or privacy masks.
        if let model = view.markedDocument {
            guard let rendered = model.render() else { view.renderFailed(); return }
            image = rendered
            document = model
        } else if let target = view.target {
            cancel()
            choose(
                target, area: frame, scroll: mode == .scroll, action: view.action,
                access: access, completion: completion)
            return
        } else {
            guard mode != .scroll else { cancel(); return }
            guard let crop = view.selectionCrop(rect) else { cancel(); NSSound.beep(); return }
            image = crop.image
            document = crop.document
        }
        let pinFrame = view.window?.convertToScreen(view.previewRect)
        let live = view.action == .pin && document == nil ? view.liveRegion(in: frame) : nil
        cancel()
        deliver(image, region, view.action, completion, document: document, pinFrame: pinFrame, live: live)
    }

    private func deliver(
        _ image: CGImage, _ region: CaptureRegion, _ action: CaptureAction,
        _ completion: Completion, document: Markup? = nil, pinFrame: CGRect? = nil, live: LiveRegion? = nil
    ) {
        switch action {
        case .copy: copyImage(image)
        case .save: PNG.save(image)
        case .pin: completion(image, pinFrame ?? region.frame, document, live)
        case .cancel: return
        }
        last = region
    }

    private func choose(
        _ target: TargetWindow, area: CGRect, scroll: Bool, action: CaptureAction, access: ScreenAccess,
        completion: @escaping Completion
    ) {
        let request = CaptureRequest()
        self.request = request
        let token = generation
        Task { [self] in
            guard token == generation else { return }
            defer { if self.request === request { self.request = nil } }
            do {
                let r = scroll ? area : target.frame
                let source = try await request.wait(timeout) { try await WindowSource(target, area: r) }
                guard token == generation else { return }
                if scroll {
                    let controller = Scrolling(source) { completion($0, $1, nil, nil) }
                    controller.closed = { [weak self] in self?.session = nil }
                    session = controller
                    controller.begin()
                } else {
                    let result = try await request.wait(timeout) { try await source.take() }
                    guard token == generation else { return }
                    deliver(result, CaptureRegion(r), action, completion, live: LiveRegion(area: r, candidates: [target]))
                }
            } catch is WindowSource.Failure {
                guard token == generation else { return }
                PinFeedback.notify(L10n.windowUnavailable) { [weak self] in
                    Task {
                        await self?.begin(pin: action == .pin, access: access, mode: scroll ? .scroll : .window,
                                          toolbar: true, completion: completion)
                    }
                }
            } catch { if token == generation { failed(error, access: access) } }
        }
    }
}
