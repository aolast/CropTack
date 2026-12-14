import AppKit

// One pair of fields and one conversion path for both entry points. The
// inline editor replaces the dimension label, without creating a new window.
final class SizeEditor: NSVisualEffectView, NSTextFieldDelegate {
    static let inlineHeight: CGFloat = 42
    private let widthField = NSTextField()
    private let heightField = NSTextField()
    private let note = NSTextField(labelWithString: "")
    private let units: NSSegmentedControl
    private let maximum: CGSize
    private let scale: CGFloat
    private let inline: Bool
    private var ratio: Double?
    private var factor: Double = 1
    private(set) var locksSize: Bool
    var submit: ((CGSize) -> Void)?
    var cancel: (() -> Void)?

    init(size: CGSize, maximum: CGSize, scale: CGFloat, inline: Bool, locked: Bool) {
        self.scale = scale
        self.maximum = maximum
        self.inline = inline
        locksSize = locked
        let labels = inline ? [L10n.pixelAbbreviation, L10n.pointAbbreviation] : [L10n.pixelUnit, L10n.pointUnit]
        units = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        let extent = inline ? CGSize(width: 356, height: Self.inlineHeight) : CGSize(width: 352, height: 193)
        super.init(frame: CGRect(origin: .zero, size: extent))
        material = .hudWindow
        state = .active
        blendingMode = .withinWindow
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = inline ? 12 : 18
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        units.selectedSegment = 0
        units.setAccessibilityLabel(L10n.sizeUnits)
        units.setToolTip(L10n.pixelUnit, forSegment: 0)
        units.setToolTip(L10n.pointUnit, forSegment: 1)
        units.target = self
        units.action = #selector(changeUnits)
        addSubview(units)
        for (i, field) in [widthField, heightField].enumerated() {
            field.font = .monospacedDigitSystemFont(ofSize: inline ? 13 : 15, weight: .medium)
            field.alignment = .center
            field.integerValue = Int(i == 0 ? size.width : size.height)
            field.setAccessibilityLabel(i == 0 ? L10n.pixelWidth : L10n.pixelHeight)
            field.delegate = self
            field.nextKeyView = i == 0 ? heightField : widthField
            addSubview(field)
        }
        let times = NSTextField(labelWithString: L10n.sizeSeparator)
        times.alignment = .center
        addSubview(times)
        note.font = .systemFont(ofSize: 12, weight: .medium)
        note.alignment = .center
        note.frame = CGRect(x: 8, y: 5, width: bounds.width - 16, height: 17)
        note.isHidden = inline
        addSubview(note)
        if inline {
            widthField.frame = CGRect(x: 8, y: 9, width: 66, height: 24)
            times.frame = CGRect(x: 74, y: 11, width: 18, height: 19)
            heightField.frame = CGRect(x: 92, y: 9, width: 66, height: 24)
            for field in [widthField, heightField] { field.bezelStyle = .roundedBezel }
            units.controlSize = .small
            units.frame = CGRect(x: 193, y: 9, width: 65, height: 24)
            func icon(_ symbol: String, _ label: String, _ x: CGFloat, _ action: Selector,
                      primary: Bool = false) -> CaptureButton {
                let button = CaptureButton(symbol, label, primary: primary)
                button.setFrameOrigin(CGPoint(x: x, y: 7))
                button.target = self
                button.action = action
                addSubview(button)
                return button
            }
            _ = icon("link", L10n.lockRatio, 162, #selector(changeLock(_:)))
            let lock = icon("lock.open", L10n.lockDimensions, 261, #selector(toggleSize(_:)))
            updateSizeLock(lock)
            _ = icon("xmark", L10n.cancel, 291, #selector(dismiss))
            let ok = icon("checkmark", L10n.applyDimensions, 321, #selector(apply), primary: true)
            ok.keyEquivalent = "\r"
        } else {
            let title = NSTextField(labelWithString: L10n.fixedSize)
            title.font = .systemFont(ofSize: 15, weight: .semibold)
            title.frame = CGRect(x: 18, y: 154, width: 310, height: 22)
            addSubview(title)
            units.frame = CGRect(x: 15, y: 116, width: 151, height: 29)
            let lock = NSButton(checkboxWithTitle: L10n.lockRatio, target: self, action: #selector(changeLock(_:)))
            lock.frame = CGRect(x: 182, y: 117, width: 162, height: 26)
            addSubview(lock)
            widthField.frame = CGRect(x: 18, y: 81, width: 142, height: 27)
            heightField.frame = CGRect(x: 192, y: 81, width: 142, height: 27)
            times.frame = CGRect(x: 166, y: 84, width: 20, height: 22)
            note.stringValue = L10n.fixedMax(String(Int(maximum.width)), String(Int(maximum.height)))
            note.textColor = .secondaryLabelColor
            note.frame = CGRect(x: 18, y: 56, width: 320, height: 18)
            let back = NSButton(title: L10n.cancel, target: self, action: #selector(dismiss))
            let ok = NSButton(title: L10n.applySize, target: self, action: #selector(apply))
            ok.keyEquivalent = "\r"
            back.frame = CGRect(x: 87, y: 13, width: 100, height: 32)
            ok.frame = CGRect(x: 189, y: 13, width: 149, height: 32)
            addSubview(back)
            addSubview(ok)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func place(at label: CGRect, selection: CGRect, within area: CGRect) {
        let x = inline ? label.minX : area.midX - frame.width / 2
        let origin = label.maxY <= selection.minY ? label.maxY - frame.height : label.minY
        let y = inline ? origin : area.midY - frame.height / 2
        setFrameOrigin(CGPoint(x: max(area.minX, min(x, area.maxX - frame.width)),
                               y: max(area.minY, min(y, area.maxY - frame.height))))
    }

    func focus() { widthField.selectText(nil) }
    @objc private func dismiss() { cancel?() }

    @objc private func toggleSize(_ sender: CaptureButton) {
        locksSize.toggle()
        updateSizeLock(sender)
    }

    private func updateSizeLock(_ button: CaptureButton) {
        let label = locksSize ? L10n.unlockDimensions : L10n.lockDimensions
        button.image = NSImage(systemSymbolName: locksSize ? "lock.fill" : "lock.open", accessibilityDescription: label)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.highlightedTool = locksSize
        button.setAccessibilityValue(locksSize)
    }

    private func number(_ field: NSTextField) -> Double? {
        guard let value = Double(field.stringValue.replacingOccurrences(of:",",with:".")),
              value.isFinite, value > 0, value <= 1_000_000 else { return nil }
        return value
    }
    private func display(_ value: Double) -> String {
        let v = (value*factor).rounded()/factor
        return v.rounded() == v ? String(Int(v)) : String(v)
    }
    @objc private func changeUnits() {
        let old = factor
        factor = units.selectedSegment == 0 ? 1 : scale
        widthField.setAccessibilityLabel(units.selectedSegment == 0 ? L10n.pixelWidth : L10n.pointWidth)
        heightField.setAccessibilityLabel(units.selectedSegment == 0 ? L10n.pixelHeight : L10n.pointHeight)
        for field in [widthField,heightField] {
            if let v = number(field) { field.stringValue = display(v*old/factor) }
        }
    }
    @objc private func changeLock(_ sender: NSButton) {
        if ratio == nil, let w = number(widthField), let h = number(heightField) {
            ratio = w / h
        } else { ratio = nil }
        sender.state = ratio == nil ? .off : .on
        (sender as? CaptureButton)?.highlightedTool = ratio != nil
        sender.setAccessibilityValue(ratio != nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let ratio, let field = obj.object as? NSTextField, let v = number(field) else { return }
        let result = field === widthField ? v / ratio : v * ratio
        guard result.isFinite, result <= 1_000_000 else { return }
        (field === widthField ? heightField : widthField).stringValue = display(result)
    }

    @objc private func apply() {
        guard let rawWidth = number(widthField), let rawHeight = number(heightField),
              let w = Int(exactly: rawWidth * factor), let h = Int(exactly: rawHeight * factor),
              w >= 1, h >= 1, w <= Int(maximum.width), h <= Int(maximum.height) else {
            note.textColor = .systemOrange
            note.stringValue = L10n.sizeRange(String(Int(maximum.width)), String(Int(maximum.height)))
            if note.isHidden {
                let extra: CGFloat = 22
                let y = max(0, frame.minY - extra)
                frame = CGRect(x: frame.minX, y: y, width: frame.width, height: frame.height + extra)
                for item in subviews where item !== note { item.frame.origin.y += extra }
                note.isHidden = false
            }
            return
        }
        submit?(CGSize(width: w, height: h))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        case #selector(NSResponder.insertNewline(_:)): apply()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            (control === widthField ? heightField : widthField).selectText(nil)
        default: return false
        }
        return true
    }
}
