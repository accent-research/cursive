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

    struct SentenceEndRevision: Equatable, Sendable {
        /// The revised spelling for the just-swiped word.
        public var word: String
        /// Score improvement over keeping `currentWord`, in nats.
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

    /// Rescores `candidates` of a just-swiped word when sentence-ending punctuation is typed after
    /// it, adding `log P(end | before, word)` when the context model provides it.
    func reviseForSentenceEnd(
        candidates: [String: Double],
        currentWord: String,
        before: [String],
        margin: Double
    ) -> SentenceEndRevision? {
        guard let contextModel, !candidates.isEmpty,
              let kept = candidates.keys.first(where: { $0 == currentWord })
              ?? candidates.keys.first(where: { $0.lowercased() == currentWord.lowercased() }),
              contextModel.endOfSentenceLogProbability(after: before + [kept]) != nil
        else { return nil }
        let alpha = CTCBeamSearch.Parameters.withContextModel.alpha
        let words = Array(candidates.keys)
        let contextTerms = Self.blendPersonalContext(
            model: contextModel, unigrams: unigramTable, phrases: phraseTable, session: sessionCache,
            candidates: words, after: before
        )
        func score(at index: Int, word: String) -> Double {
            let wordScore = alpha * ContextScore.swipeScore(Double(contextTerms[index]))
            let endLP = contextModel.endOfSentenceLogProbability(after: before + [word]).map(Double.init)
                ?? ContextScore.swipeFloor
            let endScore = alpha * ContextScore.swipeScore(endLP)
            return (candidates[word] ?? -.infinity) + wordScore + endScore
        }
        guard let keptIndex = words.firstIndex(of: kept) else { return nil }
        let keep = score(at: keptIndex, word: kept)
        var best: SentenceEndRevision?
        var bestTotal = keep
        for (index, word) in words.enumerated() where word.lowercased() != kept.lowercased() {
            let total = score(at: index, word: word)
            if total > bestTotal || (total == bestTotal && best.map { word < $0.word } ?? false) {
                bestTotal = total
                best = SentenceEndRevision(word: word, gain: total - keep)
            }
        }
        guard let best, best.gain > margin else { return nil }
        return best
    }

    /// Cross-modality `swipe → tap` look-ahead revision (`T1.3`): rescores a preceding swiped
    /// word's `swipeScores` against the following tapped word's noisy-channel `nextWordOptions`,
    /// using the same personal context blending and exact upper-bound pruning as `revisePair`.
    func reviseSwipeBeforeTap(
        first: [String: Double],
        firstWord: String,
        nextOptions: [(word: String, channel: Float)],
        before: [String],
        margin: Double
    ) -> SentenceEndRevision? {
        guard let contextModel else { return nil }
        return Self.reviseSwipeBeforeTap(
            first: first, firstWord: firstWord, nextOptions: nextOptions, before: before, margin: margin,
            contextModel: contextModel, unigrams: unigramTable, phrases: phraseTable, session: sessionCache
        )
    }

    nonisolated static func reviseSwipeBeforeTap( // swiftlint:disable:this function_parameter_count
        first: [String: Double],
        firstWord: String,
        nextOptions: [(word: String, channel: Float)],
        before: [String],
        margin: Double,
        contextModel: any ContextModel,
        unigrams: UserUnigramTable = .empty,
        phrases: PhraseTable = .empty,
        session: SessionCache = .empty
    ) -> SentenceEndRevision? {
        guard !first.isEmpty, !nextOptions.isEmpty,
              let kept = first.keys.first(where: { $0 == firstWord })
                ?? first.keys.first(where: { $0.lowercased() == firstWord.lowercased() })
        else { return nil }
        let alpha = CTCBeamSearch.Parameters.withContextModel.alpha
        let firstWords = Array(first.keys)
        let firstTerms = blendPersonalContext(
            model: contextModel, unigrams: unigrams, phrases: phrases, session: session,
            candidates: firstWords, after: before
        ).map { alpha * ContextScore.swipeScore(Double($0)) }
        let nextWords = nextOptions.map(\.word)
        let bestNextChannel = Double(nextOptions.map(\.channel).max() ?? 0)
        func nextTerm(after word: String) -> Double {
            let probs = blendPersonalContext(
                model: contextModel, unigrams: unigrams, phrases: phrases, session: session,
                candidates: nextWords, after: before + [word]
            )
            var best = -Double.infinity
            for idx in nextOptions.indices {
                let total = Double(nextOptions[idx].channel) + alpha * ContextScore.swipeScore(Double(probs[idx]))
                if total > best { best = total }
            }
            return best
        }
        guard let keptIndex = firstWords.firstIndex(of: kept) else { return nil }
        let keep = (first[kept] ?? -.infinity) + firstTerms[keptIndex] + nextTerm(after: kept)
        var best: SentenceEndRevision?
        var bestTotal = keep
        for (index, word) in firstWords.enumerated() where word.lowercased() != kept.lowercased() {
            let head = (first[word] ?? -.infinity) + firstTerms[index]
            if head + bestNextChannel <= max(bestTotal, keep + margin) {
                continue
            }
            let total = head + nextTerm(after: word)
            if total > bestTotal || (total == bestTotal && best.map { word < $0.word } ?? false) {
                bestTotal = total
                best = SentenceEndRevision(word: word, gain: total - keep)
            }
        }
        guard let best, best.gain > margin else { return nil }
        return best
    }
}
