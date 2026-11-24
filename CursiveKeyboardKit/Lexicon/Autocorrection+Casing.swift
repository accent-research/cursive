import Foundation

/// Which words automatic correction may touch, by their capitals and whether the dictionaries
/// know them (split from `Autocorrection.swift`).
extension Autocorrection {
    /// Lowercase, or capitalised at a sentence start. Not names mid-sentence, acronyms or
    /// mixed case ("iPhone").
    /// Mixed capitals ("TuEsdsy", a held or slipped shift) and all-capital words of 5 letters or
    /// more are corrected too, their capitals kept (`casedLike`; user, 2026-11-23). Shorter
    /// all-capital words may be acronyms; a capital first letter alone mid-sentence may be a name.
    static func isCorrectableCasing(_ typed: String, atSentenceStart: Bool) -> Bool {
        if typed == typed.lowercased() {
            return true
        }
        if isCapitalized(typed) {
            return atSentenceStart
        }
        if typed == typed.uppercased() {
            return typed.filter(\.isLetter).count >= allCapitalsMinimumLength
        }
        return true
    }

    static let allCapitalsMinimumLength = 5

    /// `word` (a correction of `typed`) with the capitals typed copied onto it, letter by letter
    /// through the edit; a letter added takes its neighbour's case. Capitals the word has of its
    /// own stay ("tuesdsy" → "Tuesday"). "TuEsdsy" → "TuEsday", "DEFINATELY" → "DEFINITELY".
    static func casedLike(_ typed: String, _ word: String) -> String {
        let source = Array(typed), target = Array(word)
        let lowerSource = source.map { Character($0.lowercased()) }
        let lowerTarget = target.map { Character($0.lowercased()) }
        // Edit distance table, then walk back to see which typed letter each word letter came from.
        var cost = Array(repeating: Array(repeating: 0, count: target.count + 1), count: source.count + 1)
        for i in 0 ... source.count {
            cost[i][0] = i
        }
        for j in 0 ... target.count {
            cost[0][j] = j
        }
        for i in stride(from: 1, through: source.count, by: 1) {
            for j in stride(from: 1, through: target.count, by: 1) {
                let substitution = cost[i - 1][j - 1] + (lowerSource[i - 1] == lowerTarget[j - 1] ? 0 : 1)
                cost[i][j] = min(substitution, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
            }
        }
        var from = [Int?](repeating: nil, count: target.count)
        var (i, j) = (source.count, target.count)
        while i > 0, j > 0 {
            let same = lowerSource[i - 1] == lowerTarget[j - 1]
            if cost[i][j] == cost[i - 1][j - 1] + (same ? 0 : 1) {
                from[j - 1] = i - 1
                (i, j) = (i - 1, j - 1)
            } else if cost[i][j] == cost[i][j - 1] + 1 {
                j -= 1
            } else {
                i -= 1
            }
        }
        var lastUpper: Bool?
        var result = ""
        for (index, letter) in target.enumerated() {
            let typedUpper = from[index].map { source[$0].isUppercase }
                ?? lastUpper ?? from[index...].compactMap(\.self).first.map { source[$0].isUppercase } ?? false
            if let mapped = from[index] {
                lastUpper = source[mapped].isUppercase
            }
            result += typedUpper && letter.isLetter ? letter.uppercased() : String(letter)
        }
        return result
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
