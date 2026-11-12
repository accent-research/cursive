import Foundation

/// The suggestions bar's state after a swipe: the word that was inserted and the decoder's
/// other candidates, shown as three slots (alternative · inserted word · alternative, like
/// the system keyboard's bar). Tapping an alternative replaces the inserted word.
public nonisolated struct SwipeSuggestions: Equatable, Sendable {
    /// How shift was applied to the swiped word, so a replacement gets the same treatment.
    public enum Casing: Equatable, Sendable {
        case asIs
        case capitalized
        case upper

        public func apply(to word: String) -> String {
            switch self {
            case .asIs: word
            case .capitalized: word.prefix(1).uppercased() + word.dropFirst()
            case .upper: word.uppercased()
            }
        }
    }

    public struct Slot: Equatable, Sendable {
        public var word: String
        /// The word currently in the text.
        public var isCurrent: Bool

        public init(word: String, isCurrent: Bool) {
            self.word = word
            self.isCurrent = isCurrent
        }
    }

    public static let slotCount = 3

    /// The word in the text, as inserted (casing applied).
    public private(set) var current: String
    /// The decoder's candidates, best first, without casing.
    public let candidates: [String]
    public let casing: Casing

    public init?(candidates: [String], casing: Casing) {
        guard let first = candidates.first else { return nil }
        self.candidates = candidates
        self.casing = casing
        current = casing.apply(to: first)
    }

    /// The same suggestions with the best candidate moved behind the runner-up: for a word
    /// the user just deleted and swiped again into the same word. Nil without a runner-up.
    public func passingOverFirst() -> SwipeSuggestions? {
        let rest = candidates.dropFirst().filter { $0.lowercased() != candidates[0].lowercased() }
        guard let runnerUp = rest.first else { return nil }
        return SwipeSuggestions(
            candidates: [runnerUp, candidates[0]] + rest.dropFirst(), casing: casing
        )
    }

    /// Alternatives (cased, distinct, not the current word), best first.
    public var alternatives: [String] {
        var seen: Set<String> = [current]
        return candidates.map { casing.apply(to: $0) }.filter { seen.insert($0).inserted }
    }

    /// Left: best alternative · centre: the current word · right: next alternative.
    public var slots: [Slot?] {
        let others = alternatives
        return [
            others.first.map { Slot(word: $0, isCurrent: false) },
            Slot(word: current, isCurrent: true),
            others.dropFirst().first.map { Slot(word: $0, isCurrent: false) },
        ]
    }

    /// What to do to swap the current word for `word`: delete this many characters before
    /// the cursor, then insert the new word. Nil if `textBeforeCursor` no longer ends with
    /// the current word (the user moved on or edited it), or nothing would change.
    public func replacement(with word: String, textBeforeCursor: String) -> (deleteCount: Int, insert: String)? {
        guard word != current, textBeforeCursor.hasSuffix(current) else { return nil }
        return (current.count, word)
    }

    /// The decoder's spelling (without casing) of a word shown in the bar, if it's one of
    /// the candidates.
    public func spelling(of shown: String) -> String? {
        candidates.first { casing.apply(to: $0) == shown }
    }

    /// Records that `word` replaced the current word.
    public mutating func didReplace(with word: String) {
        current = word
    }

    /// Whether the bar still describes the text: the cursor sits right after the word.
    public func isStillCurrent(textBeforeCursor: String) -> Bool {
        textBeforeCursor.hasSuffix(current)
    }
}
