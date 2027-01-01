import AppKit
import ServiceManagement

private final class AppIconView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        AppColor.dot.observe(self, #selector(refresh))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func refresh() { needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        AppIcon.draw(in: g, size: bounds.width, small: false, dot: AppColor.dot.color)
    }
}

private final class SettingsSymbol: NSImageView {
    private let tint: AppColor

    init(frame: NSRect, tint: AppColor) {
        self.tint = tint
        super.init(frame: frame)
        tint.observe(self, #selector(refresh))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func refresh() { contentTintColor = tint.color }
}

final class Settings: NSWindow {
    private let updates: Updates
    private let installer: OCRInstaller
    var changed: (String) -> Void = { _ in }
    var languageChanged: () -> Void = {}
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let version = NSTextField(labelWithString: "")
    var shortcutLabel: () -> String = { "" }
    var bindings: () -> [Binding] = { [] }
    var applyBindings: ([Binding]) -> Int? = { _ in 0 }
    var shortcutConflict: Int?
    var accessConfirmed = false
    private var loginFailure: String?
    var access: () -> Void = {}
    var engineChanged: (Engine) -> Void = { _ in }
    private enum Page: Int, CaseIterable {
        case capture, selection, pins, text, general, appearance
        var title: String {
            switch self {
            case .capture: L10n.capturePage
            case .selection: L10n.selectionPage
            case .pins: L10n.pinPage
            case .text: L10n.textPage
            case .general: L10n.generalPage
            case .appearance: L10n.appearancePage
            }
        }
    }
    private let pages = NSSegmentedControl(labels: Page.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private let body = NSView()
    private var y: CGFloat = 0
    private var speedPage: OCRSpeedView?
    var speedTestChanged: () -> Void = {}
    private let prefs = UserDefaults.standard
    init(_ updates: Updates, installer: OCRInstaller = OCRInstaller()) {
        self.installer = installer
        self.updates = updates
        super.init(contentRect: CGRect(x:0, y:0, width: 612, height: 494),
                   styleMask: [.titled,.closable,.miniaturizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        center()
        let root = contentView!
        let icon = AppIconView(frame: CGRect(x: 22, y: 414, width: 62, height: 62))
        root.addSubview(icon)
        let name = NSTextField(labelWithString: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "CropTack")
        name.font = DesignTokens.Font.appName
        name.frame = CGRect(x: 96, y: 442, width: 250, height: 28)
        root.addSubview(name)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.frame = CGRect(x: 96, y: 421, width: 280, height: 20)
        root.addSubview(subtitleLabel)
        version.alignment = .right
        version.textColor = .secondaryLabelColor
        version.frame = CGRect(x: 350, y: 442, width: 234, height: 20)
        root.addSubview(version)
        pages.target = self
        pages.action = #selector(reload)
        pages.selectedSegment = 0
        pages.segmentDistribution = .fillProportionally
        pages.frame = CGRect(x: 26, y: 364, width: 560, height: 32)
        root.addSubview(pages)
        body.frame = CGRect(x: 24, y: 20, width: 564, height: 328)
        root.addSubview(body)
        AppColor.accent.observe(self, #selector(refreshAccent))
        refreshAccent()
        refreshHeader()
    }
    @objc private func refreshAccent() {
        pages.selectedSegmentBezelColor = AppColor.accent.color
    }
    func show(page: Int? = nil) {
        if let page { pages.selectedSegment = page }
        reload()
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }
    private func settingsGroup(_ frame: CGRect) -> NSView {
        let card = NSBox(frame: frame)
        card.boxType = .custom
        card.titlePosition = .noTitle
        card.contentViewMargins = .zero
        card.fillColor = .controlBackgroundColor
        card.borderColor = .separatorColor
        card.borderWidth = 0.5
        card.cornerRadius = DesignTokens.Surface.settingsRadius
        body.addSubview(card)
        return card.contentView!
    }
    @discardableResult
    private func row(_ icon: String, _ text: String, _ detail: String, _ control: NSControl,
                     tint: AppColor = .accent, accessory: NSButton? = nil) -> NSTextField? {
        let height: CGFloat = detail.isEmpty ? 50 : 76
        y -= height
        let group = settingsGroup(CGRect(x: 0, y: y, width: body.bounds.width, height: height))
        let symbol = SettingsSymbol(frame: CGRect(x: 15, y: height/2-11, width: 22, height: 22), tint: tint)
        symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        group.addSubview(symbol)
        control.sizeToFit()
        let width = min(245,control.frame.width)
        control.frame = CGRect(x:body.bounds.width-18-width, y:(height-control.frame.height)/2,
                               width:width, height:control.frame.height)
        control.setAccessibilityLabel(text)
        group.addSubview(control)
        let title = NSTextField(labelWithString: text)
        title.font = DesignTokens.Font.setting
        let titleInset: CGFloat = 48
        let titleSpacing: CGFloat = 12
        if let accessory {
            accessory.sizeToFit()
            let right = control.frame.minX - 14
            if accessory is NSPopUpButton {
                let room = right - titleInset - titleSpacing - ceil(title.intrinsicContentSize.width)
                accessory.frame.size.width = min(max(0, room), accessory.frame.width)
            }
            accessory.setFrameOrigin(CGPoint(x: right - accessory.frame.width,
                                             y: (height - accessory.frame.height)/2))
            group.addSubview(accessory)
        }
        let available = (accessory ?? control).frame.minX - titleInset - titleSpacing
        title.frame = CGRect(x:titleInset, y: detail.isEmpty ? 15 : 45, width:available, height:19)
        group.addSubview(title)
        y -= 8
        if !detail.isEmpty {
            let info = NSTextField(wrappingLabelWithString:detail)
            info.font = DesignTokens.Font.caption
            info.textColor = .secondaryLabelColor
            info.toolTip = detail
            info.frame = CGRect(x:titleInset,y:8,width:available,height:35)
            group.addSubview(info)
            return info
        }
        return nil
    }
    private func check(_ icon: String, _ text: String, _ key: String, _ detail: String = "", on: Bool? = nil, enabled: Bool = true, accessory: NSButton? = nil) {
        let button = NSSwitch()
        button.isEnabled = enabled
        button.identifier = NSUserInterfaceItemIdentifier(key)
        button.target = self
        button.action = #selector(toggle(_:))
        let stored = prefs.bool(forKey:key)
        button.state = (on ?? (inverted(key) ? !stored : stored)) ? .on : .off
        row(icon, text, detail, button, accessory: accessory)
    }
    private func inverted(_ key: String) -> Bool { key.hasPrefix("disable") || key == "includeIcons" }

    @discardableResult
    private func buttons(_ choices: [(String, Selector)]) -> NSStackView {
        let buttons = choices.map { NSButton(title: $0.0, target: self, action: $0.1) }
        let group = NSStackView(views: buttons)
        group.distribution = .fillEqually
        group.spacing = 10
        group.frame = CGRect(x:0,y:y-34,width:body.bounds.width,height:32)
        body.addSubview(group)
        y -= 42
        return group
    }
    private func hint(_ text: String, height: CGFloat = 40) {
        let info = NSTextField(wrappingLabelWithString: text)
        info.font = DesignTokens.Font.caption
        info.textColor = .secondaryLabelColor
        info.frame = CGRect(x:8,y:y-height+2,width:body.bounds.width-16,height:height-2)
        body.addSubview(info)
        y -= height
    }
    private func menu(_ titles: [String], index: Int, action: Selector) -> NSPopUpButton {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: titles)
        menu.selectItem(at: index)
        menu.target = self
        menu.action = action
        return menu
    }

    @objc func showGuideSettings() {
        body.subviews.forEach { $0.removeFromSuperview() }
        let editor = CapturePreferencesEditor(frame: body.bounds)
        editor.close = { [weak self] in self?.reload() }
        body.addSubview(editor)
    }

    private func captureOptions() {
        let group = NSStackView()
        group.distribution = .equalSpacing
        group.frame = CGRect(x: 10, y: y-29, width: body.bounds.width-20, height: 28)
        for (title, key, hint) in [(L10n.conciseHints, "conciseHints", L10n.conciseDetail),
                                   (L10n.scanAutomatically, "disableAutoScan", L10n.autoScanDetail)] {
            let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggle(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(key)
            button.toolTip = hint
            button.setAccessibilityHelp(hint)
            button.state = prefs.bool(forKey: key) != inverted(key) ? .on : .off
            group.addArrangedSubview(button)
        }
        body.addSubview(group)
        y -= 34
    }

    override func close() {
        speedPage?.cancel()
        speedPage = nil
        super.close()
    }

    @objc func reload() {
        speedPage?.cancel()
        speedPage = nil
        body.subviews.forEach { $0.removeFromSuperview() }
        y = body.bounds.height
        switch Page(rawValue: pages.selectedSegment) ?? .capture {
        case .capture:
            check("pencil.tip.crop.circle", L10n.alwaysTools, "disableCaptureTools", L10n.toolsDetail)
            let details = NSButton(title: L10n.guideDetails, target: self, action: #selector(showGuideSettings))
            details.toolTip = L10n.guideHint
            check("scope", L10n.guides, "disableGuides", accessory: details)
            check("rectangle.on.rectangle.slash", L10n.excludePins, "excludePins")
            captureOptions()
            hint(shortcutConflict != nil ? L10n.shortcutConflict : accessConfirmed ? L10n.accessOK : shortcutLabel())
            buttons([(L10n.shortcutSettings,#selector(keys)), (L10n.checkAccess,#selector(permission))])
        case .selection:
            let smart = !prefs.bool(forKey: "disableSmart")
            check("viewfinder", L10n.smart, "disableSmart", L10n.levelsHint)
            check("lasso", L10n.shapeMask, "roundCrop", L10n.shapeHint, enabled: smart)
            check("accessibility", L10n.detectControls, "detectControls", L10n.controlHint, enabled: smart)
            if smart && prefs.bool(forKey: "detectControls") && !AXIsProcessTrusted() {
                buttons([(L10n.openAccess, #selector(openAccess))])
            }
        case .pins:
            let shadow = prefs.bool(forKey: "disableGlow") ? 0 : prefs.bool(forKey: "lightShadow") ? 1 : 2
            let shadows = menu([L10n.choiceOff, L10n.shadowLight, L10n.shadowStandard],
                               index: shadow, action: #selector(changeShadow))
            shadows.toolTip = L10n.pinGlowHint
            shadows.setAccessibilityHelp(L10n.pinGlowHint)
            row("square.on.square", L10n.pinGlow, "", shadows)
            let hud = prefs.bool(forKey: "disableHUD") ? 0 : prefs.bool(forKey: "longHUD") ? 2 : 1
            let times = [DesignTokens.Feedback.hudSeconds, DesignTokens.Feedback.longHUDSeconds]
            let durations = menu([L10n.choiceOff] + times.map { L10n.hudDuration($0.formatted()) },
                                 index: hud, action: #selector(changeHUD))
            durations.toolTip = L10n.wheelHint
            durations.setAccessibilityHelp(L10n.wheelHint)
            row("plus.magnifyingglass", L10n.hud, "", durations)
            let modifiers = TextAreaModifier.allCases
            let modifier = menu(modifiers.map(\.title), index: modifiers.firstIndex(of: .current)!,
                                action: #selector(changeAreaModifier))
            modifier.toolTip = L10n.areaModifierHelp
            modifier.setAccessibilityHelp(L10n.areaModifierHelp)
            row("rectangle.dashed", L10n.areaModifier, "", modifier)
            check("play.rectangle", L10n.liveHUD, "disableLiveHUD")
            check("clock.arrow.circlepath", L10n.remember, "remember")
            hint(L10n.moveHint, height: 19)
            hint(L10n.dragHint, height: 19)
        case .text:
            let previous = OCRSpeedTest.previous()
            let engines = NSPopUpButton()
            for engine in Engine.allCases {
                engines.addItem(withTitle: engine.choiceTitle)
                engines.lastItem?.representedObject = engine.rawValue
                if engine == previous?.recommended { engines.lastItem?.subtitle = L10n.ocrRecommended }
            }
            engines.selectItem(withTitle: Engine.preferred.name)
            engines.isEnabled = installer.installing == nil
            engines.target = self
            engines.action = #selector(selectEngine(_:))
            let status = row("text.viewfinder", L10n.engineMenu, installer.detail, engines)
            installer.progressChanged = { [weak status] text in
                status?.stringValue = text
                status?.toolTip = text
            }
            check("text.badge.minus", L10n.ignoreIcons, "includeIcons", L10n.iconHint)
            check("bolt", L10n.ocrPreload, "prewarm", L10n.preloadHint)
            let speed = (previous == nil ? L10n.ocrRunTest : L10n.ocrViewTest, #selector(showSpeedTest))
            if installer.retry != nil {
                var actions = [(L10n.retry,#selector(retryEngine))]
                if OCRDownload.configured == nil { actions.append((L10n.folder,#selector(folder))) }
                actions.append(speed)
                buttons(actions)
            } else if installer.installing != nil {
                hint(L10n.tableHint)
            } else {
                var actions = [speed]
                if Engine.preferred.pack != nil { actions.append((L10n.ocrUpdate, #selector(updateEngine))) }
                buttons(actions)
                hint(L10n.tableHint, height: 32)
            }
        case .appearance:
            row("paintpalette", L10n.themeColor, L10n.themeColorHint, AppearancePicker(.accent, label: L10n.themeColor))
            row("circle.fill", L10n.iconDotColor, L10n.iconDotHint, AppearancePicker(.dot, label: L10n.iconDotColor), tint: .dot)
            let style = AlignmentPreferences(prefs)
            let widths = AlignmentPreferences.widths, distances = AlignmentPreferences.distances
            row("align.horizontal.center", L10n.alignWidth, "",
                menu(widths.map { L10n.guidePoints(Double($0).formatted()) }, index: widths.firstIndex(of: style.width)!,
                     action: #selector(changeAlignmentWidth)))
            row("move.3d", L10n.snapDistance, L10n.snapDetail,
                menu(distances.map { $0 == 0 ? L10n.choiceOff : L10n.guidePoints(Double($0).formatted()) },
                     index: distances.firstIndex(of: style.distance)!, action: #selector(changeSnap)))
        case .general:
            let language = NSPopUpButton()
            for option in AppLanguage.allCases {
                language.addItem(withTitle: option.title)
                language.lastItem?.representedObject = option.rawValue
            }
            language.selectItem(withTitle: AppLanguage.current.title)
            language.target = self
            language.action = #selector(selectLanguage(_:))
            row("globe", L10n.interfaceLanguage, "", language)
            let status = SMAppService.mainApp.status
            let approval = status == .requiresApproval ? NSButton(title: L10n.loginSettings, target: self, action: #selector(loginSettings)) : nil
            check("power", L10n.launchLogin, "login", loginFailure ?? (status == .requiresApproval ? L10n.loginApproval : L10n.loginHint),
                  on: status == .enabled || status == .requiresApproval, accessory: approval)
            check("record.circle", L10n.movieExperiment, Recording.preference, accessory: movieFolderMenu())
            #if canImport(Sparkle)
            check("arrow.triangle.2.circlepath", L10n.autoCheck, "checkUpdates", updates.available.map { L10n.availableUpdate($0) } ?? L10n.updateWeb, on:updates.automatic)
            buttons([(L10n.checkUpdates,#selector(checkVersion))])
            #else
            check("arrow.triangle.2.circlepath", L10n.autoCheck, "checkUpdates", updates.detail, on:updates.automatic)
            let action = updates.available == nil ? L10n.checkUpdates : L10n.installUpdate
            buttons([(action,#selector(checkVersion)),(L10n.folder,#selector(folder))])
            #endif
        }
    }
    private func movieFolderMenu() -> NSPopUpButton {
        let folder = MovieSaveFolder(prefs)
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        let title = L10n.movieSaveLocation(folder.name)
        popup.addItem(withTitle: title)
        popup.lineBreakMode = .byTruncatingMiddle
        popup.toolTip = folder.preferred.path
        popup.setAccessibilityLabel(title)
        popup.setAccessibilityHelp(folder.preferred.path)
        popup.addItem(withTitle: L10n.movieDownloads)
        popup.lastItem?.target = self
        popup.lastItem?.action = #selector(useDownloads)
        popup.lastItem?.state = folder.preferred == MovieSaveFolder.downloads ? .on : .off
        popup.addItem(withTitle: L10n.movieChooseFolder)
        popup.lastItem?.target = self
        popup.lastItem?.action = #selector(chooseMovieFolder)
        popup.menu?.addItem(.separator())
        popup.addItem(withTitle: L10n.movieChoosePrefix)
        popup.lastItem?.target = self
        popup.lastItem?.action = #selector(chooseMoviePrefix)
        return popup
    }
    @objc private func chooseMoviePrefix() {
        editMoviePrefix(MovieName.prefix(prefs))
    }
    private func editMoviePrefix(_ value: String) {
        let alert = NSAlert()
        alert.messageText = L10n.moviePrefix
        alert.informativeText = MovieName.valid(value)
            ? L10n.movieNameExample(MovieName.filename(at: Date(), defaults: prefs)) : L10n.moviePrefixInvalid
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = value
        field.placeholderString = MovieName.standard
        field.setAccessibilityLabel(L10n.moviePrefix)
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.done)
        alert.addButton(withTitle: L10n.cancel)
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            if !MovieName.setPrefix(field.stringValue, in: prefs) {
                editMoviePrefix(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
    @objc private func useDownloads() {
        MovieSaveFolder.choose(MovieSaveFolder.downloads, in: prefs)
        refreshGeneral()
    }
    @objc private func chooseMovieFolder() {
        let picker = NSOpenPanel()
        picker.title = L10n.movieChooseFolder
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = MovieSaveFolder(prefs).initialDirectory
        picker.beginSheetModal(for: self) { [weak self] response in
            guard let self, response == .OK, let url = picker.url else { return }
            MovieSaveFolder.choose(url, in: prefs)
            refreshGeneral()
        }
    }
    @objc private func selectLanguage(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String,
              let language = AppLanguage(rawValue: id), language != AppLanguage.current else { return }
        AppLanguage.current = language
        languageChanged()
        refreshHeader()
        reload()
    }
    private func refreshHeader() {
        title = L10n.optionsTitle
        subtitleLabel.stringValue = L10n.settingsSubtitle
        let info = Bundle.main.infoDictionary
        let displayVersion = info?["CropTackDevelopmentVersion"] as? String ?? info?["CFBundleShortVersionString"] as? String ?? ""
        version.stringValue = L10n.versionLabel(displayVersion)
        version.toolTip = version.stringValue
        for page in Page.allCases {
            pages.setLabel(page.title, forSegment: page.rawValue)
        }
    }
    @objc private func openAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    func showKeys(_ proposed: [Binding]? = nil) {
        show(page: Page.capture.rawValue)
        body.subviews.forEach { $0.removeFromSuperview() }
        let editor = ShortcutEditor(current: proposed ?? bindings(), conflict: shortcutConflict, apply: applyBindings)
        editor.close = { [weak self] in self?.reload() }
        body.addSubview(editor)
    }
    func showRecovery() {
        show(page: Page.capture.rawValue)
        body.subviews.forEach { $0.removeFromSuperview() }
        let width = body.bounds.width
        let title = NSTextField(labelWithString: L10n.recover)
        title.font = DesignTokens.Font.heading
        title.frame = CGRect(x: 8, y: body.bounds.height - 24, width: width - 16, height: 20)
        body.addSubview(title)

        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = 16
        paragraph.paragraphSpacing = 12
        paragraph.lineSpacing = 2
        let info = NSTextField(wrappingLabelWithString: "")
        info.attributedStringValue = NSAttributedString(string: L10n.recoverDetail, attributes: [
            .font: DesignTokens.Font.body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
        ])
        let stepsBottom: CGFloat = 160
        info.frame = CGRect(x: 8, y: stepsBottom, width: width - 16, height: title.frame.minY - 12 - stepsBottom)
        info.isSelectable = true
        body.addSubview(info)

        let group = settingsGroup(CGRect(x: 0, y: 66, width: width, height: 82))
        let caption = NSTextField(labelWithString: L10n.recoverApp)
        caption.font = DesignTokens.Font.caption
        caption.textColor = .secondaryLabelColor
        caption.frame = CGRect(x: 12, y: 54, width: width - 24, height: 18)
        group.addSubview(caption)
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = CGRect(x: 12, y: 8, width: width - 24, height: 44)
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        let path = scroll.documentView as! NSTextView
        path.isEditable = false
        path.isSelectable = true
        path.drawsBackground = false
        path.textContainer?.lineFragmentPadding = 0
        path.font = DesignTokens.Font.body
        path.textColor = .labelColor
        path.string = Bundle.main.bundlePath
        path.setAccessibilityLabel(L10n.recoverApp)
        group.addSubview(scroll)
        y = 56
        let actions = buttons([(L10n.showInFinder, #selector(revealApp)),
                               (L10n.recoverCheckAccess, #selector(permission)),
                               (L10n.close, #selector(reload))])
        actions.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    @objc private func revealApp() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
    @objc private func keys() { showKeys() }
    func refreshGeneral() { if pages.selectedSegment == Page.general.rawValue { reload() } }
    func refreshText() { if pages.selectedSegment == Page.text.rawValue { reload() } }
    @objc private func permission() { access() }
    @objc private func checkVersion() { updates.check(install: updates.available != nil) }
    @objc private func folder() { updates.reveal() }
    @objc private func loginSettings() { SMAppService.openSystemSettingsLoginItems() }
    @objc func showSpeedTest() {
        guard installer.installing == nil, speedPage == nil else { return }
        body.subviews.forEach { $0.removeFromSuperview() }
        let page = OCRSpeedView(frame: body.bounds)
        page.back = { [weak self] in self?.reload() }
        page.changed = speedTestChanged
        speedPage = page
        body.addSubview(page)
        page.open()
    }

    @objc private func retryEngine() {
        if let engine = installer.retry { installer.install(engine) }
    }
    @objc private func updateEngine() { installer.install(.preferred) }
    @objc private func selectEngine(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let engine = Engine(rawValue: raw) else { return }
        engineChanged(engine)
    }
    @objc private func changeAlignmentWidth(_ sender: NSPopUpButton) {
        prefs.set(AlignmentPreferences.widths[sender.indexOfSelectedItem], forKey: "alignmentWidth")
    }
    @objc private func changeSnap(_ sender: NSPopUpButton) {
        prefs.set(AlignmentPreferences.distances[sender.indexOfSelectedItem], forKey: "alignmentDistance")
    }
    @objc private func changeShadow(_ sender: NSPopUpButton) {
        let disabled = sender.indexOfSelectedItem == 0
        let toggled = disabled != prefs.bool(forKey: "disableGlow")
        if !disabled { prefs.set(sender.indexOfSelectedItem == 1, forKey: "lightShadow") }
        prefs.set(disabled, forKey: "disableGlow")
        changed(toggled ? "disableGlow" : "lightShadow")
    }
    @objc private func changeHUD(_ sender: NSPopUpButton) {
        prefs.set(sender.indexOfSelectedItem == 0, forKey: "disableHUD")
        prefs.set(sender.indexOfSelectedItem == 2, forKey: "longHUD")
    }
    @objc private func changeAreaModifier(_ sender: NSPopUpButton) {
        TextAreaModifier.current = TextAreaModifier.allCases[sender.indexOfSelectedItem]
    }
    @objc private func toggle(_ sender: NSControl) {
        guard let key = sender.identifier?.rawValue else { return }
        let enabled = ((sender as? NSSwitch)?.state ?? (sender as? NSButton)?.state) == .on
        switch key {
        case "login":
            sender.isEnabled = false
            loginFailure = nil
            Task {
                do {
                    if enabled { try SMAppService.mainApp.register() }
                    else { try await SMAppService.mainApp.unregister() }
                } catch { loginFailure = L10n.loginFailure(error.localizedDescription) }
                refreshGeneral()
            }
        case "checkUpdates": updates.automatic = enabled
        case "detectControls":
            prefs.set(enabled, forKey: key)
            if enabled && !AXIsProcessTrusted() {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            reload()
        default:
            prefs.set(inverted(key) ? !enabled : enabled, forKey: key)
            changed(key)
            if key == "disableSmart" { reload() }
        }
    }
}
