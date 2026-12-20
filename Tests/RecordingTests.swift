import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

@MainActor
func testMovieEdits() {
    let area = RecordingArea(
        frame: CGRect(x: -1370, y: 200, width: 1200, height: 640), display: 1,
        screen: CGRect(x: -1440, y: 100, width: 1440, height: 900), scale: 2)
    check(area.source == CGRect(x: 70, y: 160, width: 1200, height: 640), "local display points, top down")
    check(area.pixels(high: false) == CGSize(width: 1920, height: 1024), "standard recording")
    check(area.pixels(high: true) == CGSize(width: 2400, height: 1280), "no upscaling")
    for mouse in 0...2 {
        let config = area.configuration(high: false, mouse: mouse)
        check(
            !config.capturesAudio && !config.captureMicrophone && config.sourceRect == area.source,
            "silent selection only")
        check(config.showsCursor == (mouse != 2) && config.showMouseClicks == (mouse == 0), "click options")
    }
    let original = MovieEdits(duration: CMTime(value: 12, timescale: 1))
    check(
        original.edited(from: 0, to: 12, keep: false) == nil && original.edited(from: 0, to: 12, keep: true) == nil,
        "no empty movie or duplicate edit")
    let cut = original.edited(from: 3.2, to: 6.6, keep: false)!
    check(abs(cut.duration.seconds - 8.6) < 1e-5 && cut.ranges[1].start.seconds == 6.6, "cut a wait")
    let trimmed = cut.edited(from: 2, to: 4, keep: true)!
    check(
        trimmed.duration.seconds == 2 && trimmed.ranges.count == 2 && trimmed.ranges[0].start.seconds == 2
            && trimmed.ranges[1].end.seconds == 7.4, "trim across previous cut")
    let again = trimmed.edited(from: 0.5, to: 1.9, keep: false)!
    check(abs(again.duration.seconds - 0.6) < 1e-5 && again.ranges.last?.start.seconds == 7.3, "multiple cuts")
    check(original.duration.seconds == 12 && original.ranges.count == 1, "edits leave original intact")
    check(
        CaptureTools(defaultAction: .pin).recordButton == nil && CaptureTools(recording: true).recordButton == nil,
        "no recording on default toolbar or pin editor")
    check(
        CaptureTools(defaultAction: .pin, recording: true).recordButton?.accessibilityLabel() == L10n.movieTool,
        "accessible opt-in recording")

    let panel = KeyPanel(CGRect(x: 120, y: 80, width: 960, height: 500))
    defer { panel.close() }
    var selections = [CGRect]()
    let view = SelectionView(CGRect(origin: .zero, size: panel.frame.size), image: rgbaContext(960, 500)!.makeImage()!)
    {
        _, _ in check(false, "recording must not submit a still image")
    }
    panel.contentView = view
    view.record = { selections.append($0) }
    view.preferRecording = true
    view.configure(.area, candidates: [], precise: true)
    view.placeSize(CGSize(width: 400, height: 240), locked: false)
    let button = view.subviews.compactMap { $0 as? CaptureTools }.first?.recordButton
    check(button?.isEnabled == true, "recording available on a clean rectangle")
    button?.performClick(nil)
    for (code, text, flags) in [(UInt16(36), "\r", NSEvent.ModifierFlags()), (15, "r", .command)] {
        view.keyDown(
            with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code)!)
    }
    check(
        selections == Array(repeating: panel.convertToScreen(view.selection), count: 3),
        "toolbar, Return and Command-R record the same screen rectangle")
}

@MainActor
func testRecordingWindow() async throws {
    let previousLanguage = AppLanguage.current
    defer { AppLanguage.current = previousLanguage }
    if CommandLine.arguments.contains("inspect") {
        AppLanguage.current = CommandLine.arguments.contains("dark") ? .chinese : .english
    }
    let prefs = Settings(Updates())
    prefs.show(page: 4)
    let cards = prefs.contentView!.subviews.flatMap(\.subviews).compactMap { $0 as? NSBox }
    let toggle = cards.flatMap { $0.contentView!.subviews }.compactMap { $0 as? NSSwitch }
        .first { $0.identifier?.rawValue == Recording.preference }!
    check(cards.allSatisfy { $0.superview!.bounds.contains($0.frame) }, "general settings fit")
    let saved = UserDefaults.standard.object(forKey: Recording.preference)
    defer { UserDefaults.standard.set(saved, forKey: Recording.preference) }
    for enabled in [true, false] {
        toggle.state = enabled ? .on : .off
        check(
            toggle.sendAction(toggle.action, to: toggle.target) && Recording.enabled == enabled,
            "experimental recording switch")
    }
    await inspect(prefs, "movie-settings")
    prefs.close()
    let panel = KeyPanel(CGRect(x: 120, y: 120, width: 360, height: 220))
    panel.backgroundColor = .systemGreen
    panel.hasShadow = false
    panel.orderFrontRegardless()
    defer { panel.close() }
    try await Task.sleep(for: .milliseconds(200))
    guard let target = RecordingArea(panel.frame.insetBy(dx: 40, dy: 30)) else { throw CocoaError(.fileReadUnknown) }
    let list = try await SCShareableContent.currentProcess
    guard
        let own = list.windows.first(where: {
            $0.windowID == CGWindowID(panel.windowNumber) && $0.owningApplication?.processID == getpid()
        }),
        let display = list.displays.first(where: { $0.displayID == target.display })
    else { throw CocoaError(.fileReadUnknown) }
    // Never record the desktop, another application, the pointer, or sound.
    let filter = SCContentFilter(display: display, including: [own])
    filter.includeMenuBar = false
    let recorder = RecordingStream()
    let file = try MovieFile()
    let watchdog = Task {
        try await Task.sleep(for: .seconds(25))
        check(false, "recording callbacks timed out")
    }
    defer { watchdog.cancel() }
    var events = recorder.events.makeAsyncIterator()
    try await recorder.start(filter: filter, config: target.configuration(high: false, mouse: 2), url: file.url)
    guard case .started = await events.next() else { throw CocoaError(.fileWriteUnknown) }
    for color in [NSColor.systemGreen, .systemRed, .systemBlue] {
        panel.backgroundColor = color
        panel.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
    }
    try await recorder.stop()
    guard case .finished = await events.next() else { throw CocoaError(.fileWriteUnknown) }
    let duration = try await file.duration()
    let original = MovieEdits(duration: duration)
    let trimmed = original.edited(from: 0.35, to: 1.22, keep: false)!
    let dest = file.url.deletingLastPathComponent().appendingPathComponent("output.mp4")
    let job = MovieExport(file: file, original: original, edits: trimmed, destination: dest, existing: nil)
    let library = MovieLibrary { false }
    library.preview(file, duration: duration, area: target.frame)
    let editor = library.editors[0]
    let root = editor.window!.contentView!
    let buttons = root.subviews.compactMap { $0 as? NSButton }
    let edit = buttons.first { $0.title == L10n.movieEdit }!
    for _ in 0..<60 where !edit.isEnabled { try await Task.sleep(for: .milliseconds(50)) }
    edit.performClick(nil)
    let bar = root.subviews.compactMap { $0 as? MovieTimeline }.first!
    bar.adjust(left: true, value: 0.35)
    bar.adjust(left: false, value: 1.22)
    await inspect(editor.window!, "movie-editor")
    buttons.first { $0.title == L10n.movieDelete }!.performClick(nil)
    check(editor.edits == trimmed, "editor applied cut")
    for _ in 0..<60 where !buttons.first(where: { $0.title == L10n.undo })!.isEnabled {
        try await Task.sleep(for: .milliseconds(50))
    }
    buttons.first { $0.title == L10n.undo }!.performClick(nil)
    check(editor.edits == original, "undo restores recording")
    for _ in 0..<60 where !buttons.first(where: { $0.title == L10n.redo })!.isEnabled {
        try await Task.sleep(for: .milliseconds(50))
    }
    buttons.first { $0.title == L10n.redo }!.performClick(nil)
    check(editor.edits == trimmed, "redo reapplies cut")
    editor.submitExport(job)
    check(editor.saved && editor.windowShouldClose(editor.window!), "export owns pending edit")
    editor.close()
    check(library.editors.isEmpty, "closing preview does not own the export")
    for _ in 0..<200 where !library.jobs.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    let asset = AVURLAsset(url: dest)
    let length = try await asset.load(.duration)
    check(abs(length.seconds - trimmed.duration.seconds) < 0.1, "background duration")
    check(try await asset.loadTracks(withMediaType: .audio).isEmpty, "silent movie")
    let generator = AVAssetImageGenerator(asset: asset)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    var sawGreen = false, sawBlue = false
    for n in 0..<Int(length.seconds * 30) {
        let (cg, _) = try await generator.image(at: CMTime(value: Int64(n), timescale: 30))
        check(CGSize(width: cg.width, height: cg.height) == target.pixels(high: false), "encoded area dimensions")
        let color = NSBitmapImageRep(cgImage: cg).colorAt(x: 20, y: 20)!.usingColorSpace(.sRGB)!
        check(color.redComponent < 0.8, "excluded red frames")
        sawGreen = sawGreen || color.greenComponent > 0.6
        sawBlue = sawBlue || color.blueComponent > 0.7
    }
    check(sawGreen && sawBlue, "retained both sides of edit")
    do { try await job.write { _ in }; check(false, "overwrote new destination") } catch {
        check((error as NSError).code == CocoaError.fileWriteFileExists.rawValue, "destination race")
    }
    let defaults = UserDefaults.standard
    let oldMouse = defaults.object(forKey: "movieMouse")
    let oldQuality = defaults.object(forKey: "movieHigh")
    defer {
        defaults.set(oldMouse, forKey: "movieMouse")
        defaults.set(oldQuality, forKey: "movieHigh")
    }
    defaults.set(true, forKey: Recording.preference)
    defaults.set(2, forKey: "movieMouse")
    // Simulate revocation during the countdown without touching the user's permissions.
    var checks = 0
    let revoked = ScreenAccess(preflight: {
        checks += 1
        return checks == 1
    }, verify: { check(false, "cancel must not request permission") })
    revoked.runAlert = { _ in .alertThirdButtonReturn }
    let blocked = Recording(target, shortcuts: Shortcuts { _ in }, access: revoked) { _, _ in
        check(false, "no content filter or stream without permission")
        return filter
    }
    blocked.show()
    let setup = NSApp.windows.first { $0.title == L10n.movieTitle && $0.isVisible }!
    let controls = (setup.contentView as! FloatingSurface).controls
    let delay = controls.compactMap { $0 as? NSPopUpButton }.first { $0.toolTip == L10n.movieTimer }!
    delay.selectItem(at: 1)
    controls.compactMap { $0 as? NSButton }.first { $0.title == L10n.movieStart }!.performClick(nil)
    for _ in 0..<100 where blocked.phase != .ended { try await Task.sleep(for: .milliseconds(50)) }
    check(blocked.phase == .ended && checks == 2, "permission revoked before the countdown ended")

    let access = ScreenAccess(preflight: { true })
    let options = Recording(target, shortcuts: Shortcuts { _ in }, access: access) { id, _ in
        check(id == display.displayID, "recording screen")
        return filter
    }
    var delivered = 0
    options.finished = { file, duration in
        if file != nil, let duration, duration.seconds > 0 { delivered += 1 }
    }
    options.show()
    if let controls = NSApp.windows.first(where: { $0.title == L10n.movieTitle && $0.isVisible }) {
        await inspect(controls, "movie-options")
        let buttons = (controls.contentView as! FloatingSurface).controls.compactMap { $0 as? NSButton }
        buttons.first { $0.title == L10n.movieStart }!.performClick(nil)
        for _ in 0..<80 where options.phase != .recording { try await Task.sleep(for: .milliseconds(50)) }
        check(options.phase == .recording, "start recording from panel")
        try await Task.sleep(for: .milliseconds(500))
        options.stop()
        options.stop()
        for _ in 0..<80 where options.phase != .ended { try await Task.sleep(for: .milliseconds(50)) }
        check(delivered == 1, "stop finalizes the recording once")
    } else {
        check(false, "missing recording options")
    }
    print("Recording, edit and background export PASS")
}
