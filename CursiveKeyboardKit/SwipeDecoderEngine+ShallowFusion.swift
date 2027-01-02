import Foundation

/// Per-engine shallow-fusion bias cache and dynamic per-swipe overlay (`docs/decisions.md` T2.4).
/// Accessed on `SwipeDecoderEngine.queue` only, so reads require zero locks.
extension SwipeDecoderEngine {
    struct ShallowFusionState {
        var cache: ShallowFusionCache?
        var supplementaryWords: Set<String> = []
        var supplementaryRevision: UInt64 = 0
        var demotionRevision: UInt64 = 0
        var packRevision: UInt64 = 0
    }

    struct ShallowFusionCacheKey: Equatable {
        var unigramVersion: UInt64
        var supplementaryRevision: UInt64
        var demotionRevision: UInt64
        var packRevision: UInt64
        var personalCount: Int
        var modelID: ObjectIdentifier?
    }

    struct ShallowFusionCache {
        var key: ShallowFusionCacheKey
        var mainTable: SubtreeBiasTable?
        var packTables: [ObjectIdentifier: SubtreeBiasTable]
    }

    private static let maxStaticBiasWords = 384
    private static let maxUnigramScanWords = 768
    private static let maxSupplementaryScanWords = 1024
    private static let supplementaryFreqCeiling: UInt8 = 160
    private static let sessionFreqCeiling: UInt8 = 185
    private static let supplementaryBias: Float = 0.65
    private static let minPersonalBias: Float = 0.85

    /// Returns the subtree shallow-fusion table for `targetLexicon`, reusing the cached static
    /// table in O(1) when no dynamic session or context-pair continuations apply.
    func shallowFusionBiasTable(
        for targetLexicon: Lexicon,
        isMain: Bool,
        context: [String]
    ) -> SubtreeBiasTable? {
        let baseTable = cachedStaticBiasTable(for: targetLexicon, isMain: isMain)
        let dynamicEntries = dynamicShallowFusionEntries(after: context)
        if dynamicEntries.isEmpty {
            return baseTable
        }
        if let baseTable {
            return baseTable.merging(dynamicEntries, in: targetLexicon)
        }
        return SubtreeBiasTable.build(for: targetLexicon, entries: dynamicEntries, maxWords: 32)
    }

    private func cachedStaticBiasTable(for targetLexicon: Lexicon, isMain: Bool) -> SubtreeBiasTable? {
        if personalWords.isEmpty && queueUnigramTable.isEmpty && shallowFusionState.supplementaryWords.isEmpty {
            shallowFusionState.cache = nil
            return nil
        }
        let unigramVersion = snapshotUnigramTable().version
        let modelID = contextModel.map { ObjectIdentifier($0 as AnyObject) }
        let cacheKey = ShallowFusionCacheKey(
            unigramVersion: unigramVersion,
            supplementaryRevision: shallowFusionState.supplementaryRevision,
            demotionRevision: shallowFusionState.demotionRevision,
            packRevision: shallowFusionState.packRevision,
            personalCount: personalWords.count,
            modelID: modelID
        )
        if let cached = shallowFusionState.cache, cached.key == cacheKey {
            return isMain ? cached.mainTable : cached.packTables[ObjectIdentifier(targetLexicon)]
        }
        let baseEntries = staticShallowFusionEntries()
        let mainTable = SubtreeBiasTable.build(
            for: lexicon, entries: baseEntries, maxWords: Self.maxStaticBiasWords
        )
        var packTables: [ObjectIdentifier: SubtreeBiasTable] = [:]
        for pack in packLexicons where pack.script == lexicon.script {
            if let table = SubtreeBiasTable.build(
                for: pack, entries: baseEntries, maxWords: Self.maxStaticBiasWords
            ) {
                packTables[ObjectIdentifier(pack)] = table
            }
        }
        shallowFusionState.cache = ShallowFusionCache(
            key: cacheKey, mainTable: mainTable, packTables: packTables
        )
        return isMain ? mainTable : packTables[ObjectIdentifier(targetLexicon)]
    }

    private func isDemotedForShallowFusion(_ word: String) -> Bool {
        queueDemotionPenalties[word] != nil || queueDemotionPenalties[word.lowercased()] != nil
    }

    private func staticShallowFusionEntries() -> [(spelling: String, bias: Float)] {
        let ceiling = Float(CTCBeamSearch.Parameters.encoderOnly.maxSubtreePruneBias)
        var entries: [(spelling: String, bias: Float)] = []
        for word in personalWords where !isDemotedForShallowFusion(word) {
            let uses = max(queueLearnedCounts[word] ?? 0, LearnedWords.newWordThreshold)
            let bias = min(ceiling, max(Self.minPersonalBias, Float(Self.learnedBoost * log1p(Double(uses)))))
            entries.append((spelling: word, bias: bias))
        }
        appendUnigramBiasEntries(into: &entries, ceiling: ceiling)
        appendSupplementaryBiasEntries(into: &entries)
        return entries
    }

    private func appendUnigramBiasEntries(
        into entries: inout [(spelling: String, bias: Float)],
        ceiling: Float
    ) {
        guard !queueUnigramTable.isEmpty, queueUnigramTable.totalUses > 0 else { return }
        let ranked = queueUnigramTable.counts
            .filter { $0.value >= LearnedWords.newWordThreshold }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(Self.maxUnigramScanWords)
        var items: [(spelling: String, uses: Int)] = []
        items.reserveCapacity(ranked.count)
        for (folded, uses) in ranked {
            guard let spelling = queueUnigramTable.spellings[folded],
                  !isDemotedForShallowFusion(spelling)
            else { continue }
            items.append((spelling: spelling, uses: uses))
        }
        guard !items.isEmpty else { return }
        let priors = contextModel?.unigramLogProbabilities(of: items.map(\.spelling))
            ?? [Float?](repeating: nil, count: items.count)
        let total = Double(queueUnigramTable.totalUses)
        for (index, item) in items.enumerated() {
            if let prior = priors[index] {
                if prior >= UserUnigramTable.commonPriorLogCeiling, !personalWords.contains(item.spelling) {
                    continue
                }
                let priorProb = max(exp(Double(prior)), 1e-8)
                let pUser = (Double(item.uses) + UserUnigramTable.tau * priorProb) / (total + UserUnigramTable.tau)
                let tilt = UserUnigramTable.gamma * min(max(log(pUser / priorProb), 0.0), UserUnigramTable.maxTilt)
                let bias = min(ceiling, Float(0.95 * tilt))
                if bias >= SubtreeBiasTable.minimumBias {
                    entries.append((spelling: item.spelling, bias: bias))
                }
            } else {
                let bias = min(ceiling, Float(Self.learnedBoost * log1p(Double(item.uses))))
                if bias >= SubtreeBiasTable.minimumBias {
                    entries.append((spelling: item.spelling, bias: bias))
                }
            }
        }
    }

    private func appendSupplementaryBiasEntries(into entries: inout [(spelling: String, bias: Float)]) {
        guard !shallowFusionState.supplementaryWords.isEmpty else { return }
        var scanned = 0
        for word in shallowFusionState.supplementaryWords where !isDemotedForShallowFusion(word) {
            scanned += 1
            if scanned > Self.maxSupplementaryScanWords {
                break
            }
            if let maxFreq = lexicon.lookup(word).map(\.frequency).max() {
                if maxFreq < Self.supplementaryFreqCeiling {
                    entries.append((spelling: word, bias: Self.supplementaryBias))
                }
                continue
            }
            for pack in packLexicons where pack.script == lexicon.script {
                if let maxFreq = pack.lookup(word).map(\.frequency).max(),
                   maxFreq < Self.supplementaryFreqCeiling
                {
                    entries.append((spelling: word, bias: Self.supplementaryBias))
                    break
                }
            }
        }
    }

    private func dynamicShallowFusionEntries(after context: [String]) -> [(spelling: String, bias: Float)] {
        var entries: [(spelling: String, bias: Float)] = []
        appendSessionTripleEntries(after: context, into: &entries)
        appendPairEntries(after: context, into: &entries)
        appendSessionWordEntries(into: &entries)
        return entries
    }

    private func appendSessionTripleEntries(
        after context: [String], into entries: inout [(spelling: String, bias: Float)]
    ) {
        guard context.count >= 2 else { return }
        let key3 = SessionCache.BigramKey(
            first: UserUnigramTable.key(for: context[context.count - 2]),
            second: UserUnigramTable.key(for: context[context.count - 1])
        )
        guard let next3 = queueSessionCache.triples[key3],
              let total3 = queueSessionCache.tripleTotals[key3], total3 > 0
        else { return }
        let top = next3.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(4)
        for (word, uses) in top where !isDemotedForShallowFusion(word) {
            let share = Double(uses) / Double(total3)
            entries.append((spelling: word, bias: Float(min(2.1, 0.95 + 1.8 * share))))
        }
    }

    private func appendPairEntries(
        after context: [String], into entries: inout [(spelling: String, bias: Float)]
    ) {
        guard let last = context.last else { return }
        let prevKey = UserUnigramTable.key(for: last)
        if let followers = queuePhraseTable.counts[prevKey] {
            let filteredSum = followers.values.reduce(0, +)
            let total = max(queuePhraseTable.totals[prevKey] ?? 0, filteredSum)
            if total > 0 {
                let weight = PhraseTable.weight(uses: total)
                let top = followers.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .prefix(8)
                for (word, uses) in top where !isDemotedForShallowFusion(word) {
                    let effProb = weight * Double(uses) / Double(total)
                    entries.append((spelling: word, bias: Float(min(2.2, 0.85 + 1.8 * effProb))))
                }
            }
        }
        if let next = queueSessionCache.pairs[prevKey],
           let pairTotal = queueSessionCache.pairTotals[prevKey], pairTotal > 0
        {
            let top = next.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(6)
            for (word, uses) in top where !isDemotedForShallowFusion(word) {
                let pairShare = Double(uses) / Double(pairTotal)
                entries.append((spelling: word, bias: Float(min(1.8, 0.75 + 1.6 * pairShare))))
            }
        }
    }

    private func appendSessionWordEntries(into entries: inout [(spelling: String, bias: Float)]) {
        guard !queueSessionCache.isEmpty else { return }
        let topWords = queueSessionCache.counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(8)
        for (folded, uses) in topWords {
            guard let spelling = queueSessionCache.spellings[folded],
                  !isDemotedForShallowFusion(spelling)
            else { continue }
            if let maxFreq = lexicon.lookup(spelling).map(\.frequency).max(),
               maxFreq >= Self.sessionFreqCeiling
            {
                continue
            }
            entries.append((spelling: spelling, bias: Float(min(1.4, 0.55 + 0.35 * log1p(Double(uses))))))
        }
    }
}
