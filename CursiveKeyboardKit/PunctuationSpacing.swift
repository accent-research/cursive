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

    static let opening: Set<Character> = ["(", "[", "{", "“"]
    static let closing: Set<Character> = [")", "]", "}", "”"]
    /// Punctuation after which a swiped word gets a space ("word," + swipe → "word, next").
    static let endsClause: Set<Character> = [".", ",", "!", "?", ";", ":"]

    /// The role of `char` typed after `text`. A straight double quote opens when the current
    /// paragraph has an even number of them so far, and closes otherwise.
    public static func role(of char: String, after text: String) -> Role {
        guard char.count == 1, let character = char.first else { return .other }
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
        while let last = rest.last, closing.contains(last) || last == "\"" || last == "'" || last == "’" {
            rest = rest.dropLast()
        }
        guard let last = rest.last, ".!?".contains(last) else { return false }
        return last != "." || !endsWithMidSentenceAbbreviation(rest)
    }

    /// Abbreviations that hardly ever end a sentence (user, 2026-11-12): titles before a name,
    /// and Latin and other abbreviations used mid-sentence, and A.M./P.M. (user's choice,
    /// though they often end a sentence). Ones that often do end a sentence ("etc.", "Jr.",
    /// "Inc.") aren't here, nor titles that are also everyday words ending sentences: "rev."
    /// (revision), "gen." (generation), "col." (column) (user, 2026-11-19). Lowercase.
    public static let midSentenceAbbreviations = titles.union([
        "e.g.", "i.e.", "vs.", "cf.", "viz.", "ca.", "approx.", "esp.", "incl.", "a.m.", "p.m.",
    ])

    /// Titles: a name follows, so the next word gets a capital, though the sentence goes on
    /// (user, 2026-11-20). After the others in `midSentenceAbbreviations`, no capital.
    public static let titles: Set<String> = [
        "mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "mt.", "hon.", "gov.", "sen.", "rep.",
        "capt.", "lt.", "sgt.", "cpl.", "pvt.", "adm.", "cmdr.", "supt.", "messrs.",
    ]

    /// The next word takes a capital (with automatic capitals by sentence): after a sentence
    /// ends, or after a title.
    public static func capitalizesNextWord(after text: String) -> Bool {
        endsSentence(text) || endsWithTitle(Substring(text))
    }

    static func endsWithTitle(_ text: Substring) -> Bool {
        titles.contains(trailingAbbreviation(text))
    }

    /// The text ends in one of `midSentenceAbbreviations` (its trailing letters and periods).
    static func endsWithMidSentenceAbbreviation(_ text: Substring) -> Bool {
        midSentenceAbbreviations.contains(trailingAbbreviation(text))
    }

    /// The text's last word with its periods, lowercased ("talk to Mr." → "mr.").
    private static func trailingAbbreviation(_ text: Substring) -> String {
        String(text.reversed().prefix { $0.isLetter || $0 == "." }.reversed()).lowercased()
    }

    /// Where the current sentence starts in `text`: after the last line break or sentence
    /// end. A period inside a word ("e.g.") or after a mid-sentence abbreviation isn't one.
    public static func sentenceStart(in text: String) -> String.Index {
        var index = text.endIndex
        while index > text.startIndex {
            index = text.index(before: index)
            let char = text[index]
            if char == "\n" {
                return text.index(after: index)
            }
            guard ".!?".contains(char) else { continue }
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
    /// "--" → "—", "..." → "…", straight quotes → curly ones (“ ” ‘ ’).
    public static func smartReplacement(
        for char: String, after text: String, dashes: Bool, quotes: Bool
    ) -> (deleteCount: Int, insert: String)? {
        switch char {
        case "-" where dashes && text.hasSuffix("-") && !text.hasSuffix("--"):
            return (1, "—")
        case "." where dashes && text.hasSuffix("..") && !text.hasSuffix("..."):
            return (2, "…")
        case "\"" where quotes:
            return (0, role(of: char, after: text) == .opening ? "“" : "”")
        case "'" where quotes:
            // Opening after a space, the start, or an opening bracket or quote; otherwise an
            // apostrophe or a closing quote.
            let opensQuote = text.last.map { $0.isWhitespace || opening.contains($0) || $0 == "‘" } ?? true
            return (0, opensQuote ? "‘" : "’")
        default:
            return nil
        }
    }
}
