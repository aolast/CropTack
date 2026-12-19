import AppKit

// A subpage in Text Recognition. Leaving it cancels the test and keeps the last completed result.
final class OCRSpeedView: NSView {
    var back: () -> Void = {}
    var changed: () -> Void = {}
    private var task: Task<Void, Never>?
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton()
    private let exitButton = NSButton()
    private var times = [Engine: NSTextField]()
    private let progress = NSProgressIndicator()

    override init(frame: NSRect) {
        super.init(frame: frame)
        heading.font = DesignTokens.Font.setting
        heading.frame = CGRect(x: 8, y: 299, width: 548, height: 21)
        addSubview(heading)
        detail.font = DesignTokens.Font.caption
        detail.textColor = .secondaryLabelColor
        detail.frame = CGRect(x: 8, y: 250, width: 548, height: 44)
        addSubview(detail)
        progress.frame = CGRect(x: 8, y: 240, width: 548, height: 12)
        progress.isDisplayedWhenStopped = false
        progress.style = .bar
        addSubview(progress)

        for (index, engine) in Engine.allCases.enumerated() {
            let card = NSBox(frame: CGRect(x: 0, y: 175 - 60 * index, width: 564, height: 52))
            card.boxType = .custom
            card.titlePosition = .noTitle
            card.contentViewMargins = .zero
            card.fillColor = .controlBackgroundColor
            card.borderColor = .separatorColor
            card.borderWidth = 0.5
            card.cornerRadius = DesignTokens.Surface.settingsRadius
            addSubview(card)
            let name = NSTextField(labelWithString: engine.name)
            name.font = DesignTokens.Font.setting
            name.frame = CGRect(x: 15, y: 15, width: 249, height: 20)
            card.contentView?.addSubview(name)
            let value = NSTextField(labelWithString: "")
            value.alignment = .right
            value.font = DesignTokens.Font.caption
            value.frame = CGRect(x: 267, y: 15, width: 280, height: 20)
            card.contentView?.addSubview(value)
            times[engine] = value
        }
        for button in [retry, exitButton] {
            button.bezelStyle = .rounded
            button.setButtonType(.momentaryPushIn)
            button.target = self
            addSubview(button)
        }
        retry.title = L10n.ocrRetest
        retry.action = #selector(run)
        retry.frame = CGRect(x: 0, y: 4, width: 277, height: 32)
        exitButton.action = #selector(leave)
        exitButton.keyEquivalent = "\u{1b}"
        exitButton.frame = CGRect(x: 287, y: 4, width: 277, height: 32)
    }
    required init?(coder: NSCoder) { fatalError() }

    func open() {
        if let result = OCRSpeedTest.previous() { display(result) }
        else { run() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        progress.stopAnimation(nil)
    }

    @objc private func leave() { cancel(); back() }

    @objc private func run() {
        guard task == nil else { return }
        let configuration = OCRSpeedTest.Configuration()
        retry.isHidden = true
        exitButton.title = L10n.cancel
        detail.stringValue = L10n.ocrTestDetail
        progress.startAnimation(nil)
        for (engine, label) in times {
            label.stringValue = configuration.includes(engine) ? L10n.ocrWaiting : L10n.ocrNotInstalled
        }
        task = Task { [weak self] in
            let result = try? await OCRSpeedTest.run(configuration: configuration) { engine, finished in
                guard let self else { return }
                self.heading.stringValue = L10n.ocrTesting(engine.name)
                for previous in Engine.allCases.prefix(while: { $0 != engine }) where configuration.includes(previous) {
                    self.times[previous]?.stringValue = finished[previous.rawValue]?.description ?? L10n.ocrTestInvalid
                }
                self.times[engine]?.stringValue = L10n.ocrRunning
            }
            guard let self, !Task.isCancelled else { return }
            task = nil
            guard let result, result.configuration == OCRSpeedTest.Configuration() else {
                progress.stopAnimation(nil)
                heading.stringValue = L10n.ocrTestFailed
                for label in times.values { label.stringValue = "" }
                retry.isHidden = false
                exitButton.title = L10n.ocrBack
                return
            }
            result.save()
            display(result)
            changed()
        }
    }

    func display(_ result: OCRSpeedTest) {
        progress.stopAnimation(nil)
        retry.isHidden = false
        exitButton.title = L10n.ocrBack
        heading.stringValue = result.recommended.map { L10n.ocrWinner($0.name) } ?? L10n.ocrNoWinner
        detail.stringValue = result.recommended == nil ? L10n.ocrNeedMore : L10n.ocrTestRule
        for (engine, label) in times {
            label.stringValue = result.timings[engine.rawValue]?.description ??
                (result.configuration.includes(engine) ? L10n.ocrTestInvalid : L10n.ocrNotInstalled)
        }
    }
}
