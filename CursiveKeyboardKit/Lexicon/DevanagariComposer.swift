import Foundation

/// On-device Hindi (`hi`) phonetic transliteration composer (zero networking, pure Swift).
///
/// Uses explicit-key `CVLX` v1 lexicons (canonical Hinglish Latin keys → Devanagari words),
/// combining exact + normalized Hinglish lookups, context reranking, partial-prefix completions,
/// a deterministic rule-based Devanagari fallback for OOV names/words, raw Latin fallback, and
/// offensive-word demotion.
public nonisolated enum DevanagariComposer {
    public static func candidates(
        forLatin raw: String,
        lexicons: [Lexicon],
        contextModel: (any ContextModel)? = nil,
        before context: [String] = [],
        transliterator: DevanagariPairTransliterator? = nil,
        deprioritized: Set<String> = [],
        limit: Int = SuggestionBarView.maxSlots
    ) -> [String] {
        let clean = raw.lowercased().filter { $0.isASCII && $0.isLetter }
        guard !raw.isEmpty, limit > 0 else { return [] }
        guard !clean.isEmpty else { return [raw] }

        var results: [String] = []
        var seen = Set<String>()
        func add(_ text: String) {
            guard !text.isEmpty, results.count < limit, seen.insert(text).inserted else { return }
            results.append(text)
        }

        // 1. Exact matches across canonical and normalized Hinglish keys.
        let queryKeys = DevanagariTransliterator.normalizedQueryKeys(for: clean)
        var exactBySpelling: [String: UInt8] = [:]
        for (keyIdx, key) in queryKeys.enumerated() {
            // Slight bonus for exact typed key over normalized variants.
            let penalty: UInt8 = keyIdx == 0 ? 0 : 10
            for lexicon in lexicons where lexicon.script == .latin {
                for entry in lexicon.lookup(key) {
                    let score = entry.frequency > penalty ? entry.frequency - penalty : 1
                    exactBySpelling[entry.spelling] = max(exactBySpelling[entry.spelling] ?? 0, score)
                }
            }
        }
        // 1b. Merge lexicon-verified Pair 4-gram hypotheses (loanwords & schwa-deleted words).
        let pairHypotheses = transliterator?.transliterate(clean, beamWidth: 16, limit: 6) ?? []
        mergePairHypotheses(pairHypotheses, lexicons: lexicons, into: &exactBySpelling)
        let rankedExact = rankEntries(exactBySpelling, contextModel: contextModel, before: context)
        for spelling in rankedExact {
            add(spelling)
        }

        // 2. Partial-prefix completions (e.g. "namas" -> "नमस्ते").
        appendCompletions(queryKeys: queryKeys, in: lexicons, limit: limit, add: add, count: { results.count })

        // 3. Pair 4-gram OOV hypotheses ahead of legacy rule-based fallback.
        for hyp in pairHypotheses.prefix(3) {
            add(hyp.text)
        }
        if results.count < limit {
            add(DevanagariTransliterator.transliterate(clean))
        }

        // 4. Raw Latin fallback so English/Hinglish words stay directly selectable.
        if results.count < limit {
            add(raw)
        }
        return demoteDeprioritized(results, raw: raw, deprioritized: deprioritized)
    }

    private static func mergePairHypotheses(
        _ hypotheses: [DevanagariPairTransliterator.Hypothesis],
        lexicons: [Lexicon],
        into exactBySpelling: inout [String: UInt8]
    ) {
        for (rankIdx, hyp) in hypotheses.enumerated() {
            let penalty = UInt8(min(24, 8 + rankIdx * 4))
            let hypKey = DevanagariTransliterator.devanagariToKey(hyp.text)
            guard !hypKey.isEmpty else { continue }
            for lexicon in lexicons where lexicon.script == .latin {
                for entry in lexicon.lookup(hypKey) where entry.spelling == hyp.text || rankIdx < 3 {
                    let score = entry.frequency > penalty ? entry.frequency - penalty : 1
                    exactBySpelling[entry.spelling] = max(exactBySpelling[entry.spelling] ?? 0, score)
                }
            }
        }
    }

    private static func appendCompletions(
        queryKeys: [String],
        in lexicons: [Lexicon],
        limit: Int,
        add: (String) -> Void,
        count: () -> Int
    ) {
        guard count() < limit else { return }
        for key in queryKeys.prefix(2) {
            for completion in prefixCompletions(for: key, in: lexicons, limit: limit) {
                add(completion)
            }
            if count() >= limit { break }
        }
    }

    private static func rankEntries(
        _ bestBySpelling: [String: UInt8],
        contextModel: (any ContextModel)?,
        before context: [String]
    ) -> [String] {
        guard !bestBySpelling.isEmpty else { return [] }
        let entries = bestBySpelling.map { Lexicon.Entry(spelling: $0.key, frequency: $0.value) }
        guard let contextModel, !context.isEmpty, entries.count > 1 else {
            return entries.sorted { lhs, rhs in
                lhs.frequency != rhs.frequency ? lhs.frequency > rhs.frequency : lhs.spelling < rhs.spelling
            }.map(\.spelling)
        }
        let scores = contextModel.contextualLogProbabilities(of: entries.map(\.spelling), after: context)
        return entries.indices.map { idx -> (entry: Lexicon.Entry, score: Float) in
            let lmScore = max(scores?[idx] ?? -14, -14)
            return (entries[idx], Float(entries[idx].frequency) * 0.08 + lmScore * 0.4)
        }.sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.entry.frequency > rhs.entry.frequency
        }.map(\.entry.spelling)
    }

    private static func prefixCompletions(for clean: String, in lexicons: [Lexicon], limit: Int) -> [String] {
        guard let key = LexiconFormat.key(for: clean, script: .latin), !key.isEmpty else { return [] }
        var bestBySpelling: [String: UInt8] = [:]
        for lexicon in lexicons where lexicon.script == .latin {
            guard let start = lexicon.node(forKey: key) else { continue }
            var stack: [(node: Lexicon.NodeID, depth: Int)] = [(start, 0)]
            var visited = 0
            while let current = stack.popLast(), visited < 200 {
                visited += 1
                if current.depth > 0 {
                    for entry in lexicon.entries(of: current.node) {
                        bestBySpelling[entry.spelling] = max(bestBySpelling[entry.spelling] ?? 0, entry.frequency)
                    }
                }
                guard current.depth < 6 else { continue }
                let range = lexicon.children(of: current.node)
                if range.count <= 1 {
                    for child in range {
                        stack.append((child, current.depth + 1))
                    }
                } else {
                    let children = range.sorted {
                        lexicon.bestFrequency(below: $0) < lexicon.bestFrequency(below: $1)
                    }
                    for child in children {
                        stack.append((child, current.depth + 1))
                    }
                }
            }
        }
        return bestBySpelling.sorted { lhs, rhs in
            lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
        }.prefix(limit).map(\.key)
    }

    private static func demoteDeprioritized(
        _ items: [String],
        raw: String,
        deprioritized: Set<String>
    ) -> [String] {
        guard !deprioritized.isEmpty else { return items }
        let hasRaw = items.last == raw
        let core = hasRaw ? items.dropLast() : items[...]
        func isDemoted(_ candidate: String) -> Bool {
            deprioritized.contains(candidate)
                || deprioritized.contains(DevanagariTransliterator.devanagariToKey(candidate))
        }
        var result = core.filter { !isDemoted($0) }
        result.append(contentsOf: core.filter { isDemoted($0) })
        if hasRaw, let last = items.last {
            result.append(last)
        }
        return result
    }
}
