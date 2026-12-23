import Foundation

/// Single-word and multi-word proper-noun auto-capitalization for `Autocorrection`.
extension Autocorrection {
    /// A matched multi-word proper-noun phrase at the end of the text before the cursor.
    public struct ProperNounPhraseMatch: Equatable, Sendable {
        public var original: String
        public var replacement: String
    }

    static let properNounMinimumFrequency = 130
    static let mixedCaseProperNounMinimumFrequency = 75
    private static let properNounMinimumLength = 4
    private static let userProperNounMinimumLength = 3

    /// Capitalizes a lowercase single-word proper noun if unambiguous: checks days/months,
    /// `unambiguousProperNouns`, and then entries that exist only capitalized (or non-acronym
    /// mixed-case) in `lexicons`. Returns nil if the word is also known in lowercase.
    public static func capitalizedProperNoun(
        _ word: String, in lexicons: [Lexicon], isEnglish: Bool = true
    ) -> String? {
        guard !word.isEmpty,
              word == word.lowercased(),
              word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" })
        else { return nil }
        if isEnglish {
            if let name = capitalizedName(word) {
                return name
            }
            if let curated = unambiguousProperNouns[word] {
                return curated
            }
        }
        let normalised = word.replacingOccurrences(of: "’", with: "'")
        guard !hasLowercaseEntry(normalised, in: referenceLexicons(in: lexicons)) else { return nil }
        let best = bestProperNounEntry(for: word, normalised: normalised, in: lexicons)
        guard let spelling = best?.spelling else { return nil }
        return word.contains("’") ? spelling.replacingOccurrences(of: "'", with: "’") : spelling
    }

    /// Matches a two- or three-word proper-noun phrase ending at `text` (e.g. "new hampshire" →
    /// "New Hampshire", "New York city" → "New York City"). Skips ALL-CAPS words and phrases
    /// that are already properly capitalized.
    public static func capitalizedProperNounPhrase(ending text: String) -> ProperNounPhraseMatch? {
        let tokens = trailingPhraseTokens(in: text, maxCount: 3)
        guard tokens.count >= 2 else { return nil }
        for length in stride(from: min(tokens.count, 3), through: 2, by: -1) {
            let slice = Array(tokens.suffix(length))
            guard isPhraseBoundary(in: text, before: slice[0].lowerBound),
                  slice.allSatisfy({ !isAllCapsToken($0.text) })
            else { continue }
            let original = String(text[slice[0].lowerBound ..< slice[length - 1].upperBound])
            let lookup = original.lowercased().replacingOccurrences(of: "’", with: "'")
            guard let target = properNounPhrases[lookup] else { continue }
            let replacement = original.contains("’") ? target.replacingOccurrences(of: "'", with: "’") : target
            guard replacement != original else { return nil }
            return ProperNounPhraseMatch(original: original, replacement: replacement)
        }
        return nil
    }

    private struct PhraseToken {
        var text: String
        var lowerBound: String.Index
        var upperBound: String.Index
    }

    private static func hasLowercaseEntry(_ normalised: String, in lexicons: [Lexicon]) -> Bool {
        lexicons.contains { lexicon in
            lexicon.lookup(normalised).contains {
                $0.spelling.replacingOccurrences(of: "’", with: "'") == normalised
            }
        }
    }

    private static func bestProperNounEntry(
        for word: String, normalised: String, in lexicons: [Lexicon]
    ) -> Lexicon.Entry? {
        var best: Lexicon.Entry?
        for lexicon in referenceLexicons(in: lexicons) {
            for entry in lexicon.lookup(word)
                where entry.spelling.lowercased().replacingOccurrences(of: "’", with: "'") == normalised
                && isReferenceProperNoun(entry, length: word.count)
            {
                if entry.frequency > (best?.frequency ?? 0) {
                    best = entry
                }
            }
        }
        for lexicon in userLexicons(in: lexicons) {
            for entry in lexicon.lookup(word)
                where entry.spelling.lowercased().replacingOccurrences(of: "’", with: "'") == normalised
                && isUserProperNoun(entry, length: word.count)
            {
                if entry.frequency > (best?.frequency ?? 0) {
                    best = entry
                }
            }
        }
        return best
    }

    private static func isReferenceProperNoun(_ entry: Lexicon.Entry, length: Int) -> Bool {
        guard length >= properNounMinimumLength else { return false }
        if isCapitalized(entry.spelling) {
            return Int(entry.frequency) >= properNounMinimumFrequency
        }
        if isNonAcronymMixedCase(entry.spelling) {
            return Int(entry.frequency) >= mixedCaseProperNounMinimumFrequency
        }
        return false
    }

    private static func isUserProperNoun(_ entry: Lexicon.Entry, length: Int) -> Bool {
        guard length >= userProperNounMinimumLength else { return false }
        return isCapitalized(entry.spelling) || isNonAcronymMixedCase(entry.spelling)
    }

    /// Mixed-case brand or surname ("iPhone", "YouTube", "GitHub", "McDonald"), excluding
    /// acronym plurals and units ("CDs", "MHz", "PhD", "UK's", "NASA's").
    static func isNonAcronymMixedCase(_ spelling: String) -> Bool {
        guard spelling.count >= 2,
              spelling.contains(where: \.isUppercase),
              spelling.contains(where: \.isLowercase)
        else { return false }
        let chars = Array(spelling)
        if chars[0].isUppercase && chars[1].isUppercase {
            return false
        }
        return true
    }

    private static func trailingPhraseTokens(in text: String, maxCount: Int) -> [PhraseToken] {
        var result: [PhraseToken] = []
        var end = text.endIndex
        while result.count < maxCount, end > text.startIndex {
            var tokenStart = end
            let lastChar = text[text.index(before: end)]
            let hasPeriod = lastChar == "."
            let scanEnd = hasPeriod ? text.index(before: end) : end
            tokenStart = scanEnd
            while tokenStart > text.startIndex {
                let prev = text.index(before: tokenStart)
                guard FinishedWord.isWordCharacter(text[prev]) else { break }
                tokenStart = prev
            }
            guard tokenStart < scanEnd else { break }
            let word = String(text[tokenStart ..< scanEnd])
            if hasPeriod, word.lowercased() != "st" { break }
            let full = String(text[tokenStart ..< end])
            result.insert(PhraseToken(text: full, lowerBound: tokenStart, upperBound: end), at: 0)
            guard tokenStart > text.startIndex else { break }
            let beforeToken = text.index(before: tokenStart)
            guard text[beforeToken] == " " else { break }
            end = beforeToken
        }
        return result
    }

    private static func isPhraseBoundary(in text: String, before index: String.Index) -> Bool {
        guard index > text.startIndex else { return true }
        return !FinishedWord.isWordCharacter(text[text.index(before: index)])
    }

    private static func isAllCapsToken(_ token: String) -> Bool {
        let letters = token.filter(\.isLetter)
        return letters.count > 1 && letters == letters.uppercased()
    }
}
