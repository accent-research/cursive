import Foundation

extension LearnedWords {
    /// Whether `word` is a likely typo of a common word: the same letters with different
    /// punctuation ("dont" for "don't"); one letter added, missing, changed or swapped; or
    /// two letters each replaced by a neighbouring key ("spaxr" for "space").
    /// Only lowercase dictionary words count, so names don't make words look like typos.
    public static func isNearMiss(_ word: String, lexicon: Lexicon) -> Bool {
        guard let key = LexiconFormat.key(for: word) else { return false }
        return TrieEditWalker.walk(
            key: key, in: lexicon, neighbours: neighbours, minFrequency: commonFrequency
        ) { node, _ in
            lexicon.entries(of: node).contains {
                $0.frequency >= commonFrequency && $0.spelling == $0.spelling.lowercased() && $0.spelling != word
            }
        }
    }

    /// Each letter's neighbouring keys on the layout in use (letters as 0–25; see
    /// `TypingLayout`).
    static var neighbours: [[UInt8]] {
        TypingLayout.neighbours
    }
}
