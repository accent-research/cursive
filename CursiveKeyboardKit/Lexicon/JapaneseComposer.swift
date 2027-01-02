import Foundation

/// On-device Japanese Kana-Kanji composition engine (zero networking, pure Swift).
///
/// Uses explicit-key `CVLX` v1 lexicons (canonical Hepburn Latin keys → Kanji/Kana spellings),
/// supporting exact lookup, Viterbi multi-bunsetsu sentence conversion, always-available Hiragana
/// and Katakana forms, prefix-span selection, partial-prefix completions, and offensive-word
/// demotion.
public nonisolated enum JapaneseComposer {
    public struct Candidate: Equatable, Sendable {
        public var text: String
        /// Characters consumed from the live display buffer (`hiragana + pendingLatin`).
        public var consumedLength: Int

        public init(text: String, consumedLength: Int) {
            self.text = text
            self.consumedLength = consumedLength
        }
    }

    private struct CandidateCollector {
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

    private static let maxRerankEntries = SuggestionBarView.maxSlots

    struct QueryContext {
        let lexicons: [Lexicon]
        let primaryLexicon: Lexicon?
        let contextModel: (any ContextModel)?
        let connectionMatrix: JapaneseConnectionMatrix?
        let before: [String]
        var rawCache: [String: [Lexicon.Entry]] = [:]
        var indexCache: [String: Int] = [:]

        mutating func entryIndex(forKey key: String, spelling: String) -> Int? {
            guard connectionMatrix != nil, let primaryLexicon else { return nil }
            let cacheKey = key + "\t" + spelling
            if let cached = indexCache[cacheKey] {
                return cached >= 0 ? cached : nil
            }
            let found = primaryLexicon.entryIndex(forKey: key, spelling: spelling)
            indexCache[cacheKey] = found ?? -1
            return found
        }

        mutating func rawEntries(_ key: String) -> [Lexicon.Entry] {
            guard !key.isEmpty else { return [] }
            if let cached = rawCache[key] {
                return cached
            }
            var bestBySpelling: [String: UInt8] = [:]
            for lexicon in lexicons where lexicon.script == .latin {
                for entry in lexicon.lookup(key) {
                    bestBySpelling[entry.spelling] = max(bestBySpelling[entry.spelling] ?? 0, entry.frequency)
                }
            }
            let entries = bestBySpelling.map { Lexicon.Entry(spelling: $0.key, frequency: $0.value) }
                .sorted { lhs, rhs in
                    lhs.frequency != rhs.frequency ? lhs.frequency > rhs.frequency : lhs.spelling < rhs.spelling
                }
            rawCache[key] = entries
            return entries
        }

        mutating func lookupRanked(
            _ key: String,
            before overrideContext: [String]? = nil,
            maxRerank: Int = JapaneseComposer.maxRerankEntries
        ) -> [Lexicon.Entry] {
            let entries = rawEntries(key)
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

    /// Generates ranked Kanji/Kana candidates for the live `hiragana + pendingLatin` buffer.
    public static func candidates(
        forHiragana hiragana: String,
        pendingLatin: String = "",
        lexicons: [Lexicon],
        contextModel: (any ContextModel)? = nil,
        connectionMatrix: JapaneseConnectionMatrix? = nil,
        before context: [String] = [],
        deprioritized: Set<String> = [],
        limit: Int = SuggestionBarView.maxSlots
    ) -> [Candidate] {
        let display = hiragana + pendingLatin
        guard !display.isEmpty, limit > 0 else { return [] }
        let trailingN = pendingLatin == "n"
        let effectiveHiragana = trailingN ? hiragana + "ん" : hiragana
        let effectiveConsumed = trailingN ? hiragana.count + 1 : hiragana.count
        let fullKey = JapaneseRomajiConverter.hiraganaToKey(effectiveHiragana)
        var collector = CandidateCollector(limit: limit)
        let primary = lexicons.first { $0.script == .latin }
        var query = QueryContext(
            lexicons: lexicons, primaryLexicon: primary, contextModel: contextModel,
            connectionMatrix: connectionMatrix, before: context
        )

        // 1. Exact full-span matches.
        if !fullKey.isEmpty {
            for item in query.lookupRanked(fullKey) {
                collector.add(item.spelling, consumed: effectiveConsumed)
            }
        }
        // 2. Viterbi multi-bunsetsu sentence conversion across Hiragana spans.
        let hiraChars = Array(effectiveHiragana)
        if hiraChars.count >= 2, let sentence = composeSentence(chars: hiraChars, query: &query) {
            collector.add(sentence, consumed: effectiveConsumed)
        }
        // 3. Exact Hiragana and Katakana forms are always offered.
        if !effectiveHiragana.isEmpty {
            collector.add(effectiveHiragana, consumed: effectiveConsumed)
            let katakana = JapaneseRomajiConverter.toKatakana(effectiveHiragana)
            if katakana != effectiveHiragana {
                collector.add(katakana, consumed: effectiveConsumed)
            }
        }
        // 4. Prefix-span candidates (longest Hiragana prefix first) for bunsetsu-by-bunsetsu commit.
        addPrefixCandidates(chars: hiraChars, query: &query, into: &collector)
        // 5. Partial-prefix completions (e.g. `ariga` -> `ありがとう`).
        let partialKey = JapaneseRomajiConverter.hiraganaToKey(hiragana) + pendingLatin.lowercased()
        if collector.items.count < limit, !partialKey.isEmpty {
            for completion in prefixCompletions(for: partialKey, in: lexicons, limit: limit) {
                collector.add(completion, consumed: display.count)
            }
        }
        // 6. Raw buffer fallback.
        if collector.items.count < limit {
            collector.add(display, consumed: display.count)
        }
        return demoteDeprioritized(collector.items, raw: display, deprioritized: deprioritized)
    }

    private static func addPrefixCandidates(
        chars: [Character],
        query: inout QueryContext,
        into collector: inout CandidateCollector
    ) {
        guard chars.count >= 2, collector.items.count < collector.limit else { return }
        for prefixLen in stride(from: chars.count - 1, through: 1, by: -1) {
            guard collector.items.count < collector.limit else { return }
            let prefix = String(chars[..<prefixLen])
            let key = JapaneseRomajiConverter.hiraganaToKey(prefix)
            guard !key.isEmpty else { continue }
            let matches = query.lookupRanked(key)
            for match in matches.prefix(prefixLen == 1 ? 4 : 3) {
                collector.add(match.spelling, consumed: prefixLen)
                if collector.items.count >= collector.limit { return }
            }
        }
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
}
