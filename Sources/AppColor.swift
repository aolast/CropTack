import AppKit

@MainActor
final class AppColor {
    static let accent = AppColor()
    private let custom: NSColor?

    var color: NSColor { custom ?? .controlAccentColor }

    private init() {
        let prefs = UserDefaults.standard
        if prefs.string(forKey: "themeColor") == "custom",
           let rgb = prefs.array(forKey: "themeColorRGB") as? [CGFloat], rgb.count == 3,
           rgb.allSatisfy({ (0...1).contains($0) }) {
            custom = NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        } else {
            custom = nil
        }
    }

    func observe(_ observer: NSObject, _ selector: Selector) {
        guard custom == nil else { return }
        NotificationCenter.default.addObserver(observer, selector: selector,
            name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    var foreground: NSColor {
        guard let rgb = custom else { return .white }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.18 ? .black : .white
    }
}
