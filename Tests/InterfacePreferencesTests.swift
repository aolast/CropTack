import AppKit

@MainActor
func testInterfacePreferences() {
    let suite = "CropTack.preferences." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "disableGuides")
    let original = CapturePreferences(crosshair: false, width: 2.5, opacity: 0.5, shade: 0.65, border: 3, cell: 10)
    original.save(defaults)
    check(CapturePreferences.load(defaults) == original, "guide style round trip")
    let editor = CapturePreferencesEditor(frame: CGRect(x: 0, y: 0, width: 564, height: 328), defaults: defaults)
    let menus = editor.subviews.compactMap { $0 as? NSPopUpButton }
    let boxes = editor.subviews.compactMap { $0 as? NSStackView }.first!.arrangedSubviews.compactMap { $0 as? NSButton }
    let actions = editor.subviews.compactMap { $0 as? NSButton }
    func send(_ title: String) {
        let button = actions.first { $0.title == title }!
        check(button.sendAction(button.action, to: button.target), "editor action")
    }
    check(menus.map(\.indexOfSelectedItem) == [3,0,3,2,2] && boxes[0].state == .off, "load persisted choices")
    boxes[1].state = .off
    _ = boxes[1].sendAction(boxes[1].action, to: boxes[1].target)
    check(!boxes[2].isEnabled && !menus[0].isEnabled && menus[4].isEnabled, "keep at least one enabled aid")
    send(L10n.resetGuides)
    send(L10n.cancel)
    check(CapturePreferences.load(defaults) == original, "cancel discards reset")
    send(L10n.done)
    check(CapturePreferences.load(defaults) == CapturePreferences() && defaults.bool(forKey: "disableGuides"),
          "reset only guide customization, keep legacy master switch")
    menus[0].selectItem(at: 2)
    _ = menus[0].sendAction(menus[0].action, to: menus[0].target)
    send(L10n.done)
    check(CapturePreferences.load(defaults).width == 2, "save edited width")
    CapturePreferences(cell: -1).save(defaults)
    check(CapturePreferences.load(defaults) == CapturePreferences(), "invalid preference has safe fallback")
    defaults.set(true, forKey: "disableAutoScan")
    check(!AutomaticScan.allows(CGSize(width: 320, height: 100), preferences: defaults), "disable automatic scan")
    defaults.set(1.5, forKey: "alignmentWidth")
    defaults.set(0, forKey: "alignmentDistance")
    let style = AlignmentPreferences(defaults)
    check(style.width == 1.5 && style.distance == 0, "disabled snapping distinct from unset")
    print("Interface preferences, guide drafts and migration PASS")
}

@MainActor
func inspectPreferencePages() async {
    let old = AppLanguage.current
    defer { AppLanguage.current = old }
    for (lang, appearance) in [(AppLanguage.english, NSAppearance.Name.aqua), (.chinese, .darkAqua)] {
        AppLanguage.current = lang
        let panel = Settings(Updates())
        panel.appearance = NSAppearance(named: appearance)
        panel.shortcutLabel = { L10n.keyTooltip("CropTack", "⌥A", "⌃⌥S") }
        func snapshot(_ name: String) async {
            guard CommandLine.arguments.contains("inspect") else { return }
            panel.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(250))
            let view = panel.contentView!
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            let out = rgbaContext(rep.pixelsWide, rep.pixelsHigh)!
            let rect = CGRect(x: 0, y: 0, width: out.width, height: out.height)
            panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                out.setFillColor(NSColor.windowBackgroundColor.cgColor)
                out.fill(rect)
            }
            out.draw(rep.cgImage!, in: rect)
            try? PNG.data(out.makeImage()!).write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
        }
        for page in [0,2,3,4,5] {
            panel.show(page: page)
            await snapshot("prefs-\(lang.rawValue)-\(page)")
            if page == 4 {
                panel.contentView!.layoutSubtreeIfNeeded()
                let cards = panel.contentView!.subviews.flatMap(\.subviews).compactMap { $0 as? NSBox }
                let controls = cards.flatMap { $0.contentView!.subviews }
                let toggle = controls.first { $0.identifier?.rawValue == Recording.preference }!
                let popup = toggle.superview!.subviews.compactMap { $0 as? NSPopUpButton }.first!
                let title = toggle.superview!.subviews.compactMap { $0 as? NSTextField }.first!
                check(popup.pullsDown && popup.titleOfSelectedItem != L10n.movieChooseFolder &&
                      popup.itemArray.filter({ !$0.isSeparatorItem }).map(\.title) ==
                        [L10n.movieSaveLocation(MovieSaveFolder().name), L10n.movieDownloads,
                         L10n.movieChooseFolder, L10n.movieChoosePrefix],
                      "recording save folder and reset are available before enabling recording")
                check(title.frame.width >= title.intrinsicContentSize.width - 1 &&
                      title.frame.maxX < popup.frame.minX && popup.frame.maxX < toggle.frame.minX,
                      "folder control fits between recording label and switch")
                let before = MovieName.prefix()
                popup.menu!.performActionForItem(at: popup.numberOfItems - 1)
                try? await Task.sleep(for: .milliseconds(300))
                let sheet = panel.attachedSheet!
                check(sheet.firstResponder is NSTextView, "filename prefix can be edited from the keyboard")
                func cancelButton(_ view: NSView) -> NSButton? {
                    if let button = view as? NSButton, button.title == L10n.cancel { return button }
                    for child in view.subviews {
                        if let button = cancelButton(child) { return button }
                    }
                    return nil
                }
                (sheet.firstResponder as? NSTextView)?.string = "Discard this draft"
                cancelButton(sheet.contentView!)?.performClick(nil)
                for _ in 0..<30 where panel.attachedSheet != nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                check(panel.attachedSheet == nil && MovieName.prefix() == before, "cancel preserves the prefix")
            }
            if page == 2 {
                let old = UserDefaults.standard.object(forKey: TextAreaModifier.key)
                defer { UserDefaults.standard.set(old, forKey: TextAreaModifier.key) }
                func modifierMenu() -> NSPopUpButton {
                    let rows = panel.contentView!.subviews.flatMap(\.subviews).compactMap { $0 as? NSBox }
                    check(rows.count == 5 && rows.allSatisfy { $0.superview!.bounds.contains($0.frame) },
                          "all pin settings fit")
                    return rows.flatMap { $0.contentView!.subviews }.compactMap { $0 as? NSPopUpButton }
                        .first { $0.accessibilityLabel() == L10n.areaModifier }!
                }
                for choice in [TextAreaModifier.control, .command] {
                    let menu = modifierMenu()
                    menu.selectItem(withTitle: choice.title)
                    check(menu.sendAction(menu.action, to: menu.target), "change text selection modifier")
                    panel.reload()
                    check(TextAreaModifier.current == choice && modifierMenu().title == choice.title,
                          "persist selection modifier after reloading pin settings")
                }
            }
            if page == 3 {
                let previous = UserDefaults.standard.object(forKey: "ocrSpeedTest")
                defer { UserDefaults.standard.set(previous, forKey: "ocrSpeedTest") }
                UserDefaults.standard.removeObject(forKey: "ocrSpeedTest")
                panel.showSpeedTest()
                panel.reload()
                check(OCRSpeedTest.previous() == nil, "leaving the speed test cancels it")
                panel.showSpeedTest()
                for _ in 0..<200 where OCRSpeedTest.previous() == nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                check(OCRSpeedTest.previous() != nil, "manual speed test finishes")
                await snapshot("prefs-\(lang.rawValue)-speed")
                let speed = panel.contentView?.subviews.flatMap(\.subviews).compactMap { $0 as? OCRSpeedView }.first
                check(speed != nil, "speed results stay in settings")
                speed?.display(OCRSpeedTest(configuration: .init(cpu: 1, mlx: 1), timings: [
                    "vision": .init(first: 120, repeated: 30), "paddle": .init(first: 155, repeated: 90),
                    "mlx": .init(first: 80, repeated: 15)
                ]))
                await snapshot("prefs-\(lang.rawValue)-recommend")
                let back = speed?.subviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\u{1b}" }
                back?.performClick(nil)
                check(speed?.superview == nil, "Esc button returns to recognition settings")
            }
            if page == 0 {
                panel.showGuideSettings()
                await snapshot("prefs-\(lang.rawValue)-guides")
                panel.showRecovery()
                panel.contentView!.layoutSubtreeIfNeeded()
                await snapshot("prefs-\(lang.rawValue)-recovery")
                let views = panel.contentView!.subviews.flatMap(\.subviews)
                let steps = views.compactMap { $0 as? NSTextField }.first { $0.stringValue == L10n.recoverDetail }!
                let card = views.compactMap { $0 as? NSBox }.first!
                let scroll = card.contentView!.subviews.compactMap { $0 as? NSScrollView }.first!
                let path = scroll.documentView as! NSTextView
                let actions = views.compactMap { $0 as? NSStackView }.first!
                let buttons = actions.arrangedSubviews.compactMap { $0 as? NSButton }
                check(steps.cell!.cellSize(forBounds: steps.bounds).height <= steps.bounds.height &&
                      steps.frame.minY > card.frame.maxY && card.frame.minY > actions.frame.maxY,
                      "recovery steps, path and actions fit on separate rows")
                check(path.string == Bundle.main.bundlePath && path.isSelectable && !path.isEditable,
                      "recovery path can be copied independently")
                check(buttons.map(\.title) == [L10n.showInFinder, L10n.recoverCheckAccess, L10n.close] &&
                      actions.distribution == .fillEqually, "preserve recovery action order and widths")
                check(actions.superview!.bounds.contains(actions.frame) &&
                      buttons.allSatisfy { $0.frame.width >= $0.intrinsicContentSize.width - 1 },
                      "all three localized recovery actions fit")
                buttons.last!.performClick(nil)
                check(card.superview == nil, "Close returns to capture settings")
            }
        }
        panel.close()
    }
}

@MainActor
func testPreferenceWindows(_ image: CGImage) async {
    let prefs = UserDefaults.standard
    let keys = ["disableGlow", "lightShadow", "disableHUD", "longHUD", "disableGuides",
                "conciseHints", "disableAutoScan", "captureAids"]
    let previous = keys.map { prefs.object(forKey: $0) }
    defer { for (key, value) in zip(keys, previous) { prefs.set(value, forKey: key) } }
    for key in keys { prefs.removeObject(forKey: key) }
    prefs.set(true, forKey: "disableGuides")
    prefs.set(true, forKey: "conciseHints")
    prefs.set(true, forKey: "disableAutoScan")
    CapturePreferences(thirds: false, magnifier: false, width: 2, shade: 0.5, border: 3).save()
    let bounds = CGRect(x: 0, y: 0, width: 480, height: 280)
    let view = SelectionView(bounds, image: rgbaContext(960, 560)!.makeImage()!) { _, _ in }
    let panel = KeyPanel(bounds.offsetBy(dx: 100, dy: 160))
    defer { panel.close() }
    panel.contentView = view
    view.configure(.area, candidates: [], precise: true)
    let labels = view.subviews.compactMap { $0 as? SelectionLabel }
    check(labels.allSatisfy(\.isHidden), "hide routine capture hints")
    view.renderFailed()
    check(labels.contains { !$0.isHidden && $0.stringValue == L10n.renderError }, "keep errors visible")
    let layers = view.layer!.sublayers!
    check((layers[1] as? CAShapeLayer)?.fillColor?.alpha == 0.5 &&
          (layers[2] as? CAShapeLayer)?.lineWidth == 3, "mask and outline preferences")
    let guide = layers[3].sublayers![1] as! CAShapeLayer
    func toggle() {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: CGPoint(x: 50, y: 50), modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "g",
            charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5)!)
    }
    toggle()
    check(guide.path != nil && guide.lineWidth == 2, "G restores custom guides when initially disabled")
    toggle()
    check(guide.path == nil && prefs.bool(forKey: "disableGuides"), "G preserves disabled preference")
    view.placeSize(CGSize(width: 400, height: 220))
    check(view.lens == nil && labels.contains { !$0.isHidden }, "retain dimensions without a passive scan")

    let pin = Pin(image: image, frame: CGRect(x: 140, y: 150, width: 480, height: 140), postpone: true)
    defer { pin.close() }
    pin.makeKeyAndOrderFront(nil)
    for _ in 0..<30 where pin.lift == nil { try? await Task.sleep(for: .milliseconds(20)) }
    guard let shadow = pin.lift?.contentView?.layer else { check(false, "pin shadow attached"); return }
    prefs.set(true, forKey: "lightShadow")
    pin.refreshShadowStrength()
    check(shadow.opacity == 0.5 && pin.alphaValue == 1, "light shadow leaves pin untouched")
    prefs.set(true, forKey: "longHUD")
    pin.setZoom(1.2)
    func visibleHUD() -> Bool { pin.childWindows?.contains { $0 is PinFeedback && $0.isVisible } == true }
    try? await Task.sleep(for: .milliseconds(1050))
    check(visibleHUD(), "long zoom HUD remains after default duration")
    try? await Task.sleep(for: .milliseconds(1150))
    check(!visibleHUD(), "long zoom HUD disappears")
    prefs.set(true, forKey: "disableHUD")
    pin.setZoom(1)
    check(!visibleHUD(), "disabled zoom HUD")
    print("Capture hint filtering, G, passive scan, pin shadow and HUD durations PASS")
}
