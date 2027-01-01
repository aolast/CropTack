import AppKit
import Vision
import ScreenCaptureKit
import Carbon.HIToolbox

// No arguments is the everyday suite. Only explicit commands may use the desktop.
let quietTests = CommandLine.arguments.count == 1

// The hosted macOS image can lack the system text recognizer. Probe Vision
// directly on a synthetic image so failures in CropTack itself still fail CI.
func supportsVisionText(_ image: CGImage) throws -> Bool {
    let env = ProcessInfo.processInfo.environment
    guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted" else { return true }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    request.usesLanguageCorrection = false
    do {
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return true
    } catch {
        guard String(describing: error as NSError) == "TextRecognition.CRImageReaderError.unknownError" else { throw error }
        print("::warning::Vision text recognition unavailable on hosted macOS. Run Vision tests on a physical Mac.")
        return false
    }
}

func check(_ value: Bool, _ message: String) {
    if !value { print("FAIL", message); exit(1) }
}

@MainActor
func testShortcuts() {
    var received = [CaptureShortcut]()
    let keys = Shortcuts { received.append($0) }
    // Reserve an S shortcut to exercise partial registration and rollback.
    let conflict = ShortcutPair.controlOptionShift
    var blocker: EventHotKeyRef?
    let blocked = conflict.binding(for: .copy)
    let err = RegisterEventHotKey(blocked.code, blocked.modifiers,
                                  EventHotKeyID(signature: 0x54455354, id: 10),
                                  GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &blocker)
    guard err == noErr, let blocker else {
        print("Shortcut collision fixture unavailable, OSStatus", err)
        return
    }
    defer { keys.uninstall() }
    keys.install(preferred: conflict)
    check(keys.active != nil && keys.active != conflict, "fallback after one key is busy")
    let original = keys.active
    check(!keys.activate(conflict) && keys.active == original, "preserve old bindings on conflict")
    UnregisterEventHotKey(blocker)
    check(keys.activate(conflict), "release partial registration and switch pairs")
    let originalKeys = keys.bindings
    check(!keys.activate([originalKeys[0], originalKeys[0]]), "reject duplicate keys")
    check(keys.activate(originalKeys.reversed()) && keys.bindings.first == originalKeys.last, "remap custom keys")
    check(keys.activate(originalKeys), "restore shortcut mapping")
    for command in CaptureShortcut.allCases {
        var event: EventRef?
        check(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                          GetCurrentEventTime(), 0, &event) == noErr, "create Carbon event")
        defer { ReleaseEvent(event) }
        var hotKey = EventHotKeyID(signature: Shortcuts.signature, id: keys.id(for: command))
        check(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                                EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size,
                                &hotKey) == noErr, "attach hotkey ID")
        check(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr, "Carbon event dispatch")
    }
    check(received == [.pin, .copy], "both actions dispatched exactly once")
    print("Shortcut registration, conflict handling, switching and dispatch PASS")
}

@MainActor
func testLanguagePicker(_ image: CGImage) {
    let previous = AppLanguage.current
    defer { AppLanguage.current = previous }
    let settings = Settings(Updates())
    let pin = Pin(image: image, frame: CGRect(x: 100, y: 250, width: 480, height: 160), postpone: true)
    pin.edit()
    defer { settings.close(); pin.close() }
    settings.languageChanged = { pin.editing?.refreshLanguage(on: pin) }
    func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = find(type, in: child) { return match }
        }
        return nil
    }
    let root = settings.contentView!
    let tabs = find(NSSegmentedControl.self, in: root)!
    tabs.selectedSegment = 4
    settings.reload()
    // Commit the focused width field before setting the test value on the canvas.
    pin.editing?.tools.window?.makeFirstResponder(nil)
    pin.editing?.canvas.stroke = 8
    pin.editing?.canvas.changed?()
    for option in [AppLanguage.chinese, .english, .system] {
        let picker = find(NSPopUpButton.self, in: root)!
        check(picker.numberOfItems == 3, "system, Chinese and English")
        picker.selectItem(withTitle: option.title)
        check(picker.sendAction(picker.action, to: picker.target), "change language")
        check(AppLanguage.current == option, "persist language")
        check(settings.title == L10n.optionsTitle && tabs.label(forSegment: 4) == L10n.generalPage, "settings language")
        let labels = (0..<tabs.segmentCount).compactMap { tabs.label(forSegment: $0) }
        check(labels == [L10n.capturePage, L10n.selectionPage, L10n.pinPage, L10n.textPage, L10n.generalPage, L10n.appearancePage],
              "group capture and smart selection")
        check(find(NSPopUpButton.self, in: root)?.titleOfSelectedItem == option.title, "retain chosen language")
        let bar = pin.editing!.tools
        check(bar.subviews.contains { $0.toolTip == L10n.done }, "refresh markup language")
        check(find(PixelControls.self, in: bar)?.subviews.contains { $0.toolTip == L10n.scrollStroke && ($0 as? NSTextField)?.integerValue == 8 } == true &&
              pin.editing?.canvas.stroke == 8, "preserve stroke selection")
    }
    print("Live language switching in settings and markup PASS")
}

@MainActor
func testPermissionPrompts() async {
    let previous = AppLanguage.current
    defer { AppLanguage.current = previous }
    for language in [AppLanguage.chinese, .english] {
        AppLanguage.current = language
        var allowed = false
        var probes = 0, opened = 0, confirmed = 0, recoveries = 0
        let access = ScreenAccess(preflight: { allowed }, verify: {
            probes += 1
            if !allowed { throw NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue) }
        })
        var prompts = [[String]]()
        var choice = NSApplication.ModalResponse.alertFirstButtonReturn
        access.runAlert = { alert in
            prompts.append(alert.buttons.map(\.title))
            check(alert.buttons.last?.keyEquivalent == "\u{1b}", "Esc dismisses the permission alert")
            return choice
        }
        access.openSettings = { opened += 1 }
        access.confirmed = { confirmed += 1 }
        access.recovery = { recoveries += 1 }

        check(await access.check() == false, "request must stop the pending capture")
        check(prompts == [[L10n.requestAccess, L10n.troubleshoot, L10n.later]] && probes == 1 && opened == 0,
              "leave the system prompt alone even if verification immediately reports denial")
        choice = .alertSecondButtonReturn
        check(await access.check(reportSuccess: true) == false, "retry from settings")
        check(prompts.count == 2 && prompts.last == [L10n.openSettings, L10n.requestAccess, L10n.troubleshoot, L10n.cancel]
              && probes == 2 && opened == 0, "retry and open settings are separate actions")
        choice = .alertThirdButtonReturn
        await access.check()
        check(recoveries == 1 && opened == 0 && probes == 2, "troubleshooting does not request or open settings")
        choice = .alertFirstButtonReturn
        await access.check()
        check(opened == 1 && probes == 2 && confirmed == 0, "open only on explicit selection")
        allowed = true
        check(await access.check() && prompts.count == 4 && probes == 2, "grant supersedes prior denial")
        check(await access.check(reportSuccess: true) && confirmed == 1 && probes == 3, "manual verification reports success")
        allowed = false
        choice = .alertFirstButtonReturn
        check(await access.check(forRecording: true) == false && probes == 4 && opened == 2,
              "recording rechecks a stale grant and blocks after revocation")
        var verified = false
        let firstRun = ScreenAccess(preflight: { false }, verify: { verified = true })
        firstRun.runAlert = { alert in
            check(alert.informativeText == L10n.movieAccessDetail, "explain manual restart after authorization")
            return .alertFirstButtonReturn
        }
        check(await firstRun.check(forRecording: true) == false && verified, "never record automatically after a prompt")
        check(await firstRun.check(forRecording: true), "new attempt accepts fresh framework confirmation")
    }
    print("Screen permission requests and settings actions PASS")
}

@MainActor
func test() async {
    await testPermissionPrompts()
    var allowed = false
    var rejected = false
    var probes = 0
    let access = ScreenAccess(preflight: { allowed }, verify: {
        probes += 1
        if rejected { throw NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue) }
    })
    check(await access.status() == .unconfirmed && probes == 0, "startup should not trigger a screen request")
    allowed = true
    check(await access.status() == .available && probes == 0, "permission granted")
    allowed = false
    check(await access.status(confirm: true) == .available, "framework success supersedes false preflight")
    check(await access.status() == .available && probes == 1, "no repeated prompt")
    rejected = true
    check(await access.status(confirm: true) == .denied, "permission revoked")
    check(await access.status() == .denied, "revocation clears prior verification and enables recovery")
    let error = NSError(domain: "other", code: SCStreamError.Code.userDeclined.rawValue)
    if case .failure = ScreenAccess.classify(error) {} else { check(false, "non-permission error") }
    let rect = CGRect(x: -100, y: 900, width: 200, height: 200)
    check(topDown(rect, height: 900).origin == CGPoint(x: -100, y: -200), "screen origin")
    let dense = CommandLine.arguments.contains("dense")
    let size = dense ? CGSize(width: 640, height: 320) : CGSize(width: 480, height: 140)
    let ctx = CGContext(data: nil, width: Int(size.width)*2, height: Int(size.height)*2, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSColor.white.setFill()
    CGRect(origin: .zero, size: size).fill()
    let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black]
    if dense {
        for i in 0..<12 {
            let line = "Snapin 文字识别测试 0123456789 · Select and copy text in screenshots."
            (line as NSString).draw(at: CGPoint(x: 12, y: 10+i*25), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
        }
    } else {
        ("Snapin Hello World" as NSString).draw(at: CGPoint(x: 20, y: 78), withAttributes: style)
        ("截图文字测试" as NSString).draw(at: CGPoint(x: 20, y: 18), withAttributes: style)
    }
    NSGraphicsContext.restoreGraphicsState()
    let image = ctx.makeImage()!
    if CommandLine.arguments.contains("export-bench") {
        let path = dense ? ".build/ocr-dense.png" : ".build/ocr-bilingual.png"
        try! PNG.data(image).write(to: URL(fileURLWithPath: path))
        exit(0)
    }
    if CommandLine.arguments.count >= 4, ["pack-test","install-mlx"].contains(CommandLine.arguments[1]) {
        do { try await testOCRPacks(image,size:size,install:CommandLine.arguments[1] == "install-mlx") }
        catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("update-test") {
        do { try testUpdateFiles() } catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("preferences") {
        testInterfacePreferences()
        await testPreferenceWindows(image)
        await inspectPreferencePages()
        exit(0)
    }
    if CommandLine.arguments.contains("settings") {
        let panel = Settings(Updates())
        panel.shortcutLabel = { L10n.keyTooltip("CropTack", "⌥A","⌃⌥S") }
        for i in 0...5 { panel.show(page: i); await inspect(panel, "settings-\(i)") }
        panel.close()
        exit(0)
    }
    if CommandLine.arguments.contains("warm") { await Reader.shared.warm(.vision) }
    if CommandLine.arguments.contains("inline") {
        await testInlineEditing()
        exit(0)
    }
    if CommandLine.arguments.contains("review-ocr") {
        await testProofreading()
        await testProofingPanel()
        testPinUX()
        testPinDragZones()
        do { try await testTableImage(hasVision: true) } catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("pin-drag") { testPinDragZones(); exit(0) }
    if CommandLine.arguments.contains("live-pin") { await testLivePin(); exit(0) }
    if CommandLine.arguments.contains("pin-perf") {
        let engine = CommandLine.arguments.compactMap(Engine.init(rawValue:)).first ?? .vision
        await testInteractivePerformance(image, size: size, engine: engine)
        exit(0)
    }
    if CommandLine.arguments.contains("mlx-idle") {
        do { try await testMLXIdle(image, size: size) } catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.count > 1, let engine = Engine(rawValue: CommandLine.arguments[1]) {
        if CommandLine.arguments.contains("native") {
            do { try await nativeBenchmark(engine: engine, image: image, dense: dense) }
            catch { print(error); exit(1) }
            exit(0)
        }
        for iteration in 0..<6 {
            let start = CACurrentMediaTime(), cpu = clock()
            do {
                let layout = try await Reader.shared.recognize(image, size: size, engine: engine)
                let wall = (CACurrentMediaTime()-start)*1000
                let ms = Double(clock()-cpu)*1000/Double(CLOCKS_PER_SEC)
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print(engine, iteration, "wall ms", Int(wall), "cpu ms", Int(ms), "peak MiB", usage.ru_maxrss/1048576)
                if iteration == 0 { print(layout.lines.count, "lines", layout.lines.first?.text ?? "") }
                if dense {
                    check(layout.lines.count == 12 && layout.lines.allSatisfy { $0.text.contains("文字识别测试") }, "dense OCR")
                    continue
                }
                check(layout.all == "Snapin Hello World\n截图文字测试", "benchmark recognition")
            } catch { print(error); exit(1) }
        }
        await Reader.shared.unload()
        exit(0)
    }
    if CommandLine.arguments.contains("elements") { await testElements(); exit(0) }
    if CommandLine.arguments.contains("scroll-perf") {
        await measureScrollPanel(preview: CommandLine.arguments.contains("preview"))
        exit(0)
    }
    if CommandLine.arguments.contains(where: { ["wheel-ui", "wheel-perf", "nudge-perf"].contains($0) }) {
        await testParameterWheel()
        exit(0)
    }
    if CommandLine.arguments.contains("marks") { await testMarkLayers(); exit(0) }
    if CommandLine.arguments.contains("panels") {
        do { try await testPanels(image) } catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("toolbar-ui") { await testToolbar(); await testInlineEditing(); exit(0) }
    if CommandLine.arguments.contains("copy-perf") { await measureClipboard(); exit(0) }
    if CommandLine.arguments.contains("draft-perf") { measureDraft(image); exit(0) }
    if CommandLine.arguments.contains("text-perf") { measureMark(text: true); exit(0) }
    if CommandLine.arguments.contains("mark-perf") { measureMark(text: false); exit(0) }
    if CommandLine.arguments.contains("size-ui") { await testCaptureUX(); exit(0) }
    if CommandLine.arguments.contains("size-perf") { measureSelectionControl(toolbar: false); exit(0) }
    if CommandLine.arguments.contains("toolbar-perf") { measureSelectionControl(toolbar: true); exit(0) }
    if CommandLine.arguments.contains("hover-perf") { await measureHover(); exit(0) }
    if CommandLine.arguments.contains("overlay-perf") {
        do { try await measureOverlay() } catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("scenes") {
        do { try await testScenes() } catch { print(error); exit(1) }
        exit(0)
    }
    if CommandLine.arguments.contains("many") {
        for _ in 0..<(CommandLine.arguments.contains("extended") ? 6 : 3) { await testManyPins(image, size:size) }
        exit(0)
    }
    if quietTests || CommandLine.arguments.contains("full") || CommandLine.arguments.contains("recording") {
        await testMovieEdits()
        if !quietTests {
            do { try await testRecordingWindow() } catch { print("Recording test",error); exit(1) }
            if CommandLine.arguments.contains("recording") { exit(0) }
        }
    }
    guard quietTests || ["full", "ux", "barcodes"].contains(CommandLine.arguments[1]) else {
        print("Unknown test command. Run without arguments for quiet tests or use full for window tests.")
        exit(2)
    }
    check(Engine.allCases == [.vision, .paddle, .mlx], "available OCR engines")
    await testProofreading()
    testAppearance()
    if !quietTests { await testProofingPanel() }
    testInterfacePreferences()
    check(ShortcutPair.standard.bindings.map(\.display) == ["⌥A", "⌃⌥S"], "default pin and copy shortcuts")
    check(ShortcutPair.controlOption.bindings.map(\.display) == ["⌃⌥A", "⌃⌥S"], "preserve Control + Option preset")
    do { try await testBarcodes(image) } catch { print(error); exit(1) }
    if CommandLine.arguments.contains("barcodes") { exit(0) }
    await testCaptureRecovery(image)
    await testToolbar()
    await testMarkLayers()
    await testParameterWheel()
    if !quietTests {
        do { try await testPanels(image) } catch { print(error); exit(1) }
        await testInlineEditing()
        await testPreferenceWindows(image)
        await testPinShadow()
    }
    await testCaptureUX()
    let development = ShortcutPair.candidates(preferred: nil, development: true)
    check(development == [.controlShift, .controlOptionShift] &&
          Set(development.flatMap(\.bindings)).isDisjoint(with: ShortcutPair.standard.bindings), "reserve release shortcuts")
    check(ShortcutPair.candidates(preferred: .standard, development: true).first == .standard, "honor explicit shortcut choice")
    check(ShortcutPair.candidates(preferred: nil, development: false) == ShortcutPair.allCases, "preserve release defaults")
    for instance in ["org.croptack.CropTack.Dev.123456", "org.croptack.CropTack.Dev.654321"] {
        check(LocalUpdate.folder(for: instance).path.hasSuffix("/" + instance + "/Updates"), "isolate local updates and OCR")
    }
    check(LocalUpdate.folder(for: "test.Snapin").path.hasSuffix("/Snapin/Updates"), "preserve pre-release updates")
    check(LocalUpdate.folder(for: "org.croptack.CropTack").path.hasSuffix("/CropTack/Updates"), "separate public updates")
    testPinUX()
    if !quietTests { testPinDragZones() }
    let hasVision: Bool
    do {
        hasVision = try supportsVisionText(image)
        try await testOCRSpeed(hasVision: hasVision)
        try await testTableImage(hasVision: hasVision)
    } catch { print(error); exit(1) }
    if CommandLine.arguments.contains("ux") { exit(0) }
    await testSmartHover()
    await testElements()
    if !quietTests {
        testLanguagePicker(image)
        testShortcuts()
    }
    await testFeatures(image, size: size, engine: hasVision ? .vision : .paddle)
    if !quietTests { await testLivePin() }
    do { try await testMLXRows() } catch { print(error); exit(1) }
    let panel = KeyPanel(CGRect(origin: .zero, size: size))
    var result: CGRect?
    let selector = SelectionView(panel.frame, image: image) { _, rect in result = rect }
    panel.contentView = selector
    if !quietTests { panel.makeKeyAndOrderFront(nil) }
    check(panel.animationBehavior == .none, "no automatic pop animation")
    check(panel.frame.size == size && selector.bounds.size == size, "capture overlay at final size")
    check(selector.layer?.sublayers?.first?.contentsScale == 2, "retina content scale")
    check(selector.layer?.sublayers?.first?.frame == selector.bounds, "no initial rescaling")
    func drag(_ type: NSEvent.EventType, x: Int, y: Int) {
        let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        if !quietTests { panel.sendEvent(event); return }
        // A hidden panel does not dispatch mouse events to its content view.
        switch type {
        case .leftMouseDown: selector.mouseDown(with: event)
        case .leftMouseDragged: selector.mouseDragged(with: event)
        case .leftMouseUp: selector.mouseUp(with: event)
        case .rightMouseDown: selector.rightMouseDown(with: event)
        default: preconditionFailure("Unexpected selection event")
        }
    }
    drag(.leftMouseDown, x: 410, y: 130)
    drag(.leftMouseDragged, x: 10, y: 70)
    drag(.leftMouseUp, x: 10, y: 70)
    check(result == CGRect(x: 10, y: 70, width: 400, height: 60), "reverse select")
    drag(.rightMouseDown, x: 50, y: 50)
    check(result == nil, "cancel")
    panel.close()
    let start = CACurrentMediaTime()
    for _ in 0..<100 {
        let crop = extract(image, rect: CGRect(x: 10, y: 70, width: 400, height: 60), size: size)
        check(crop?.width == 800 && crop?.height == 120, "retina crop")
    }
    print("100 crops ms", (CACurrentMediaTime() - start) * 1000)
    for engine in Engine.allCases where engine != .vision || hasVision {
        if quietTests {
            do {
                let layout = try await Reader.shared.recognize(image, size: size, engine: engine)
                check(layout.all == "Snapin Hello World\n截图文字测试", "bilingual OCR \(engine)")
                print(engine, "bilingual OCR PASS")
            } catch { print(engine, error); exit(1) }
        } else {
            await testPin(image: image, size: size, engine: engine)
        }
        await Reader.shared.unload()
    }
    print(quietTests ? "Quiet tests PASS. Run make test-full for visible window tests." : "PASS")
    exit(0)
}

let app = NSApplication.shared
if CommandLine.arguments.contains("inspect") {
    if CommandLine.arguments.contains("light") { app.appearance = NSAppearance(named: .aqua) }
    if CommandLine.arguments.contains("dark") { app.appearance = NSAppearance(named: .darkAqua) }
}
if quietTests {
    // A command-line process normally starts prohibited. AppKit can return
    // false for a redundant change, so check the effective policy instead.
    if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
    check(app.activationPolicy() == .prohibited, "disable test app activation")
    for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
                 NSWindow.didChangeOcclusionStateNotification] {
        _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { event in
            let window = event.object as? NSWindow
            MainActor.assumeIsolated {
                if name == NSWindow.didChangeOcclusionStateNotification,
                   let window, !window.occlusionState.contains(.visible) { return }
                check(false, "Quiet tests must stay in the background (\(name.rawValue))")
            }
        }
    }
} else {
    app.setActivationPolicy(.accessory)
}
Task { await test() }
app.run()
