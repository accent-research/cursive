import Foundation

/// Localized key labels (`space`, `return`) and native display names for all `KeyboardLanguage` cases.
public extension KeyboardLanguage {
    private static let spaceLabels: [KeyboardLanguage: String] = [
        .enUS: "space", .enGB: "space", .enCA: "space", .enAU: "space",
        .es: "espacio", .frFR: "espace", .frCA: "espace", .de: "Leerzeichen",
        .pt: "espaço", .it: "spazio", .nl: "spatie",
        .tr: "boşluk", .pl: "spacja", .sv: "mellanslag", .no: "mellomrom",
        .da: "mellemrum", .fi: "väli", .cs: "mezera", .sk: "medzera",
        .hu: "szóköz", .ro: "spațiu", .ca: "espai", .id: "spasi",
        .vi: "dấu cách", .ms: "ruang",
        .ru: "пробел", .kk: "бос орын", .uk: "пробіл", .bg: "интервал",
        .be: "прабел", .sr: "размак", .mk: "празно место", .ky: "боштук",
        .mn: "зай", .tg: "фосила",
        .el: "διάστημα", .hy: "բացատ", .ka: "ინტერვალი",
        .sl: "preslednica", .lt: "tarpas", .lv: "atstarpe", .et: "tühik",
        .is: "bil", .sq: "hapësirë", .eu: "zuriunea", .gl: "espazo",
        .cy: "bwlch", .ga: "spás", .mt: "spazju", .af: "spasie",
        .sw: "nafasi", .fil: "espasyo", .az: "boşluq", .uz: "boʻsh joy",
        .ar: "مسافة", .he: "רווח", .fa: "فاصله", .ur: "وقفہ",
        .ko: "스페이스",
        .zhHans: "空格",
        .zhHant: "空白",
        .ja: "空白",
        .hi: "स्पेस",
        .th: "เว้นวรรค",
    ]

    private static let returnLabels: [KeyboardLanguage: String] = [
        .enUS: "return", .enGB: "return", .enCA: "return", .enAU: "return", .nl: "return",
        .es: "intro", .frFR: "retour", .frCA: "retour", .de: "Eingabe",
        .pt: "retorno", .it: "invio",
        .tr: "giriş", .pl: "powrót", .sv: "retur", .no: "retur",
        .da: "retur", .ro: "retur", .fi: "rivinvaihto",
        .cs: "enter", .sk: "enter", .hu: "enter", .id: "enter",
        .ca: "retorn", .vi: "nhập", .ms: "masuk",
        .ru: "ввод", .kk: "енгізу", .uk: "ввід", .bg: "въведи",
        .be: "увод", .sr: "унеси", .mk: "внеси", .ky: "киргизүү",
        .mn: "оруулах", .tg: "ворид",
        .el: "εισαγωγή", .hy: "մուտք", .ka: "შეყვანა",
        .sl: "vnesi", .lt: "įvesti", .lv: "ievadīt", .et: "sisesta",
        .is: "slá inn", .sq: "fut", .eu: "sartu", .gl: "intro",
        .cy: "dychwelyd", .ga: "fill", .mt: "daħħal", .af: "invoer",
        .sw: "ingiza", .fil: "ipasok", .az: "daxil et", .uz: "kiritish",
        .ar: "إدخال", .he: "החזר", .fa: "ورود", .ur: "داخل کریں",
        .ko: "이동",
        .zhHans: "换行",
        .zhHant: "換行",
        .ja: "改行",
        .hi: "रिटर्न",
        .th: "รีเทิร์น",
    ]

    private static let nativeTitles: [KeyboardLanguage: String] = [
        .enUS: "English (US)", .enGB: "English (UK)", .enCA: "English (Canada)", .enAU: "English (Australia)",
        .es: "Español", .frFR: "Français (France)", .frCA: "Français (Canada)", .de: "Deutsch",
        .pt: "Português", .it: "Italiano", .nl: "Nederlands",
        .tr: "Türkçe", .pl: "Polski", .sv: "Svenska", .no: "Norsk",
        .da: "Dansk", .fi: "Suomi", .cs: "Čeština", .sk: "Slovenčina",
        .hu: "Magyar", .ro: "Română", .ca: "Català", .id: "Bahasa Indonesia",
        .vi: "Tiếng Việt", .ms: "Bahasa Melayu",
        .ru: "Русский", .kk: "Қазақ тілі", .uk: "Українська", .bg: "Български",
        .be: "Беларуская", .sr: "Српски", .mk: "Македонски", .ky: "Кыргызча",
        .mn: "Монгол", .tg: "Тоҷикӣ",
        .el: "Ελληνικά", .hy: "Հայերեն", .ka: "ქართული",
        .sl: "Slovenščina", .lt: "Lietuvių", .lv: "Latviešu", .et: "Eesti",
        .is: "Íslenska", .sq: "Shqip", .eu: "Euskara", .gl: "Galego",
        .cy: "Cymraeg", .ga: "Gaeilge", .mt: "Malti", .af: "Afrikaans",
        .sw: "Kiswahili", .fil: "Filipino", .az: "Azərbaycan", .uz: "Oʻzbek",
        .ar: "العربية", .he: "עברית", .fa: "فارسی", .ur: "اردو",
        .ko: "한국어",
        .zhHans: "简体中文 (拼音)",
        .zhHant: "繁體中文",
        .ja: "日本語",
        .hi: "हिन्दी",
        .th: "ไทย",
    ]

    var spaceKeyLabel: String {
        Self.spaceLabels[self] ?? "space"
    }

    var returnKeyLabel: String {
        Self.returnLabels[self] ?? "return"
    }

    var nativeTitle: String {
        Self.nativeTitles[self] ?? rawValue
    }
}
