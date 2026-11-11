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

    private static func quoteCount(inParagraphOf text: String) -> Int {
        let paragraph = text.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        return paragraph.count { $0 == "\"" }
    }
}
