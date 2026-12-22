import AppKit

@MainActor
final class RecordingBar: FloatingSurface {
    private final class TimerLabel: NSTextField {
        override var mouseDownCanMoveWindow: Bool { true }
    }

    // A non-key panel otherwise renders both switch tracks in gray.
    private final class FloatingSwitch: NSSwitch {
        override var state: NSControl.StateValue { didSet { tintTrack() } }

        init() {
            super.init(frame: .zero)
            controlSize = .small
            wantsLayer = true
            AppColor.accent.observe(self, #selector(tintTrack))
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func tintTrack() {
            layer?.backgroundColor = state == .on ? AppColor.accent.color.cgColor : nil
        }
    }

    // The switch is the only focusable element. Its label also accepts clicks.
    private final class SwitchLabel: NSButton {
        let toggle = FloatingSwitch()

        init(symbol: String) {
            super.init(frame: .zero)
            isBordered = false
            refusesFirstResponder = true
            setAccessibilityElement(false)
            font = DesignTokens.Font.hint
            alignment = .left
            image = FloatingSymbol.image(symbol)
            imagePosition = .imageLeading
            target = self
            action = #selector(activateSwitch)
        }

        required init?(coder: NSCoder) { fatalError() }

        func label(_ text: String) {
            attributedTitle = NSAttributedString(string: text,
                attributes: [.font: DesignTokens.Font.hint, .foregroundColor: NSColor.labelColor])
            contentTintColor = .labelColor
            toggle.setAccessibilityLabel(text)
            isEnabled = toggle.isEnabled
        }

        func place(width: CGFloat, center: CGFloat) {
            let size = toggle.fittingSize
            toggle.frame = CGRect(x: width - size.width - 14, y: center - size.height / 2,
                                  width: size.width, height: size.height)
            toggle.layer?.cornerRadius = size.height / 2
            frame = CGRect(x: 10, y: center - 15, width: toggle.frame.minX - 10, height: 30)
        }

        @objc private func activateSwitch() {
            guard toggle.isEnabled else { return }
            toggle.state = toggle.state == .on ? .off : .on
            toggle.sendAction(toggle.action, to: toggle.target)
        }
    }

    private let dot = NSView()
    private let elapsed = TimerLabel(labelWithString: "00:00")
    private let divider = NSBox()
    private let line = NSBox()
    let mic = CaptureButton("mic.slash", L10n.movieMic)
    let speaker = CaptureButton("speaker.slash", L10n.movieSound)
    let cover = CaptureButton("eye", L10n.movieCover)
    let more = CaptureButton("chevron.down", L10n.movieExpand)
    let action = CaptureButton("record.circle", L10n.movieStart, primary: true)
    private let clicksLabel = SwitchLabel(symbol: "cursorarrow.click")
    private let appWindowsLabel = SwitchLabel(symbol: "rectangle.inset.filled")
    var highlight: NSSwitch { clicksLabel.toggle }
    var appWindows: NSSwitch { appWindowsLabel.toggle }
    let pointer = NSPopUpButton()
    let quality = NSPopUpButton()
    private let footerLine = NSBox()
    private let settings = NSTextField(labelWithString: "")
    let delay = NSPopUpButton()
    let sizeLabel = NSTextField(labelWithString: "")
    let warning = NSTextField(labelWithString: L10n.movieWarning)
    let cancel = CaptureButton("xmark", L10n.cancel)
    private var expanded = false
    private var recording = false
    private var main: [CaptureButton] { [mic, speaker, cover, more, action] }
    private var options: [NSView] {
        [line, clicksLabel, highlight, pointer, quality, appWindowsLabel, appWindows, footerLine, settings]
    }
    private var setup: [NSView] { [sizeLabel, delay, cancel, warning] }

    init() {
        super.init(radius: DesignTokens.Toolbar.height / 2)
        for view in [dot, elapsed, divider] + main + options + setup { addSubview(view) }
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        elapsed.font = DesignTokens.Font.digits
        elapsed.alignment = .center
        divider.boxType = .separator
        line.boxType = .separator
        for control in [pointer, quality, delay] {
            control.controlSize = .small
            control.font = DesignTokens.Font.caption
        }
        footerLine.boxType = .separator
        appWindows.state = .off
        settings.font = DesignTokens.Font.caption
        settings.textColor = .secondaryLabelColor
        settings.alignment = .center
        sizeLabel.font = DesignTokens.Font.digits
        warning.font = DesignTokens.Font.caption
        warning.textColor = .secondaryLabelColor
        cancel.keyEquivalent = "\u{1b}"
        let mouse = UserDefaults.standard.integer(forKey: "movieMouse")
        pointer.addItems(withTitles: [L10n.moviePointer, L10n.movieHidden])
        pointer.selectItem(at: mouse == 2 ? 1 : 0)
        highlight.state = UserDefaults.standard.object(forKey: "movieHighlight") as? Bool ?? (mouse == 0) ? .on : .off
        delay.addItems(withTitles: [L10n.movieNow, L10n.movieDelay("3"), L10n.movieDelay("5")])
        quality.addItems(withTitles: [L10n.movieStandard, L10n.movieHigh])
        quality.selectItem(at: UserDefaults.standard.bool(forKey: "movieHigh") ? 1 : 0)
        for (control, title) in [(pointer, L10n.movieMouse), (delay, L10n.movieTimer), (quality, L10n.movieQuality)] {
            control.toolTip = title
            control.setAccessibilityLabel(title)
        }
        more.target = self
        more.action = #selector(toggle)
        for view in main { view.autoresizingMask = [.minXMargin, .minYMargin] }
        for view in options { view.autoresizingMask = [.minYMargin] }
        divider.autoresizingMask = [.minYMargin, .minXMargin]
        for view in [dot, elapsed] { view.autoresizingMask = [.minYMargin, .minXMargin, .maxXMargin] }
    }

    required init?(coder: NSCoder) { fatalError() }

    func prepare(recording: Bool, canScale: Bool) -> CGSize {
        self.recording = recording
        expanded = false
        for control in setup { control.isHidden = recording }
        action.isHidden = false
        action.primaryColor = recording ? .systemRed : nil
        action.keyEquivalent = recording ? "" : "\r"
        action.image = FloatingSymbol.image(recording ? "stop.fill" : "record.circle", size: recording ? 11 : 14)
        cover.isEnabled = recording
        pointer.isEnabled = !recording
        quality.isEnabled = !recording && canScale
        elapsed.stringValue = "00:00"
        dot.layer?.backgroundColor = (recording ? NSColor.systemRed : .secondaryLabelColor).cgColor
        refresh()
        return barSize
    }

    func countDown() {
        expanded = false
        for view in options + main + [delay, dot, divider, elapsed] { view.isHidden = true }
    }

    func refresh() {
        action.setLabel(recording ? L10n.movieStopMenu : L10n.movieStart)
        mic.setLabel(mic.highlightedTool ? L10n.movieMicOff : L10n.movieMic)
        speaker.setLabel(speaker.highlightedTool ? L10n.movieSoundOff : L10n.movieSound)
        cover.setLabel(cover.highlightedTool ? L10n.movieRestore : L10n.movieCover)
        more.setLabel(expanded ? L10n.movieCollapse : L10n.movieExpand)
        more.image = FloatingSymbol.image(expanded ? "chevron.up" : "chevron.down", size: 11)
        more.setAccessibilityExpanded(expanded)
        clicksLabel.label(L10n.movieHighlight)
        appWindowsLabel.label(L10n.movieAppWindows)
        elapsed.setAccessibilityHelp(L10n.movieDragControls)
        for (index, label) in [L10n.moviePointer, L10n.movieHidden].enumerated() { pointer.item(at: index)?.title = label }
        settings.stringValue = L10n.movieSummary(pointer.title, quality.title)
        settings.toolTip = L10n.movieFixedSettings
    }

    func setWindowSwitchEnabled(_ enabled: Bool) {
        appWindows.isEnabled = enabled
        appWindowsLabel.isEnabled = enabled
    }

    func updateTimer(_ seconds: Int) {
        elapsed.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    var barSize: CGSize {
        let optionsHeight: CGFloat = expanded ? 102 : 0
        // Reserve the longer localized toggle row even when collapsed, so
        // expanding never moves the timer or any of the primary controls.
        let rowWidth = ceil(appWindowsLabel.fittingSize.width + appWindows.fittingSize.width) + 32
        return CGSize(width: recording ? max(244, rowWidth) : 336,
                      height: DesignTokens.Toolbar.height + optionsHeight + (recording ? 0 : 62))
    }

    func position() {
        let t = DesignTokens.Toolbar.self
        let width = barSize.width
        let top = barSize.height
        for (index, button) in main.reversed().enumerated() {
            button.isHidden = false
            button.frame = CGRect(x: width - t.inset - t.target - CGFloat(index) * t.pitch,
                y: top - t.inset - t.target, width: t.target, height: t.target)
        }
        let x = mic.frame.minX - 3
        for view in [dot, elapsed, divider] { view.isHidden = false }
        divider.frame = CGRect(x: x, y: top - 26, width: 1, height: 16)
        dot.frame = CGRect(x: 11 + floor((x - 72) / 2), y: top - 21, width: 6, height: 6)
        elapsed.frame = CGRect(x: dot.frame.maxX + 1, y: top - 26, width: 52, height: 16)
        positionOptions(width: width, top: top)
        if !recording {
            warning.frame = CGRect(x: 12, y: 38, width: width - 24, height: 18)
            sizeLabel.frame = CGRect(x: 12, y: 11, width: 158, height: 18)
            delay.frame = CGRect(x: 172, y: 7, width: 120, height: 25)
            cancel.frame = CGRect(x: width - 37, y: 5, width: t.target, height: t.target)
        }
    }

    private func positionOptions(width: CGFloat, top: CGFloat) {
        for view in [line, clicksLabel, highlight, appWindowsLabel, appWindows] { view.isHidden = !expanded }
        for view in [pointer, quality] { view.isHidden = !expanded || recording }
        for view in [footerLine, settings] { view.isHidden = !expanded || !recording }
        guard expanded else { return }
        line.frame = CGRect(x: 12, y: top - 37, width: width - 24, height: 1)
        clicksLabel.place(width: width, center: top - 56)
        appWindowsLabel.place(width: width, center: top - 86)
        if recording {
            footerLine.frame = CGRect(x: 12, y: top - 105, width: width - 24, height: 1)
            settings.frame = CGRect(x: 12, y: top - 129, width: width - 24, height: 16)
        } else {
            let half = width / 2
            pointer.frame = CGRect(x: 10, y: top - 129, width: half - 14, height: 25)
            quality.frame = CGRect(x: half + 4, y: top - 129, width: half - 14, height: 25)
        }
    }

    func frameForSize(in window: NSWindow) -> CGRect {
        let old = window.frame
        let size = barSize
        let visible = window.screen?.visibleFrame ?? old
        return CGRect(x: max(visible.minX, min(visible.maxX, old.maxX) - size.width),
                      y: max(visible.minY, min(visible.maxY, old.maxY) - size.height),
                      width: size.width, height: size.height)
    }

    @objc private func toggle() {
        guard let window else { return }
        expanded.toggle()
        refresh()
        let frame = frameForSize(in: window)
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        positionOptions(width: frame.width, top: bounds.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? 0.2 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.action.isHidden else { return }
                self.position()
            }
        }
    }

    static let microphones: [NSImage] = (0...3).map { level in
        let base = FloatingSymbol.image("mic", size: 13)!
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            NSColor.black.setStroke()
            for i in 0..<level {
                let path = NSBezierPath()
                path.lineWidth = 1
                path.lineCapStyle = .round
                for sign: CGFloat in [-1, 1] {
                    let x = rect.midX + sign * (5 + CGFloat(i) * 1.8)
                    let y = rect.midY + 2
                    let h = 1.2 + CGFloat(i) * 0.8
                    path.move(to: CGPoint(x: x, y: y - h))
                    path.curve(to: CGPoint(x: x, y: y + h), controlPoint1: CGPoint(x: x + sign, y: y - h / 2),
                        controlPoint2: CGPoint(x: x + sign, y: y + h / 2))
                }
                path.stroke()
            }
            return true
        }
        image.isTemplate = true
        return FloatingSymbol.centered(image)
    }

    func meter(_ voice: Int, _ sound: Int) {
        let micImage = mic.highlightedTool ? Self.microphones[voice] : FloatingSymbol.image("mic.slash")
        let speakerImage = FloatingSymbol.image(speaker.highlightedTool
            ? ["speaker", "speaker.wave.1", "speaker.wave.2", "speaker.wave.3"][sound] : "speaker.slash")
        if mic.image !== micImage { mic.image = micImage }
        if speaker.image !== speakerImage { speaker.image = speakerImage }
    }
}
