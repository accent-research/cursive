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
    // Tier-1 Latin expansion (1.2)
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
    // Tier-1 Cyrillic (1.2.1)
    case ru
    case kk
    case uk
    case bg
    case be
    case sr
    case mk
    case ky
    case mn
    case tg
    // Tier-1 Non-Latin LTR alphabetic (1.2.1)
    case el
    case hy
    case ka
    // Tier-1 Additional Latin (1.2.1)
    case sl
    case lt
    case lv
    case et
    case `is`
    case sq
    case eu
    case gl
    case cy
    case ga
    case mt
    case af
    case sw
    case fil
    case az
    case uz
    // Tier-1 RTL abjads (1.2.1)
    case ar
    case he
    case fa
    case ur
    // Tier-1 Korean Hangul (1.2.1)
    case ko
    // Complex scripts — Chinese Pinyin & Traditional Chinese (Pinyin / Zhuyin), Japanese
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja
    case hi
    case th
    // swiftlint:enable identifier_name

    public static let primaryKey = "primaryLanguage"
    public static let enabledKey = "enabledLanguages"
    public static let layoutsKey = "languageLayouts"
    public static let defaultValue = KeyboardLanguage.enUS

    public static let allLearningScopes: [String] = [
        "en", "es", "fr", "de", "pt", "it", "nl",
        "tr", "pl", "sv", "no", "da", "fi", "cs", "sk", "hu", "ro", "ca", "id", "vi", "ms",
        "ru", "kk", "uk", "bg", "be", "sr", "mk", "ky", "mn", "tg",
        "el", "hy", "ka",
        "sl", "lt", "lv", "et", "is", "sq", "eu", "gl", "cy", "ga", "mt", "af", "sw", "fil", "az", "uz",
        "ar", "he", "fa", "ur",
        "ko",
        "zh-Hans",
        "zh-Hant",
        "ja",
        "hi",
        "th",
    ]

    /// Learning scopes that ship translated `.xcstrings` UI catalogs across app, keyboard, and kit.
    public static let uiLocalizedScopes: Set<String> = Set(allLearningScopes).subtracting(["th"])

    /// The `.lproj` code for this language's UI translation, or `nil` when Cursive falls back to
    /// the device's system language. Apple's `.xcstrings` compiler emits Norwegian (`no`) as `nb.lproj`.
    public var uiLocalizationCode: String? {
        guard Self.uiLocalizedScopes.contains(learningScopeID) else { return nil }
        return learningScopeID == "no" ? "nb" : learningScopeID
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
        case .zhHans, .zhHant:
            KeyboardKitStrings.locale.language.languageCode?.identifier == "en"
                ? (self == .zhHans ? "Chinese (Simplified)" : "Chinese (Traditional)")
                : (KeyboardKitStrings.locale.localizedString(forIdentifier: rawValue)?.localizedCapitalized
                    ?? nativeTitle)
        default:
            KeyboardKitStrings.locale.localizedString(forLanguageCode: rawValue)?.localizedCapitalized ?? nativeTitle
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
        case .zhHans: "拼音"
        case .zhHant: "繁體"
        case .ja: "あ"
        case .hi: "हि"
        case .th: "ก"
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

    public var usesWordSpaces: Bool {
        self != .zhHans && self != .zhHant && self != .ja && self != .th
    }

    public var usesPinyinComposition: Bool {
        self == .zhHans || self == .zhHant
    }

    public var usesJapaneseComposition: Bool {
        self == .ja
    }

    public var usesDevanagariComposition: Bool {
        self == .hi
    }

    public var usesComposition: Bool {
        usesPinyinComposition || usesJapaneseComposition || usesDevanagariComposition
    }

    /// Learning-store folder scope (`en` keeps the legacy `Learning/` root).
    public var learningScopeID: String {
        switch self {
        case .enUS, .enGB, .enCA, .enAU: "en"
        case .frFR, .frCA: "fr"
        default: rawValue
        }
    }

    private static let koreanShiftMap: [String: String] = [
        "ㅂ": "ㅃ", "ㅈ": "ㅉ", "ㄷ": "ㄸ", "ㄱ": "ㄲ", "ㅅ": "ㅆ", "ㅐ": "ㅒ", "ㅔ": "ㅖ",
    ]

    private static let georgianShiftMap: [String: String] = [
        "წ": "ჭ", "რ": "ღ", "ტ": "თ", "ს": "შ", "ჯ": "ჟ", "ზ": "ძ", "ც": "ჩ",
    ]

    private static let devanagariShiftMap: [String: String] = [
        "अ": "ऋ", "आ": "ऑ", "इ": "ऍ", "ई": "ॉ", "उ": "ॅ", "ऊ": "ॐ", "ए": "ऐ", "ऐ": "ऽ", "ओ": "औ", "औ": "।",
        "ौ": "औ", "ै": "ऐ", "ा": "आ", "ी": "ई", "ू": "ऊ", "ब": "भ", "ह": "ङ", "ग": "घ", "द": "ध", "ज": "झ", "ड": "ढ",
        "ो": "ओ", "े": "ए", "्": "अ", "ि": "इ", "ु": "उ", "प": "फ", "र": "ृ", "क": "ख", "त": "थ", "च": "छ", "ट": "ठ",
        "ं": "ँ", "म": "ण", "न": "ञ", "व": "ळ", "ल": "ष", "स": "ः", "य": "़", "श": "ऋ",
    ]

    private static let thaiShiftMap: [String: String] = [
        "ภ": "๓", "ถ": "๔", "ุ": "ู", "ึ": "฿", "ค": "๕", "ต": "๖", "จ": "๗", "ข": "๘", "ช": "๙",
        "ๆ": "๐", "ไ": "\"", "ำ": "ฎ", "พ": "ฑ", "ะ": "ธ", "ั": "ํ", "ี": "๊", "ร": "ณ", "น": "ฯ",
        "ย": "ญ", "บ": "ฐ", "ล": ",",
        "ฟ": "ฤ", "ห": "ฆ", "ก": "ฏ", "ด": "โ", "เ": "ฌ", "้": "็", "่": "๋", "า": "ษ", "ส": "ศ",
        "ว": "ซ", "ง": ".",
        "ผ": "(", "ป": ")", "แ": "ฉ", "อ": "ฮ", "ิ": "ฺ", "ื": "์", "ท": "?", "ม": "ฒ", "ใ": "ฬ", "ฝ": "ฦ",
    ]

    /// Language-aware uppercase / shifted conversion for a single key character.
    public func uppercasedCharacter(_ char: String) -> String {
        switch self {
        case .tr, .az:
            if char == "i" { return "İ" }
            if char == "ı" { return "I" }
            return char.uppercased()
        case .ko:
            return Self.koreanShiftMap[char] ?? char
        case .ka:
            return Self.georgianShiftMap[char] ?? char
        case .hi:
            return Self.devanagariShiftMap[char] ?? char
        case .th:
            return Self.thaiShiftMap[char] ?? char
        case .he, .ar, .fa, .ur:
            return char
        default:
            return char == "ß" ? "ẞ" : char.uppercased()
        }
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
