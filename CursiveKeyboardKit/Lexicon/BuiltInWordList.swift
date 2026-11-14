import Foundation

/// The built-in dictionary as an alphabetical, searchable list, for the app's Built-in
/// dictionary page (user, 2026-11-14: see what's there before adding a word).
public nonisolated struct BuiltInWordList: Sendable {
    /// Every spelling, alphabetical by its folded form.
    public let words: [String]
    /// `words` folded (see `fold`), in the same order.
    private let folded: [String]

    public init(lexicon: Lexicon) {
        self.init(spellings: lexicon.allEntries().map(\.spelling))
    }

    init(spellings: [String]) {
        let keys: [String] = spellings.map(Self.fold)
        let order: [Int] = spellings.indices.sorted { (lhs: Int, rhs: Int) -> Bool in
            keys[lhs] == keys[rhs] ? spellings[lhs] < spellings[rhs] : keys[lhs] < keys[rhs]
        }
        words = order.map { spellings[$0] }
        folded = order.map { keys[$0] }
    }

    /// Lowercase letters and digits only, accents dropped: "Don't" and "dont" match, as do
    /// "built-in" and "builtin", "café" and "cafe".
    public static func fold(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Words containing `query` (folded), those starting with it first; everything for an
    /// empty query.
    public func matches(_ query: String) -> [String] {
        let needle = Self.fold(query)
        guard !needle.isEmpty else { return words }
        var starting: [String] = []
        var containing: [String] = []
        for (index, key) in folded.enumerated() where key.contains(needle) {
            if key.hasPrefix(needle) {
                starting.append(words[index])
            } else {
                containing.append(words[index])
            }
        }
        return starting + containing
    }
}
