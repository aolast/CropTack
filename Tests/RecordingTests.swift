import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

@MainActor
func testMovieEdits() async {
    await testMovieSaveFolder()
    let area = RecordingArea(
        frame: CGRect(x: -1370, y: 200, width: 1200, height: 640), display: 1,
        screen: CGRect(x: -1440, y: 100, width: 1440, height: 900), scale: 2)
    check(area.source == CGRect(x: 70, y: 160, width: 1200, height: 640), "local display points, top down")
    check(area.pixels(high: false) == CGSize(width: 1920, height: 1024), "standard recording")
    check(area.pixels(high: true) == CGSize(width: 2400, height: 1280), "no upscaling")
    let barSize = CGSize(width: 360, height: 44)
    let visible = area.screen.insetBy(dx: 0, dy: 30)
    for frame in [
        CGRect(x: -1000, y: 250, width: 700, height: 400),
        CGRect(x: -1400, y: 100, width: 800, height: 900),
        CGRect(x: -900, y: 100, width: 800, height: 900),
        CGRect(x: -1350, y: 100, width: 1200, height: 800),
        area.screen,
    ] {
        let sample = RecordingArea(frame: frame, display: 1, screen: area.screen, scale: 2)
        let bar = sample.controlFrame(size: barSize, visibleFrame: visible)
        check(visible.contains(bar) && bar.size == barSize, "recording controls remain accessible")
        check(bar.intersects(frame) == (frame == area.screen), "try all four sides before overlapping")
    }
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
private func testMovieSaveFolder() async {
    let suite = "CropTack.movieFolder." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    check(MovieSaveFolder(defaults).initialDirectory == downloads, "MP4 saves start in Downloads")
    do {
        let temp = try MovieFile()
        defer { withExtendedLifetime(temp) {} }
        let folder = temp.url.deletingLastPathComponent().appendingPathComponent("100% Clips", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        MovieSaveFolder.choose(folder, in: defaults)
        let chosen = MovieSaveFolder(defaults)
        check(chosen.initialDirectory.path == folder.path && chosen.name == "100% Clips", "persist custom folder")
        let date = Date()
        let name = MovieName.filename(at: date, defaults: defaults)
        check(name.range(of: #"^CropTack \d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2}\.mp4$"#,
                         options: .regularExpression) != nil, "human-readable timestamp")
        check(MovieName.setPrefix("  演示 100%  ", in: defaults), "custom prefix")
        for invalid in ["../escape", ".hidden", "bad:name", "a\nb", String(repeating: "x", count: 41)] {
            check(!MovieName.setPrefix(invalid, in: defaults), "reject unsafe filename")
        }
        let next = try MovieFile(start: date, defaults: defaults)
        check(next.url.lastPathComponent == name.replacingOccurrences(of: "CropTack", with: "演示 100%"),
              "recording uses trimmed prefix and recording time")
        check(MovieName.setPrefix("", in: defaults) && MovieName.prefix(defaults) == "CropTack", "reset prefix")
        check(!next.url.path.hasPrefix(folder.path), "unsaved video stays outside the export folder")
        let bytes = Data("working copy".utf8)
        try bytes.write(to: next.url)
        let first = try await next.saveOriginal(in: folder, fallback: folder)
        let sentinel = Data("existing original".utf8)
        try sentinel.write(to: first)
        let second = try await next.saveOriginal(in: folder, fallback: folder)
        check(second.lastPathComponent.hasSuffix(" (2).mp4"), "collision creates a numbered file")
        check(try Data(contentsOf: first) == sentinel, "never overwrite the older file")
        check(try Data(contentsOf: second) == bytes, "original saved without re-encoding")
        let missing = folder.appendingPathComponent("missing", isDirectory: true)
        let backup = try await next.saveOriginal(in: missing, fallback: folder)
        check(backup.lastPathComponent.hasSuffix(" (3).mp4"), "offline folder falls back to Downloads")
        do {
            _ = try await next.saveOriginal(in: missing, fallback: missing)
            check(false, "could not save to missing folder")
        } catch {
            check(try Data(contentsOf: next.url) == bytes, "failure leaves working copy intact")
        }
        check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3, "no staging files")
        let history = MovieHistory(defaults)
        history.record(first, duration: 30, kind: .recording)
        history.record(second, duration: 25, kind: .edit)
        history.record(first, duration: 10, kind: .copy)
        let restored = MovieHistory(defaults)
        check(restored.entries.map(\.kind) == [.copy, .edit] && restored.entries.first?.duration == 10,
              "history persists in save order and deduplicates by path")
        restored.remove(first)
        check(MovieHistory(defaults).entries.count == 1, "removed entry stays out of history")
        check(try Data(contentsOf: first) == sentinel, "removing a history entry keeps the file")
        try FileManager.default.removeItem(at: folder)
        check(chosen.initialDirectory == downloads && MovieSaveFolder(defaults).preferred == chosen.preferred,
              "missing folder falls back to Downloads without forgetting the preference")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        check(MovieSaveFolder(defaults).initialDirectory.path == folder.path, "reuse the folder when available again")
        MovieSaveFolder.choose(downloads, in: defaults)
        check(MovieSaveFolder(defaults).preferred == downloads, "reset the recording folder")
    } catch {
        check(false, "recording save directory fixture: \(error)")
    }
}

@MainActor
func testRecordingWindow() async throws {
    let previousLanguage = AppLanguage.current
    defer { AppLanguage.current = previousLanguage }
    if CommandLine.arguments.contains("inspect") {
        AppLanguage.current = CommandLine.arguments.contains("dark") ? .chinese : .english
    }
    try await testRecordingMedia()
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
    let suite = "CropTack.history." + UUID().uuidString
    let historyDefaults = UserDefaults(suiteName: suite)!
    defer { historyDefaults.removePersistentDomain(forName: suite) }
    let history = MovieHistory(historyDefaults)
    let library = MovieLibrary(history: history) { false }
    let folder = file.url.deletingLastPathComponent().appendingPathComponent("test-output", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    library.preview(file, duration: duration, area: target.frame, folder: folder, fallback: folder)
    let editor = library.editors[0]
    for _ in 0..<100 where file.savingOriginal { try await Task.sleep(for: .milliseconds(50)) }
    let savedURL = folder.appendingPathComponent(file.url.lastPathComponent)
    check(file.savedOriginal == savedURL && editor.saved && editor.windowShouldClose(editor.window!),
          "auto-save without a panel, original closes without discarding")
    let originalBytes = try Data(contentsOf: file.url)
    check(try Data(contentsOf: savedURL) == originalBytes, "automatic save is the complete original")
    let root = editor.window!.contentView!
    let editorControls = root.subviews.compactMap { $0 as? FloatingSurface }.flatMap(\.controls)
    let buttons = editorControls.compactMap { $0 as? NSButton }
    let bar = editorControls.compactMap { $0 as? MovieTimeline }.first!
    for _ in 0..<80 where !bar.enabled { try await Task.sleep(for: .milliseconds(50)) }
    func tool(_ title: String) -> NSButton { buttons.first { $0.accessibilityLabel() == title }! }
    let delete = tool(L10n.movieDelete), previous = tool(L10n.undo), next = tool(L10n.redo)
    let more = tool(L10n.movieMore)
    let actions = [previous, next, delete, more]
    for (left, right) in zip(actions, actions.dropFirst()) {
        check(right.frame.midX - left.frame.midX == DesignTokens.Toolbar.pitch && left.frame.midY == right.frame.midY,
              "editor actions share toolbar pitch and center")
    }
    let drag = tool(L10n.movieDrag("MP4"))
    check(!bar.isHidden && bar.full && !delete.isEnabled && !drag.isHidden, "full recording opens ready to drag")
    check(buttons.contains { $0.title == L10n.movieSaveCopy }, "save a copy of original")
    editor.window!.appearance = NSAppearance(named: .aqua)
    await inspect(editor.window!, "movie-editor-full")
    bar.adjust(left: true, value: 0.35)
    bar.adjust(left: false, value: 1.22)
    check(editor.output == original.edited(from: 0.35, to: 1.22, keep: true) && editor.edits == original,
          "non-destructive range export")
    check(drag.isHidden && buttons.contains { $0.title == L10n.movieExportSelection },
          "a partial range cannot drag the full recording")
    await inspect(editor.window!, "movie-editor")
    let editorLanguage = AppLanguage.current
    AppLanguage.current = .chinese
    editor.window!.appearance = NSAppearance(named: .darkAqua)
    library.refreshLanguage()
    check(buttons.contains { $0.title == L10n.movieExportSelection }, "refresh selected range language")
    await inspect(editor.window!, "movie-editor-zh")
    let hover = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: editor.window!.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    editor.mouseEntered(with: hover)
    check(bar.previewDeletion, "trash hover previews the affected range")
    await inspect(editor.window!, "movie-delete")
    editor.mouseExited(with: hover)
    AppLanguage.current = editorLanguage
    library.refreshLanguage()
    check(!bar.previewDeletion, "leaving trash restores normal selection")
    check(delete.isEnabled && delete.sendAction(delete.action, to: delete.target), "delete selection from editor")
    check(editor.edits == trimmed && bar.full && !delete.isEnabled, "editor cuts and selects the remainder")
    check(!editor.saved, "preserve unsaved edit confirmation")
    for _ in 0..<60 where !previous.isEnabled { try await Task.sleep(for: .milliseconds(50)) }
    previous.performClick(nil)
    check(editor.edits == original && editor.saved && bar.start == 0.35 && bar.end == 1.22,
          "undo restores saved recording and both handles")
    for _ in 0..<60 where !next.isEnabled { try await Task.sleep(for: .milliseconds(50)) }
    next.performClick(nil)
    check(editor.edits == trimmed && bar.full, "redo reapplies cut")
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
    check(try Data(contentsOf: savedURL) == originalBytes, "background edit leaves original untouched")
    check(MovieHistory(historyDefaults).entries.map(\.kind) == [.edit, .recording], "history includes closed exports")
    try await testHistoryWindow(library, history: history, original: savedURL)
    for writable in [true, false] {
        let working = try MovieFile()
        try originalBytes.write(to: working.url)
        let destination = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if writable { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false) }
        library.preview(working, duration: duration, area: target.frame, folder: destination, fallback: destination)
        library.editors[0].close()
        check(library.busy, "closing a preview leaves the automatic save running")
        for _ in 0..<100 where working.savingOriginal { try await Task.sleep(for: .milliseconds(50)) }
        if writable {
            check(!library.busy && working.savedOriginal != nil, "closed preview still saves original")
        } else {
            check(library.editors.count == 1 && !library.editors[0].saved, "failed save restores the preview")
            check(history.entries.count == 3, "failed saves do not create history")
            check(try Data(contentsOf: working.url) == originalBytes, "preview retains the complete recording")
            library.editors[0].close()
        }
    }
    do { try await job.write { _ in }; check(false, "overwrote new destination") } catch {
        check((error as NSError).code == CocoaError.fileWriteFileExists.rawValue, "destination race")
    }
    let defaults = UserDefaults.standard
    let oldHighlight = defaults.object(forKey: "movieHighlight")
    let oldMouse = defaults.object(forKey: "movieMouse")
    let oldQuality = defaults.object(forKey: "movieHigh")
    defer {
        defaults.set(oldHighlight, forKey: "movieHighlight")
        defaults.set(oldMouse, forKey: "movieMouse")
        defaults.set(oldQuality, forKey: "movieHigh")
    }
    defaults.set(true, forKey: Recording.preference)
    defaults.set(2, forKey: "movieMouse")
    defaults.set(false, forKey: "movieHighlight")
    // Simulate revocation during the countdown without touching the user's permissions.
    var checks = 0
    let revoked = ScreenAccess(preflight: {
        checks += 1
        return checks == 1
    }, verify: { check(false, "cancel must not request permission") })
    revoked.runAlert = { _ in .alertThirdButtonReturn }
    let blocked = Recording(target, shortcuts: Shortcuts { _ in }, access: revoked) { _, _, _ in
        check(false, "no content filter or stream without permission")
        throw CancellationError()
    }
    blocked.show()
    let setup = NSApp.windows.first { $0.title == L10n.movieTitle && $0.isVisible }!
    let controls = (setup.contentView as! FloatingSurface).controls
    let delay = controls.compactMap { $0 as? NSPopUpButton }.first { $0.toolTip == L10n.movieTimer }!
    delay.selectItem(at: 1)
    controls.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == L10n.movieStart }!.performClick(nil)
    for _ in 0..<100 where blocked.phase != .ended { try await Task.sleep(for: .milliseconds(50)) }
    check(blocked.phase == .ended && checks == 2, "permission revoked before the countdown ended")

    let access = ScreenAccess(preflight: { true })
    let full = RecordingArea(target.screen)!
    let shortcuts = Shortcuts { _ in }
    let testKey = CommandLine.arguments.contains("inspect") && CommandLine.arguments.contains("dark")
    if testKey { shortcuts.install(preferred: .controlOptionShift) }
    defer { shortcuts.uninstall() }
    let options = Recording(full, shortcuts: shortcuts, access: access) { id, border, marker in
        check(id == display.displayID, "recording screen")
        let windows = try await SCShareableContent.currentProcess.windows
        guard let frame = windows.first(where: { $0.windowID == border }),
            let ring = windows.first(where: { $0.windowID == marker })
        else { throw CocoaError(.fileReadUnknown) }
        // Limit both filters to this process. The blue window stands in for
        // another app behind CropTack, and the ring stays in both filters.
        let off = SCContentFilter(display: display, including: [own, ring])
        let on = SCContentFilter(display: display, including: [own.owningApplication!], exceptingWindows: [frame])
        off.includeMenuBar = false
        on.includeMenuBar = false
        return RecordingFilters(excludingApp: off, includingApp: on)
    }
    let menu = NSMenu()
    menu.autoenablesItems = false
    options.changed = { [weak options] in
        menu.removeAllItems()
        options?.addControls(to: menu)
    }
    var delivered = 0
    var recorded: MovieFile?
    options.finished = { file, duration in
        recorded = file
        if file != nil, let duration, duration.seconds > 0 { delivered += 1 }
    }
    options.show()
    check(menu.items.first?.title == L10n.movieCancel, "cancel setup from the menu")
    if let controls = NSApp.windows.first(where: { $0.title == L10n.movieTitle && $0.isVisible }) {
        await inspect(controls, "movie-options")
        let view = controls.contentView as! RecordingBar
        view.more.performClick(nil)
        try await Task.sleep(for: .milliseconds(350))
        check(!view.appWindows.isHidden && view.appWindows.state == .off && !view.quality.isHidden
            && view.quality.itemTitles == ["1080p", "1440p"], "exclude app windows by default before recording")
        if testKey { view.appWindows.state = .on }
        await inspect(controls, "movie-setup-expanded")
        let stop = view.action
        let effect = view.highlight
        check(stop.accessibilityLabel() == L10n.movieStart, "explicit start action")
        stop.performClick(nil)
        for _ in 0..<80 where options.phase != .recording { try await Task.sleep(for: .milliseconds(50)) }
        check(options.phase == .recording, "start recording from panel")
        check(controls.isVisible && !controls.isKeyWindow && controls.isMovableByWindowBackground,
              "full-screen recording keeps movable controls without taking focus")
        check(menu.items.first?.title == L10n.movieStopMenu, "stop comes first")
        if !testKey { check(menu.items.first?.keyEquivalent == "", "no unregistered shortcut") }
        check(view.appWindows.isHidden && effect.isHidden, "options stay outside the compact row")
        check(!view.mic.highlightedTool && !view.speaker.highlightedTool, "silent by default")
        check(view.speaker.toolTip == L10n.movieSound, "recording tooltip")
        let row = [view.mic, view.speaker, view.cover, view.more, view.action]
        for (a, b) in zip(row, row.dropFirst()) {
            check(a.frame.midY == b.frame.midY && b.frame.midX - a.frame.midX == 34, "toolbar pitch")
        }
        await inspect(controls, "movie-compact")
        // Render synthetic levels on the buttons without enabling capture.
        view.mic.highlightedTool = true
        view.speaker.highlightedTool = true
        view.meter(3, 2)
        await inspect(controls, "movie-levels")
        view.mic.highlightedTool = false
        view.speaker.highlightedTool = false
        view.meter(0, 0)
        let compactFrame = controls.frame
        view.more.performClick(nil)
        try await Task.sleep(for: .milliseconds(400))
        check(!effect.isHidden && !view.pointer.isEnabled && !view.quality.isEnabled, "options expand in place")
        check(!effect.frame.intersects(stop.frame) && effect.frame.width >= effect.fittingSize.width,
              "highlight switch and stop button fit")
        check(stop.accessibilityLabel() == L10n.movieStopMenu && stop.keyEquivalent.isEmpty, "explicit stop action")
        check(controls.frame.width == compactFrame.width && controls.frame.maxY == compactFrame.maxY,
              "expand vertically below the same toolbar")
        effect.state = .on
        check(effect.sendAction(effect.action, to: effect.target), "click highlight switch")
        check(menu.item(withTitle: L10n.movieHighlight)?.state == .on, "highlight toggle updates the menu")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.movieHighlight))
        check(effect.state == .off && defaults.integer(forKey: "movieMouse") == 2, "session-only change")
        await inspect(controls, "movie-controls")
        check(!view.appWindows.isHidden && view.appWindows.accessibilityLabel() == L10n.movieAppWindows
            && view.bounds.contains(view.appWindows.frame), "app capture switch in second row")
        let appLabel = view.controls.compactMap { $0 as? NSButton }.first { $0.attributedTitle.string == L10n.movieAppWindows }
        check(appLabel.map { $0.frame.width >= $0.fittingSize.width } == true, "the full window capture label fits")
        check(view.appWindows.frame.midX == effect.frame.midX && view.appWindows.frame.maxY < effect.frame.minY
            && (view.appWindows.state == .on) == testKey, "preserve the chosen capture scope when starting")
        func includeWindows(_ on: Bool) async throws {
            view.appWindows.state = on ? .on : .off
            check(view.appWindows.sendAction(view.appWindows.action, to: view.appWindows.target), "switch window filter")
            for _ in 0..<60 where !view.appWindows.isEnabled { try await Task.sleep(for: .milliseconds(50)) }
            check(view.appWindows.isEnabled && controls.isVisible && options.phase == .recording
                && menu.item(withTitle: L10n.movieControls)?.state == .on, "capture filter leaves desktop controls visible")
        }
        if !testKey { try await includeWindows(true) }
        view.cover.performClick(nil)
        check(view.cover.highlightedTool && view.cover.toolTip == L10n.movieRestore, "cover the video")
        try await Task.sleep(for: .milliseconds(350))
        view.cover.performClick(nil)
        view.more.performClick(nil)
        try await Task.sleep(for: .milliseconds(350))
        check(effect.isHidden && controls.frame.height == DesignTokens.Toolbar.height, "collapse inline options")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.movieControls))
        check(!controls.isVisible && view.appWindows.state == .on && options.phase == .recording, "hide controls without stopping")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.movieControls))
        check(controls.isVisible && options.phase == .recording, "recover controls")
        // Place a solid blue test window directly behind the controls.
        let frame = controls.frame
        panel.setFrame(frame.insetBy(dx: -60, dy: -5), display: true)
        panel.backgroundColor = .blue
        panel.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        // Disable app capture while the same control bar remains on screen.
        try await includeWindows(false)
        panel.backgroundColor = .systemBlue
        panel.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(550))
        if testKey { stop.performClick(nil) } else { menu.performActionForItem(at: 0) }
        check(options.phase == .finishing && menu.items.first?.isEnabled == false, "disable stop while saving")
        options.stop()
        for _ in 0..<80 where options.phase != .ended { try await Task.sleep(for: .milliseconds(50)) }
        check(delivered == 1, "stop finalizes the recording once")
        let movie = AVURLAsset(url: recorded!.url)
        let end = try await movie.load(.duration)
        let sample = AVAssetImageGenerator(asset: movie)
        sample.requestedTimeToleranceBefore = .zero
        sample.requestedTimeToleranceAfter = .zero
        let (image, _) = try await sample.image(at: end - CMTime(value: 1, timescale: 4))
        let pixels = NSBitmapImageRep(cgImage: image)
        let y = Int((full.screen.maxY - frame.midY) / full.screen.height * CGFloat(image.height))
        // Compare to the same encoded color outside the bar, allowing for H.264 and display profiles.
        let scale = CGFloat(image.width) / full.screen.width
        let (included, _) = try await sample.image(at: end - CMTime(value: 85, timescale: 100))
        let stopX = Int((frame.minX + stop.frame.midX - full.screen.minX + 8) * scale)
        let livePixel = NSBitmapImageRep(cgImage: included).colorAt(x: stopX, y: y)!.usingColorSpace(.sRGB)!
        check(livePixel.redComponent > livePixel.blueComponent + 0.3, "red stop control captured while enabled")
        let referenceX = Int((frame.minX - 30 - full.screen.minX) * scale)
        let reference = pixels.colorAt(x: referenceX, y: y)!.usingColorSpace(.sRGB)!
        check(reference.blueComponent > reference.redComponent + 0.5, "blue test window captured")
        let after = pixels.colorAt(x: stopX, y: y)!.usingColorSpace(.sRGB)!
        check(after.blueComponent > after.redComponent + 0.5, "red stop control removed while still visible")
        let center = Int((frame.midX - full.screen.minX) * scale)
        for x in stride(from: center - 30, through: center + 30, by: 3) {
            let color = pixels.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            check(abs(color.blueComponent - reference.blueComponent) < 0.08
                && abs(color.redComponent - reference.redComponent) < 0.08, "control bar excluded from movie")
        }
    } else {
        check(false, "missing recording options")
    }
    print("Recording, edit and background export PASS")
}

// Exercise the encoder, levels and cuts without opening either audio device.
@MainActor
private func testRecordingMedia() async throws {
    let config = SCStreamConfiguration()
    config.width = 320
    config.height = 180
    config.capturesAudio = true
    config.captureMicrophone = true
    let file = try MovieFile()
    let writer = try RecordingWriter(config: config, url: file.url)
    var buffer: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer) == noErr,
        let buffer else { throw CocoaError(.fileWriteUnknown) }
    CVPixelBufferLockBaseAddress(buffer, [])
    memset(CVPixelBufferGetBaseAddress(buffer)!, 255, CVPixelBufferGetDataSize(buffer))
    CVPixelBufferUnlockBaseAddress(buffer, [])
    let start = CMTime(value: 50, timescale: 1)
    try writer.frame(buffer, at: start)
    func tone(_ amplitude: Float, _ rate: Double, channels: AVAudioChannelCount, at time: CMTime) throws -> CMSampleBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let length = AVAudioFrameCount(rate / 10)
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length)!
        pcm.frameLength = length
        for c in 0..<Int(channels) {
            for n in 0..<Int(length) {
                pcm.floatChannelData![c][n] = amplitude * Float(sin(Double(n) * 2 * .pi * 440 / rate))
            }
        }
        return try RecordingAudio.sample(pcm, at: time)
    }
    for i in 0..<15 {
        let time = start + CMTime(value: Int64(i), timescale: 10)
        if i == 5 || i == 10 {
            try writer.cover(i == 5, at: time)
            writer.audio.set(.microphone, on: i == 10, at: time)
        }
        let mic = try tone(0.6, 44100, channels: 1, at: time)
        let system = try tone(i < 10 ? 0.01 : 0, 48000, channels: 2, at: time)
        _ = try writer.receive(mic, type: .microphone)
        _ = try writer.receive(system, type: .audio)
        check(writer.audio.level(.microphone) == ((5..<10).contains(i) ? 0 : 3), "gate microphone and meter")
        check(writer.audio.level(.audio) == (i < 10 ? 1 : 0), "independent speaker meter")
        check(writer.audio.level(.audio) == 0, "no stale ripple")
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        do {
            try writer.finish(at: start + CMTime(value: 15, timescale: 10)) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        } catch { continuation.resume(throwing: error) }
    }
    let duration = try await file.duration()
    check(abs(duration.seconds - 1.5) < 0.06, "extend last still frame")
    let asset = AVURLAsset(url: file.url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    for i in [2, 7, 12] {
        let (cg, _) = try await generator.image(at: CMTime(value: Int64(i), timescale: 10))
        let color = NSBitmapImageRep(cgImage: cg).colorAt(x: 20, y: 20)!.usingColorSpace(.sRGB)!
        check(i == 7 ? color.redComponent < 0.1 : color.redComponent > 0.9, "blackout and restore at idle")
    }
    let original = MovieEdits(duration: duration)
    let edits = original.edited(from: 0.4, to: 1.1, keep: false)!
    let destination = file.url.deletingLastPathComponent().appendingPathComponent("edited.mp4")
    let job = MovieExport(file: file, original: original, edits: edits, destination: destination, existing: nil)
    try await job.write { _ in }
    try await testMovieImport(asset, original: original, folder: file.url.deletingLastPathComponent())
    for movie in [asset, AVURLAsset(url: destination)] {
        let tracks = try await movie.loadTracks(withMediaType: .audio)
        check(tracks.count == 1, "one mixed AAC track before and after editing")
        let range = try await tracks[0].load(.timeRange)
        let length = try await movie.load(.duration)
        check(abs(range.duration.seconds - length.seconds) < 0.08, "audio follows the video cuts")
        let reader = try AVAssetReader(asset: movie)
        let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        check(reader.startReading(), "decode the exported audio")
        var peaks: [Float] = [0, 0, 0]
        while let sample = output.copyNextSampleBuffer() {
            let t = sample.presentationTimeStamp.seconds
            let index = t < 0.3 ? 0 : (t > length.seconds - 0.3 ? 2 : 1)
            if index == 1 && abs(t - length.seconds / 2) > 0.08 { continue }
            guard let block = sample.dataBuffer else { continue }
            var values = [Float](repeating: 0, count: block.dataLength / MemoryLayout<Float>.size)
            try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
            peaks[index] = max(peaks[index], values.max() ?? 0)
        }
        check(reader.status == .completed && peaks[0] > 0.15 && peaks[2] > 0.15, "retain voice on both sides")
        if movie === asset {
            check(peaks[1] > 0.002 && peaks[1] < 0.05, "only quiet system audio during microphone mute")
        } else {
            check(peaks[1] > 0.15, "quiet middle removed from audio as well as video")
        }
    }
}

@MainActor
private func testHistoryWindow(_ library: MovieLibrary, history: MovieHistory, original: URL) async throws {
    let menu = NSMenu()
    library.populate(menu)
    check(menu.items.prefix(2).map(\.title) == [L10n.movieHistory, L10n.movieOpen], "video menu entry points")
    menu.performActionForItem(at: 0)
    let window = NSApp.windows.compactMap { $0 as? MovieHistoryWindow }.first { $0.isVisible }!
    defer { window.close() }
    let controls = window.contentView!.subviews
    let table = controls.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
    let search = controls.compactMap { $0 as? NSSearchField }.first!
    func click(_ title: String) {
        controls.compactMap { $0 as? NSButton }.first { $0.title == title }!.performClick(nil)
    }
    let language = AppLanguage.current
    for (lang, appearance) in [(AppLanguage.english, NSAppearance.Name.aqua), (.chinese, .darkAqua)] {
        AppLanguage.current = lang
        window.appearance = NSAppearance(named: appearance)
        library.refreshLanguage()
        check(table.numberOfRows == 2 && window.title == L10n.movieHistory, "localized history")
        await inspect(window, "history-" + lang.rawValue)
        window.setContentSize(window.contentMinSize)
        window.displayIfNeeded()
        await inspect(window, "history-small-" + lang.rawValue)
        check(table.rect(ofColumn: 0).maxX <= table.visibleRect.maxX + 1, "history fits narrow window")
        window.setContentSize(CGSize(width: 620, height: 444))
    }
    AppLanguage.current = language
    library.refreshLanguage()
    search.stringValue = original.lastPathComponent
    window.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    check(table.numberOfRows == 1, "filter by filename")
    click(L10n.movieForget)
    check(history.entries.count == 1 && table.numberOfRows == 0, "remove filtered result")
    click(L10n.undo)
    check(history.entries.count == 2 && table.numberOfRows == 1, "restore removed entry")
    click(L10n.movieEdit)
    for _ in 0..<80 where library.editors.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    check(library.editors.count == 1 && library.editors[0].saved, "open a saved MP4 as an editor")
    try await library.openVideo(original)
    check(library.editors.count == 1 && history.entries.count == 2, "reuse editor without another auto-save")
    library.editors[0].close()
}

@MainActor
private func testMovieImport(_ source: AVAsset, original: MovieEdits, folder: URL) async throws {
    let suite = "CropTack.import." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let history = MovieHistory(defaults)
    let library = MovieLibrary(history: history) { false }
    let missing = folder.appendingPathComponent("absent.mp4")
    do { try await library.openVideo(missing); check(false, "missing movie opened") }
    catch MovieLibrary.OpenError.missing {}
    try Data("not video".utf8).write(to: missing)
    do { try await library.openVideo(missing); check(false, "invalid movie opened") }
    catch MovieLibrary.OpenError.unsupported {}
    let track = try await source.loadTracks(withMediaType: .video)[0]
    let sound = try await source.loadTracks(withMediaType: .audio)[0]
    let rotated = try original.composition(track: track, sound: sound,
        transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0))
    let url = folder.appendingPathComponent("Portrait.MOV")
    let session = AVAssetExportSession(asset: rotated, presetName: AVAssetExportPresetPassthrough)!
    try await session.export(to: url, as: .mov)
    let bytes = try Data(contentsOf: url)
    try await library.openVideo(url)
    let editor = library.editors[0]
    let controls = editor.window!.contentView!.subviews.compactMap { $0 as? FloatingSurface }.flatMap(\.controls)
    let timeline = controls.compactMap { $0 as? MovieTimeline }.first!
    for _ in 0..<60 where !timeline.enabled { try await Task.sleep(for: .milliseconds(50)) }
    check(editor.saved && !timeline.isHidden && timeline.duration > 1, "MOV opens directly into editing")
    let buttons = controls.compactMap { $0 as? NSButton }
    let drag = buttons.first { $0.accessibilityLabel() == L10n.movieDrag("MOV") }!
    func key(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) {
        let window = editor.window!
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code)!)
    }
    let scrubber = controls.compactMap { $0 as? NSSlider }.first!
    func mark(_ time: Double, code: UInt16, text: String) {
        scrubber.doubleValue = time
        _ = scrubber.sendAction(scrubber.action, to: scrubber.target)
        key(code, text)
    }
    mark(0.4, code: 34, text: "i")
    mark(1.1, code: 31, text: "o")
    check(timeline.start == 0.4 && timeline.end == 1.1, "I and O align handles to playhead")
    let x = 9 + (timeline.bounds.width - 18) * timeline.start / timeline.duration
    func mouse(_ type: NSEvent.EventType, _ offset: CGFloat) -> NSEvent {
        let point = timeline.convert(CGPoint(x: x + offset, y: timeline.bounds.midY), to: nil)
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: editor.window!.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    timeline.mouseDown(with: mouse(.leftMouseDown, 0))
    timeline.mouseDragged(with: mouse(.leftMouseDragged, 24))
    check(timeline.start > 0.4, "drag a handle")
    key(53, "\u{1b}")
    check(!timeline.dragging && timeline.start == 0.4 && timeline.time == 1.1, "escape cancels range drag")
    check(drag.isHidden, "hide unmatched MOV")
    key(49, " ")
    check(timeline.time == 0.4 && buttons.contains { $0.accessibilityLabel() == L10n.moviePause },
          "play from selection start when positioned on its end")
    for _ in 0..<60 where !buttons.contains(where: { $0.accessibilityLabel() == L10n.moviePlay }) {
        try await Task.sleep(for: .milliseconds(50))
    }
    check(abs(timeline.time - 1.1) < 0.01 && buttons.contains { $0.accessibilityLabel() == L10n.moviePlay },
          "play selection stops at its end")
    let selected = editor.output!
    let clip = folder.appendingPathComponent("range.mp4")
    let saveRange = MovieExport(file: editor.file, original: editor.original, edits: selected, destination: clip, existing: nil)
    editor.submitExport(saveRange)
    for _ in 0..<200 where !library.jobs.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    let rangeDuration = try await AVURLAsset(url: clip).load(.duration)
    check(abs(rangeDuration.seconds - 0.7) < 0.1 && !drag.isHidden && drag.toolTip == clip.path,
          "drag is bound to exported selection")
    check(editor.edits == editor.original && !timeline.full, "selection export preserves full timeline")
    key(0, "a", flags: .command)
    check(timeline.full && drag.toolTip == url.path, "select all restores MOV drag")
    key(51, "\u{7f}")
    check(editor.edits == editor.original, "delete is inert when all is selected")
    timeline.adjust(left: true, value: 0.4)
    timeline.adjust(left: false, value: 1.1)
    let menu = editor.actionsMenu()
    check(menu.items.first?.title == L10n.movieTrim && !menu.items.contains { $0.title == L10n.movieAgain },
          "local movie can trim but cannot retake")
    menu.performActionForItem(at: 0)
    check(editor.edits == selected && timeline.full, "commit trim from More")
    for _ in 0..<60 where !timeline.enabled { try await Task.sleep(for: .milliseconds(50)) }
    key(6, "z", flags: .command)
    check(editor.edits == editor.original && editor.output == selected, "undo restores trimmed selection")
    for _ in 0..<60 where !timeline.enabled { try await Task.sleep(for: .milliseconds(50)) }
    key(51, "\u{7f}")
    let edits = editor.original.edited(from: 0.4, to: 1.1, keep: false)!
    check(editor.edits == edits, "keyboard deletion cuts the same range")
    let output = folder.appendingPathComponent("portrait-edited.mp4")
    let job = MovieExport(file: editor.file, original: editor.original, edits: edits, destination: output, existing: nil)
    try await job.write { _ in }
    let result = AVURLAsset(url: output)
    let video = try await result.loadTracks(withMediaType: .video)[0]
    check(try await video.load(.naturalSize) == CGSize(width: 180, height: 320), "portrait export stays upright")
    check(try await result.loadTracks(withMediaType: .audio).count == 1, "import retains audio")
    let overwrite = MovieExport(file: editor.file, original: editor.original, edits: edits,
                                destination: url, existing: try MovieExport.identity(url))
    do { try await overwrite.write { _ in }; check(false, "overwrote imported video") }
    catch CocoaError.fileWriteFileExists {}
    editor.close()
    check(history.entries.map(\.url) == [clip.standardizedFileURL] && library.editors.isEmpty, "only index the saved clip")
    check(try Data(contentsOf: url) == bytes, "import preserves original bytes")
    print("Local MOV import, orientation, source protection and audio PASS")
}
