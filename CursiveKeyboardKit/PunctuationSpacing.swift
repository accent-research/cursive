import Foundation

/// Where automatic spaces go around punctuation next to swiped words: opening quotes and
/// brackets start a new word (a space before them after a swiped word), closing ones end the
/// word before them (no space before, and a space before the next swiped word).
public nonisolated enum PunctuationSpacing {
    public enum Role: Equatable, Sendable {
        case opening
        case closing
        case other
    }

    static let opening: Set<Character> = ["(", "[", "{", "“", "«", "„", "‹", "‚", "⟨", "¡", "¿"]
    static let closing: Set<Character> = [")", "]", "}", "”", "»", "›", "⟩"]
    /// Punctuation after which a swiped word gets a space ("word," + swipe → "word, next").
    static let endsClause: Set<Character> = [
        ".", ",", "!", "?", ";", ":", "،", "؛", "؟", "۔", "։", "՞", "՜", "՛", "·", "।", "॥",
    ]
    static let sentenceTerminators: Set<Character> = [".", "!", "?", "؟", "۔", "։", "।"]
    /// Symbols that start a token after a swiped word or deferred post-punctuation space.
    static let leadingWordSymbols: Set<Character> = ["§", "№", "¶", "@", "#", "&", "•"]

    /// The role of `char` typed after `text`. A straight double quote opens when the current
    /// paragraph has an even number of them so far, and closes otherwise.
    public static func role(of char: String, after text: String) -> Role {
        guard char.count == 1, let character = char.first else { return .other }
        if character == "“" {
            let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            return paragraph.count { $0 == "„" } > paragraph.count { $0 == "“" } ? .closing : .opening
        }
        if opening.contains(character) {
            return .opening
        }
        if closing.contains(character) {
            return .closing
        }
        if character == "\"" {
            return quoteCount(inParagraphOf: text).isMultiple(of: 2) ? .opening : .closing
        }
        return .other
    }

    /// Whether a swiped word inserted after `text` needs a space first.
    public static func needsSpaceBeforeWord(after text: String) -> Bool {
        guard let last = text.last else { return false }
        if last.isLetter || last.isNumber || endsClause.contains(last) {
            return true
        }
        return role(of: String(last), after: String(text.dropLast())) == .closing
    }

    /// Whether typing `char` after a swiped word or deferred post-punctuation space should
    /// insert a space before `char` (letters, digits, currency, opening delimiters/quotes,
    /// prefix symbols such as `§`/`№`/`@`/`#`/`&`, or emoji).
    public static func startsNewToken(_ char: String, after text: String) -> Bool {
        guard let first = char.first else { return false }
        if first.isLetter || first.isNumber || first.isCurrencySymbol || leadingWordSymbols.contains(first) {
            return true
        }
        if role(of: char, after: text) == .opening || char == "‘" {
            return true
        }
        return char.unicodeScalars.contains {
            $0.properties.isEmojiPresentation || ($0.properties.isEmoji && !$0.isASCII)
        }
    }

    /// Double quotes so far in the current paragraph, straight or curly (smart punctuation
    /// turns straight ones curly as they're typed).
    private static func quoteCount(inParagraphOf text: String) -> Int {
        let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        return paragraph.count { $0 == "\"" || $0 == "“" || $0 == "”" }
    }

    /// A closing bracket or quote, straight or curly, that can end a word ("(see this)",
    /// "“hi”", "dogs'").
    public static func closesWord(_ char: Character) -> Bool {
        closing.contains(char) || char == "\"" || char == "'" || char == "’"
    }

    /// The text ends a sentence: `. ! ?`, perhaps followed by closing quotes or brackets
    /// ('really?' or '"done."'), so a word swiped next starts a sentence.
    public static func endsSentence(_ text: String) -> Bool {
        var rest = Substring(text)
        while let last = rest.last,
              closing.contains(last) || last == "\"" || last == "'" || last == "’"
              || (last == "“" && rest.contains("„"))
        {
            rest = rest.dropLast()
        }
        guard let last = rest.last, sentenceTerminators.contains(last) else { return false }
        return last != "." || abbreviation(endingWith: rest) == nil
    }

    /// What a period after an abbreviation means. One table, three groups (user, 2026-11-20:
    /// one rule, no overlapping exceptions):
    /// - `title` (2026-11-12, capital since 2026-11-20): a name follows. The next word gets a
    ///   capital, but the sentence goes on (the decoder's context, the learner).
    /// - `midSentence` (2026-11-12): Latin and other abbreviations used inside a sentence, and
    ///   A.M./P.M. (the user's choice, though they often end one). No capital; the sentence
    ///   goes on.
    /// - Not in the table: the period ends the sentence, as after any word. That's "etc.",
    ///   "Jr." and "Inc.", which often end one, and "rev.", "gen." and "col.", everyday words
    ///   (revision, generation, column) more than titles (2026-11-19).
    public enum Abbreviation: Sendable {
        case title, midSentence
    }

    /// The abbreviations with a group, lowercase, with their periods.
    public static let abbreviations: [String: Abbreviation] = {
        let titles = [
            "mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "mt.", "hon.", "gov.", "sen.", "rep.",
            "capt.", "lt.", "sgt.", "cpl.", "pvt.", "adm.", "cmdr.", "supt.", "messrs.",
        ]
        let midSentence = ["e.g.", "i.e.", "vs.", "cf.", "viz.", "ca.", "approx.", "esp.", "incl.", "a.m.", "p.m."]
        return Dictionary(uniqueKeysWithValues: titles.map { ($0, Abbreviation.title) }
            + midSentence.map { ($0, Abbreviation.midSentence) })
    }()

    /// The next word takes a capital (with automatic capitals by sentence): after a sentence
    /// ends, or after a title.
    public static func capitalizesNextWord(after text: String) -> Bool {
        endsSentence(text) || abbreviation(endingWith: Substring(text)) == .title
    }

    /// The group of the abbreviation the text ends with, if it's in the table.
    static func abbreviation(endingWith text: Substring) -> Abbreviation? {
        abbreviations[trailingAbbreviation(text)]
    }

    /// The text's last word with its periods, lowercased ("talk to Mr." → "mr.").
    private static func trailingAbbreviation(_ text: Substring) -> String {
        String(text.reversed().prefix { $0.isLetter || $0 == "." }.reversed()).lowercased()
    }

    /// Where the current sentence starts in `text`: after the last line break or sentence
    /// end. A period inside a word ("e.g.") or after a title or mid-sentence abbreviation isn't one.
    public static func sentenceStart(in text: String) -> String.Index {
        var index = text.endIndex
        while index > text.startIndex {
            index = text.index(before: index)
            let char = text[index]
            if char == "\n" {
                return text.index(after: index)
            }
            guard sentenceTerminators.contains(char) else { continue }
            let next = text.index(after: index)
            if next < text.endIndex, text[next].isLetter {
                continue
            }
            if endsSentence(String(text[...index])) {
                return next
            }
        }
        return text.startIndex
    }

    // MARK: - Smart punctuation

    /// What smart punctuation does with `char` typed after `text`: delete this many
    /// characters before the cursor, then insert this instead. Nil: type it as is.
    /// "--" → "—", "..." → "…", straight quotes → language-appropriate curly/guillemet quotes.
    public static func smartReplacement(
        for char: String, after text: String, dashes: Bool, quotes: Bool,
        language: KeyboardLanguage = .enUS
    ) -> (deleteCount: Int, insert: String)? {
        switch char {
        case "-" where dashes && text.hasSuffix("-") && !text.hasSuffix("--"):
            return (1, "—")
        case "." where dashes && text.hasSuffix("..") && !text.hasSuffix("..."):
            return (2, "…")
        case "\"" where quotes:
            return (0, doubleQuoteReplacement(after: text, language: language))
        case "'" where quotes:
            return (0, singleQuoteReplacement(after: text, language: language))
        default:
            return nil
        }
    }

    private static func doubleQuoteReplacement(after text: String, language: KeyboardLanguage) -> String {
        let pair = language.doubleQuotes
        if pair == ("“", "”") {
            return role(of: "\"", after: text) == .opening ? pair.opening : pair.closing
        }
        let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        let openCount = paragraph.count { String($0) == pair.opening }
        let closeCount = paragraph.count { String($0) == pair.closing }
        let straightCount = paragraph.count { $0 == "\"" }
        return openCount <= closeCount && straightCount.isMultiple(of: 2) ? pair.opening : pair.closing
    }

    private static func singleQuoteReplacement(after text: String, language: KeyboardLanguage) -> String {
        let pair = language.singleQuotes
        let opensQuote = text.last.map {
            $0.isWhitespace || opening.contains($0) || String($0) == pair.opening
        } ?? true
        if opensQuote {
            return pair.opening
        }
        if pair != ("‘", "’") {
            let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
            let openCount = paragraph.count { String($0) == pair.opening }
            let closeCount = paragraph.count { String($0) == pair.closing }
            if openCount > closeCount {
                return pair.closing
            }
        }
        return "’"
    }
}
