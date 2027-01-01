import AppKit

@MainActor
private func checkFloatingSymbols() {
    let symbols = Tool.allCases.map(\.icon) + CaptureAction.allCases.map { $0.presentation.symbol }
        + ShapeStyle.Kind.allCases.map(\.icon) + PenTip.allCases.map(\.icon)
    let controls = ["ellipsis", "play.fill", "pause.fill", "cursorarrow.click", "rectangle.inset.filled", "mic.slash", "speaker.slash", "speaker", "speaker.wave.1", "speaker.wave.2", "speaker.wave.3",
                    "eye", "eye.slash", "xmark", "record.circle", "lock.fill", "lock.open", "eyedropper", "checkmark", "plus", "minus", "link", "trash",
                    "macwindow", "arrow.uturn.backward", "arrow.uturn.forward", "minus.magnifyingglass",
                    "plus.magnifyingglass", "arrow.down.right.and.arrow.up.left"]
    var images = (symbols + controls + ["rectangle.dashed", "number", "arrow.left.and.right"]).map { ($0, FloatingSymbol.image($0)!) }
    for name in TextStyle.allCases.map({ $0.presentation.icon }) + ["link", "doc"] {
        images.append((name, FloatingSymbol.image(name, size: 13)!))
    }
    for image in RecordingBar.microphones { images.append(("mic", image)) }
    for name in ["chevron.left", "chevron.right", "chevron.up", "chevron.down", "stop.fill"] {
        images.append((name, FloatingSymbol.image(name, size: 11)!))
    }
    for name in ["chevron.up", "chevron.down"] {
        images.append((name, FloatingSymbol.image(name, size: 10)!))
    }
    images.append(("blur", OptionSymbols.blur))
    for option in BadgeStyle.Shape.allCases { images.append((option.title, option.icon!)) }
    for kind in ShapeStyle.Kind.allCases {
        for filled in [false, true] { images.append((kind.title, OptionSymbols.paint(kind, filled: filled))) }
    }
    images.append(("line group", LineControls.icon))
    images.append(("open link", FloatingSymbol.image("arrow.up.right", weight: .semibold)!))
    func checkSymbol(_ name: String, _ image: NSImage) -> CGRect {
        check(image.isTemplate && image.size == CGSize(width: 20, height: 20), "toolbar template \(name)")
        let g = rgbaContext(40, 40)!
        g.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()

        // Check the final rendered pixels, independently of the button frame.
        let bitmap = NSBitmapImageRep(cgImage: g.makeImage()!)
        var bounds = CGRect.null
        var weight: CGFloat = 0, xMoment: CGFloat = 0, yMoment: CGFloat = 0
        for y in 0..<40 {
            for x in 0..<40 {
                let alpha = bitmap.colorAt(x: x, y: y)!.alphaComponent
                weight += alpha
                xMoment += (CGFloat(x) + 0.5) * alpha
                yMoment += (CGFloat(y) + 0.5) * alpha
                if alpha > 0.25 { bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        check(weight > 0 && !bounds.isNull, "visible ink for \(name)")
        let x = (bounds.midX + xMoment / weight) / 2
        let y = (bounds.midY + yMoment / weight) / 2
        check(hypot(x - 20, y - 20) <= 1, "optical center within one Retina pixel for \(name)")
        return bounds
    }
    for (name, image) in images { _ = checkSymbol(name, image) }
    let diameter = checkSymbol("diameter", OptionSymbols.diameter)
    let plain = checkSymbol("plain number", OptionSymbols.plainNumber)
    check(diameter.width <= 30 && diameter.height <= 30 && plain.height <= 24, "compact number controls at 2x")
    for field in LineControls.Field.allCases {
        for choice in field.choices(LineStyle()) {
            let name = field.title + " " + choice.title
            let bounds = checkSymbol(name, field.preview(choice.style))
            // At 2×, limit the visible sample to 18 × 10 pt and the tips to 10 × 10 pt.
            let tip = field == .start || field == .end
            check(bounds.width <= (tip ? 20 : 36) && bounds.height <= 20, "compact line sample \(name)")
        }
    }
}

@MainActor
func testAppearance() {
    checkFloatingSymbols()
    let dimensions = SelectionLabel(digits: true), hint = SelectionLabel(digits: false)
    dimensions.stringValue = "960 × 540"
    hint.stringValue = L10n.inlineHelp
    check(dimensions.frame.height == 22 && hint.frame.height == 24,
          "selection labels keep their heights after text measurement")
    check(PinFeedback.Notice.success.presentation.seconds == 1.5 &&
          PinFeedback.Notice.info.presentation.seconds == 2.5 &&
          PinFeedback.Notice.warning.presentation.seconds == 4 &&
          PinFeedback.Notice.error.presentation.seconds == 4, "notification reading times")
    let prefs = UserDefaults.standard
    let keys = ["themeColor", "themeColorRGB", "iconDotColor", "iconDotColorRGB"]
    let previous = keys.map { prefs.object(forKey: $0) }
    keys.forEach { prefs.removeObject(forKey: $0) }
    defer {
        AppColor.accent.select(.system)
        AppColor.dot.select(.original)
        for (key, value) in zip(keys, previous) { prefs.set(value, forKey: key) }
    }
    let theme = AppearancePicker(.accent, label: L10n.themeColor)
    let dot = AppearancePicker(.dot, label: L10n.iconDotColor)
    for picker in [theme, dot] {
        check(picker.well.colorWellStyle == .minimal && picker.well.pulldownAction == nil,
              "one swatch opens the native color picker")
        check(picker.bounds.contains(picker.well.frame), "swatch fits in the settings row")
    }
    let status = StatusDot(frame: CGRect(x: 0, y: 0, width: 6, height: 6))
    let host = NSWindow(contentRect: status.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = status
    defer { host.close() }
    let option = CaptureButton("square", L10n.rectangle)
    for selected in [false, true, false] {
        option.highlightedTool = selected
        check(option.accessibilityValue() as? Bool == selected, "toolbar highlight matches accessibility state")
    }
    let action = CaptureButton("checkmark", L10n.done, primary: true)
    func select(_ picker: AppearancePicker, _ mode: AppColor.Mode) {
        picker.popup.selectItem(withTitle: mode.title)
        check(picker.popup.sendAction(picker.popup.action, to: picker.popup.target), "choose color mode")
    }
    func pick(_ picker: AppearancePicker, _ color: NSColor) {
        picker.well.color = color
        check(picker.well.sendAction(picker.well.action, to: picker.well.target), "choose color")
        check(picker.popup.titleOfSelectedItem == L10n.customColor, "color well switches to custom")
    }
    check(AppColor.accent.color == .controlAccentColor && AppColor.dot.color == AppIcon.originalDot, "default colors")
    check(status.hitTest(CGPoint(x: 3, y: 3)) == nil, "menu dot passes clicks through")
    select(dot, .theme)
    status.needsDisplay = false
    let bright = NSColor(srgbRed: 1, green: 0.75, blue: 0.25, alpha: 1)
    pick(theme, bright)
    check(status.needsDisplay && dot.well.color == bright && AppColor.dot.color == bright, "live linked icon")
    action.setFrameSize(CGSize(width: 32, height: 30))
    let bitmap = action.bitmapImageRepForCachingDisplay(in: action.bounds)!
    action.cacheDisplay(in: action.bounds, to: bitmap)
    let tint = bitmap.colorAt(x: bitmap.pixelsWide / 5, y: bitmap.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
    check(abs(tint.greenComponent - 0.75) < 0.03 && abs(tint.blueComponent - 0.25) < 0.03 &&
          action.contentTintColor == .black, "live toolbar contrast")
    check(bitmap.colorAt(x: bitmap.pixelsWide / 7, y: bitmap.pixelsHigh / 7)!.alphaComponent < 0.1,
          "the corners of the rectangular target are outside the circular highlight")
    check(AppColor(.themeColor).color == bright && AppColor(.iconDotColor).mode == .theme, "restore after launch")
    let dark = NSColor(srgbRed: 0.15, green: 0.04, blue: 0.32, alpha: 1)
    pick(dot, dark)
    select(theme, .system)
    check(AppColor.dot.color == dark && AppColor(.iconDotColor).color == dark, "independent icon")
    select(dot, .original)
    check(dot.well.color == AppIcon.originalDot, "restore original dot")
    select(theme, .custom)
    select(dot, .custom)
    check(theme.well.color == bright && dot.well.color == dark, "remember both custom swatches")
    prefs.set([1.0, 2.0], forKey: "iconDotColorRGB")
    check(AppColor(.iconDotColor).mode == .original, "ignore malformed colors")
    print("Accent and menu dot settings, live updates and persistence PASS")
}
