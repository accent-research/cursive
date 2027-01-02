import Foundation

/// On-device Simplified Chinese Pinyin composition engine (zero networking, pure Swift).
///
/// Supports full-span phrase lookup, Viterbi multi-word sentence composition, abbreviated-initial
/// (`简拼`, e.g. `zg` → `中国`), prefix-span selection (committing a prefix while keeping the
/// remainder in the buffer), partial-syllable completions, and raw Latin fallback.
public nonisolated enum PinyinComposer {
    public struct Candidate: Equatable, Sendable {
        public var text: String
        public var consumedLength: Int

        public init(text: String, consumedLength: Int) {
            self.text = text
            self.consumedLength = consumedLength
        }
    }

    struct CandidateCollector {
        let limit: Int
        var items: [Candidate] = []
        var indexByText: [String: Int] = [:]

        mutating func add(_ text: String, consumed: Int) {
            guard !text.isEmpty, consumed > 0 else { return }
            if let existing = indexByText[text] {
                if consumed > items[existing].consumedLength {
                    items[existing].consumedLength = consumed
                }
                return
            }
            guard items.count < limit else { return }
            indexByText[text] = items.count
            items.append(Candidate(text: text, consumedLength: consumed))
        }
    }

    private struct SpanMatch {
        var text: String
        var frequency: Float
        var spanLength: Int
    }

    struct CleanMapping {
        var clean: String
        /// `rawEnd[i]` is the 1-based consumed character count in `raw` after matching `clean[..<i]`.
        var rawEnd: [Int]
        /// Character offsets in `clean` where an explicit `'` syllable separator appeared.
        var explicitBreaks: Set<Int>
    }

    private static let maxRerankEntries = SuggestionBarView.maxSlots
    private static let maxSentenceRerankEntries = 8

    struct QueryContext {
        let lexicons: [Lexicon]
        let contextModel: (any ContextModel)?
        let before: [String]
        var rawCache: [String: [Lexicon.Entry]] = [:]

        mutating func lookupRanked(
            _ key: String,
            before overrideContext: [String]? = nil,
            maxRerank: Int = PinyinComposer.maxRerankEntries
        ) -> [Lexicon.Entry] {
            guard !key.isEmpty else { return [] }
            let entries: [Lexicon.Entry]
            if let cached = rawCache[key] {
                entries = cached
            } else {
                var bestBySpelling: [String: UInt8] = [:]
                for lexicon in lexicons where lexicon.script == .latin {
                    for entry in lexicon.lookup(key) {
                        bestBySpelling[entry.spelling] = max(bestBySpelling[entry.spelling] ?? 0, entry.frequency)
                    }
                }
                entries = bestBySpelling.map { Lexicon.Entry(spelling: $0.key, frequency: $0.value) }
                    .sorted { lhs, rhs in
                        lhs.frequency != rhs.frequency ? lhs.frequency > rhs.frequency : lhs.spelling < rhs.spelling
                    }
                rawCache[key] = entries
            }
            guard !entries.isEmpty else { return [] }
            let activeContext = overrideContext ?? before
            guard let contextModel, !activeContext.isEmpty, entries.count > 1, maxRerank > 1 else {
                return entries
            }
            let rerankCount = min(entries.count, maxRerank)
            let head = Array(entries.prefix(rerankCount))
            let scores = contextModel.contextualLogProbabilities(of: head.map(\.spelling), after: activeContext)
            let rankedHead = head.indices.map { idx -> (entry: Lexicon.Entry, score: Float) in
                let lmScore = max(scores?[idx] ?? -14, -14)
                return (head[idx], Float(head[idx].frequency) * 0.08 + lmScore * 0.4)
            }.sorted { lhs, rhs in
                lhs.score != rhs.score ? lhs.score > rhs.score : lhs.entry.frequency > rhs.entry.frequency
            }.map(\.entry)
            return rerankCount == entries.count ? rankedHead : rankedHead + entries.dropFirst(rerankCount)
        }
    }

    /// Generates ranked Hanzi (and trailing raw Latin) candidates for `raw`.
    public static func candidates(
        for raw: String,
        lexicons: [Lexicon],
        contextModel: (any ContextModel)? = nil,
        before context: [String] = [],
        tapContext: TapContext? = nil,
        deprioritized: Set<String> = [],
        limit: Int = SuggestionBarView.maxSlots
    ) -> [Candidate] {
        guard !raw.isEmpty, limit > 0 else { return [] }
        let mapping = cleanKeyAndMap(for: raw)
        guard !mapping.clean.isEmpty else {
            return [Candidate(text: raw, consumedLength: raw.count)]
        }
        let segments = segment(raw)
        let allExactSyllables = segments.allSatisfy { validSyllables.contains($0) }
        var collector = CandidateCollector(limit: limit)
        var query = QueryContext(lexicons: lexicons, contextModel: contextModel, before: context)

        let exactFull = query.lookupRanked(mapping.clean)
        let fuzzy = fuzzyCandidates(for: FuzzyQuery(
            cleanBytes: mapping.clean.utf8.map { $0 - 97 }, rawEnd: mapping.rawEnd,
            explicitBreaks: mapping.explicitBreaks, lexicons: lexicons,
            tapContext: tapContext, limit: limit
        ))
        // Spatial override only when tap landed past a key boundary into a lexical phrase.
        if let topSpatial = fuzzy.spatialPromotions.first,
           shouldPromoteSpatial(topSpatial, hasExactFull: !exactFull.isEmpty)
        {
            collector.add(topSpatial.spelling, consumed: raw.count)
        }
        for item in exactFull { collector.add(item.spelling, consumed: raw.count) }
        addSentenceAndFuzzyMatches(
            raw: raw, segments: segments, allExactSyllables: allExactSyllables,
            mapping: mapping, fuzzy: fuzzy, query: &query, into: &collector
        )
        // 3. Abbreviated-initial (`简拼`) matches for short initial-only sequences (e.g. `zg`, `nh`).
        if segments.count >= 2, segments.count <= 4, segments.allSatisfy({ $0.count == 1 }) {
            for item in initialMatches(for: segments, in: lexicons, limit: limit) {
                collector.add(item, consumed: raw.count)
            }
        }
        // 4. Prefix-span candidates (longest matching prefix first) for multi-step selection.
        addPrefixCandidates(segments: segments, mapping: mapping, query: &query, into: &collector)
        // 5. Partial-prefix completions (e.g. `zhon` → `中`, `中国`).
        if collector.items.count < limit {
            for item in prefixCompletions(for: mapping.clean, in: lexicons, limit: limit) {
                collector.add(item, consumed: raw.count)
            }
        }
        // 6. Raw Latin fallback.
        if collector.items.count < limit {
            collector.add(raw, consumed: raw.count)
        }
        return demoteDeprioritized(collector.items, raw: raw, deprioritized: deprioritized)
    }

    private static func demoteDeprioritized(
        _ items: [Candidate],
        raw: String,
        deprioritized: Set<String>
    ) -> [Candidate] {
        guard !deprioritized.isEmpty else { return items }
        let hasRaw = items.last?.text == raw
        let core = hasRaw ? items.dropLast() : items[...]
        var result = core.filter { !deprioritized.contains($0.text) }
        result.append(contentsOf: core.filter { deprioritized.contains($0.text) })
        if hasRaw, let last = items.last {
            result.append(last)
        }
        return result
    }

    private static func cleanKeyAndMap(for raw: String) -> CleanMapping {
        var clean = ""
        var rawEnd: [Int] = [0]
        var explicitBreaks = Set<Int>()
        var count = 0
        for char in raw.lowercased() {
            count += 1
            if char == "ü" {
                clean.append("v")
                rawEnd.append(count)
            } else if char >= "a", char <= "z" {
                clean.append(char)
                rawEnd.append(count)
            } else if char == "'", !clean.isEmpty {
                explicitBreaks.insert(clean.count)
            }
        }
        return CleanMapping(clean: clean, rawEnd: rawEnd, explicitBreaks: explicitBreaks)
    }

    static func composeSentence(
        segments: [String],
        rawLength: Int,
        mapping: CleanMapping,
        query: inout QueryContext
    ) -> Candidate? {
        let count = segments.count
        var cleanOffsets = [Int](repeating: 0, count: count + 1)
        for idx in 0 ..< count {
            cleanOffsets[idx + 1] = cleanOffsets[idx] + segments[idx].count
        }
        let negInf: Float = -1e9
        var dpScore = [Float](repeating: negInf, count: count + 1)
        var dpText = [String](repeating: "", count: count + 1)
        var dpPrev = [Int](repeating: -1, count: count + 1)
        dpScore[0] = 0

        for end in 1 ... count {
            let minStart = max(0, end - 4)
            for start in minStart ..< end where dpScore[start] > negInf * 0.5 {
                let spanKey = segments[start ..< end].joined()
                let ctx = start == 0 ? query.before : [dpText[start]]
                guard let best = query.lookupRanked(
                    spanKey, before: ctx, maxRerank: maxSentenceRerankEntries
                ).first
                else { continue }
                let spanLen = end - start
                let bonus: Float = spanLen > 1 ? 2.0 * Float(spanLen - 1) : 0
                let score = dpScore[start] + Float(best.frequency) * 0.1 + bonus
                if score > dpScore[end] {
                    dpScore[end] = score
                    dpText[end] = best.spelling
                    dpPrev[end] = start
                }
            }
        }
        guard dpScore[count] > negInf * 0.5 else { return nil }
        var parts: [String] = []
        var cursor = count
        while cursor > 0 {
            parts.append(dpText[cursor])
            cursor = dpPrev[cursor]
        }
        parts.reverse()
        let consumed = mapping.rawEnd.last ?? rawLength
        return Candidate(text: parts.joined(), consumedLength: consumed)
    }

    private static func addPrefixCandidates(
        segments: [String],
        mapping: CleanMapping,
        query: inout QueryContext,
        into collector: inout CandidateCollector
    ) {
        guard segments.count >= 2, collector.items.count < collector.limit else { return }
        var cleanLengths: [Int] = []
        var running = 0
        for segment in segments {
            running += segment.count
            cleanLengths.append(running)
        }
        for segCount in stride(from: segments.count - 1, through: 1, by: -1) {
            guard collector.items.count < collector.limit else { return }
            let prefixKey = segments[..<segCount].joined()
            let cleanLen = cleanLengths[segCount - 1]
            let consumed = cleanLen < mapping.rawEnd.count ? mapping.rawEnd[cleanLen] : mapping.rawEnd.last ?? 0
            let matches = query.lookupRanked(prefixKey)
            for match in matches.prefix(segCount == 1 ? 6 : 3) {
                collector.add(match.spelling, consumed: consumed)
                if collector.items.count >= collector.limit { return }
            }
        }
    }
}

extension PinyinComposer {
    private struct InitialWalker {
        let initials: [Character]
        let lexicon: Lexicon
        var visits = 0
        let maxVisits = 400
        var results: [Lexicon.Entry] = []

        mutating func walk(node: Lexicon.NodeID, segIndex: Int) {
            guard visits < maxVisits else { return }
            visits += 1
            if segIndex == initials.count {
                results.append(contentsOf: lexicon.entries(of: node))
                return
            }
            guard let syllables = PinyinComposer.syllablesByFirstLetter[initials[segIndex]] else { return }
            for syllable in syllables {
                guard visits < maxVisits else { return }
                var current = node
                var matched = true
                for byte in syllable.utf8 {
                    guard byte >= 97, byte <= 122, let next = lexicon.child(of: current, letter: byte - 97) else {
                        matched = false
                        break
                    }
                    current = next
                }
                if matched {
                    walk(node: current, segIndex: segIndex + 1)
                }
            }
        }
    }

    static func initialMatches(for segments: [String], in lexicons: [Lexicon], limit: Int) -> [String] {
        let initials = segments.compactMap(\.first)
        var bestBySpelling: [String: UInt8] = [:]
        for lexicon in lexicons where lexicon.script == .latin {
            var walker = InitialWalker(initials: initials, lexicon: lexicon)
            walker.walk(node: Lexicon.root, segIndex: 0)
            for entry in walker.results {
                bestBySpelling[entry.spelling] = max(bestBySpelling[entry.spelling] ?? 0, entry.frequency)
            }
        }
        return bestBySpelling.sorted { lhs, rhs in
            lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
        }.prefix(limit).map(\.key)
    }

    static func prefixCompletions(for clean: String, in lexicons: [Lexicon], limit: Int) -> [String] {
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
                guard current.depth < 4 else { continue }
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
}
