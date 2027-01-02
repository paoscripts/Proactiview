import Foundation

enum AppLocalization {
    private static let preferenceKey = "ProactiviewAppLanguage"

    static var languageCode: String {
#if DEBUG && targetEnvironment(simulator)
        if let requested = ProcessInfo.processInfo.environment["PROACTIVIEW_UI_LANGUAGE"],
           let code = AppSettings.localizedLanguageCode(requested) { return code }
#endif
        let stored = UserDefaults.standard.string(forKey: preferenceKey)
        return stored.flatMap(AppSettings.localizedLanguageCode)
            ?? AppSettings.defaultLanguageCode
    }

    static func setLanguage(_ languageCode: String) {
        guard let code = AppSettings.localizedLanguageCode(languageCode) else { return }
        UserDefaults.standard.set(code, forKey: preferenceKey)
    }

    static func string(_ key: String, languageCode code: String = AppLocalization.languageCode) -> String {
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let languageBundle = Bundle(url: resources.appendingPathComponent(code + ".lproj", isDirectory: true))
        let englishBundle = Bundle(url: resources.appendingPathComponent("en.lproj", isDirectory: true))
        let fallback = englishBundle?.localizedString(forKey: key, value: key, table: nil) ?? key
        return languageBundle?.localizedString(forKey: key, value: fallback, table: nil) ?? fallback
    }
}

func L(_ key: String) -> String {
    AppLocalization.string(key)
}
