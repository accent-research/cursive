import Foundation

/// Deterministic Taiwan Zhuyin (Bopomofo) to Hanyu Pinyin converter with exact raw-offset mapping.
///
/// Outputs ASCII lowercase Pinyin matching `PinyinComposer.validSyllables` (`ü` → `v`), separated
/// by `'` between syllables so `PinyinComposer` preserves unambiguous Zhuyin boundaries and maps
/// candidate `consumedLength` cleanly back to the raw Zhuyin buffer.
public nonisolated enum ZhuyinConverter {
    public struct Conversion: Equatable, Sendable {
        public var pinyin: String
        /// `pinyinToRawEnd[i]` is the 1-based count of raw Zhuyin characters consumed after `pinyin.prefix(i)`.
        public var pinyinToRawEnd: [Int]

        public func rawConsumed(forPinyinConsumed count: Int) -> Int {
            guard !pinyinToRawEnd.isEmpty else { return 0 }
            let clamped = min(max(count, 0), pinyinToRawEnd.count - 1)
            return pinyinToRawEnd[clamped]
        }
    }

    private struct SyllableDraft {
        var initial: Character?
        var medial: Character?
        var final: Character?
        var rawEnd: Int
    }

    private static let initials: [Character: String] = [
        "ㄅ": "b", "ㄆ": "p", "ㄇ": "m", "ㄈ": "f",
        "ㄉ": "d", "ㄊ": "t", "ㄋ": "n", "ㄌ": "l",
        "ㄍ": "g", "ㄎ": "k", "ㄏ": "h",
        "ㄐ": "j", "ㄑ": "q", "ㄒ": "x",
        "ㄓ": "zh", "ㄔ": "ch", "ㄕ": "sh", "ㄖ": "r",
        "ㄗ": "z", "ㄘ": "c", "ㄙ": "s",
    ]

    private static let medials: Set<Character> = ["ㄧ", "ㄨ", "ㄩ"]
    private static let finals: Set<Character> = [
        "ㄚ", "ㄛ", "ㄜ", "ㄝ", "ㄞ", "ㄟ", "ㄠ", "ㄡ", "ㄢ", "ㄣ", "ㄤ", "ㄥ", "ㄦ",
    ]
    private static let toneMarks: Set<Character> = ["ˊ", "ˇ", "ˋ", "˙"]
    private static let standaloneISyllables: Set<String> = ["zh", "ch", "sh", "r", "z", "c", "s"]

    /// True for standard Bopomofo letters (`ㄅ`–`ㄩ`) and Mandarin tone marks (`ˊˇˋ˙`).
    public static func isZhuyinScalar(_ scalar: UnicodeScalar) -> Bool {
        if scalar.value >= 0x3105 && scalar.value <= 0x3129 {
            return true
        }
        switch scalar.value {
        case 0x02CA, 0x02C7, 0x02CB, 0x02D9:
            return true
        default:
            return false
        }
    }

    /// Converts a raw Zhuyin string into apostrophe-delimited Hanyu Pinyin plus offset mapping.
    public static func convert(_ raw: String) -> Conversion {
        let syllables = splitSyllables(raw)
        var pinyin = ""
        var offsets: [Int] = [0]
        var lastRawEnd = 0

        for draft in syllables {
            let token = pinyinToken(for: draft)
            guard !token.isEmpty else { continue }
            if !pinyin.isEmpty {
                pinyin.append("'")
                offsets.append(lastRawEnd)
            }
            for char in token {
                pinyin.append(char)
                offsets.append(draft.rawEnd)
            }
            lastRawEnd = draft.rawEnd
        }
        return Conversion(pinyin: pinyin, pinyinToRawEnd: offsets)
    }

    private static func splitSyllables(_ raw: String) -> [SyllableDraft] {
        var result: [SyllableDraft] = []
        var current: SyllableDraft?
        var rawIndex = 0

        func flush() {
            if let draft = current {
                result.append(draft)
                current = nil
            }
        }

        for char in raw {
            rawIndex += 1
            if toneMarks.contains(char) {
                if var draft = current {
                    draft.rawEnd = rawIndex
                    result.append(draft)
                    current = nil
                }
            } else if initials[char] != nil {
                flush()
                current = SyllableDraft(initial: char, rawEnd: rawIndex)
            } else if medials.contains(char) {
                if current?.medial != nil || current?.final != nil {
                    flush()
                }
                var draft = current ?? SyllableDraft(rawEnd: rawIndex)
                draft.medial = char
                draft.rawEnd = rawIndex
                current = draft
            } else if finals.contains(char) {
                if char == "ㄦ" {
                    flush()
                    result.append(SyllableDraft(final: char, rawEnd: rawIndex))
                    continue
                }
                if current?.final != nil {
                    flush()
                }
                var draft = current ?? SyllableDraft(rawEnd: rawIndex)
                draft.final = char
                draft.rawEnd = rawIndex
                current = draft
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    private static func pinyinToken(for draft: SyllableDraft) -> String {
        let initStr = draft.initial.flatMap { initials[$0] } ?? ""
        if draft.medial == nil, draft.final == nil {
            if standaloneISyllables.contains(initStr) {
                return initStr + "i"
            }
            return initStr
        }
        let rime = pinyinRime(initial: initStr, medial: draft.medial, final: draft.final)
        return initStr + rime
    }

    private static func pinyinRime(initial: String, medial: Character?, final: Character?) -> String {
        let hasInit = !initial.isEmpty
        switch medial {
        case "ㄧ":
            return iRime(final: final, hasInitial: hasInit)
        case "ㄨ":
            return uRime(final: final, hasInitial: hasInit)
        case "ㄩ":
            return vRime(final: final, initial: initial)
        default:
            return bareRime(final: final)
        }
    }

    private static func bareRime(final: Character?) -> String {
        switch final {
        case "ㄚ": "a"
        case "ㄛ": "o"
        case "ㄜ", "ㄝ": "e"
        case "ㄞ": "ai"
        case "ㄟ": "ei"
        case "ㄠ": "ao"
        case "ㄡ": "ou"
        case "ㄢ": "an"
        case "ㄣ": "en"
        case "ㄤ": "ang"
        case "ㄥ": "eng"
        case "ㄦ": "er"
        default: ""
        }
    }

    private static func iRime(final: Character?, hasInitial: Bool) -> String {
        switch final {
        case nil: hasInitial ? "i" : "yi"
        case "ㄚ": hasInitial ? "ia" : "ya"
        case "ㄛ": hasInitial ? "io" : "yo"
        case "ㄜ", "ㄝ": hasInitial ? "ie" : "ye"
        case "ㄞ": hasInitial ? "iai" : "yai"
        case "ㄠ": hasInitial ? "iao" : "yao"
        case "ㄡ": hasInitial ? "iu" : "you"
        case "ㄢ": hasInitial ? "ian" : "yan"
        case "ㄣ": hasInitial ? "in" : "yin"
        case "ㄤ": hasInitial ? "iang" : "yang"
        case "ㄥ": hasInitial ? "ing" : "ying"
        default: (hasInitial ? "i" : "yi") + bareRime(final: final)
        }
    }

    private static func uRime(final: Character?, hasInitial: Bool) -> String {
        switch final {
        case nil: hasInitial ? "u" : "wu"
        case "ㄚ": hasInitial ? "ua" : "wa"
        case "ㄛ": hasInitial ? "uo" : "wo"
        case "ㄞ": hasInitial ? "uai" : "wai"
        case "ㄟ": hasInitial ? "ui" : "wei"
        case "ㄢ": hasInitial ? "uan" : "wan"
        case "ㄣ": hasInitial ? "un" : "wen"
        case "ㄤ": hasInitial ? "uang" : "wang"
        case "ㄥ": hasInitial ? "ong" : "weng"
        default: (hasInitial ? "u" : "wu") + bareRime(final: final)
        }
    }

    private static func vRime(final: Character?, initial: String) -> String {
        let isJQX = initial == "j" || initial == "q" || initial == "x"
        if initial.isEmpty {
            switch final {
            case nil: return "yu"
            case "ㄝ", "ㄜ": return "yue"
            case "ㄢ": return "yuan"
            case "ㄣ": return "yun"
            case "ㄥ": return "yong"
            default: return "yu" + bareRime(final: final)
            }
        }
        if isJQX {
            switch final {
            case nil: return "u"
            case "ㄝ", "ㄜ": return "ue"
            case "ㄢ": return "uan"
            case "ㄣ": return "un"
            case "ㄥ": return "iong"
            default: return "u" + bareRime(final: final)
            }
        }
        switch final {
        case nil: return "v"
        case "ㄝ", "ㄜ": return "ve"
        case "ㄢ": return "van"
        case "ㄣ": return "vn"
        case "ㄥ": return "iong"
        default: return "v" + bareRime(final: final)
        }
    }
}
