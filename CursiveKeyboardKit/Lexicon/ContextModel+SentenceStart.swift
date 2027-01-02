import Foundation

/// Sentence-start (`<s>`) predictions for mid-message sentence breaks (`. ` / `? ` / `! `).
///
/// Keeps `predictions(after: [], limit:)` returning `[]` so empty fields stay quiet while allowing
/// `SwipeDecoderEngine.personalizedSentenceStartPredictions` to combine neural `<s>` starters,
/// n-gram `<s>` bigrams, personal vocabulary, and topical `SessionCache` words once prior text
/// exists in the field.
public extension NGramModel {
    func sentenceStartPredictions(limit: Int) -> [String] {
        guard compact, let lexicon, limit > 0 else { return [] }
        let ranked: [(Int, Float)] = data.withUnsafeBytes { raw in
            let bFrom = u32(raw, bigramStart + 4 * startID)
            let bTo = u32(raw, bigramStart + 4 * startID + 4)
            guard bFrom < bTo else { return [] }
            let ctx = V5Context(zeroth: nil, first: nil, second: startID)
            var candidates: [(Int, Float)] = []
            candidates.reserveCapacity(bTo - bFrom)
            for index in bFrom ..< bTo {
                let wordID = entry(raw, bigramWord, index).word
                guard wordID != startID, wordID != unknownID else { continue }
                let score: Float = if let v5Layout {
                    v5LogScore(raw, wordID, context: ctx, layout: v5Layout)
                } else {
                    logScore(raw, wordID, first: nil, second: startID)
                }
                candidates.append((wordID, score))
            }
            return candidates.sorted { $0.1 > $1.1 }
        }
        var seen = Set<String>()
        var result: [String] = []
        for (wordID, _) in ranked {
            guard let word = lexicon.spelling(atEntry: wordID),
                  seen.insert(word.lowercased()).inserted
            else { continue }
            result.append(word)
            if result.count == limit { break }
        }
        return result
    }
}

public extension NeuralContextModel {
    func sentenceStartPredictions(limit: Int) -> [String] {
        guard limit > 0, let distribution = distribution(after: []) else { return [] }
        let startSlot = vocab.firstWordIndex
        let end = min(distribution.count, vocab.count)
        guard end > startSlot else { return [] }
        var top: [(id: Int, score: Float)] = []
        top.reserveCapacity(limit + 1)
        var cutoff = -Float.infinity
        for index in startSlot ..< end where distribution[index] > cutoff && !vocab.isEmptyWord(at: index) {
            let score = distribution[index]
            let slot = top.firstIndex { $0.score < score } ?? top.count
            top.insert((index, score), at: slot)
            if top.count > limit {
                top.removeLast()
            }
            if top.count == limit {
                cutoff = top[limit - 1].score
            }
        }
        return top.map { vocab.word(at: $0.id) }
    }
}

public extension BlendedContextModel {
    func sentenceStartPredictions(limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let poolLimit = max(limit * 4, Self.predictionPool)
        let fromNGram = ngram.sentenceStartPredictions(limit: poolLimit)
        let fromNeural = neural.sentenceStartPredictions(limit: poolLimit).map(preferredSpelling)
        var seen = Set<String>()
        let pool = (fromNGram + fromNeural).filter { seen.insert($0.lowercased()).inserted }
        guard !pool.isEmpty else { return [] }
        let scores = logProbabilities(of: pool, after: [])
        let ranked = pool.indices.sorted { lhs, rhs in
            scores[lhs] != scores[rhs] ? scores[lhs] > scores[rhs] : lhs < rhs
        }
        return Array(ranked.prefix(limit).map { pool[$0] })
    }
}

public extension SwipeDecoderEngine {
    /// Personalized sentence-start predictions combining topical RAM-only `SessionCache` words,
    /// personal vocabulary, and `model.sentenceStartPredictions` (for mid-message sentence breaks).
    func personalizedSentenceStartPredictions(demoted: Set<String>, limit: Int) -> [String] {
        guard limit > 0, let model = contextModel else { return [] }
        let unigramSnapshot = snapshotUnigramTable()
        let unigrams = unigramSnapshot.table
        let session = sessionCache
        let fromSession = session.predictions(
            after: [],
            unigramLogProbabilities: { model.unigramLogProbabilities(of: $0) },
            limit: Self.personalSessionPool
        )
        let fromUnigrams = cachedUnigramPredictions(
            snapshot: unigramSnapshot, model: model, limit: Self.personalUnigramPool
        )
        let fromModel = model.sentenceStartPredictions(limit: max(limit * 4, Self.searchLimit) + demoted.count)
        var seen = Set<String>()
        let userPool = (fromSession + fromUnigrams).map { word in
            !unigrams.isPersonal(word) && LearnedWords.isCommonLowercaseOnly(word, in: lexicon)
                ? word.lowercased() : word
        }
        let pool = (userPool + fromModel).filter { word in
            !demoted.contains(word) && !demoted.contains(word.lowercased())
                && seen.insert(UserUnigramTable.key(for: word)).inserted
        }
        guard !pool.isEmpty else { return [] }
        let scores = Self.blendPersonalContext(
            model: model, unigrams: unigrams, phrases: .empty, session: session, candidates: pool, after: []
        )
        let ranked = pool.indices.sorted { lhs, rhs in
            scores[lhs] != scores[rhs] ? scores[lhs] > scores[rhs] : lhs < rhs
        }
        return Array(ranked.prefix(limit).map { pool[$0] })
    }
}
