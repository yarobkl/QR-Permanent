import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, fr, en, es
    case brazilianPortuguese = "pt-BR"
    case ar, ln

    static let storageKey = "qrPermanent.uiLanguage"
    var id: String { rawValue }
    var isRightToLeft: Bool { self == .ar }

    var endonym: String {
        switch self {
        case .system: return ""
        case .fr: return "Français"
        case .en: return "English"
        case .es: return "Español"
        case .brazilianPortuguese: return "Português (Brasil)"
        case .ar: return "العربية"
        case .ln: return "Lingála"
        }
    }

    static func match(_ identifier: String) -> Self? {
        let primary = identifier.replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").first?.lowercased()
        switch primary {
        case "fr": return .fr
        case "en": return .en
        case "es": return .es
        case "pt": return .brazilianPortuguese
        case "ar": return .ar
        case "ln": return .ln
        default: return nil
        }
    }

    static func resolve(_ stored: String, preferredLanguages: [String]) -> Self {
        if let choice = Self(rawValue: stored), choice != .system { return choice }
        return preferredLanguages.compactMap(match).first ?? .fr
    }

    static func text(_ key: String, locale: Locale, bundle: Bundle = .main) -> String {
        let language = match(locale.identifier) ?? .fr
        let path = bundle.path(forResource: language.rawValue, ofType: "lproj")
        let localBundle = path.flatMap(Bundle.init(path:)) ?? bundle
        // Source strings are French, including the fallback for incomplete Lingála coverage.
        return localBundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, locale: Locale, _ arguments: CVarArg...) -> String {
        String(format: text(key, locale: locale), locale: locale, arguments: arguments)
    }
}
