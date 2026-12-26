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

    private struct VariantEntry: Equatable, Sendable {
        var uses: Int
        var isKnown: Bool
        var isPersonal: Bool
    }

    private(set) var counts: [String: Int]
    private(set) var spellings: [String: String]
    private(set) var oovKeys: Set<String>
    private(set) var totalUses: Int
    private var variantsByKey: [String: [String: VariantEntry]]

    public static let empty = UserUnigramTable(
        counts: [:], spellings: [:], oovKeys: [], totalUses: 0, variantsByKey: [:]
    )

    public var isEmpty: Bool {
        counts.isEmpty || totalUses == 0
    }

    public init(learnedCounts: [String: Int], personalWords: Set<String> = [], lexicon: Lexicon?) {
        var merged = learnedCounts
        for word in personalWords where LearnedWords.isLearnable(word) {
            merged[word] = max(merged[word] ?? 0, LearnedWords.newWordThreshold)
        }
        var byKey: [String: Int] = [:]
        var oov = Set<String>()
        var variants: [String: [String: VariantEntry]] = [:]
        var total = 0
        for (spelling, uses) in merged where uses > 0 {
            let key = Self.key(for: spelling)
            let isPersonal = personalWords.contains(spelling)
            let isKnown = LearnedWords.isKnown(spelling, in: lexicon)
                || LearnedWords.isKnown(spelling.lowercased(), in: lexicon)
            guard isKnown || uses >= LearnedWords.newWordThreshold || isPersonal else {
                continue
            }
            variants[key, default: [:]][spelling] = VariantEntry(
                uses: uses, isKnown: isKnown, isPersonal: isPersonal
            )
            byKey[key, default: 0] += uses
            total += uses
            if !isKnown {
                oov.insert(key)
            }
        }
        counts = byKey
        spellings = variants.compactMapValues { Self.bestSpelling(from: $0, lexicon: lexicon) }
        oovKeys = oov
        totalUses = total
        variantsByKey = variants
    }

    private init(
        counts: [String: Int],
        spellings: [String: String],
        oovKeys: Set<String>,
        totalUses: Int,
        variantsByKey: [String: [String: VariantEntry]]
    ) {
        self.counts = counts
        self.spellings = spellings
        self.oovKeys = oovKeys
        self.totalUses = totalUses
        self.variantsByKey = variantsByKey
    }

    /// Incrementally updates one spelling's count without rescanning the rest of the table.
    /// Produces a table identical to rebuilding from scratch with the updated count.
    public mutating func update(
        spelling: String, learnedCount: Int, isPersonal: Bool, lexicon: Lexicon?
    ) {
        let effectiveUses = isPersonal && LearnedWords.isLearnable(spelling)
            ? max(learnedCount, LearnedWords.newWordThreshold) : learnedCount
        let key = Self.key(for: spelling)
        var variants = variantsByKey[key] ?? [:]
        let isKnown = variants[spelling]?.isKnown
            ?? (LearnedWords.isKnown(spelling, in: lexicon)
                || LearnedWords.isKnown(spelling.lowercased(), in: lexicon))
        let eligible = effectiveUses > 0
            && (isKnown || effectiveUses >= LearnedWords.newWordThreshold || isPersonal)
        if eligible {
            variants[spelling] = VariantEntry(uses: effectiveUses, isKnown: isKnown, isPersonal: isPersonal)
        } else {
            variants.removeValue(forKey: spelling)
        }
        totalUses -= counts[key] ?? 0
        if variants.isEmpty {
            variantsByKey.removeValue(forKey: key)
            counts.removeValue(forKey: key)
            spellings.removeValue(forKey: key)
            oovKeys.remove(key)
            return
        }
        variantsByKey[key] = variants
        var keyTotal = 0
        var hasOOV = false
        for entry in variants.values {
            keyTotal += entry.uses
            if !entry.isKnown { hasOOV = true }
        }
        counts[key] = keyTotal
        totalUses += keyTotal
        spellings[key] = Self.bestSpelling(from: variants, lexicon: lexicon)
        if hasOOV {
            oovKeys.insert(key)
        } else {
            oovKeys.remove(key)
        }
    }

    private static func normalizedSpelling(_ spelling: String, isPersonal: Bool, lexicon: Lexicon?) -> String {
        !isPersonal && LearnedWords.isCommonLowercaseOnly(spelling, in: lexicon)
            ? spelling.lowercased() : spelling
    }

    private static func bestSpelling(
        from variants: [String: VariantEntry], lexicon: Lexicon?
    ) -> String? {
        var aggregated: [String: Int] = [:]
        for (spelling, entry) in variants {
            let display = normalizedSpelling(spelling, isPersonal: entry.isPersonal, lexicon: lexicon)
            aggregated[display, default: 0] += entry.uses
        }
        return aggregated.min { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let lhsLower = lhs.key == lhs.key.lowercased()
            let rhsLower = rhs.key == rhs.key.lowercased()
            if lhsLower != rhsLower { return lhsLower }
            return lhs.key < rhs.key
        }?.key
    }

    static func key(for word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    public func contains(_ word: String) -> Bool {
        counts[Self.key(for: word)] != nil
    }

    /// Whether `word` was explicitly added to the user's personal dictionary.
    public func isPersonal(_ word: String) -> Bool {
        variantsByKey[Self.key(for: word)]?[word]?.isPersonal == true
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

    private static let predictionChunkSize = 32

    /// Top active user words (`uses >= newWordThreshold`) that are out-of-vocabulary or rarer than
    /// `commonPriorLogCeiling`, so personal names and domain terms enter the next-word candidate pool.
    public func predictions(
        unigramLogProbabilities: ([String]) -> [Float?], limit: Int
    ) -> [String] {
        guard !isEmpty, limit > 0 else { return [] }
        let ranked = counts.filter { $0.value >= LearnedWords.newWordThreshold }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        guard !ranked.isEmpty else { return [] }
        var result: [String] = []
        result.reserveCapacity(limit)
        var start = 0
        while start < ranked.count, result.count < limit {
            let end = min(start + Self.predictionChunkSize, ranked.count)
            let chunk = ranked[start ..< end].compactMap { spellings[$0.key] }
            start = end
            guard !chunk.isEmpty else { continue }
            let priors = unigramLogProbabilities(chunk)
            for (index, word) in chunk.enumerated() where priors.indices.contains(index) {
                if let prior = priors[index], prior >= Self.commonPriorLogCeiling {
                    continue
                }
                result.append(word)
                if result.count == limit {
                    return result
                }
            }
        }
        return result
    }
}
