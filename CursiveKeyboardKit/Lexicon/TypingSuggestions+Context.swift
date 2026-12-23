import Foundation

/// Contextual + personalized ranking of tap-typing prefix completions and typo suggestions,
/// split from `TypingSuggestions.swift`.
extension TypingSuggestions {
    private struct CandidateScore {
        var word: String
        var channel: Float
        var staticScore: Int
    }

    private static func contextualCandidates(
        for typed: String,
        key: [UInt8],
        lexicons: [Lexicon],
        limit: Int
    ) -> [CandidateScore] {
        let isKnown = lexicons.contains { lexicon in
            lexicon.lookup(typed).contains { $0.spelling == typed || $0.spelling == typed.lowercased() }
        }
        let extra = isKnown ? knownWordPenalty : 0
        let allowsCapitalised = typed.first?.isUppercase == true
        var bestByWord: [String: (channel: Float, staticScore: Int)] = [:]
        func offer(_ spelling: String, channel: Float, staticScore: Int) {
            guard spelling != typed else { return }
            if let old = bestByWord[spelling], old.channel > channel
                || (old.channel == channel && old.staticScore >= staticScore)
            {
                return
            }
            bestByWord[spelling] = (channel, staticScore)
        }
        let poolLimit = max(limit * 8, contextualCompletionPool)
        for lexicon in lexicons {
            for (spelling, frequency) in completions(of: key, in: lexicon, limit: poolLimit) {
                offer(spelling, channel: 0, staticScore: frequency)
            }
        }
        if let proper = Autocorrection.capitalizedProperNoun(typed, in: lexicons) {
            offer(proper, channel: 0, staticScore: properNounFrequency(for: proper, in: lexicons))
        }
        for (spelling, candidate) in correctionCandidates(for: key, lexicons: lexicons)
            where allowsCapitalised || spelling == spelling.lowercased()
        {
            let penalty = candidate.penalty == 0 ? 0 : candidate.penalty + extra
            let channel = penalty == 0 ? Float(0) : contextualTypoPrior - Float(penalty) * contextualNatsPerPoint
            offer(spelling, channel: channel, staticScore: candidate.frequency - penalty)
        }
        for (spelling, candidate) in sloppyPrefixCandidates(for: key, lexicons: lexicons, limit: min(poolLimit, 16))
            where allowsCapitalised || spelling == spelling.lowercased()
            || (key.count >= 5 && Autocorrection.isProperNoun(spelling, in: lexicons))
        {
            let penalty = candidate.penalty + extra
            let channel = contextualTypoPrior - Float(penalty) * contextualNatsPerPoint
            offer(spelling, channel: channel, staticScore: candidate.frequency - penalty)
        }
        return bestByWord.map {
            CandidateScore(word: $0.key, channel: $0.value.channel, staticScore: $0.value.staticScore)
        }
    }

    static func contextualSuggestions(
        for typed: String,
        key: [UInt8],
        lexicons: [Lexicon],
        limit: Int,
        contextScores: ([String]) -> [Float]?
    ) -> [String]? {
        let entries = contextualCandidates(for: typed, key: key, lexicons: lexicons, limit: limit)
        guard !entries.isEmpty else { return [] }
        guard let logProbs = contextScores(entries.map(\.word)), logProbs.count == entries.count else { return nil }
        let ranked = entries.indices.sorted { lhs, rhs in
            let left = entries[lhs], right = entries[rhs]
            let leftTotal = logProbs[lhs] + left.channel
            let rightTotal = logProbs[rhs] + right.channel
            if leftTotal != rightTotal {
                return leftTotal > rightTotal
            }
            return left.staticScore != right.staticScore ? left.staticScore > right.staticScore : left.word < right.word
        }.map { entries[$0].word }
        var seen: Set<String> = [typed]
        return ranked.map { cased($0, like: typed) }.filter { seen.insert($0).inserted }.prefix(limit).map(\.self)
    }
}
