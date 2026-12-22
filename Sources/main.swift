import AppKit

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "CropTack"
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let capture = Capture()
    private var recording: Recording?
    private var movies: MovieLibrary?
    private var defaultIcon: NSImage?
    private let statusDot = StatusDot()
    private let movieMenu = NSMenu()
    private let access = ScreenAccess()
    private let recovery = Recovery()
    private let prefs = UserDefaults.standard
    private let updates = Updates()
    private let installer = OCRInstaller()
    private var settings: Settings?
    private var failedKeys: [Binding]?
    private var updating = false
    private var warmup: Task<Void, Never>?
    private let extra = NSMenu()
    private let management = NSMenu()
    private let solo = SoloPins()
    private let engines = NSMenu()
    private var pins: [Pin] = []
    private var delay: Task<Void, Never>?
    private lazy var shortcuts: Shortcuts = Shortcuts { [weak self] command in
        guard let self else { return }
        start(command == .pin, started: shortcuts.eventTime)
    }
    private let shortcutMenu = NSMenu()
    private let menu = NSMenu()
    private var captureItems = [CaptureShortcut: NSMenuItem]()

    @discardableResult
    private func add(_ title: String, _ action: Selector?, icon: String? = nil, to parent: NSMenu? = nil) -> NSMenuItem {
        let item = (parent ?? menu).addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        return item
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        if let button = status.button,
           let url = Bundle.main.url(forResource: "CropTack-frame", withExtension: "svg"),
           let frame = NSImage(contentsOf: url) {
            frame.isTemplate = true
            frame.accessibilityDescription = appName
            button.image = frame
            let dot = statusDot
            dot.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 6),
                dot.heightAnchor.constraint(equalToConstant: 6),
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 5),
                dot.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: -5)
            ])
        } else {
            status.button?.image = NSImage(systemSymbolName: "pin.square", accessibilityDescription: appName)
        }
        defaultIcon = status.button?.image
        configureMovies()
        let preferred = prefs.string(forKey: "shortcutPair").flatMap(ShortcutPair.init)
        let custom = prefs.data(forKey: "customKeys").flatMap { try? JSONDecoder().decode([Binding].self, from: $0) }
        shortcuts.install(preferred: preferred, custom: custom)
        installer.changed = { [weak self] in
            self?.refreshEngines()
            if self?.installer.installing == nil { self?.scheduleWarmup() }
        }
        rebuildMenu()
        updates.ready = { [weak self] in
            guard let self else { return false }
            return installer.installing == nil && !PNG.isSaving && pins.isEmpty && !capture.active && recording == nil
                && movies?.busy != true && delay == nil && NSApp.modalWindow == nil
        }
        updates.suspend = { [weak self] in
            self?.updating = true
            self?.shortcuts.uninstall()
        }
        updates.restore = { [weak self] in
            self?.updating = false
            self?.shortcuts.install(preferred: preferred, custom: custom)
            self?.refreshShortcuts()
        }
        updates.changed = { [weak self] in self?.settings?.refreshGeneral() }
        access.confirmed = { [weak self] in
            guard let self else { return }
            if let settings, settings.isVisible {
                settings.accessConfirmed = true
                settings.show(page: 0)
            } else { PinFeedback.notify(L10n.accessOK, kind: .success) }
        }
        access.recovery = { [weak self] in self?.settingsWindow().showRecovery() }
        updates.start()
        scheduleWarmup()
        Task { [self] in
            if shortcuts.bindings.isEmpty || (custom != nil && shortcuts.bindings != custom) {
                failedKeys = custom ?? []
                PinFeedback.notify(L10n.shortcutConflict)
            }
            await access.check()
        }
    }

    private func rebuildMenu() {
        for item in menu.items { item.submenu = nil }
        [menu, shortcutMenu, extra, management, engines].forEach { $0.removeAllItems() }
        captureItems.removeAll()
        if let recording {
            recording.addControls(to: menu)
            menu.addItem(.separator())
        }
        for command in CaptureShortcut.allCases {
            let item = add(command.title, #selector(shoot(_:)), icon: command == .pin ? "pin" : "doc.on.doc")
            item.tag = Int(command.rawValue)
            captureItems[command] = item
        }
        add(L10n.windowCapture, #selector(window), icon: "macwindow")
        add(L10n.longCapture, #selector(long), icon: "arrow.up.and.down.square")
        if recording == nil && Recording.enabled {
            add(L10n.movieTitle, #selector(recordArea), icon: "record.circle")
        }
        movieMenu.removeAllItems()
        if movies?.busy == true || (Recording.enabled && movies?.hasMenu == true) {
            movies?.populate(movieMenu)
            add(L10n.movieJobs,nil,icon:"film").submenu = movieMenu
        }
        add(L10n.repeatCapture, #selector(repeatLast), icon: "arrow.clockwise", to: extra)
        add(L10n.fixedCapture, #selector(fixedSize), icon: "aspectratio", to: extra)
        add(L10n.delay, #selector(delayed), icon: "timer", to: extra)
        add(L10n.toolbar, #selector(tools), icon: "pencil.tip.crop.circle", to: extra)
        extra.autoenablesItems = false
        add(L10n.captureModes, nil, icon: "ellipsis.circle").submenu = extra

        menu.addItem(.separator())
        add(L10n.paste, #selector(pastePin), icon: "doc.on.clipboard")
        add(L10n.hidePins, #selector(togglePins), icon: "eye.slash")
        add(L10n.restoreInput, #selector(restoreInput), icon: "cursorarrow.click")
        add(L10n.recoverPin, #selector(restore), icon: "arrow.uturn.backward", to: management)
        add(L10n.closeAll, #selector(clearPins), icon: "xmark.square", to: management)
        management.autoenablesItems = false
        add(L10n.pinWindows, nil, icon: "square.stack").submenu = management

        menu.addItem(.separator())
        for pair in ShortcutPair.allCases {
            add(pair.label, #selector(changeShortcuts(_:)), to: shortcutMenu).representedObject = pair.rawValue
        }
        add(L10n.keyCustom, #selector(customize), to: shortcutMenu)
        add(L10n.shortcuts, nil, icon: "keyboard").submenu = shortcutMenu
        refreshShortcuts()
        rebuildEngines()
        add(L10n.engineMenu, nil, icon: "text.viewfinder").submenu = engines
        add(L10n.checkUpdates, #selector(showUpdate), icon: "arrow.down.circle")
        add(L10n.prefs, #selector(preferences), icon: "gearshape").keyEquivalent = ","
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        status.menu = menu
    }

    @objc private func showUpdate() {
        #if canImport(Sparkle)
        updates.check()
        #else
        settingsWindow().show(page: 4)
        #endif
    }
    @objc private func preferences() { settingsWindow().show() }

    private func settingsWindow() -> Settings {
        if settings == nil {
            let panel = Settings(updates,installer:installer)
            panel.languageChanged = { [weak self] in
                guard let self else { return }
                rebuildMenu()
                pins.forEach { $0.editing?.refreshLanguage(on: $0) }
                recording?.refreshLanguage()
                capture.refreshLanguage()
                pins.forEach { $0.lens?.refreshLanguage() }
            }
            panel.bindings = { [weak self] in self?.failedKeys ?? self?.shortcuts.bindings ?? [] }
            panel.applyBindings = { [weak self] keys in self?.applyKeys(keys) }
            panel.shortcutLabel = { [weak self] in self?.shortcutTip ?? L10n.shortcuts }
            panel.access = { [weak self] in self?.checkAccess() }
            panel.speedTestChanged = { [weak self] in self?.rebuildEngines() }
            panel.engineChanged = { [weak self] in self?.changeEngine($0) }
            panel.changed = { [weak self] key in
                guard let self else { return }
                switch key {
                case Recording.preference:
                    configureMovies()
                    rebuildMenu()
                case "remember": if !prefs.bool(forKey: "remember") { recovery.clear() }
                case "disableGlow": pins.forEach { $0.refreshAppearance() }
                case "lightShadow": pins.forEach { $0.refreshShadowStrength() }
                case "disableAutoScan": pins.forEach { $0.refreshScanPreference() }
                case "includeIcons": pins.forEach { $0.refreshFiltering() }
                case "prewarm": scheduleWarmup()
                default: break
                }
            }
            settings = panel
        }
        settings?.shortcutConflict = failedKeys == nil ? nil : shortcuts.conflictIndex ?? 0
        return settings!
    }

    private func scheduleWarmup() {
        warmup?.cancel()
        guard prefs.bool(forKey: "prewarm") else { return }
        let engine = Engine.preferred
        warmup = Task(priority: .utility) {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await Reader.shared.warm(engine)
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        movies?.populate(movieMenu)
        func item(_ action: Selector) -> NSMenuItem? {
            (menu.items + extra.items + management.items).first { $0.action == action }
        }
        let update = item(#selector(showUpdate))
        #if canImport(Sparkle)
        update?.isEnabled = updates.canCheck
        #else
        update?.isHidden = updates.available == nil
        #endif
        update?.title = updates.available.map { L10n.availableUpdate($0) } ?? L10n.checkUpdates
        let hasVisible = pins.contains(where: \.isVisible)
        let canRecover = prefs.bool(forKey: "remember") && recovery.last != nil
        item(#selector(restoreInput))?.isHidden = !pins.contains(where: \.ignoresMouseEvents)
        let hide = item(#selector(togglePins))
        hide?.isHidden = pins.isEmpty
        hide?.title = solo.active ? L10n.endSolo : hasVisible ? L10n.hidePins : L10n.showPins
        hide?.image = NSImage(systemSymbolName: hasVisible && !solo.active ? "eye.slash" : "eye", accessibilityDescription: nil)
        self.menu.items.first { $0.submenu === management }?.isHidden = pins.isEmpty && !canRecover
        item(#selector(restore))?.isHidden = !canRecover
        item(#selector(clearPins))?.isHidden = pins.isEmpty
        let canCapture = recording == nil && !capture.active
        for action in [#selector(shoot(_:)), #selector(window), #selector(long), #selector(tools), #selector(fixedSize),
                       #selector(recordArea)] {
            for entry in (menu.items + extra.items) where entry.action == action { entry.isEnabled = canCapture }
        }
        item(#selector(repeatLast))?.isEnabled = canCapture && capture.last != nil
        item(#selector(delayed))?.isEnabled = canCapture || delay != nil
        item(#selector(delayed))?.title = delay == nil ? L10n.delay : L10n.cancelDelay
    }
    private var shortcutTip: String {
        let keys = shortcuts.bindings
        return keys.count == 2 ? L10n.keyTooltip(appName, keys[0].display, keys[1].display) : L10n.shortcutTipMissing(appName)
    }

    private func refreshShortcuts() {
        let keys = shortcuts.bindings
        for (command, item) in captureItems {
            let i = Int(command.rawValue) - 1
            item.title = L10n.shortcutLabel(command.title, keys.indices.contains(i) ? keys[i].display : L10n.shortcutMissing)
        }
        for item in shortcutMenu.items {
            item.state = !keys.isEmpty && (item.representedObject as? String) == shortcuts.active?.rawValue ? .on : .off
        }
        let active = recording?.isRunning == true
        statusDot.isHidden = active
        status.button?.image = active
            ? NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: appName) : defaultIcon
        let label = recording.map { L10n.movieSummary(appName, $0.menuTitle) }
        status.button?.toolTip = label ?? shortcutTip
        status.button?.setAccessibilityLabel(label ?? appName)
    }

    @objc private func changeShortcuts(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let pair = ShortcutPair(rawValue: name) else { return }
        guard shortcuts.activate(pair) else {
            failedKeys = pair.bindings
            customize()
            return
        }
        failedKeys = nil
        settings?.shortcutConflict = nil
        prefs.set(name, forKey: "shortcutPair")
        prefs.removeObject(forKey: "customKeys")
        refreshShortcuts()
    }
    @objc private func customize() { settingsWindow().showKeys() }
    private func applyKeys(_ keys: [Binding]) -> Int? {
        guard shortcuts.activate(keys) else {
            failedKeys = keys
            settings?.shortcutConflict = shortcuts.conflictIndex ?? 0
            return shortcuts.conflictIndex ?? 0
        }
        failedKeys = nil
        settings?.shortcutConflict = nil
        prefs.set(try? JSONEncoder().encode(keys), forKey: "customKeys")
        refreshShortcuts()
        return nil
    }
    private func rebuildEngines() {
        engines.removeAllItems()
        engines.autoenablesItems = false
        let preferred = Engine.preferred
        let recommended = OCRSpeedTest.previous()?.recommended
        for engine in Engine.allCases {
            let item = add(engine.choiceTitle,#selector(setEngine(_:)),to:engines)
            item.representedObject = engine.rawValue
            if engine == recommended { item.subtitle = L10n.ocrRecommended }
            item.state = preferred == engine ? .on : .off
            item.isEnabled = installer.installing == nil
        }
        if let engine = installer.installing {
            engines.addItem(.separator())
            add(L10n.ocrInstalling(engine.name),nil,to:engines).isEnabled = false
        } else if preferred.pack != nil {
            engines.addItem(.separator())
            add(L10n.ocrUpdate,#selector(updateEngine),to:engines)
        }
    }

    private func refreshEngines() {
        rebuildEngines()
        settings?.refreshText()
    }

    @objc private func updateEngine() {
        settingsWindow().show(page: 3)
        installer.install(.preferred)
    }

    @objc private func setEngine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let engine = Engine(rawValue: raw) else { return }
        changeEngine(engine)
    }

    private func changeEngine(_ engine: Engine) {
        guard installer.installing == nil else { return }
        if engine.needsInstall {
            settingsWindow().show(page: 3)
            installer.install(engine)
        } else if Engine.preferred != engine {
            installer.clearReport()
            Engine.preferred = engine
            refreshEngines()
            Task { await Reader.shared.unload() }
            scheduleWarmup()
        }
    }
    @objc private func pastePin() {
        guard !updating else { return }
        guard let image = NSImage(pasteboard: .general),
              let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        else { PinFeedback.notify(L10n.noImage, kind: .info); return }
        let size = CGSize(width: CGFloat(bitmap.width)/screen.backingScaleFactor, height: CGFloat(bitmap.height)/screen.backingScaleFactor)
        pin(bitmap, CGRect(x: screen.visibleFrame.midX-size.width/2, y: screen.visibleFrame.midY-size.height/2, width: size.width, height: size.height))
    }
    @objc private func togglePins() {
        if solo.active { solo.restore(); return }
        let hide = pins.contains(where: \.isVisible)
        for p in pins {
            if hide { p.orderOut(nil) }
            else { p.orderFrontRegardless() }
        }
    }
    @objc private func restoreInput() { solo.restore(); pins.forEach { $0.ignoresMouseEvents = false; $0.orderFrontRegardless() } }
    @objc private func restore() {
        guard let (crop, frame) = recovery.last else { return }
        recovery.clear()
        pin(crop.image, frame, document:crop.document)
    }
    @objc private func checkAccess() { Task { await access.check(reportSuccess: true) } }
    @objc private func shoot(_ sender: NSMenuItem) { start(sender.tag == 1) }
    @objc private func fixedSize() { start(true, fixed: true) }
    @objc private func tools() { start(true, toolbar: true) }
    @objc private func window() { start(true, mode: .window) }
    @objc private func long() { start(true, mode: .scroll) }
    @objc private func repeatLast() { start(true, repeatLast: true) }
    @objc private func delayed() {
        if let delay { delay.cancel(); self.delay = nil; return }
        delay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.delay = nil
            self?.start(true)
        }
    }
    @objc private func clearPins() { pins.forEach { $0.close() } }
    private func configureMovies() {
        movies?.editors.forEach { $0.refresh() }
        guard Recording.enabled else {
            capture.onRecord = nil
            recording?.stop()
            return
        }
        if movies == nil {
            let library = MovieLibrary { [weak self] in self?.recording != nil || self?.capture.active == true }
            library.changed = { [weak self] in self?.rebuildMenu() }
            library.retake = { [weak self] area in self?.prepareMovie(area) }
            movies = library
            for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                          NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(stopMovie), name:event, object:nil)
            }
        }
        capture.onRecord = { [weak self] in self?.prepareMovie($0) }
    }

    @objc private func stopMovie() { recording?.stop() }
    @objc private func recordArea() { start(true, recordingMode:true) }
    private func prepareMovie(_ frame: CGRect) {
        guard Recording.enabled, !updating, recording == nil, !capture.active else { return }
        guard let area = RecordingArea(frame) else { PinFeedback.notify(L10n.movieTooSmall); return }
        let session = Recording(area, shortcuts: shortcuts, access: access)
        recording = session
        session.changed = { [weak self] in self?.rebuildMenu() }
        session.back = { [weak self] in self?.start(true,recordingMode:true,restoreArea:frame) }
        session.finished = { [weak self] file,duration in
            guard let self else { return }
            recording = nil
            if let file, let duration { movies?.preview(file,duration:duration,area:frame) }
            rebuildMenu()
        }
        session.show()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { recording?.stop(); capture.displayChanged() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let recording { recording.stop(); return .terminateCancel }
        guard movies?.canQuit() != false else { return .terminateCancel }
        shortcuts.uninstall()
        delay?.cancel()
        warmup?.cancel()
        capture.cancel()
        clearPins()
        recovery.clear()
        Task {
            await Reader.shared.unload()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func pin(_ image: CGImage, _ frame: CGRect, document: Markup? = nil, live: LiveRegion? = nil) {
        let window = Pin(image: image, frame: frame, document: document, live: live)
        solo.restore()
        window.onSolo = { [weak self] pin in
            guard let self else { return }
            solo.toggle(pin, among:pins)
        }
        window.onClose = { [weak self] closed in
            guard let self else { return }
            solo.closing(closed)
            if prefs.bool(forKey: "remember") { recovery.keep(closed.bitmap, closed.originalFrame, mask:closed.outputMask) }
            pins.removeAll { $0 === closed }
        }
        pins.append(window)
        window.makeKeyAndOrderFront(nil)
    }
    private func start(_ pin: Bool, mode: CaptureMode = .area, repeatLast: Bool = false, toolbar: Bool = false, fixed: Bool = false, started: CFTimeInterval = CACurrentMediaTime(), recordingMode: Bool = false, restoreArea: CGRect? = nil) {
        Task { [self] in
            guard !updating, !capture.active, recording == nil, !recordingMode || Recording.enabled,
                  await access.check(forRecording: recordingMode), !updating, !capture.active, recording == nil,
                  !recordingMode || Recording.enabled else { return }
            await capture.begin(pin: pin, access: access, mode: mode, repeatLast: repeatLast, toolbar: toolbar, fixed: fixed, started: started, recording:recordingMode,restoreArea:restoreArea) { [weak self] image, frame, document, live in
                self?.pin(image, frame, document: document, live: live)
            }
        }
    }
}

let application = NSApplication.shared
let delegate = App()
application.delegate = delegate
application.run()
