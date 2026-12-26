import Foundation

/// Display titles for all `LetterLayout` cases (kept in `Shared/` with no `CursiveKeyboardKit` dependency).
public extension LetterLayout {
    private static let titles: [LetterLayout: String] = [
        .qwerty: "QWERTY", .qwertySpanish: "QWERTY (Ñ)",
        .qwertyTurkish: "Türkçe Q", .turkishF: "Türkçe F",
        .qwertyNordicAao: "QWERTY (ÅÄÖ)", .qwertyNorwegian: "QWERTY (ÅØÆ)", .qwertyDanish: "QWERTY (ÅÆØ)",
        .qwertz: "QWERTZ", .qwertzUmlaut: "QWERTZ (ÄÖÜ)",
        .azerty: "AZERTY", .bepo: "BÉPO", .neo2: "Neo 2",
        .dvorak: "Dvorak", .dvorakGerman: "Dvorak (DE)", .dvorakSpanish: "Dvorak (Ñ)",
        .nativo: "Nativo", .colemak: "Colemak", .colemakDH: "Colemak-DH", .workman: "Workman",
        .kasroz: "KASROZ", .clearflow: "ClearFlow",
        .jcuken: "ЙЦУКЕН", .jcukenFull: "ЙЦУКЕН (ЁЪ)",
        .kazakhCyrillic: "Қазақша", .ukrainianJcuken: "ЙЦУКЕН (UA)", .belarusianJcuken: "ЙЦУКЕН (BY)",
        .bulgarianPhonetic: "Фонетична", .bulgarianBDS: "БДС",
        .serbianCyrillic: "Ћирилица", .macedonianCyrillic: "Кирилица (MK)",
        .mongolianCyrillic: "Монгол (ФЦУЖЭ)",
        .greek: "Ελληνικά", .armenian: "Հայերեն",
        .georgian: "ქართული", .georgianFull: "ქართული (33)",
        .hebrew: "עברית", .arabic: "العربية", .persian: "فارسی", .urdu: "اردو",
        .korean2Beolsik: "두벌식",
        .zhuyin: "注音",
        .japaneseKana: "かな",
        .devanagariInScript: "हिन्दी",
        .thaiKedmanee: "ไทย (เกษมณี)",
        .qwertyEstonian: "QWERTY (ÕÄÖÜ)", .icelandic: "QWERTY (ÐÆÞ)",
        .azerbaijani: "Azərbaycan", .uzbekLatin: "Oʻzbek (ʻ)",
    ]

    var title: String {
        Self.titles[self] ?? rawValue
    }

    /// Whether this layout supports swipe typing (false for tap/flick-composed layouts).
    var supportsSwiping: Bool {
        switch self {
        case .zhuyin, .japaneseKana, .devanagariInScript, .thaiKedmanee:
            false
        default:
            true
        }
    }
}
