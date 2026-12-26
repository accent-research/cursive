import Foundation

/// Per-language layout filtering, punctuation, localized TLDs, and apostrophe elisions
/// for `KeyboardLanguage`.
public extension KeyboardLanguage {
    private static let layoutTable: [KeyboardLanguage: [LetterLayout]] = [
        .enUS: [.qwerty, .dvorak, .colemak, .colemakDH, .workman, .kasroz, .clearflow],
        .enGB: [.qwerty, .dvorak, .colemak, .colemakDH, .workman, .kasroz, .clearflow],
        .enCA: [.qwerty, .dvorak, .colemak, .colemakDH, .workman, .kasroz, .clearflow],
        .enAU: [.qwerty, .dvorak, .colemak, .colemakDH, .workman, .kasroz, .clearflow],
        .es: [.qwertySpanish, .dvorakSpanish],
        .frFR: [.azerty, .bepo],
        .frCA: [.qwerty, .azerty, .bepo],
        .de: [.qwertz, .qwertzUmlaut, .neo2, .dvorakGerman],
        .pt: [.qwerty, .nativo],
        .it: [.qwerty, .dvorak],
        .nl: [.qwerty, .azerty, .dvorak, .colemak],
        .tr: [.qwerty, .qwertyTurkish, .turkishF],
        .pl: [.qwerty, .dvorak],
        .sv: [.qwertyNordicAao, .qwerty],
        .fi: [.qwertyNordicAao, .qwerty],
        .no: [.qwertyNorwegian, .qwerty],
        .da: [.qwertyDanish, .qwerty],
        .cs: [.qwertz, .qwerty],
        .sk: [.qwertz, .qwerty],
        .hu: [.qwertz, .qwerty],
        .ro: [.qwerty, .qwertz],
        .ca: [.qwertySpanish, .qwerty],
        .id: [.qwerty], .vi: [.qwerty], .ms: [.qwerty],
        .ru: [.jcuken, .jcukenFull],
        .kk: [.kazakhCyrillic, .jcuken],
        .uk: [.ukrainianJcuken],
        .be: [.belarusianJcuken],
        .bg: [.bulgarianPhonetic, .bulgarianBDS],
        .sr: [.serbianCyrillic],
        .mk: [.macedonianCyrillic],
        .ky: [.jcuken, .jcukenFull],
        .tg: [.jcuken, .jcukenFull],
        .mn: [.mongolianCyrillic, .jcuken],
        .el: [.greek],
        .hy: [.armenian],
        .ka: [.georgian, .georgianFull],
        .sl: [.qwertz, .qwerty],
        .sq: [.qwertz, .qwerty],
        .lt: [.qwerty], .lv: [.qwerty], .cy: [.qwerty],
        .ga: [.qwerty], .mt: [.qwerty], .af: [.qwerty], .sw: [.qwerty],
        .et: [.qwertyEstonian, .qwerty],
        .is: [.icelandic, .qwerty],
        .eu: [.qwertySpanish, .qwerty],
        .gl: [.qwertySpanish, .qwerty],
        .fil: [.qwerty, .qwertySpanish],
        .az: [.azerbaijani, .qwerty],
        .uz: [.uzbekLatin, .qwerty],
        .he: [.hebrew],
        .ar: [.arabic],
        .fa: [.persian],
        .ur: [.urdu],
        .ko: [.korean2Beolsik],
        .zhHans: [.qwerty],
        .zhHant: [.qwerty, .zhuyin],
        .ja: [.qwerty, .japaneseKana],
        .hi: [.qwerty, .devanagariInScript],
        .th: [.thaiKedmanee],
    ]

    /// Layouts authentic and appropriate for this language (strict per-language filtering).
    var allowedLayouts: [LetterLayout] {
        Self.layoutTable[self] ?? [.qwerty]
    }

    var defaultLayout: LetterLayout {
        allowedLayouts[0]
    }

    private static let currencyTable: [KeyboardLanguage: String] = [
        .enGB: "£", .cy: "£",
        .tr: "₺", .vi: "₫",
        .ru: "₽", .be: "₽",
        .kk: "₸", .uk: "₴", .mn: "₮",
        .hy: "֏", .ka: "₾", .az: "₼",
        .he: "₪", .ar: "﷼", .fa: "﷼", .ur: "₨",
        .ko: "₩", .fil: "₱", .zhHans: "¥", .zhHant: "$", .ja: "¥", .hi: "₹", .th: "฿",
        .enUS: "$", .enCA: "$", .enAU: "$", .frCA: "$", .id: "$", .ms: "$",
        .ky: "$", .tg: "$", .uz: "$", .af: "$", .sw: "$",
    ]

    /// Single-character currency symbol displayed on the `123` layer.
    var currencySymbol: String {
        Self.currencyTable[self] ?? "€"
    }

    var doubleQuotes: (opening: String, closing: String) {
        switch self {
        case .frFR, .frCA, .no, .ca, .ru, .uk, .be, .kk, .ky, .mn, .tg, .el, .hy, .sq, .eu, .gl, .ar, .fa:
            ("«", "»")
        case .de, .cs, .sk, .da, .bg, .sr, .mk, .ka, .sl, .lt, .lv, .et, .is:
            ("„", "“")
        case .pl, .hu, .ro:
            ("„", "”")
        case .sv, .fi, .he:
            ("”", "”")
        case .zhHant, .ja:
            ("「", "」")
        default:
            ("“", "”")
        }
    }

    var singleQuotes: (opening: String, closing: String) {
        switch self {
        case .frFR, .frCA, .no, .ca, .ru, .uk, .be, .kk, .ky, .mn, .tg, .el, .hy, .sq, .eu, .gl, .ar, .fa:
            ("‹", "›")
        case .de, .cs, .sk, .da, .bg, .sr, .mk, .ka, .sl, .lt, .lv, .et, .is:
            ("‚", "‘")
        case .pl, .hu, .ro:
            ("‚", "’")
        case .sv, .fi, .he:
            ("’", "’")
        case .zhHant, .ja:
            ("『", "』")
        default:
            ("‘", "’")
        }
    }

    /// Bottom-row punctuation on the `123` and `#+=` layers (matches Apple's template).
    var numbersPunctuationRow: String {
        switch self {
        case .es, .ca, .eu, .gl: ".,¿?¡!'"
        case .ar, .fa: ".,،؟!'"
        case .ur: ".,،؟۔'"
        case .el: ".,;!'"
        case .hy: ".,՞՜։'"
        case .zhHans, .zhHant: "。，？！、'"
        case .ja: "。、？！ー'"
        case .hi: ".,?!।'"
        default: ".,?!'"
        }
    }

    private static let tldTable: [KeyboardLanguage: [String]] = [
        .enUS: [".org", ".net", ".edu", ".us"],
        .enGB: [".co.uk", ".uk", ".org", ".net"],
        .enCA: [".ca", ".org", ".net", ".edu"],
        .frCA: [".ca", ".org", ".net", ".edu"],
        .enAU: [".com.au", ".au", ".org", ".net"],
        .es: [".es", ".mx", ".org", ".net"],
        .frFR: [".fr", ".org", ".net", ".eu"],
        .de: [".de", ".at", ".ch", ".org"],
        .pt: [".pt", ".br", ".org", ".net"],
        .it: [".it", ".org", ".net", ".eu"],
        .nl: [".nl", ".be", ".org", ".net"],
        .tr: [".tr", ".com.tr", ".org", ".net"],
        .pl: [".pl", ".org", ".net", ".eu"],
        .sv: [".se", ".org", ".net", ".eu"],
        .no: [".no", ".org", ".net", ".eu"],
        .da: [".dk", ".org", ".net", ".eu"],
        .fi: [".fi", ".org", ".net", ".eu"],
        .cs: [".cz", ".org", ".net", ".eu"],
        .sk: [".sk", ".org", ".net", ".eu"],
        .hu: [".hu", ".org", ".net", ".eu"],
        .ro: [".ro", ".org", ".net", ".eu"],
        .ca: [".cat", ".es", ".org", ".net"],
        .id: [".id", ".co.id", ".org", ".net"],
        .vi: [".vn", ".org", ".net", ".edu"],
        .ms: [".my", ".org", ".net", ".edu"],
        .ru: [".ru", ".org", ".net", ".рф"],
        .kk: [".kz", ".org", ".net", ".ru"],
        .uk: [".ua", ".org", ".net", ".eu"],
        .bg: [".bg", ".org", ".net", ".eu"],
        .be: [".by", ".org", ".net", ".eu"],
        .sr: [".rs", ".org", ".net", ".eu"],
        .mk: [".mk", ".org", ".net", ".eu"],
        .ky: [".kg", ".org", ".net", ".ru"],
        .mn: [".mn", ".org", ".net", ".edu"],
        .tg: [".tj", ".org", ".net", ".ru"],
        .el: [".gr", ".org", ".net", ".eu"],
        .hy: [".am", ".org", ".net", ".edu"],
        .ka: [".ge", ".org", ".net", ".eu"],
        .sl: [".si", ".org", ".net", ".eu"],
        .lt: [".lt", ".org", ".net", ".eu"],
        .lv: [".lv", ".org", ".net", ".eu"],
        .et: [".ee", ".org", ".net", ".eu"],
        .is: [".is", ".org", ".net", ".eu"],
        .sq: [".al", ".org", ".net", ".eu"],
        .eu: [".eus", ".es", ".org", ".net"],
        .gl: [".gal", ".es", ".org", ".net"],
        .cy: [".cymru", ".uk", ".org", ".net"],
        .ga: [".ie", ".org", ".net", ".eu"],
        .mt: [".mt", ".org", ".net", ".eu"],
        .af: [".za", ".co.za", ".org", ".net"],
        .sw: [".ke", ".tz", ".org", ".net"],
        .fil: [".ph", ".com.ph", ".org", ".net"],
        .az: [".az", ".org", ".net", ".eu"],
        .uz: [".uz", ".org", ".net", ".edu"],
        .ar: [".sa", ".ae", ".eg", ".org"],
        .he: [".il", ".co.il", ".org", ".net"],
        .fa: [".ir", ".org", ".net", ".edu"],
        .ur: [".pk", ".org", ".net", ".edu"],
        .ko: [".kr", ".co.kr", ".org", ".net"],
        .zhHans: [".cn", ".com.cn", ".org", ".net"],
        .zhHant: [".tw", ".hk", ".com.tw", ".org"],
        .ja: [".jp", ".co.jp", ".org", ".net"],
        .hi: [".in", ".co.in", ".org", ".net"],
        .th: [".th", ".co.th", ".org", ".net"],
    ]

    /// Localized TLDs offered when holding the `.com` URL key.
    var preferredTLDs: [String] {
        Self.tldTable[self] ?? [".org", ".net", ".edu"]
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
