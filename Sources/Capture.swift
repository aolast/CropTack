import AppKit
@preconcurrency import ScreenCaptureKit
import os

enum CaptureMode { case area, window, scroll }

@MainActor
final class Capture {
    private var panels: [KeyPanel] = []
    private var busy = false
    typealias Completion = (CGImage, CGRect, Markup?) -> Void
    private(set) var last: CaptureRegion?
    private var session: Scrolling?
    private var generation = 0
    func refreshLanguage() {
        session?.refreshLanguage()
        panels.forEach { ($0.contentView as? SelectionView)?.refreshLanguage() }
    }
    var active: Bool { busy || !panels.isEmpty || session != nil }
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "CropTack", category: "Capture")

    private func snapshot(_ rect: CGRect, scale: CGFloat) async throws -> CGImage {
        if UserDefaults.standard.bool(forKey: "excludePins"),
            let screen = NSScreen.screens.first(where: {
                topDown($0.frame, height: NSScreen.screens[0].frame.height) == rect
            }),
            let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        {
            let list = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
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
        }
        return try await SCScreenshotManager.captureImage(in: rect)
    }

    func displayChanged() {
        if let session { session.displayChanged() } else { cancel() }
    }

    func cancel() {
        generation += 1
        session?.stop()
        for panel in panels {
            (panel.contentView as? SelectionView)?.cancelDetection()
            panel.close()
        }
        panels.removeAll()
    }

    func begin(
        pin: Bool, access: ScreenAccess, mode: CaptureMode = .area, repeatLast: Bool = false,
        toolbar: Bool = false, fixed: Bool = false, started: CFTimeInterval = CACurrentMediaTime(),
        completion: @escaping Completion
    ) async {
        guard !active, let main = NSScreen.screens.first else { return }
        busy = true
        defer { busy = false }
        let token = generation
        let screens = NSScreen.screens
        let frames = screens.map { $0.frame }
        do {
            if repeatLast {
                guard let last, let screen = screens.first(where: { $0.frame.contains(last.frame) }) else {
                    PinFeedback.notify(L10n.noRegion) { [weak self] in
                        Task { await self?.begin(pin: pin, access: access, completion: completion) }
                    }
                    return
                }
                let snap = try await snapshot(
                    topDown(screen.frame, height: main.frame.height), scale: screen.backingScaleFactor)
                guard token == generation, let part = last.crop(snap, in: screen.frame) else { return }
                completion(part.image, last.frame, part.document)
                return
            }
            let smart = !UserDefaults.standard.bool(forKey: "disableSmart")
            let candidates = TargetWindow.list(height: main.frame.height, includeDock: smart && mode != .scroll)
            // Take all snapshots before showing any masks.
            for (index, frame) in frames.enumerated() {
                let scale = screens[index].backingScaleFactor
                let image = try await snapshot(topDown(frame, height: main.frame.height), scale: scale)
                guard token == generation else { return }
                let panel = KeyPanel(frame)
                panel.level = .screenSaver
                panel.hasShadow = false
                let view = SelectionView(frame, image: image) { [weak self] view, rect in
                    guard let self, generation == token else { return }
                    finishSelection(view, rect: rect, mode: mode, access: access, completion: completion)
                }
                panel.contentView = view
                panel.setFrame(frame, display: false, animate: false)
                panel.acceptsMouseMovedEvents = true
                let visible = screens[index].visibleFrame
                let targets = candidates.compactMap { $0.onDisplay(frame, visible: visible) }
                view.configure(
                    mode, candidates: targets, precise: toolbar || SelectionView.showsToolbar(mode),
                    smart: smart, fallback: pin ? .pin : .copy,
                    controls: mode != .scroll && UserDefaults.standard.bool(forKey: "detectControls"),
                    rounded: UserDefaults.standard.bool(forKey: "roundCrop"))
                panel.makeFirstResponder(view)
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
            cancel()
            access.captureFailed(error)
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
        cancel()
        deliver(image, region, view.action, completion, document: document, pinFrame: pinFrame)
    }

    private func deliver(
        _ image: CGImage, _ region: CaptureRegion, _ action: CaptureAction,
        _ completion: Completion, document: Markup? = nil, pinFrame: CGRect? = nil
    ) {
        switch action {
        case .copy: copyImage(image)
        case .save: PNG.save(image)
        case .pin: completion(image, pinFrame ?? region.frame, document)
        case .scan, .cancel: return
        }
        last = region
    }

    private func choose(
        _ target: TargetWindow, area: CGRect, scroll: Bool, action: CaptureAction, access: ScreenAccess,
        completion: @escaping Completion
    ) {
        busy = true
        let token = generation
        Task { [self] in
            defer { busy = false }
            do {
                let r = scroll ? area : target.frame
                let source = try await WindowSource(target, area: r)
                guard token == generation else { return }
                if scroll {
                    let controller = Scrolling(source) { completion($0, $1, nil) }
                    controller.closed = { [weak self] in self?.session = nil }
                    session = controller
                    controller.begin()
                } else {
                    let result = try await source.take()
                    guard token == generation else { return }
                    deliver(result, CaptureRegion(r), action, completion)
                }
            } catch is WindowSource.Failure {
                guard token == generation else { return }
                PinFeedback.notify(L10n.lostWindow) { [weak self] in
                    Task {
                        await self?.begin(pin: action == .pin, access: access, mode: scroll ? .scroll : .window,
                                          toolbar: true, completion: completion)
                    }
                }
            } catch { if token == generation { access.captureFailed(error) } }
        }
    }
}
