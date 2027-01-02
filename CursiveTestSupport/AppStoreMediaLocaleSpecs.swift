import Foundation

/// Per-locale App Store screenshot and preview video demo script (`docs/roadmap.md` §6.7).
/// Pure Foundation so both `CursiveUITests` and `CursiveTests` can validate every locale.
struct LocaleMediaSpec: Sendable {
    struct SwipeWord: Sendable, Equatable {
        /// Physical unshifted keycap characters on the locale's default layout.
        let keys: String
        /// Expected text produced by swiping `keys` (before sentence-initial capitalization).
        let expected: String
        /// Optional swipe-up capitalization or double-loop `ALL CAPS` gesture.
        let gesture: SwipeGestureKind

        init(keys: String, expected: String, gesture: SwipeGestureKind = .normal) {
            self.keys = keys
            self.expected = expected
            self.gesture = gesture
        }
    }

    enum SentenceTerminator: Sendable, Equatable {
        case doubleSpace
        case numbersPunctuation(String)
    }

    struct SwipeSentence: Sendable, Equatable {
        let words: [SwipeWord]
        let terminator: SentenceTerminator
    }

    struct ComposedWord: Sendable, Equatable {
        /// Compositional input sequence (Zhuyin Bopomofo or Hiragana) for the word.
        let keys: String
        /// Expected committed text produced by selecting the top-1 candidate.
        let expected: String
    }

    struct ComposedSentence: Sendable, Equatable {
        let words: [ComposedWord]
        let terminator: SentenceTerminator
    }

    enum KanaFlickDirection: Sendable, Equatable {
        case center
        case left
        // swiftlint:disable:next identifier_name
        case up
        case right
        case down
    }

    struct KanaFlickStep: Sendable, Equatable {
        let baseKey: String
        let direction: KanaFlickDirection
        let dakutenTaps: Int
    }

    enum InputMode: Sendable, Equatable {
        case swipe(
            screenshotWords: [SwipeWord],
            expectedScreenshot: String,
            videoSentences: [SwipeSentence],
            expectedVideo: String
        )
        case tapOnly(
            screenshotPrefix: String,
            screenshotRemainder: String,
            expectedScreenshot: String,
            videoText: String,
            expectedVideo: String
        )
        case zhuyin(
            screenshotWords: [ComposedWord],
            expectedScreenshot: String,
            videoSentences: [ComposedSentence],
            expectedVideo: String
        )
        case kanaFlick(
            screenshotWords: [ComposedWord],
            expectedScreenshot: String,
            videoSentences: [ComposedSentence],
            expectedVideo: String
        )
    }

    let ascLocale: String
    let languageID: String
    let layoutID: String
    let anchorKey: String
    let dictionarySearch: String
    let inputMode: InputMode

    /// Whether words are joined with ASCII spaces (`false` for CJK and Thai).
    var usesWordSpaces: Bool {
        !["zh-Hans", "zh-Hant", "ja", "th"].contains(languageID)
    }

    /// Maps shifted `.thaiKedmanee` Unicode scalars back to their unshifted base keycap scalar.
    static let thaiUnshiftedBase: [UnicodeScalar: UnicodeScalar] = {
        let pairs: [(UnicodeScalar, UnicodeScalar)] = [
            ("๓", "ภ"), ("๔", "ถ"), ("ู", "ุ"), ("฿", "ึ"), ("๕", "ค"), ("๖", "ต"), ("๗", "จ"), ("๘", "ข"), ("๙", "ช"),
            ("๐", "ๆ"), ("\"", "ไ"), ("ฎ", "ำ"), ("ฑ", "พ"), ("ธ", "ะ"), ("ํ", "ั"), ("๊", "ี"), ("ณ", "ร"), ("ฯ", "น"),
            ("ญ", "ย"), ("ฐ", "บ"), (",", "ล"),
            ("ฤ", "ฟ"), ("ฆ", "ห"), ("ฏ", "ก"), ("โ", "ด"), ("ฌ", "เ"), ("็", "้"), ("๋", "่"), ("ษ", "า"), ("ศ", "ส"),
            ("ซ", "ว"), (".", "ง"),
            ("(", "ผ"), (")", "ป"), ("ฉ", "แ"), ("ฮ", "อ"), ("ฺ", "ิ"), ("์", "ื"), ("?", "ท"), ("ฒ", "ม"), ("ฬ", "ใ"),
            ("ฦ", "ฝ"),
        ]
        return Dictionary(uniqueKeysWithValues: pairs)
    }()

    /// Maps shifted `.devanagariInScript` scalars (only those absent from the unshifted rows)
    /// back to their unshifted base keycap scalar.
    static let devanagariUnshiftedBase: [UnicodeScalar: UnicodeScalar] = {
        let pairs: [(UnicodeScalar, UnicodeScalar)] = [
            ("ऋ", "अ"), ("ऑ", "आ"), ("ऍ", "इ"), ("ॉ", "ई"), ("ॅ", "उ"), ("ॐ", "ऊ"), ("ऽ", "ऐ"), ("।", "औ"),
            ("भ", "ब"), ("ङ", "ह"), ("घ", "ग"), ("ध", "द"), ("झ", "ज"), ("ढ", "ड"),
            ("फ", "प"), ("ृ", "र"), ("ख", "क"), ("थ", "त"), ("छ", "च"), ("ठ", "ट"),
            ("ँ", "ं"), ("ण", "म"), ("ञ", "न"), ("ळ", "व"), ("ष", "ल"), ("ः", "स"), ("़", "य"),
        ]
        return Dictionary(uniqueKeysWithValues: pairs)
    }()

    static let all: [String: LocaleMediaSpec] = {
        var merged = latinSpecs
        for (key, value) in extendedSpecs {
            merged[key] = value
        }
        return merged
    }()

    static func forASCLocale(_ locale: String) -> LocaleMediaSpec {
        all[locale] ?? all["en-US"] ?? fallbackEnglish
    }

    static let fallbackEnglish = LocaleMediaSpec(
        ascLocale: "en-US",
        languageID: "en-US",
        layoutID: "qwerty",
        anchorKey: "g",
        dictionarySearch: "swipe",
        inputMode: .swipe(
            screenshotWords: [
                .init(keys: "cursive", expected: "cursive"),
                .init(keys: "is", expected: "is"),
                .init(keys: "your", expected: "your"),
                .init(keys: "keyboard", expected: "keyboard"),
            ],
            expectedScreenshot: "Cursive is your keyboard",
            videoSentences: [
                .init(words: [
                    .init(keys: "cursive", expected: "cursive"),
                    .init(keys: "swipe", expected: "swipe", gesture: .swipeUpCapitalize),
                    .init(keys: "is", expected: "is"),
                    .init(keys: "your", expected: "your"),
                    .init(keys: "keyboard", expected: "keyboard"),
                ], terminator: .doubleSpace),
                .init(words: [
                    .init(keys: "no", expected: "no"),
                    .init(keys: "telemetry", expected: "telemetry"),
                ], terminator: .doubleSpace),
                .init(words: [
                    .init(keys: "no", expected: "no", gesture: .loopAllCaps),
                    .init(keys: "censorship", expected: "censorship"),
                ], terminator: .doubleSpace),
            ],
            expectedVideo: "Cursive Swipe is your keyboard. No telemetry. NO censorship."
        )
    )

    static func w(_ keys: String, _ expected: String? = nil, gesture: SwipeGestureKind = .normal) -> SwipeWord {
        SwipeWord(keys: keys, expected: expected ?? keys, gesture: gesture)
    }

    static func s(
        _ words: [String], terminator: SentenceTerminator = .doubleSpace
    ) -> SwipeSentence {
        SwipeSentence(words: words.map { w($0) }, terminator: terminator)
    }

    static func englishVariant(_ locale: String) -> LocaleMediaSpec {
        LocaleMediaSpec(
            ascLocale: locale,
            languageID: locale,
            layoutID: fallbackEnglish.layoutID,
            anchorKey: fallbackEnglish.anchorKey,
            dictionarySearch: fallbackEnglish.dictionarySearch,
            inputMode: fallbackEnglish.inputMode
        )
    }

    static func spanishVariant(_ locale: String) -> LocaleMediaSpec {
        LocaleMediaSpec(
            ascLocale: locale, languageID: "es", layoutID: "qwertySpanish",
            anchorKey: "g", dictionarySearch: "teclado",
            inputMode: .swipe(
                screenshotWords: [w("escribe"), w("privado"), w("siempre")],
                expectedScreenshot: "Escribe privado siempre",
                videoSentences: [
                    s(["escribe", "con", "libertad"]),
                    .init(words: [
                        w("teclado"), w("privado"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Escribe con libertad. Teclado privado OFFLINE."
            )
        )
    }

    static func frenchVariant(_ locale: String, layoutID: String) -> LocaleMediaSpec {
        let shotWords: [SwipeWord] = locale == "fr-CA"
            ? [w("ecris", "écris"), w("rapide"), w("simple")]
            : [w("ecris", "écris"), w("vite"), w("simple")]
        let expectedShot = locale == "fr-CA" ? "Écris rapide simple" : "Écris vite simple"
        return LocaleMediaSpec(
            ascLocale: locale, languageID: locale, layoutID: layoutID,
            anchorKey: "g", dictionarySearch: "clavier",
            inputMode: .swipe(
                screenshotWords: shotWords,
                expectedScreenshot: expectedShot,
                videoSentences: [
                    .init(words: [
                        w("clavier"), w("prive", "privé"), w("simple"),
                    ], terminator: .doubleSpace),
                    .init(words: [
                        w("toujours"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Clavier privé simple. Toujours OFFLINE."
            )
        )
    }

    static func portugueseVariant(_ locale: String) -> LocaleMediaSpec {
        LocaleMediaSpec(
            ascLocale: locale, languageID: "pt", layoutID: "qwerty",
            anchorKey: "g", dictionarySearch: "teclado",
            inputMode: .swipe(
                screenshotWords: [w("escreva"), w("privado"), w("sempre")],
                expectedScreenshot: "Escreva privado sempre",
                videoSentences: [
                    s(["teclado", "privado", "seguro"]),
                    s(["sem", "telemetria"]),
                    .init(words: [
                        w("sempre"), w("offline", gesture: .loopAllCaps),
                    ], terminator: .doubleSpace),
                ],
                expectedVideo: "Teclado privado seguro. Sem telemetria. Sempre OFFLINE."
            )
        )
    }
}

extension LocaleMediaSpec {
    static func unshiftedBase(for scalar: UnicodeScalar, layoutID: String) -> UnicodeScalar? {
        switch layoutID {
        case "thaiKedmanee": thaiUnshiftedBase[scalar]
        case "devanagariInScript": devanagariUnshiftedBase[scalar]
        default: nil
        }
    }

    private static let kanaFlickMap: [Character: KanaFlickStep] = {
        let rows: [(String, [Character])] = [
            ("あ", ["あ", "い", "う", "え", "お"]),
            ("か", ["か", "き", "く", "け", "こ"]),
            ("さ", ["さ", "し", "す", "せ", "そ"]),
            ("た", ["た", "ち", "つ", "て", "と"]),
            ("な", ["な", "に", "ぬ", "ね", "の"]),
            ("は", ["は", "ひ", "ふ", "へ", "ほ"]),
            ("ま", ["ま", "み", "む", "め", "も"]),
            ("や", ["や", "（", "ゆ", "）", "よ"]),
            ("ら", ["ら", "り", "る", "れ", "ろ"]),
            ("わ", ["わ", "を", "ん", "ー", "〜"]),
            ("、", ["、", "。", "？", "！", "・"]),
        ]
        let directions: [KanaFlickDirection] = [.center, .left, .up, .right, .down]
        var map: [Character: KanaFlickStep] = [:]
        for (base, chars) in rows {
            for (index, char) in chars.enumerated() {
                map[char] = KanaFlickStep(baseKey: base, direction: directions[index], dakutenTaps: 0)
            }
        }
        let oneTap: [(Character, Character)] = [
            ("ぁ", "あ"), ("ぃ", "い"), ("ぅ", "う"), ("ぇ", "え"), ("ぉ", "お"),
            ("が", "か"), ("ぎ", "き"), ("ぐ", "く"), ("げ", "け"), ("ご", "こ"),
            ("ざ", "さ"), ("じ", "し"), ("ず", "す"), ("ぜ", "せ"), ("ぞ", "そ"),
            ("だ", "た"), ("ぢ", "ち"), ("っ", "つ"), ("で", "て"), ("ど", "と"),
            ("ば", "は"), ("び", "ひ"), ("ぶ", "ふ"), ("べ", "へ"), ("ぼ", "ほ"),
            ("ゃ", "や"), ("ゅ", "ゆ"), ("ょ", "よ"), ("ゎ", "わ"),
        ]
        for (target, baseChar) in oneTap {
            if let step = map[baseChar] {
                map[target] = KanaFlickStep(baseKey: step.baseKey, direction: step.direction, dakutenTaps: 1)
            }
        }
        let twoTap: [(Character, Character)] = [
            ("ゔ", "う"), ("づ", "つ"),
            ("ぱ", "は"), ("ぴ", "ひ"), ("ぷ", "ふ"), ("ぺ", "へ"), ("ぽ", "ほ"),
        ]
        for (target, baseChar) in twoTap {
            if let step = map[baseChar] {
                map[target] = KanaFlickStep(baseKey: step.baseKey, direction: step.direction, dakutenTaps: 2)
            }
        }
        return map
    }()

    static func kanaFlickStep(for char: Character) -> KanaFlickStep? {
        kanaFlickMap[char]
    }
}
