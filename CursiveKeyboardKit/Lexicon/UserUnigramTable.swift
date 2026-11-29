import Foundation

/// Bayesian prior-ratio marginal unigram adaptation from the user's learned word counts and
/// personal dictionary (`docs/decisions.md`, 2026-11-28, evaluated on
/// `EnronPersonalizationValidation`).
///
/// Unlike linear unigram interpolation `(1 − w) · P_bg(w | c) + w · P_user(w)`, which adds
/// unconditional probability mass to high-frequency function words ("the", "to", "and") regardless
/// of syntax, marginal adaptation tilts in-vocabulary words by their smoothed personal-to-background
/// ratio:
///
///     tilt(w) = γ · clamp(log((c(w) + τ · P_0(w)) / ((N + τ) · P_0(w))), minTilt, maxTilt)
///
/// Words used at ordinary English rates (`P_user ≈ P_0`) receive zero tilt, while domain words the
/// user writes far more often than general web text (`P_user ≫ P_0`) are boosted multiplicatively
/// with the context model's syntactic score. Out-of-vocabulary words (`P_0(w) = nil`, active once
/// used `LearnedWords.newWordThreshold` times or in `PersonalDictionary`) receive clean linear
/// probability mass `w_oov · c(w) / N` instead of the background n-gram's lumped `<unk>` score.
public nonisolated struct UserUnigramTable: Equatable, Sendable {
    /// Dirichlet prior strength (virtual words of background English) before tilting away from `P_0`.
    static let tau = 1000.0
    /// Log-ratio exponent (`0.5`: geometric mean between background and personal unigram rates).
    static let gamma = 0.5
    static let minTilt = -0.4
    static let maxTilt = 4.5
    /// Maximum probability share reserved for active out-of-vocabulary words, and half-saturation uses.
    static let oovMaxWeight = 0.15
    static let oovHalfUses = 500.0
    /// Words commoner than `0.2 %` in C4 ("the", "to", "in", …) already come from the context model's
    /// own candidate pool and are excluded from the personal unigram candidate supplement.
    static let commonPriorLogCeiling = Float(log(0.002))

    let counts: [String: Int]
    let spellings: [String: String]
    let oovKeys: Set<String>
    let totalUses: Int

    public static let empty = UserUnigramTable(counts: [:], spellings: [:], oovKeys: [], totalUses: 0)

    public var isEmpty: Bool {
        counts.isEmpty || totalUses == 0
    }

    public init(learnedCounts: [String: Int], personalWords: Set<String> = [], lexicon: Lexicon?) {
        var merged = learnedCounts
        for word in personalWords where LearnedWords.isLearnable(word) {
            merged[word] = max(merged[word] ?? 0, LearnedWords.newWordThreshold)
        }
        var byKey: [String: Int] = [:]
        var bestSpelling: [String: (spelling: String, uses: Int)] = [:]
        var oov = Set<String>()
        var total = 0
        for (spelling, uses) in merged where uses > 0 {
            let key = Self.key(for: spelling)
            let isKnown = LearnedWords.isKnown(spelling, in: lexicon)
                || LearnedWords.isKnown(spelling.lowercased(), in: lexicon)
            guard isKnown || uses >= LearnedWords.newWordThreshold || personalWords.contains(spelling) else {
                continue
            }
            byKey[key, default: 0] += uses
            total += uses
            if !isKnown {
                oov.insert(key)
            }
            if let existing = bestSpelling[key] {
                if uses > existing.uses || (uses == existing.uses && spelling < existing.spelling) {
                    bestSpelling[key] = (spelling, uses)
                }
            } else {
                bestSpelling[key] = (spelling, uses)
            }
        }
        counts = byKey
        spellings = bestSpelling.mapValues(\.spelling)
        oovKeys = oov
        totalUses = total
    }

    private init(counts: [String: Int], spellings: [String: String], oovKeys: Set<String>, totalUses: Int) {
        self.counts = counts
        self.spellings = spellings
        self.oovKeys = oovKeys
        self.totalUses = totalUses
    }

    static func key(for word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    public func contains(_ word: String) -> Bool {
        counts[Self.key(for: word)] != nil
    }

    /// Tilts in-vocabulary log-probabilities by the user's marginal unigram ratio and assigns
    /// active out-of-vocabulary words `w_oov · c(w) / N` (leaving unlearned unknown words untouched).
    public func blend(
        _ logProbabilities: [Float], of candidates: [String], unigramLogProbabilities: [Float?]
    ) -> [Float] {
        guard !isEmpty, logProbabilities.count == candidates.count,
              unigramLogProbabilities.count == candidates.count
        else { return logProbabilities }
        let total = Double(totalUses)
        let wOOV = Self.oovMaxWeight * total / (total + Self.oovHalfUses)
        return candidates.indices.map { index in
            let key = Self.key(for: candidates[index])
            let uses = counts[key] ?? 0
            if let unigramLog = unigramLogProbabilities[index] {
                let prior = max(exp(Double(unigramLog)), 1e-8)
                let pUser = (Double(uses) + Self.tau * prior) / (total + Self.tau)
                let tilt = Self.gamma * min(max(log(pUser / prior), Self.minTilt), Self.maxTilt)
                let prob = (1.0 - wOOV) * exp(min(Double(logProbabilities[index]) + tilt, 0.0))
                return Float(log(max(prob, 1e-12)))
            }
            if oovKeys.contains(key), uses > 0 {
                let prob = wOOV * Double(uses) / total
                return Float(log(max(prob, 1e-12)))
            }
            return logProbabilities[index]
        }
    }

    /// Top active user words (`uses >= newWordThreshold`) that are out-of-vocabulary or rarer than
    /// `commonPriorLogCeiling`, so personal names and domain terms enter the next-word candidate pool.
    public func predictions(
        unigramLogProbabilities: ([String]) -> [Float?], limit: Int
    ) -> [String] {
        guard !isEmpty, limit > 0 else { return [] }
        let ranked = counts.filter { $0.value >= LearnedWords.newWordThreshold }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        guard !ranked.isEmpty else { return [] }
        let words = ranked.compactMap { spellings[$0.key] }
        let priors = unigramLogProbabilities(words)
        var result: [String] = []
        result.reserveCapacity(limit)
        for (index, word) in words.enumerated() where priors.indices.contains(index) {
            if let prior = priors[index], prior >= Self.commonPriorLogCeiling {
                continue
            }
            result.append(word)
            if result.count == limit {
                break
            }
        }
        return result
    }
}
