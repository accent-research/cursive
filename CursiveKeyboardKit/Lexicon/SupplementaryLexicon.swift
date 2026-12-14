import Foundation

/// In-memory view of iOS's `UILexicon` (Contacts names and Text Replacements), kept strictly in
/// RAM for the active keyboard process (`docs/privacy.md`).
public nonisolated struct SupplementaryLexicon: Equatable, Sendable {
    public static let maxWords = 5000

    public struct Entry: Equatable, Sendable {
        public var userInput: String
        public var documentText: String

        public init(userInput: String, documentText: String) {
            self.userInput = userInput
            self.documentText = documentText
        }
    }

    public struct Replacement: Equatable, Sendable {
        public var shortcut: String
        public var replacement: String
    }

    public static let empty = SupplementaryLexicon(entries: [])

    public let words: [String]
    public let wordSet: Set<String>
    private let lowercasedWordSet: Set<String>
    public let exactReplacements: [String: String]
    public let lowercasedReplacements: [String: String]
    public let maxShortcutLength: Int

    public var isEmpty: Bool {
        words.isEmpty && exactReplacements.isEmpty
    }

    public init(entries: [Entry]) {
        var collectedWords: [String] = []
        var seenWords = Set<String>()
        var exact: [String: String] = [:]
        var lower: [String: String] = [:]
        var maxLength = 0

        for entry in entries {
            let input = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty, !entry.documentText.isEmpty else { continue }
            if entry.userInput == entry.documentText {
                Self.appendContactWords(from: input, into: &collectedWords, seen: &seenWords)
            } else {
                exact[input] = entry.documentText
                let lowered = input.lowercased()
                if lower[lowered] == nil {
                    lower[lowered] = entry.documentText
                }
                maxLength = max(maxLength, input.count)
            }
        }

        words = collectedWords
        wordSet = seenWords
        lowercasedWordSet = Set(collectedWords.map { $0.lowercased() })
        exactReplacements = exact
        lowercasedReplacements = lower
        maxShortcutLength = maxLength
    }

    private static func appendContactWords(
        from text: String,
        into collected: inout [String],
        seen: inout Set<String>
    ) {
        guard collected.count < maxWords else { return }
        for part in text.split(whereSeparator: \.isWhitespace) {
            let word = String(part)
            guard LearnedWords.isLearnable(word), seen.insert(word).inserted else { continue }
            collected.append(word)
            if collected.count >= maxWords { return }
        }
    }

    public func containsWord(_ word: String) -> Bool {
        wordSet.contains(word) || lowercasedWordSet.contains(word.lowercased())
    }

    public func replacement(forTextBeforeCursor before: String) -> Replacement? {
        guard !exactReplacements.isEmpty, let last = before.last, !last.isWhitespace else { return nil }
        let token = String(before.reversed().prefix { !$0.isWhitespace }.reversed())
        if token.count <= maxShortcutLength, let hit = lookup(token) {
            return hit
        }
        let word = String(token.reversed().prefix { FinishedWord.isWordCharacter($0) }.reversed())
        guard !word.isEmpty, word.count < token.count, word.count <= maxShortcutLength else { return nil }
        return lookup(word)
    }

    private func lookup(_ slice: String) -> Replacement? {
        if let target = exactReplacements[slice] {
            return Replacement(shortcut: slice, replacement: target)
        }
        if let target = lowercasedReplacements[slice.lowercased()] {
            return Replacement(shortcut: slice, replacement: target)
        }
        return nil
    }
}
