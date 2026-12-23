import Foundation

/// Languages supported by Cursive's keyboard engine (`docs/roadmap.md` §6.4).
/// `en-US` is bundled offline inside the app; other packs live under `LanguagePacks/<id>/`
/// in the shared App Group (populated on demand by Apple-hosted Managed Background Assets).
public nonisolated enum KeyboardLanguage: String, CaseIterable, Codable, Sendable {
    // swiftlint:disable identifier_name
    case enUS = "en-US"
    case enGB = "en-GB"
    case enCA = "en-CA"
    case enAU = "en-AU"
    case es
    case frFR = "fr-FR"
    case frCA = "fr-CA"
    case de
    case pt
    case it
    case nl
    // Tier-1 Latin expansion
    case tr
    case pl
    case sv
    case no
    case da
    case fi
    case cs
    case sk
    case hu
    case ro
    case ca
    case id
    case vi
    case ms
    // swiftlint:enable identifier_name

    public static let primaryKey = "primaryLanguage"
    public static let enabledKey = "enabledLanguages"
    public static let layoutsKey = "languageLayouts"
    public static let defaultValue = KeyboardLanguage.enUS

    public static let allLearningScopes: [String] = [
        "en", "es", "fr", "de", "pt", "it", "nl",
        "tr", "pl", "sv", "no", "da", "fi", "cs", "sk", "hu", "ro", "ca", "id", "vi", "ms",
    ]

    /// Learning scopes that ship translated `.xcstrings` UI catalogs across app, keyboard, and kit.
    public static let uiLocalizedScopes: Set<String> = ["en", "es", "fr", "de", "pt", "it", "nl"]

    /// The `.lproj` code for this language's UI translation, or `nil` when Cursive falls back to
    /// the device's system language.
    public var uiLocalizationCode: String? {
        Self.uiLocalizedScopes.contains(learningScopeID) ? learningScopeID : nil
    }

    /// Locale to apply to SwiftUI views for this language, falling back to `.current` when untranslated.
    public var uiLocale: Locale {
        uiLocalizationCode != nil ? Locale(identifier: rawValue) : .current
    }

    public var title: String {
        switch self {
        case .enUS: String(localized: "English (US)", bundle: KeyboardKitStrings.bundle)
        case .enGB: String(localized: "English (UK)", bundle: KeyboardKitStrings.bundle)
        case .enCA: String(localized: "English (Canada)", bundle: KeyboardKitStrings.bundle)
        case .enAU: String(localized: "English (Australia)", bundle: KeyboardKitStrings.bundle)
        case .es: String(localized: "Spanish", bundle: KeyboardKitStrings.bundle)
        case .frFR: String(localized: "French (France)", bundle: KeyboardKitStrings.bundle)
        case .frCA: String(localized: "French (Canada)", bundle: KeyboardKitStrings.bundle)
        case .de: String(localized: "German", bundle: KeyboardKitStrings.bundle)
        case .pt: String(localized: "Portuguese", bundle: KeyboardKitStrings.bundle)
        case .it: String(localized: "Italian", bundle: KeyboardKitStrings.bundle)
        case .nl: String(localized: "Dutch", bundle: KeyboardKitStrings.bundle)
        default:
            KeyboardKitStrings.locale.localizedString(forLanguageCode: rawValue)?.localizedCapitalized ?? nativeTitle
        }
    }

    public var spaceKeyLabel: String {
        switch self {
        case .enUS, .enGB, .enCA, .enAU: "space"
        case .es: "espacio"
        case .frFR, .frCA: "espace"
        case .de: "Leerzeichen"
        case .pt: "espaço"
        case .it: "spazio"
        case .nl: "spatie"
        case .tr: "boşluk"
        case .pl: "spacja"
        case .sv: "mellanslag"
        case .no: "mellomrom"
        case .da: "mellemrum"
        case .fi: "väli"
        case .cs: "mezera"
        case .sk: "medzera"
        case .hu: "szóköz"
        case .ro: "spațiu"
        case .ca: "espai"
        case .id: "spasi"
        case .vi: "dấu cách"
        case .ms: "ruang"
        }
    }

    public var returnKeyLabel: String {
        switch self {
        case .enUS, .enGB, .enCA, .enAU, .nl: "return"
        case .es: "intro"
        case .frFR, .frCA: "retour"
        case .de: "Eingabe"
        case .pt: "retorno"
        case .it: "invio"
        case .tr: "giriş"
        case .pl: "powrót"
        case .sv, .no, .da, .ro: "retur"
        case .fi: "rivinvaihto"
        case .cs, .sk, .hu, .id: "enter"
        case .ca: "retorn"
        case .vi: "nhập"
        case .ms: "masuk"
        }
    }

    public var nativeTitle: String {
        switch self {
        case .enUS: "English (US)"
        case .enGB: "English (UK)"
        case .enCA: "English (Canada)"
        case .enAU: "English (Australia)"
        case .es: "Español"
        case .frFR: "Français (France)"
        case .frCA: "Français (Canada)"
        case .de: "Deutsch"
        case .pt: "Português"
        case .it: "Italiano"
        case .nl: "Nederlands"
        case .tr: "Türkçe"
        case .pl: "Polski"
        case .sv: "Svenska"
        case .no: "Norsk"
        case .da: "Dansk"
        case .fi: "Suomi"
        case .cs: "Čeština"
        case .sk: "Slovenčina"
        case .hu: "Magyar"
        case .ro: "Română"
        case .ca: "Català"
        case .id: "Bahasa Indonesia"
        case .vi: "Tiếng Việt"
        case .ms: "Bahasa Melayu"
        }
    }

    public var shortBadge: String {
        switch self {
        case .enUS: "EN"
        case .enGB: "EN-GB"
        case .enCA: "EN-CA"
        case .enAU: "EN-AU"
        case .frFR: "FR"
        case .frCA: "FR-CA"
        default: rawValue.uppercased()
        }
    }

    public var isBundled: Bool { self == .enUS }

    /// Apple-hosted Managed Background Assets pack identifier (`nil` for bundled `en-US`).
    public var assetPackID: String? {
        isBundled ? nil : "lang-\(rawValue.lowercased())"
    }

    public var isEnglish: Bool {
        switch self {
        case .enUS, .enGB, .enCA, .enAU: true
        default: false
        }
    }

    /// Learning-store folder scope (`en` keeps the legacy `Learning/` root).
    public var learningScopeID: String {
        switch self {
        case .enUS, .enGB, .enCA, .enAU: "en"
        case .frFR, .frCA: "fr"
        default: rawValue
        }
    }

    /// Language-aware uppercase conversion for a single key character (Turkish `i` → `İ`, German `ß` → `ẞ`).
    public func uppercasedCharacter(_ char: String) -> String {
        if self == .tr {
            if char == "i" { return "İ" }
            if char == "ı" { return "I" }
        }
        return char == "ß" ? "ẞ" : char.uppercased()
    }
}

public extension KeyboardSettings {
    /// Active physical letter layout for `language`, always clamped to `language.allowedLayouts`.
    func layout(for language: KeyboardLanguage) -> LetterLayout {
        if let chosen = languageLayouts[language], language.allowedLayouts.contains(chosen) {
            return chosen
        }
        if language == primaryLanguage, language.allowedLayouts.contains(letterLayout) {
            return letterLayout
        }
        return language.defaultLayout
    }

    /// Sets the preferred layout for `language`, falling back to its default if disallowed.
    mutating func setLayout(_ layout: LetterLayout, for language: KeyboardLanguage) {
        let valid = language.allowedLayouts.contains(layout) ? layout : language.defaultLayout
        languageLayouts[language] = valid
        if language == primaryLanguage {
            letterLayout = valid
        }
    }

    /// Deduplicates `list` preserving order and guarantees `primary` is included.
    static func normalizedEnabledLanguages(
        _ list: [KeyboardLanguage],
        primary: KeyboardLanguage
    ) -> [KeyboardLanguage] {
        var seen = Set<KeyboardLanguage>()
        var result: [KeyboardLanguage] = []
        for language in list where seen.insert(language).inserted {
            result.append(language)
        }
        if !seen.contains(primary) {
            result.insert(primary, at: 0)
        }
        return result.isEmpty ? [.enUS] : result
    }
}
