import Foundation

/// Languages supported by Cursive's keyboard engine, Wave 1 (`docs/roadmap.md` §6.4).
/// `en-US` is bundled offline inside the app; other packs live under `LanguagePacks/<id>/`
/// in the shared App Group (populated by Managed Background Assets in Phase 3).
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
    // swiftlint:enable identifier_name

    public static let primaryKey = "primaryLanguage"
    public static let enabledKey = "enabledLanguages"
    public static let layoutsKey = "languageLayouts"
    public static let defaultValue = KeyboardLanguage.enUS

    public static let allLearningScopes: [String] = ["en", "es", "fr", "de", "pt", "it", "nl"]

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
        }
    }

    public var shortBadge: String {
        switch self {
        case .enUS: "EN"
        case .enGB: "EN-GB"
        case .enCA: "EN-CA"
        case .enAU: "EN-AU"
        case .es: "ES"
        case .frFR: "FR"
        case .frCA: "FR-CA"
        case .de: "DE"
        case .pt: "PT"
        case .it: "IT"
        case .nl: "NL"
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
        case .es: "es"
        case .de: "de"
        case .pt: "pt"
        case .it: "it"
        case .nl: "nl"
        }
    }

    /// Layouts authentic and appropriate for this language (strict per-language filtering).
    public var allowedLayouts: [LetterLayout] {
        switch self {
        case .enUS, .enGB, .enCA, .enAU:
            [.qwerty, .dvorak, .colemak, .colemakDH, .workman, .kasroz, .clearflow]
        case .es:
            [.qwertySpanish, .dvorakSpanish]
        case .frFR:
            [.azerty, .bepo]
        case .frCA:
            [.qwerty, .azerty, .bepo]
        case .de:
            [.qwertz, .qwertzUmlaut, .neo2, .dvorakGerman]
        case .pt:
            [.qwerty, .nativo]
        case .it:
            [.qwerty, .dvorak]
        case .nl:
            [.qwerty, .azerty, .dvorak, .colemak]
        }
    }

    public var defaultLayout: LetterLayout {
        allowedLayouts[0]
    }

    public var currencySymbol: String {
        switch self {
        case .enGB: "£"
        case .es, .frFR, .de, .pt, .it, .nl: "€"
        case .enUS, .enCA, .enAU, .frCA: "$"
        }
    }

    public var doubleQuotes: (opening: String, closing: String) {
        switch self {
        case .frFR, .frCA: ("«", "»")
        case .de: ("„", "“")
        default: ("“", "”")
        }
    }

    public var singleQuotes: (opening: String, closing: String) {
        switch self {
        case .frFR, .frCA: ("‹", "›")
        case .de: ("‚", "‘")
        default: ("‘", "’")
        }
    }

    /// Language-prioritized accent variants placed first after the key's secondary symbol.
    /// Empty for English so default pop-up ordering stays unchanged.
    public var preferredAccents: [String: [String]] {
        switch self {
        case .enUS, .enGB, .enCA, .enAU:
            [:]
        case .es:
            ["a": ["á"], "e": ["é"], "i": ["í"], "n": ["ñ"], "o": ["ó"], "u": ["ú", "ü"]]
        case .frFR, .frCA:
            [
                "a": ["à", "â", "æ"], "c": ["ç"], "e": ["é", "è", "ê", "ë"],
                "i": ["î", "ï"], "o": ["ô", "œ"], "u": ["ù", "û", "ü"], "y": ["ÿ"],
            ]
        case .de:
            ["a": ["ä"], "o": ["ö"], "s": ["ß"], "u": ["ü"]]
        case .pt:
            [
                "a": ["ã", "á", "â", "à"], "c": ["ç"], "e": ["é", "ê"],
                "i": ["í"], "o": ["õ", "ó", "ô"], "u": ["ú"],
            ]
        case .it:
            ["a": ["à"], "e": ["è", "é"], "i": ["ì", "î"], "o": ["ò", "ó"], "u": ["ù", "ú"]]
        case .nl:
            ["e": ["ë", "é", "è"], "i": ["ï"], "o": ["ö"], "u": ["ü"]]
        }
    }

    public var usesApostropheElisions: Bool {
        self == .frFR || self == .frCA || self == .it
    }

    /// Common apostrophe elision prefixes (lowercase, no apostrophe), ordered longest-first.
    public var elisionPrefixes: [String] {
        switch self {
        case .frFR, .frCA:
            ["jusqu", "lorsqu", "puisqu", "quoiqu", "qu", "c", "d", "j", "l", "m", "n", "s", "t"]
        case .it:
            [
                "quest", "quell", "anch", "bell", "dall", "dell", "nell", "sant", "sull",
                "all", "com", "un", "c", "d", "l", "m", "n", "s", "t", "v",
            ]
        default:
            []
        }
    }

    /// Splits a French/Italian elided token (e.g. `"L’arbre"` → `("L’", "arbre")`).
    public func splitElision(_ word: String) -> (prefix: String, stem: String)? {
        guard usesApostropheElisions, let markIndex = word.firstIndex(where: { $0 == "'" || $0 == "’" }) else {
            return nil
        }
        let stemStart = word.index(after: markIndex)
        guard stemStart < word.endIndex else { return nil }
        let stem = String(word[stemStart...])
        guard stem.first?.isLetter == true else { return nil }
        let rawPrefix = word[..<markIndex].lowercased()
        guard elisionPrefixes.contains(rawPrefix) else { return nil }
        return (String(word[...markIndex]), stem)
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
