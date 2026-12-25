import Foundation

/// Deterministic Romaji ↔ Hiragana ↔ Katakana and canonical Hepburn key converter for Japanese.
///
/// The canonical ASCII `[a-z]+` key produced by `hiraganaToKey` matches what Phase 2's offline
/// pack builder will emit from Mozc Hiragana readings so QWERTY Romaji swipes decode with zero
/// GPU retraining.
public nonisolated enum JapaneseRomajiConverter {
    public struct Conversion: Equatable, Sendable {
        public var hiragana: String
        public var pendingLatin: String

        public var display: String { hiragana + pendingLatin }
    }

    private static let vowels: Set<Character> = ["a", "i", "u", "e", "o"]
    private static let sokuonConsonants: Set<Character> = [
        "k", "s", "t", "c", "g", "z", "j", "d", "b", "p", "h", "f", "m", "r", "w", "y", "v",
    ]

    private static let romajiTable: [String: String] = [
        // Vowels & long mark
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お", "-": "ー",
        // Small kana (l-/x- prefix)
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "ltu": "っ", "ltsu": "っ", "xtu": "っ", "xtsu": "っ",
        "lya": "ゃ", "lyu": "ゅ", "lyo": "ょ", "xya": "ゃ", "xyu": "ゅ", "xyo": "ょ",
        "lwa": "ゎ", "xwa": "ゎ", "lka": "ヵ", "xka": "ヵ", "lke": "ヶ", "xke": "ヶ",
        // Syllabic n
        "nn": "ん", "n'": "ん", "xn": "ん",
        // K / G
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "kya": "きゃ", "kyi": "きぃ", "kyu": "きゅ", "kye": "きぇ", "kyo": "きょ",
        "gya": "ぎゃ", "gyi": "ぎぃ", "gyu": "ぎゅ", "gye": "ぎぇ", "gyo": "ぎょ",
        // S / Z (Hepburn + Kunrei-shiki)
        "sa": "さ", "si": "し", "shi": "し", "su": "す", "se": "せ", "so": "そ",
        "za": "ざ", "zi": "じ", "ji": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "sha": "しゃ", "sya": "しゃ", "shu": "しゅ", "syu": "しゅ", "she": "しぇ", "sye": "しぇ",
        "sho": "しょ", "syo": "しょ", "syi": "しぃ",
        "ja": "じゃ", "zya": "じゃ", "jya": "じゃ", "ju": "じゅ", "zyu": "じゅ", "jyu": "じゅ",
        "je": "じぇ", "zye": "じぇ", "jye": "じぇ", "jo": "じょ", "zyo": "じょ", "jyo": "じょ",
        "zyi": "じぃ", "jyi": "じぃ",
        // T / D (Hepburn + Kunrei-shiki)
        "ta": "た", "ti": "ち", "chi": "ち", "tu": "つ", "tsu": "つ", "te": "て", "to": "と",
        "da": "だ", "di": "ぢ", "du": "づ", "dzu": "づ", "de": "で", "do": "ど",
        "cha": "ちゃ", "tya": "ちゃ", "cya": "ちゃ", "chu": "ちゅ", "tyu": "ちゅ", "cyu": "ちゅ",
        "che": "ちぇ", "tye": "ちぇ", "cye": "ちぇ", "cho": "ちょ", "tyo": "ちょ", "cyo": "ちょ",
        "tyi": "ちぃ", "cyi": "ちぃ",
        "dya": "ぢゃ", "dyi": "ぢぃ", "dyu": "ぢゅ", "dye": "ぢぇ", "dyo": "ぢょ",
        "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
        "thi": "てぃ", "dhi": "でぃ", "thu": "てゅ", "dhu": "でゅ",
        // N
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "nya": "にゃ", "nyi": "にぃ", "nyu": "にゅ", "nye": "にぇ", "nyo": "にょ",
        // H / F / B / P
        "ha": "は", "hi": "ひ", "hu": "ふ", "fu": "ふ", "he": "へ", "ho": "ほ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ", "fyu": "ふゅ",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "hya": "ひゃ", "hyi": "ひぃ", "hyu": "ひゅ", "hye": "ひぇ", "hyo": "ひょ",
        "bya": "びゃ", "byi": "びぃ", "byu": "びゅ", "bye": "びぇ", "byo": "びょ",
        "pya": "ぴゃ", "pyi": "ぴぃ", "pyu": "ぴゅ", "pye": "ぴぇ", "pyo": "ぴょ",
        // M / Y / R / W / V
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "mya": "みゃ", "myi": "みぃ", "myu": "みゅ", "mye": "みぇ", "myo": "みょ",
        "ya": "や", "yu": "ゆ", "ye": "いぇ", "yo": "よ",
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "rya": "りゃ", "ryi": "りぃ", "ryu": "りゅ", "rye": "りぇ", "ryo": "りょ",
        "wa": "わ", "wi": "うぃ", "we": "うぇ", "wo": "を",
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "kwa": "くぁ", "gwa": "ぐぁ",
    ]

    private static let kanaToHepburn: [String: String] = [
        "きゃ": "kya", "きゅ": "kyu", "きょ": "kyo",
        "ぎゃ": "gya", "ぎゅ": "gyu", "ぎょ": "gyo",
        "しゃ": "sha", "しゅ": "shu", "しぇ": "she", "しょ": "sho",
        "じゃ": "ja", "じゅ": "ju", "じぇ": "je", "じょ": "jo",
        "ちゃ": "cha", "ちゅ": "chu", "ちぇ": "che", "ちょ": "cho",
        "ぢゃ": "dya", "ぢゅ": "dyu", "ぢょ": "dyo",
        "にゃ": "nya", "にゅ": "nyu", "にょ": "nyo",
        "ひゃ": "hya", "ひゅ": "hyu", "ひょ": "hyo",
        "びゃ": "bya", "びゅ": "byu", "びょ": "byo",
        "ぴゃ": "pya", "ぴゅ": "pyu", "ぴょ": "pyo",
        "みゃ": "mya", "みゅ": "myu", "みょ": "myo",
        "りゃ": "rya", "りゅ": "ryu", "りょ": "ryo",
        "ふぁ": "fa", "ふぃ": "fi", "ふぇ": "fe", "ふぉ": "fo",
        "てぃ": "thi", "でぃ": "dhi", "うぃ": "wi", "うぇ": "we",
        "ゔぁ": "va", "ゔぃ": "vi", "ゔぇ": "ve", "ゔぉ": "vo",
        "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
        "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
        "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
        "さ": "sa", "し": "shi", "す": "su", "せ": "se", "そ": "so",
        "ざ": "za", "じ": "ji", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
        "た": "ta", "ち": "chi", "つ": "tsu", "て": "te", "と": "to",
        "だ": "da", "ぢ": "di", "づ": "du", "で": "de", "ど": "do",
        "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
        "は": "ha", "ひ": "hi", "ふ": "fu", "へ": "he", "ほ": "ho",
        "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
        "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
        "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
        "や": "ya", "ゆ": "yu", "よ": "yo",
        "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
        "わ": "wa", "を": "wo", "ん": "n", "ゔ": "vu",
        "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o",
        "ゃ": "ya", "ゅ": "yu", "ょ": "yo", "ゎ": "wa",
    ]

    /// Converts lowercase Romaji (plus `-` and `'`) into live Hiragana + trailing pending Latin.
    public static func convertRomaji(_ raw: String) -> Conversion {
        let chars = Array(raw.lowercased())
        var hiragana = ""
        var index = 0
        while index < chars.count {
            let current = chars[index]
            if current == "'" {
                index += 1
                continue
            }
            if current == "n", index + 2 < chars.count, chars[index + 1] == "n",
               vowels.contains(chars[index + 2]) || chars[index + 2] == "y"
            {
                hiragana.append("ん")
                index += 1
                continue
            }
            if let matched = matchLongestRomaji(chars, at: index) {
                hiragana.append(matched.kana)
                index += matched.length
                continue
            }
            if let special = handleDoubleOrN(chars, at: index) {
                hiragana.append(special.kana)
                index += special.advance
                continue
            }
            // Wait for more characters if the remaining slice can still form a valid Romaji syllable.
            let tail = String(chars[index...])
            if canExtendRomaji(tail) {
                return Conversion(hiragana: hiragana, pendingLatin: tail)
            }
            hiragana.append(current)
            index += 1
        }
        return Conversion(hiragana: hiragana, pendingLatin: "")
    }

    /// Converts Hiragana (`ぁ`–`ゖ`) to Katakana (`ァ`–`ヶ`), preserving `ー` and other symbols.
    public static func toKatakana(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x3041, scalar.value <= 0x3096,
               let mapped = UnicodeScalar(scalar.value + 0x60)
            {
                scalars.append(mapped)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Canonical ASCII lowercase Hepburn key for `hiragana` (matches Phase 2 pack keys).
    public static func hiraganaToKey(_ hiragana: String) -> String {
        hiraganaKeyMap(hiragana).key
    }

    /// Canonical ASCII key plus `hiraganaEndForKeyOffset[i]` mapping key prefix length back to Hiragana chars.
    public static func hiraganaKeyMap(_ hiragana: String) -> (key: String, hiraganaEndForKeyOffset: [Int]) {
        let chars = Array(hiragana)
        var key = ""
        var offsets: [Int] = [0]
        var index = 0
        while index < chars.count {
            let current = chars[index]
            if current == "っ" {
                if let next = nextSyllableKey(chars, at: index + 1), let first = next.key.first {
                    let sokuon = (next.key.hasPrefix("ch") && first == "c") ? Character("c") : first
                    key.append(sokuon)
                    offsets.append(index + 1)
                } else {
                    for letter in "xtu" {
                        key.append(letter)
                        offsets.append(index + 1)
                    }
                }
                index += 1
                continue
            }
            if current == "ー" {
                let vowel = key.last { vowels.contains($0) } ?? "a"
                key.append(vowel)
                offsets.append(index + 1)
                index += 1
                continue
            }
            if let token = nextSyllableKey(chars, at: index) {
                for letter in token.key {
                    key.append(letter)
                    offsets.append(index + token.length)
                }
                index += token.length
                continue
            }
            if let ascii = current.asciiValue, (97 ... 122).contains(ascii) {
                key.append(current)
                offsets.append(index + 1)
            }
            index += 1
        }
        return (key, offsets)
    }

    private static func matchLongestRomaji(_ chars: [Character], at index: Int) -> (kana: String, length: Int)? {
        for length in stride(from: min(4, chars.count - index), through: 1, by: -1) {
            let slice = String(chars[index ..< index + length])
            if let kana = romajiTable[slice] {
                return (kana, length)
            }
        }
        return nil
    }

    private static func handleDoubleOrN(_ chars: [Character], at index: Int) -> (kana: String, advance: Int)? {
        guard index + 1 < chars.count else { return nil }
        let first = chars[index]
        let second = chars[index + 1]
        if first == "n" {
            if second == "'" { return ("ん", 2) }
            if !vowels.contains(second), second != "y" {
                return ("ん", 1)
            }
        }
        if first == second, sokuonConsonants.contains(first), first != "n" {
            return ("っ", 1)
        }
        if first == "t", second == "c", index + 2 < chars.count, chars[index + 2] == "h" {
            return ("っ", 1)
        }
        return nil
    }

    private static func canExtendRomaji(_ tail: String) -> Bool {
        guard !tail.isEmpty, tail.count <= 3 else { return false }
        if tail == "n" || tail == "tc" { return true }
        return romajiTable.keys.contains { $0.hasPrefix(tail) }
    }

    private static func nextSyllableKey(_ chars: [Character], at index: Int) -> (key: String, length: Int)? {
        guard index < chars.count else { return nil }
        if index + 1 < chars.count {
            let pair = String(chars[index ... index + 1])
            if let mapped = kanaToHepburn[pair] {
                return (mapped, 2)
            }
        }
        let single = String(chars[index])
        if let mapped = kanaToHepburn[single] {
            return (mapped, 1)
        }
        return nil
    }
}
