import Foundation

/// Keep dynamic messages, SwiftUI views and detached scanner tasks in the same language.
var appEnglish: Bool {
    switch UserDefaults.standard.string(forKey: "interfaceLanguage") {
    case "ru": return false
    case "en": return true
    default: return !(Locale.preferredLanguages.first ?? "ru").hasPrefix("ru")
    }
}

func L(_ ru: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String {
    appEnglish ? en() : ru()
}
