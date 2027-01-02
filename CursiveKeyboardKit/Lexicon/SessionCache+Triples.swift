import Foundation

/// Blending and candidate-extraction helpers for `SessionCache` (split from `SessionCache.swift`).
extension SessionCache {
    func blendUnigrams(
        into probs: inout [Double], candidates: [String], unigramLogProbabilities: [Float?]
    ) {
        guard totalWords > 0 else { return }
        let weight = Self.unigramMaxWeight * Double(totalWords) / (Double(totalWords) + Self.unigramHalfWords)
        let invTotal = 1.0 / Double(totalWords)
        for index in candidates.indices {
            let key = UserUnigramTable.key(for: candidates[index])
            let prior = unigramLogProbabilities[index]
            let eligible = prior == nil || (prior ?? 0) < UserUnigramTable.commonPriorLogCeiling
            let sessionShare = eligible ? Double(counts[key] ?? 0) * invTotal : 0.0
            probs[index] = (1.0 - weight) * probs[index] + weight * sessionShare
        }
    }

    func blendPairs(into probs: inout [Double], candidates: [String], after context: [String]) {
        guard let prev = context.last.map(UserUnigramTable.key(for:)),
              let next = pairs[prev], let pairTotal = pairTotals[prev], pairTotal > 0
        else { return }
        var byWord: [String: Int] = [:]
        for (word, uses) in next {
            byWord[UserUnigramTable.key(for: word), default: 0] += uses
        }
        let weight = Self.pairMaxWeight * Double(pairTotal) / (Double(pairTotal) + Self.pairHalfUses)
        let invPairTotal = 1.0 / Double(pairTotal)
        for index in candidates.indices {
            let key = UserUnigramTable.key(for: candidates[index])
            let pairShare = Double(byWord[key] ?? 0) * invPairTotal
            probs[index] = (1.0 - weight) * probs[index] + weight * pairShare
        }
    }

    func blendTriples(into probs: inout [Double], candidates: [String], after context: [String]) {
        guard context.count >= 2 else { return }
        let key3 = BigramKey(
            first: UserUnigramTable.key(for: context[context.count - 2]),
            second: UserUnigramTable.key(for: context[context.count - 1])
        )
        guard let next3 = triples[key3], let total3 = tripleTotals[key3], total3 > 0 else { return }
        var byWord: [String: Int] = [:]
        for (word, uses) in next3 {
            byWord[UserUnigramTable.key(for: word), default: 0] += uses
        }
        let weight = Self.tripleMaxWeight * Double(total3) / (Double(total3) + Self.tripleHalfUses)
        let invTotal = 1.0 / Double(total3)
        for index in candidates.indices {
            let key = UserUnigramTable.key(for: candidates[index])
            let share = Double(byWord[key] ?? 0) * invTotal
            probs[index] = (1.0 - weight) * probs[index] + weight * share
        }
    }

    /// Top session candidates (3-gram continuations, 2-gram pairs, and non-function session words).
    public func predictions(
        after context: [String],
        unigramLogProbabilities: ([String]) -> [Float?],
        limit: Int
    ) -> [String] {
        guard !isEmpty, limit > 0 else { return [] }
        var fromTriples: [String] = []
        if context.count >= 2 {
            let key3 = BigramKey(
                first: UserUnigramTable.key(for: context[context.count - 2]),
                second: UserUnigramTable.key(for: context[context.count - 1])
            )
            if let next3 = triples[key3] {
                fromTriples = next3.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .prefix(limit).map(\.key)
            }
        }
        var fromPairs: [String] = []
        if let prev = context.last.map(UserUnigramTable.key(for:)), let next = pairs[prev] {
            fromPairs = next.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(limit).map(\.key)
        }
        let rankedWords = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .compactMap { spellings[$0.key] }
        let priors = rankedWords.isEmpty ? [] : unigramLogProbabilities(rankedWords)
        var fromWords: [String] = []
        for (index, word) in rankedWords.enumerated() where priors.indices.contains(index) {
            if let prior = priors[index], prior >= UserUnigramTable.commonPriorLogCeiling {
                continue
            }
            fromWords.append(word)
            if fromWords.count == limit {
                break
            }
        }
        var seen = Set<String>()
        let combined = (fromTriples + fromPairs + fromWords).filter {
            seen.insert(UserUnigramTable.key(for: $0)).inserted
        }
        return Array(combined.prefix(limit))
    }
}
