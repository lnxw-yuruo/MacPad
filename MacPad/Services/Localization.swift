import Foundation

/// Runtime language selection applies to native SwiftUI and AppKit application labels.
func L(_ key: String) -> String {
    let language = interfaceLanguageIdentifier()
    guard let path = Bundle.main.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return key }
    return bundle.localizedString(forKey: key, value: key, table: nil)
}

func LF(_ format: String, _ arguments: CVarArg...) -> String {
    String(format: L(format), arguments: arguments)
}

func interfaceLanguageIdentifier(_ configured: String? = nil) -> String {
    let selection = configured ?? MacPadEnvironment.defaults.string(forKey: "interfaceLanguage") ?? "system"
    let identifier = selection == "system" ? (Locale.preferredLanguages.first ?? "en") : selection
    return identifier.hasPrefix("zh") ? "zh-Hans" : identifier.hasPrefix("ja") ? "ja" : identifier.hasPrefix("de") ? "de" : "en"
}
