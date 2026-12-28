import Foundation

/// Compact K=3 contextual beam-Viterbi sentence conversion for `JapaneseComposer`, combining
/// unigram frequencies, `CNG3` contextual log-probabilities, and optional Mozc `CCON` v1
/// quantized POS-class transition costs.
extension JapaneseComposer {
    static let sentenceBeamWidth = 3
    static let sentenceSpanEntries = 3
    static let sentenceWordPenalty: Float = 4.5
    static let sentenceLMWeight: Float = 0.65
    static let sentenceLMFloor: Float = -14.0
    static let sentenceConnectionWeight: Float = 0.25

    struct SentenceState {
        var score: Float
        var text: String
        var prevPos: Int
        var prevSlot: Int
        var lastWords: [String]
        var lastEntryIndex: Int?
    }

    static func composeSentence(chars: [Character], query: inout QueryContext) -> String? {
        let count = chars.count
        var beams = [[SentenceState]](repeating: [], count: count + 1)
        beams[0] = [
            SentenceState(
                score: 0, text: "", prevPos: -1, prevSlot: -1,
                lastWords: Array(query.before.suffix(2)), lastEntryIndex: nil
            ),
        ]
        for start in 0 ..< count where !beams[start].isEmpty {
            let maxEnd = min(count, start + 8)
            for end in (start + 1) ... maxEnd {
                expandSentenceSpan(start: start, end: end, chars: chars, query: &query, beams: &beams)
            }
        }
        guard !beams[count].isEmpty else { return nil }
        var bestSlot = 0
        var bestFinal: Float = -.infinity
        for (slot, state) in beams[count].enumerated() {
            let eosBonus: Float = if let conn = query.connectionMatrix, let idx = state.lastEntryIndex {
                sentenceConnectionWeight * conn.eosScore(afterEntry: idx)
            } else {
                0
            }
            let total = state.score + eosBonus
            if total > bestFinal {
                bestFinal = total
                bestSlot = slot
            }
        }
        var parts: [String] = []
        var pos = count
        var slot = bestSlot
        while pos > 0 {
            let state = beams[pos][slot]
            parts.append(state.text)
            pos = state.prevPos
            slot = state.prevSlot
        }
        return parts.reversed().joined()
    }

    private static func expandSentenceSpan(
        start: Int,
        end: Int,
        chars: [Character],
        query: inout QueryContext,
        beams: inout [[SentenceState]]
    ) {
        let slice = String(chars[start ..< end])
        let spanKey = JapaneseRomajiConverter.hiraganaToKey(slice)
        let raw = query.rawEntries(spanKey)
        guard !raw.isEmpty else {
            guard end - start == 1 else { return }
            for (slot, state) in beams[start].enumerated() {
                insertSentenceState(
                    SentenceState(
                        score: state.score - 26.0, text: slice, prevPos: start, prevSlot: slot,
                        lastWords: [], lastEntryIndex: nil
                    ),
                    into: &beams[end]
                )
            }
            return
        }
        let head = Array(raw.prefix(sentenceSpanEntries))
        let headSpellings = head.map(\.spelling)
        let headIndices = head.map { query.entryIndex(forKey: spanKey, spelling: $0.spelling) }
        for (slot, state) in beams[start].enumerated() {
            expandSentenceState(
                start: start, end: end, slot: slot, state: state,
                head: head, headSpellings: headSpellings, headIndices: headIndices,
                query: query, beams: &beams
            )
        }
    }

    private static func expandSentenceState( // swiftlint:disable:this function_parameter_count
        start: Int,
        end: Int,
        slot: Int,
        state: SentenceState,
        head: [Lexicon.Entry],
        headSpellings: [String],
        headIndices: [Int?],
        query: QueryContext,
        beams: inout [[SentenceState]]
    ) {
        let activeModel: (any ContextModel)? = if start == 0 {
            query.contextModel
        } else {
            (query.contextModel as? BlendedContextModel)?.ngram ?? query.contextModel
        }
        let lmScores: [Float]? = if let model = activeModel, !state.lastWords.isEmpty {
            model.contextualLogProbabilities(of: headSpellings, after: state.lastWords)
        } else {
            nil
        }
        for idx in head.indices {
            let entry = head[idx]
            let unigram = (Float(entry.frequency) - 255.0) * 0.08
            let lmTerm: Float = if let lmScores {
                sentenceLMWeight * max(lmScores[idx], sentenceLMFloor)
            } else {
                0
            }
            let connTerm: Float = if let conn = query.connectionMatrix, let entryIdx = headIndices[idx] {
                sentenceConnectionWeight * conn.transitionScore(
                    fromPrevEntry: state.lastEntryIndex, toEntry: entryIdx
                )
            } else {
                0
            }
            let suffix = state.lastWords.last.map { [$0, entry.spelling] } ?? [entry.spelling]
            insertSentenceState(
                SentenceState(
                    score: state.score + unigram + lmTerm + connTerm - sentenceWordPenalty,
                    text: entry.spelling, prevPos: start, prevSlot: slot,
                    lastWords: suffix, lastEntryIndex: headIndices[idx]
                ),
                into: &beams[end]
            )
        }
    }

    private static func insertSentenceState(_ candidate: SentenceState, into bucket: inout [SentenceState]) {
        if let existing = bucket.firstIndex(where: {
            $0.lastWords == candidate.lastWords && $0.lastEntryIndex == candidate.lastEntryIndex
        }) {
            if candidate.score > bucket[existing].score {
                bucket[existing] = candidate
            } else {
                return
            }
        } else {
            bucket.append(candidate)
        }
        bucket.sort { $0.score > $1.score }
        if bucket.count > sentenceBeamWidth {
            bucket.removeLast()
        }
    }
}
