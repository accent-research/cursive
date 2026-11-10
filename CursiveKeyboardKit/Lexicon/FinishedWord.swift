import Foundation

/// The word just before the cursor, at the moment the user finishes it (space, return,
/// punctuation, or the next swipe), for learning.
public nonisolated struct FinishedWord: Equatable, Sendable {
    public var word: String
    /// Nothing but whitespace since the start of the text or the last . ! ? or newline, so a
    /// leading capital probably came from shift.
    public var atSentenceStart: Bool

    /// Nil if the text doesn't end in a word (it ends in a space or punctuation already).
    public init?(textBeforeCursor text: String) {
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            let char = text[previous]
            guard char.isLetter || char.isNumber || char == "'" || char == "’" || char == "-" else { break }
            start = previous
        }
        var word = String(text[start...]).replacingOccurrences(of: "’", with: "'")
        while let first = word.first, first == "'" || first == "-" {
            word.removeFirst()
        }
        while let last = word.last, last == "'" || last == "-" {
            word.removeLast()
        }
        guard word.contains(where: \.isLetter) else { return nil }
        self.word = word
        let before = text[..<start].trimmingCharacters(in: .whitespaces)
        atSentenceStart = before.isEmpty || before.last.map { ".!?\n".contains($0) } == true
    }
}
