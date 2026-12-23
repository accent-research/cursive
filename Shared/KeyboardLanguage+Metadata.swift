import Foundation

/// Per-language layout filtering, punctuation, localized TLDs, preferred accent ordering,
/// and apostrophe elisions for `KeyboardLanguage`.
public extension KeyboardLanguage {
    /// Layouts authentic and appropriate for this language (strict per-language filtering).
    var allowedLayouts: [LetterLayout] {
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
        case .tr:
            [.qwerty, .qwertyTurkish, .turkishF]
        case .pl:
            [.qwerty, .dvorak]
        case .sv, .fi:
            [.qwertyNordicAao, .qwerty]
        case .no:
            [.qwertyNorwegian, .qwerty]
        case .da:
            [.qwertyDanish, .qwerty]
        case .cs, .sk, .hu:
            [.qwertz, .qwerty]
        case .ro:
            [.qwerty, .qwertz]
        case .ca:
            [.qwertySpanish, .qwerty]
        case .id, .vi, .ms:
            [.qwerty]
        }
    }

    var defaultLayout: LetterLayout {
        allowedLayouts[0]
    }

    var currencySymbol: String {
        switch self {
        case .enGB: "£"
        case .tr: "₺"
        case .vi: "₫"
        case .enUS, .enCA, .enAU, .frCA, .id, .ms: "$"
        case .es, .frFR, .de, .pt, .it, .nl, .pl, .sv, .no, .da, .fi, .cs, .sk, .hu, .ro, .ca: "€"
        }
    }

    var doubleQuotes: (opening: String, closing: String) {
        switch self {
        case .frFR, .frCA, .no, .ca: ("«", "»")
        case .de, .cs, .sk, .da: ("„", "“")
        case .pl, .hu, .ro: ("„", "”")
        case .sv, .fi: ("”", "”")
        default: ("“", "”")
        }
    }

    var singleQuotes: (opening: String, closing: String) {
        switch self {
        case .frFR, .frCA, .no, .ca: ("‹", "›")
        case .de, .cs, .sk, .da: ("‚", "‘")
        case .pl, .hu, .ro: ("‚", "’")
        case .sv, .fi: ("’", "’")
        default: ("‘", "’")
        }
    }

    /// Bottom-row punctuation on the `123` and `#+=` layers (matches Apple's template).
    var numbersPunctuationRow: String {
        switch self {
        case .es, .ca: ".,¿?¡!'"
        default: ".,?!'"
        }
    }

    /// Localized TLDs offered when holding the `.com` URL key.
    var preferredTLDs: [String] {
        switch self {
        case .enGB: [".co.uk", ".uk", ".org", ".net"]
        case .enCA, .frCA: [".ca", ".org", ".net", ".edu"]
        case .enAU: [".com.au", ".au", ".org", ".net"]
        case .es: [".es", ".mx", ".org", ".net"]
        case .frFR: [".fr", ".org", ".net", ".eu"]
        case .de: [".de", ".at", ".ch", ".org"]
        case .pt: [".pt", ".br", ".org", ".net"]
        case .it: [".it", ".org", ".net", ".eu"]
        case .nl: [".nl", ".be", ".org", ".net"]
        case .tr: [".tr", ".com.tr", ".org", ".net"]
        case .pl: [".pl", ".org", ".net", ".eu"]
        case .sv: [".se", ".org", ".net", ".eu"]
        case .no: [".no", ".org", ".net", ".eu"]
        case .da: [".dk", ".org", ".net", ".eu"]
        case .fi: [".fi", ".org", ".net", ".eu"]
        case .cs: [".cz", ".org", ".net", ".eu"]
        case .sk: [".sk", ".org", ".net", ".eu"]
        case .hu: [".hu", ".org", ".net", ".eu"]
        case .ro: [".ro", ".org", ".net", ".eu"]
        case .ca: [".cat", ".es", ".org", ".net"]
        case .id: [".id", ".co.id", ".org", ".net"]
        case .vi: [".vn", ".org", ".net", ".edu"]
        case .ms: [".my", ".org", ".net", ".edu"]
        case .enUS: [".org", ".net", ".edu", ".us"]
        }
    }

    /// Language-prioritized accent variants placed first after the key's secondary symbol.
    /// Empty for English, Indonesian, and Malay so default pop-up ordering stays unchanged.
    var preferredAccents: [String: [String]] {
        switch self {
        case .enUS, .enGB, .enCA, .enAU, .id, .ms:
            [:]
        case .es:
            ["a": ["á"], "e": ["é"], "i": ["í"], "n": ["ñ"], "o": ["ó"], "u": ["ú", "ü"], "v": ["¿"]]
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
        case .tr:
            ["c": ["ç"], "g": ["ğ"], "i": ["ı", "î"], "o": ["ö"], "s": ["ş"], "u": ["ü", "û"]]
        case .pl:
            [
                "a": ["ą"], "c": ["ć"], "e": ["ę"], "l": ["ł"], "n": ["ń"],
                "o": ["ó"], "s": ["ś"], "z": ["ż", "ź"],
            ]
        case .sv, .fi:
            ["a": ["å", "ä"], "o": ["ö"]]
        case .no:
            ["a": ["å", "æ"], "o": ["ø"]]
        case .da:
            ["a": ["æ", "å"], "o": ["ø"]]
        case .cs:
            [
                "a": ["á"], "c": ["č"], "d": ["ď"], "e": ["ě", "é"], "i": ["í"],
                "n": ["ň"], "o": ["ó"], "r": ["ř"], "s": ["š"], "t": ["ť"],
                "u": ["ů", "ú"], "y": ["ý"], "z": ["ž"],
            ]
        case .sk:
            [
                "a": ["á", "ä"], "c": ["č"], "d": ["ď"], "e": ["é"], "i": ["í"],
                "l": ["ĺ", "ľ"], "n": ["ň"], "o": ["ó", "ô"], "r": ["ŕ"],
                "s": ["š"], "t": ["ť"], "u": ["ú"], "y": ["ý"], "z": ["ž"],
            ]
        case .hu:
            ["a": ["á"], "e": ["é"], "i": ["í"], "o": ["ö", "ő", "ó"], "u": ["ü", "ű", "ú"]]
        case .ro:
            ["a": ["ă", "â"], "i": ["î"], "s": ["ș", "ş"], "t": ["ț", "ţ"]]
        case .ca:
            ["a": ["à"], "c": ["ç"], "e": ["è", "é"], "i": ["í", "ï"], "o": ["ò", "ó"], "u": ["ú", "ü"], "v": ["¿"]]
        case .vi:
            [
                "a": ["ă", "â", "á", "à", "ả", "ã", "ạ"], "d": ["đ"],
                "e": ["ê", "é", "è", "ẻ", "ẽ", "ẹ"], "i": ["í", "ì", "ỉ", "ĩ", "ị"],
                "o": ["ô", "ơ", "ó", "ò", "ỏ", "õ", "ọ"], "u": ["ư", "ú", "ù", "ủ", "ũ", "ụ"],
                "y": ["ý", "ỳ", "ỷ", "ỹ", "ỵ"],
            ]
        }
    }

    var usesApostropheElisions: Bool {
        self == .frFR || self == .frCA || self == .it || self == .ca
    }

    /// Common apostrophe elision prefixes (lowercase, no apostrophe), ordered longest-first.
    var elisionPrefixes: [String] {
        switch self {
        case .frFR, .frCA:
            ["jusqu", "lorsqu", "puisqu", "quoiqu", "qu", "c", "d", "j", "l", "m", "n", "s", "t"]
        case .it:
            [
                "quest", "quell", "anch", "bell", "dall", "dell", "nell", "sant", "sull",
                "all", "com", "un", "c", "d", "l", "m", "n", "s", "t", "v",
            ]
        case .ca:
            ["l", "d", "s", "m", "t", "n"]
        default:
            []
        }
    }

    /// Splits a French/Italian/Catalan elided token (e.g. `"L’arbre"` → `("L’", "arbre")`).
    func splitElision(_ word: String) -> (prefix: String, stem: String)? {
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
