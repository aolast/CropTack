import Foundation

enum AppLanguage: String, CaseIterable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    private static let preference = "interfaceLanguage"

    static var current: Self {
        get { UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .system }
        set {
            if newValue == .system { UserDefaults.standard.removeObject(forKey: preference) }
            else { UserDefaults.standard.set(newValue.rawValue, forKey: preference) }
        }
    }

    var title: String {
        switch self {
        case .system: L10n.systemLanguage
        case .chinese: L10n.simplifiedChinese
        case .english: L10n.english
        }
    }

    // Cache bundles, not localized strings. The system option honors the user's
    // macOS per-app preference without writing to AppleLanguages.
    private static let bundles: [Self: Bundle] = {
        var result: [Self: Bundle] = [.system: .main]
        for language in allCases where language != .system {
            if let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj") {
                result[language] = Bundle(url: url)
            }
        }
        return result
    }()

    static func string(_ key: String) -> String {
        let bundle = bundles[current] ?? .main
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
