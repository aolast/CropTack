import AppKit

@MainActor
func testAppearance() {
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
    check(action.layer?.backgroundColor == bright.cgColor && action.contentTintColor == .black, "live toolbar contrast")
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
