import Foundation

/// Shared display strings for the native app and the independently launched MCP Bridge.
/// Error codes, arguments, identifiers and user content never pass through this lookup.
public enum CoreLocalization {
    private static let launchLanguage: String = {
        let main = Bundle.main
        let preferences: [String]
        let known = Set(Bundle.module.localizations).subtracting(["Base"])
        if !known.isDisjoint(with: main.localizations) {
            preferences = main.preferredLocalizations
        } else {
            // Command-line executables have no native main-bundle localization.
            preferences = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        }
        return Bundle.preferredLocalizations(from: Bundle.module.localizations, forPreferences: preferences).first ?? "zh-Hans"
    }()

    public static var currentLanguage: String { launchLanguage }

    public static func normalizedLanguage(_ language: String? = nil) -> String {
        let code = (language ?? launchLanguage).lowercased()
        if code.hasPrefix("en") { return "en" }
        if code.hasPrefix("ja") { return "ja" }
        if code.hasPrefix("ko") { return "ko" }
        if code.hasPrefix("es") { return "es" }
        if code.hasPrefix("fr") { return "fr" }
        if code.hasPrefix("pt") { return "pt" }
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh_hant")
            || code.hasPrefix("zh-tw") || code.hasPrefix("zh_tw")
            || code.hasPrefix("zh-hk") || code.hasPrefix("zh_hk")
            || code.hasPrefix("zh-mo") || code.hasPrefix("zh_mo") {
            return "zh-Hant"
        }
        return "zh-Hans"
    }

    public static func isEnglish(_ language: String? = nil) -> Bool {
        normalizedLanguage(language) == "en"
    }

    public static func text(_ key: String, language: String? = nil) -> String {
        let requested = language ?? launchLanguage
        let resolved = Bundle.module.path(forResource: requested, ofType: "lproj") != nil
            ? requested
            : (Bundle.preferredLocalizations(from: Bundle.module.localizations, forPreferences: [requested]).first ?? requested)
        let bundle: Bundle
        if let path = Bundle.module.path(forResource: resolved, ofType: "lproj"),
           let localized = Bundle(path: path) {
            bundle = localized
        } else {
            bundle = .module
        }
        return bundle.localizedString(forKey: key, value: nil, table: "Core")
    }

    public static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), arguments: arguments)
    }

    public static func format(_ key: String, language: String?, _ arguments: CVarArg...) -> String {
        String(format: text(key, language: language), arguments: arguments)
    }
}
