import Foundation

/// Trie-synchronized lexicon search and Viterbi sentence decoding over fuzzy Pinyin edges
/// (`docs/decisions.md` T2.2).
extension PinyinComposer {
    private struct TrieState {
        var node: Lexicon.NodeID
        var position: Int
        var syllables: Int
        var penalty: Float
    }

    private struct SpanWord {
        var start: Int
        var end: Int
        var spelling: String
        var frequency: UInt8
        var penalty: Float
        var syllables: Int
    }

    private static let maxTrieBeamPerPos = 16
    private static let maxWordSyllables = 4

    static func fuzzyCandidates(for request: FuzzyQuery) -> FuzzyResult {
        let length = request.cleanBytes.count
        guard length >= 2, length <= maxFuzzyLength else {
            return FuzzyResult(fullMatches: [], sentences: [], spatialPromotions: [])
        }
        let usableTaps: TapContext? = (request.tapContext?.points.count == length
            && (request.tapContext?.effectiveCentres.count ?? 0) >= 26) ? request.tapContext : nil
        var edgesByStart = [[SyllableEdge]](repeating: [], count: length)
        for start in 0 ..< length {
            edgesByStart[start] = syllableEdges(
                from: start, cleanBytes: request.cleanBytes,
                explicitBreaks: request.explicitBreaks, tapContext: usableTaps
            )
        }
        let spans = collectWordSpans(length: length, edgesByStart: edgesByStart, lexicons: request.lexicons)
        let crossSwaps = crossSyllableTranspositions(
            cleanBytes: request.cleanBytes, explicitBreaks: request.explicitBreaks, lexicons: request.lexicons
        )
        var fullMap: [String: FuzzyWord] = [:]
        for span in spans where span.start == 0 && span.end == length && span.penalty > 0 {
            let item = FuzzyWord(
                spelling: span.spelling, frequency: span.frequency,
                penalty: span.penalty, spanLength: length, syllableCount: span.syllables
            )
            keepBetter(item, in: &fullMap)
        }
        for swap in crossSwaps {
            keepBetter(swap, in: &fullMap)
        }
        let rankedFull = fullMap.values.sorted { lhs, rhs in
            let lScore = Float(lhs.frequency) * 0.1 - lhs.penalty * 2.2
            let rScore = Float(rhs.frequency) * 0.1 - rhs.penalty * 2.2
            return lScore != rScore ? lScore > rScore : lhs.frequency > rhs.frequency
        }
        let spatialPromotions = usableTaps == nil ? [] : rankedFull.filter { $0.penalty <= 1.9 }
        let sentences = fuzzyViterbiSentences(
            length: length, rawEnd: request.rawEnd, spans: spans, limit: max(2, request.limit / 3)
        )
        return FuzzyResult(
            fullMatches: Array(rankedFull.prefix(request.limit)),
            sentences: sentences,
            spatialPromotions: spatialPromotions
        )
    }

    static func addSentenceAndFuzzyMatches( // swiftlint:disable:this function_parameter_count
        raw: String, segments: [String], allExactSyllables: Bool, mapping: CleanMapping,
        fuzzy: FuzzyResult, query: inout QueryContext, into collector: inout CandidateCollector
    ) {
        if segments.count >= 2, allExactSyllables,
           let sentence = composeSentence(segments: segments, rawLength: raw.count, mapping: mapping, query: &query)
        {
            collector.add(sentence.text, consumed: sentence.consumedLength)
        }
        for item in fuzzy.fullMatches { collector.add(item.spelling, consumed: raw.count) }
        for sentence in fuzzy.sentences { collector.add(sentence.text, consumed: sentence.consumedLength) }
        if segments.count >= 2, !allExactSyllables,
           let sentence = composeSentence(segments: segments, rawLength: raw.count, mapping: mapping, query: &query)
        {
            collector.add(sentence.text, consumed: sentence.consumedLength)
        }
    }

    static func shouldPromoteSpatial(_ topSpatial: FuzzyWord, hasExactFull: Bool) -> Bool {
        if !hasExactFull && (topSpatial.frequency >= 140 || topSpatial.syllableCount >= 2) {
            return true
        }
        return topSpatial.penalty <= 1.5
    }

    private static func keepBetter(_ item: FuzzyWord, in map: inout [String: FuzzyWord]) {
        if let existing = map[item.spelling] {
            let newScore = Float(item.frequency) * 0.1 - item.penalty * 2.2
            let oldScore = Float(existing.frequency) * 0.1 - existing.penalty * 2.2
            if newScore <= oldScore { return }
        }
        map[item.spelling] = item
    }

    private static func crossSyllableTranspositions(
        cleanBytes: [UInt8], explicitBreaks: Set<Int>, lexicons: [Lexicon]
    ) -> [FuzzyWord] {
        var results: [FuzzyWord] = []
        let count = cleanBytes.count
        guard count >= 3 else { return results }
        for idx in 0 ..< (count - 1) where cleanBytes[idx] != cleanBytes[idx + 1] {
            if explicitBreaks.contains(idx + 1) { continue }
            var swapped = cleanBytes
            swapped.swapAt(idx, idx + 1)
            for lexicon in lexicons where lexicon.script == .latin {
                guard let node = lexicon.node(forKey: swapped) else { continue }
                for entry in lexicon.entries(of: node) {
                    results.append(FuzzyWord(
                        spelling: entry.spelling, frequency: entry.frequency,
                        penalty: 3.2, spanLength: count, syllableCount: 2
                    ))
                }
            }
        }
        return results
    }

    private static func collectWordSpans(
        length: Int, edgesByStart: [[SyllableEdge]], lexicons: [Lexicon]
    ) -> [SpanWord] {
        var bestByKey: [String: SpanWord] = [:]
        for lexicon in lexicons where lexicon.script == .latin {
            for wordStart in 0 ..< length {
                walkTrieFrom(
                    wordStart: wordStart, length: length, edgesByStart: edgesByStart,
                    lexicon: lexicon, into: &bestByKey
                )
            }
        }
        return Array(bestByKey.values)
    }

    private static func walkTrieFrom(
        wordStart: Int, length: Int, edgesByStart: [[SyllableEdge]],
        lexicon: Lexicon, into bestByKey: inout [String: SpanWord]
    ) {
        var buckets = [[TrieState]](repeating: [], count: length + 1)
        buckets[wordStart] = [TrieState(node: Lexicon.root, position: wordStart, syllables: 0, penalty: 0)]
        for pos in wordStart ..< length where !buckets[pos].isEmpty {
            let active = buckets[pos].sorted { $0.penalty < $1.penalty }.prefix(maxTrieBeamPerPos)
            for state in active where state.syllables < maxWordSyllables {
                for edge in edgesByStart[pos] {
                    let nextPenalty = state.penalty + edge.penalty
                    guard nextPenalty <= maxLatticePenalty else { continue }
                    guard let nextNode = advance(state.node, along: edge.bytes, in: lexicon) else { continue }
                    let nextSyls = state.syllables + 1
                    buckets[edge.end].append(
                        TrieState(node: nextNode, position: edge.end, syllables: nextSyls, penalty: nextPenalty)
                    )
                    if lexicon.entryCount(of: nextNode) > 0, let top = lexicon.entries(of: nextNode).first {
                        let span = SpanWord(
                            start: wordStart, end: edge.end, spelling: top.spelling,
                            frequency: top.frequency, penalty: nextPenalty, syllables: nextSyls
                        )
                        recordSpanWord(span, into: &bestByKey)
                    }
                }
            }
        }
    }

    private static func advance(_ start: Lexicon.NodeID, along bytes: [UInt8], in lexicon: Lexicon) -> Lexicon.NodeID? {
        var node = start
        for letter in bytes {
            guard let next = lexicon.child(of: node, letter: letter) else { return nil }
            node = next
        }
        return node
    }

    private static func recordSpanWord(_ span: SpanWord, into bestByKey: inout [String: SpanWord]) {
        let key = "\(span.start):\(span.end):\(span.spelling)"
        if let existing = bestByKey[key], existing.penalty <= span.penalty && existing.frequency >= span.frequency {
            return
        }
        bestByKey[key] = span
    }

    private static func fuzzyViterbiSentences(
        length: Int, rawEnd: [Int], spans: [SpanWord], limit: Int
    ) -> [Candidate] {
        var byEnd = [[SpanWord]](repeating: [], count: length + 1)
        for span in spans { byEnd[span.end].append(span) }
        let negInf: Float = -1e9
        var dpScore = [Float](repeating: negInf, count: length + 1)
        var dpText = [String](repeating: "", count: length + 1)
        var dpPen = [Float](repeating: 0, count: length + 1)
        var dpPrev = [Int](repeating: -1, count: length + 1)
        dpScore[0] = 0
        for end in 1 ... length {
            for span in byEnd[end] where dpScore[span.start] > negInf * 0.5 {
                let totalPen = dpPen[span.start] + span.penalty
                guard totalPen <= maxLatticePenalty + 1.2 else { continue }
                let bonus: Float = span.syllables > 1 ? 2.2 * Float(span.syllables - 1) : 0
                let score = dpScore[span.start] + Float(span.frequency) * 0.1 + bonus - span.penalty * 2.2
                if score > dpScore[end] {
                    dpScore[end] = score
                    dpText[end] = span.spelling
                    dpPen[end] = totalPen
                    dpPrev[end] = span.start
                }
            }
        }
        guard dpScore[length] > negInf * 0.5, dpPen[length] > 0 else { return [] }
        var parts: [String] = []
        var cursor = length
        while cursor > 0 {
            parts.append(dpText[cursor])
            cursor = dpPrev[cursor]
        }
        parts.reverse()
        let consumed = length < rawEnd.count ? rawEnd[length] : rawEnd.last ?? length
        return Array([Candidate(text: parts.joined(), consumedLength: consumed)].prefix(limit))
    }
}
