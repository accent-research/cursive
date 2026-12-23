import Foundation

/// Deterministic KS X 5002 Korean 2-beolsik Jamo syllable composer and Jamo-by-Jamo backspace
/// decomposer matching iOS's first-party Korean keyboard behavior.
public nonisolated enum HangulComposer {
    private static let syllableBase: UInt32 = 0xAC00
    private static let syllableEnd: UInt32 = 0xD7A3
    private static let vowelCount = 21
    private static let tailCount = 28

    private static let leads: [Character] = [
        "ㄱ", "ㄲ", "ㄴ", "ㄷ", "ㄸ", "ㄹ", "ㅁ", "ㅂ", "ㅃ", "ㅅ",
        "ㅆ", "ㅇ", "ㅈ", "ㅉ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ",
    ]

    private static let vowels: [Character] = [
        "ㅏ", "ㅐ", "ㅑ", "ㅒ", "ㅓ", "ㅔ", "ㅕ", "ㅖ", "ㅗ", "ㅘ",
        "ㅙ", "ㅚ", "ㅛ", "ㅜ", "ㅝ", "ㅞ", "ㅟ", "ㅠ", "ㅡ", "ㅢ", "ㅣ",
    ]

    private static let tails: [Character?] = [
        nil, "ㄱ", "ㄲ", "ㄳ", "ㄴ", "ㄵ", "ㄶ", "ㄷ", "ㄹ", "ㄺ",
        "ㄻ", "ㄼ", "ㄽ", "ㄾ", "ㄿ", "ㅀ", "ㅁ", "ㅂ", "ㅄ", "ㅅ",
        "ㅆ", "ㅇ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ",
    ]

    private static let leadIndex: [Character: Int] = Dictionary(
        uniqueKeysWithValues: leads.enumerated().map { ($0.element, $0.offset) }
    )
    private static let vowelIndex: [Character: Int] = Dictionary(
        uniqueKeysWithValues: vowels.enumerated().map { ($0.element, $0.offset) }
    )
    private static let tailIndex: [Character: Int] = Dictionary(
        uniqueKeysWithValues: tails.enumerated().compactMap { offset, char in char.map { ($0, offset) } }
    )

    private struct Pair: Hashable {
        let first: Character
        let second: Character
    }

    private static let compoundVowels: [Pair: Character] = [
        Pair(first: "ㅗ", second: "ㅏ"): "ㅘ",
        Pair(first: "ㅗ", second: "ㅐ"): "ㅙ",
        Pair(first: "ㅗ", second: "ㅣ"): "ㅚ",
        Pair(first: "ㅜ", second: "ㅓ"): "ㅝ",
        Pair(first: "ㅜ", second: "ㅔ"): "ㅞ",
        Pair(first: "ㅜ", second: "ㅣ"): "ㅟ",
        Pair(first: "ㅡ", second: "ㅣ"): "ㅢ",
    ]

    private static let splitVowel: [Character: (first: Character, second: Character)] = Dictionary(
        uniqueKeysWithValues: compoundVowels.map { ($0.value, ($0.key.first, $0.key.second)) }
    )

    private static let compoundFinals: [Pair: Character] = [
        Pair(first: "ㄱ", second: "ㅅ"): "ㄳ",
        Pair(first: "ㄴ", second: "ㅈ"): "ㄵ",
        Pair(first: "ㄴ", second: "ㅎ"): "ㄶ",
        Pair(first: "ㄹ", second: "ㄱ"): "ㄺ",
        Pair(first: "ㄹ", second: "ㅁ"): "ㄻ",
        Pair(first: "ㄹ", second: "ㅂ"): "ㄼ",
        Pair(first: "ㄹ", second: "ㅅ"): "ㄽ",
        Pair(first: "ㄹ", second: "ㅌ"): "ㄾ",
        Pair(first: "ㄹ", second: "ㅍ"): "ㄿ",
        Pair(first: "ㄹ", second: "ㅎ"): "ㅀ",
        Pair(first: "ㅂ", second: "ㅅ"): "ㅄ",
    ]

    private static let splitFinal: [Character: (first: Character, second: Character)] = Dictionary(
        uniqueKeysWithValues: compoundFinals.map { ($0.value, ($0.key.first, $0.key.second)) }
    )

    /// Returns `true` for Hangul Compatibility Jamo (`U+3131 ... U+3163`).
    public static func isJamo(_ char: Character) -> Bool {
        guard char.unicodeScalars.count == 1, let scalar = char.unicodeScalars.first else { return false }
        return (0x3131 ... 0x3163).contains(scalar.value)
    }

    /// Composes a newly tapped 2-beolsik Jamo onto `previous` (if any).
    /// When `deletePrevious` is `true`, replace the last character before the cursor with `insert`.
    public static func compose(jamo: Character, after previous: Character?) -> (deletePrevious: Bool, insert: String) {
        guard let previous else { return (false, String(jamo)) }

        if let parts = decomposeSyllable(previous) {
            return composeOntoSyllable(parts, jamo: jamo)
        }
        if let lead = leadIndex[previous], let vowel = vowelIndex[jamo] {
            return (true, String(syllable(lead: lead, vowel: vowel, tail: 0)))
        }
        if let combined = compoundVowels[Pair(first: previous, second: jamo)] {
            return (true, String(combined))
        }
        return (false, String(jamo))
    }

    /// Removes the last composed Jamo from `previous` on backspace.
    /// Returns `nil` when a normal single-character deletion should happen instead.
    public static func decomposeOnBackspace(_ previous: Character) -> String? {
        if let parts = decomposeSyllable(previous) {
            if parts.tail > 0, let tailChar = tails[parts.tail] {
                if let pair = splitFinal[tailChar], let firstTail = tailIndex[pair.first] {
                    return String(syllable(lead: parts.lead, vowel: parts.vowel, tail: firstTail))
                }
                return String(syllable(lead: parts.lead, vowel: parts.vowel, tail: 0))
            }
            let vowelChar = vowels[parts.vowel]
            if let pair = splitVowel[vowelChar], let firstVowel = vowelIndex[pair.first] {
                return String(syllable(lead: parts.lead, vowel: firstVowel, tail: 0))
            }
            return String(leads[parts.lead])
        }
        if let pair = splitVowel[previous] {
            return String(pair.first)
        }
        return nil
    }

    private struct SyllableParts {
        let lead: Int
        let vowel: Int
        let tail: Int
    }

    private static func composeOntoSyllable(
        _ parts: SyllableParts,
        jamo: Character
    ) -> (deletePrevious: Bool, insert: String) {
        if parts.tail == 0 {
            if let nextVowel = compoundVowels[Pair(first: vowels[parts.vowel], second: jamo)],
               let combinedIdx = vowelIndex[nextVowel]
            {
                return (true, String(syllable(lead: parts.lead, vowel: combinedIdx, tail: 0)))
            }
            if let newTail = tailIndex[jamo] {
                return (true, String(syllable(lead: parts.lead, vowel: parts.vowel, tail: newTail)))
            }
            return (false, String(jamo))
        }
        guard let currentTail = tails[parts.tail] else { return (false, String(jamo)) }
        if let vowel = vowelIndex[jamo] {
            if let pair = splitFinal[currentTail],
               let keptTail = tailIndex[pair.first],
               let nextLead = leadIndex[pair.second]
            {
                let first = syllable(lead: parts.lead, vowel: parts.vowel, tail: keptTail)
                let second = syllable(lead: nextLead, vowel: vowel, tail: 0)
                return (true, String([first, second]))
            }
            if let nextLead = leadIndex[currentTail] {
                let first = syllable(lead: parts.lead, vowel: parts.vowel, tail: 0)
                let second = syllable(lead: nextLead, vowel: vowel, tail: 0)
                return (true, String([first, second]))
            }
            return (false, String(jamo))
        }
        if let combined = compoundFinals[Pair(first: currentTail, second: jamo)],
           let combinedIdx = tailIndex[combined]
        {
            return (true, String(syllable(lead: parts.lead, vowel: parts.vowel, tail: combinedIdx)))
        }
        return (false, String(jamo))
    }

    private static func decomposeSyllable(_ char: Character) -> SyllableParts? {
        guard char.unicodeScalars.count == 1, let scalar = char.unicodeScalars.first else { return nil }
        guard scalar.value >= syllableBase, scalar.value <= syllableEnd else { return nil }
        let offset = Int(scalar.value - syllableBase)
        let lead = offset / (vowelCount * tailCount)
        let vowel = (offset % (vowelCount * tailCount)) / tailCount
        let tail = offset % tailCount
        return SyllableParts(lead: lead, vowel: vowel, tail: tail)
    }

    private static func syllable(lead: Int, vowel: Int, tail: Int) -> Character {
        let code = syllableBase + UInt32((lead * vowelCount + vowel) * tailCount + tail)
        guard let scalar = UnicodeScalar(code) else { return " " }
        return Character(scalar)
    }
}
