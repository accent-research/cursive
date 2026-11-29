import Foundation

/// Decoding swipes in pairs (design-notes item 23; user, 2026-11-18): when a swipe follows a
/// swiped word, the pairs of their candidates are scored together, and the first word changes
/// when another pair wins by more than a margin. Measured on FUTO's public data
/// (`training/cursive_train/pairs.py`): at 1 nat, first-word top-1 +0.4 points on swipe-1,
/// changing ~0.4 % of first words.
public extension SwipeDecoderEngine {
    struct PairRevision: Equatable, Sendable {
        /// The first word's new spelling and the second's, as the dictionary spells them.
        public var first: String
        public var second: String
        /// How far the new pair beats the best pair keeping the first word, in nats.
        public var gain: Double
    }

    /// The margin a pair must win by, from Correction strength (proposed from the measured
    /// trade-off, 2026-11-17: Cautious 2.0, Balanced 1.0, Eager 0.5).
    static func pairMargin(for strength: CorrectionStrength) -> Double {
        switch strength {
        case .cautious: 2.0
        case .balanced: 1.0
        case .eager: 0.5
        }
    }

    /// The pair to use instead, if one beats keeping `firstWord` by more than `margin`.
    /// `first` and `second` are `lastSwipeScores` of the two swipes; `before` the sentence's
    /// words before the first. Scored as the single-word ranking does (learned pairs blended in,
    /// the context floor), so the user's own use counts.
    ///
    /// Exact pruning (item 19, 2026-11-19: 3.3 ms a swipe on the phone, scoring 16 × 16 pairs
    /// with the context model): a first word is paired with every second word only if it could
    /// still win, its swipe and context scores plus the best second word's swipe score (context
    /// only lowers a score: its terms are at most 0) beating both the best so far and keeping
    /// the word by the margin. The result is the same as scoring every pair (`pruning: false`).
    func revisePair(
        first: [String: Double], firstWord: String, second: [String: Double], before: [String], margin: Double,
        pruning: Bool = true
    ) -> PairRevision? {
        guard let contextModel, !first.isEmpty, !second.isEmpty else { return nil }
        let alpha = CTCBeamSearch.Parameters.withContextModel.alpha
        guard let kept = first.keys.first(where: { $0 == firstWord })
            ?? first.keys.first(where: { $0.lowercased() == firstWord.lowercased() })
        else { return nil }
        let unigrams = unigramTable
        let phrases = phraseTable
        let session = sessionCache
        func context(_ words: [String], after: [String]) -> [Double] {
            Self.blendPersonalContext(
                model: contextModel, unigrams: unigrams, phrases: phrases, session: session,
                candidates: words, after: after
            ).map { alpha * ContextScore.swipeScore(Double($0)) }
        }
        let firstWords = Array(first.keys)
        let secondWords = Array(second.keys)
        let firstTerms = context(firstWords, after: before)
        func bestSecond(after word: String) -> (String, Double) {
            let terms = context(secondWords, after: before + [word])
            var best = (secondWords[0], -Double.infinity)
            for (index, word) in secondWords.enumerated() {
                let total = (second[word] ?? -.infinity) + terms[index]
                if total > best.1 || (total == best.1 && word < best.0) {
                    best = (word, total)
                }
            }
            return best
        }
        guard let keptIndex = firstWords.firstIndex(of: kept) else { return nil }
        let keptSecond = bestSecond(after: kept)
        let keep = (first[kept] ?? -.infinity) + firstTerms[keptIndex] + keptSecond.1
        var best: PairRevision?
        var bestTotal = keep
        let bestSecondSwipe = second.values.max() ?? -.infinity
        for (index, word) in firstWords.enumerated() where word.lowercased() != kept.lowercased() {
            let head = (first[word] ?? -.infinity) + firstTerms[index]
            if pruning, head + bestSecondSwipe <= max(bestTotal, keep + margin) {
                continue
            }
            let next = bestSecond(after: word)
            let total = (first[word] ?? -.infinity) + firstTerms[index] + next.1
            if total > bestTotal {
                bestTotal = total
                best = PairRevision(first: word, second: next.0, gain: total - keep)
            }
        }
        guard let best, best.gain > margin else { return nil }
        return best
    }
}
