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
        /// Shown in quotes: typed as is, not a word the dictionaries know.
        public var isQuoted: Bool

        public init(word: String, isCurrent: Bool, isQuoted: Bool = false) {
            self.word = word
            self.isCurrent = isCurrent
            self.isQuoted = isQuoted
        }
    }

    public static let slotCount = 3

    /// The word in the text, as inserted (casing applied).
    public private(set) var current: String
    /// The decoder's candidates, best first, without casing.
    public let candidates: [String]
    public let casing: Casing
    /// Keep the uncased top candidate in the bar when swipe-up capitalization forced Title Case.
    public var includeUncasedCurrent = false
    /// Each candidate's swipe score without the context term (`SwipeDecoderEngine.lastSwipeScores`),
    /// for pair decoding; empty if unknown.
    public var swipeScores: [String: Double] = [:]

    public init?(candidates: [String], casing: Casing, includeUncasedCurrent: Bool = false) {
        guard let first = candidates.first else { return nil }
        self.candidates = candidates
        self.casing = casing
        self.includeUncasedCurrent = includeUncasedCurrent
        current = casing.apply(to: first)
    }

    /// The same suggestions with the best candidate moved behind the runner-up: for a word
    /// the user just deleted and swiped again into the same word. Nil without a runner-up.
    public func passingOverFirst() -> SwipeSuggestions? {
        let rest = candidates.dropFirst().filter { $0.lowercased() != candidates[0].lowercased() }
        guard let runnerUp = rest.first else { return nil }
        var passed = SwipeSuggestions(
            candidates: [runnerUp, candidates[0]] + rest.dropFirst(),
            casing: casing,
            includeUncasedCurrent: includeUncasedCurrent
        )
        passed?.swipeScores = swipeScores
        return passed
    }

    /// Alternatives (cased, distinct, not the current word), best first.
    public var alternatives: [String] {
        var seen: Set<String> = [current]
        var result: [String] = []
        if includeUncasedCurrent, let first = candidates.first, seen.insert(first).inserted {
            result.append(first)
        }
        for candidate in candidates {
            let cased = casing.apply(to: candidate)
            if seen.insert(cased).inserted {
                result.append(cased)
            }
        }
        return Self.withoutAbbreviationVariants(result, shown: [current])
    }

    /// `words` without extra spellings of an abbreviation (user, 2026-11-12: "am", "AM" and
    /// "A.M." filled the bar). Spellings with the same letters, ignoring case and periods, of
    /// which one has periods, count as one: shown are the first of them (from `shown`, then
    /// `words`) and, if that has no periods, the first with periods ("am" · "A.M.", "us" ·
    /// "U.S."). Words without a period form keep their variants ("john" · "John").
    public static func withoutAbbreviationVariants(_ words: [String], shown: [String]) -> [String] {
        func letters(_ word: String) -> String {
            word.lowercased().replacingOccurrences(of: ".", with: "")
        }
        let abbreviated = Set((shown + words).filter { $0.contains(".") }.map(letters))
        var shownGroups: [String: Bool] = [:] // letters → a period form is shown
        for word in shown where abbreviated.contains(letters(word)) {
            shownGroups[letters(word), default: false] = shownGroups[letters(word), default: false]
                || word.contains(".")
        }
        return words.filter { word in
            let group = letters(word)
            guard abbreviated.contains(group) else { return true }
            switch shownGroups[group] {
            case nil:
                shownGroups[group] = word.contains(".")
                return true
            case false? where word.contains("."):
                shownGroups[group] = true
                return true
            default:
                return false
            }
        }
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

    /// The alternatives the three slots have no room for, best first: the bar scrolls to them
    /// after a swipe (user, 2026-11-19: "pie" lost to "poor" and "pour" on the same shape).
    public var moreSlots: [Slot] {
        alternatives.dropFirst(2).map { Slot(word: $0, isCurrent: false) }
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
        candidates.first { casing.apply(to: $0) == shown } ?? candidates.first { $0 == shown }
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
