import Foundation

/// The word just before the cursor, at the moment the user finishes it (space, return,
/// punctuation, or the next swipe), for learning.
public nonisolated struct FinishedWord: Equatable, Sendable {
    public var word: String
    /// Nothing but whitespace since the start of the text or the last . ! ? or newline, so a
    /// leading capital probably came from shift.
    public var atSentenceStart: Bool

    public static func isWordCharacter(_ char: Character) -> Bool {
        char.isLetter || char.isNumber || char == "'" || char == "’" || char == "-"
            || char == "׳" || char == "״"
            || char.unicodeScalars.contains { (0x0900 ... 0x0963).contains($0.value) }
            || char.unicodeScalars.contains { (0x0E01 ... 0x0E4E).contains($0.value) }
    }

    /// The last `count` words of `text` (oldest first), ignoring spaces and punctuation
    /// between and after them. Used to check that a word waiting to be learned is still
    /// there, unedited, once the next word is finished.
    public static func lastWords(in text: String, count: Int) -> [String] {
        var words: [String] = []
        var rest = Substring(text)
        while words.count < count {
            while let last = rest.last, !isWordCharacter(last) {
                rest.removeLast()
            }
            guard !rest.isEmpty else { break }
            let start = rest.lastIndex { !isWordCharacter($0) }.map { rest.index(after: $0) } ?? rest.startIndex
            if let word = FinishedWord(textBeforeCursor: String(rest[start...]))?.word {
                words.insert(word, at: 0)
            }
            rest = rest[..<start]
        }
        return words
    }

    /// Nil if the text doesn't end in a word (it ends in a space or punctuation already).
    public init?(textBeforeCursor text: String) {
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            guard Self.isWordCharacter(text[previous]) else { break }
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
        atSentenceStart = before.isEmpty || before.last == "\n" || PunctuationSpacing.endsSentence(before)
    }
}

/// The word the cursor is in or touching, for tap-typing suggestions: its letters before the
/// cursor (`head`) and after it (`tail`). Tapping into an earlier word puts the cursor at its
/// start, middle or end, and the bar should be about that word, not the one before it.
public nonisolated struct WordAtCursor: Equatable, Sendable {
    public var head: String
    public var tail: String

    public var word: String {
        head + tail
    }

    public init(head: String, tail: String = "") {
        self.head = head
        self.tail = tail
    }

    /// Nil unless a letter is right next to the cursor (on either side) and the word has one.
    public init?(before: String, after: String) {
        head = String(before.reversed().prefix(while: FinishedWord.isWordCharacter).reversed())
        tail = String(after.prefix(while: FinishedWord.isWordCharacter))
        guard head.last?.isLetter == true || tail.first?.isLetter == true,
              (head + tail).contains(where: \.isLetter)
        else { return nil }
    }

    /// The text after the cursor starts with a word, so the cursor isn't where a new word goes.
    public static func startsWord(_ after: String) -> Bool {
        after.first.map(FinishedWord.isWordCharacter) ?? false
    }
}
