import Foundation

/// Which words automatic correction may touch, by their capitals and whether the dictionaries
/// know them (split from `Autocorrection.swift`).
extension Autocorrection {
    /// Lowercase, or capitalised at a sentence start. Not names mid-sentence, acronyms or
    /// mixed case ("iPhone").
    static func isCorrectableCasing(_ typed: String, atSentenceStart: Bool) -> Bool {
        if typed == typed.lowercased() {
            return true
        }
        guard atSentenceStart, let first = typed.first, first.isUppercase else { return false }
        return typed.dropFirst() == typed.dropFirst().lowercased()
    }

    /// In a dictionary as typed (lowercase), so rare real words are kept.
    /// Whether the dictionaries have the word. An acronym alone doesn't make its lowercase
    /// spelling a word (user report, 2026-11-14: "abd" wasn't corrected to "and" because of
    /// "ABD"); typed lowercase, it's a typo of a word unless nothing better is near.
    static func isKnown(_ lower: String, in lexicons: [Lexicon]) -> Bool {
        lexicons.contains { lexicon in
            lexicon.lookup(lower)
                .contains { $0.spelling.lowercased() == lower && !isAcronym($0.spelling, typed: lower) }
        }
    }

    /// The dictionaries have `lower` in capitals only ("LOL", "ABD").
    static func isAcronymOnly(_ lower: String, in lexicons: [Lexicon]) -> Bool {
        let entries = lexicons.flatMap { $0.lookup(lower) }.filter { $0.spelling.lowercased() == lower }
        return !entries.isEmpty && entries.allSatisfy { isAcronym($0.spelling, typed: lower) }
    }

    /// A capital and then lowercase letters ("Tuesday").
    static func isCapitalized(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        return word.dropFirst() == word.dropFirst().lowercased() && word.count > 1
    }

    /// The dictionaries have the word only capitalised (days, months, places, names), not in
    /// lowercase as well.
    static func isProperNoun(_ spelling: String, in lexicons: [Lexicon]) -> Bool {
        guard isCapitalized(spelling) else { return false }
        let lower = spelling.lowercased()
        return !lexicons.contains { $0.lookup(lower).contains { $0.spelling == lower } }
    }

    static func isAcronym(_ spelling: String, typed: String) -> Bool {
        spelling.count > 1 && spelling == spelling.uppercased() && spelling != typed
    }
}
