import Foundation

/// `CNG3` v5 Modified Kneser-Ney 4-gram layout and scoring (`docs/decisions.md` T2.4).
///
/// Header (64 bytes, little-endian):
/// magic `"CNG3"`, version `5`, `words`, `bigrams`, `biContexts`, `trigrams`, `triContexts`,
/// `fourgrams`, `levels`, `step`, `lexEntries`, `lexPool`, `unigramNormalizer`, `backoffLevels`,
/// `knStep`, `knUnigramNormalizer`.
///
/// Raw marginal `unigrams` remain at offset `64` so `unigramLogProbability(of:)` stays exact for
/// `UserUnigramTable`, while `knUnigrams` holds normalized continuation probabilities for backoff.
/// Suffix-grouping `ctx3` by `c2(u, v)` lets one `c2` lookup serve both 4-grams and 3-grams.
extension NGramModel {
    struct V5Context: Sendable {
        var zeroth: Int?
        var first: Int?
        var second: Int
    }

    struct V5Layout: Sendable {
        var knUnigrams: Int
        var uniBackoff: Int
        var context3Start: Int
        var context3Word: Int
        var fourgramStart: Int
        var fourgramWord: Int
        var quadBook: [Float]
        var bo1Book: [Float]
        var bo2Book: [Float]
        var bo3Book: [Float]
        var knStep: Float
        var knUnigramNormalizer: Float
    }

    private struct V5HeaderCounts {
        var words: Int
        var bigrams: Int
        var biContexts: Int
        var trigrams: Int
        var triContexts: Int
        var fourgrams: Int
        var levels: Int
        var backoffLevels: Int
    }

    private static func v5HeaderCounts(of data: Data, lexicon: Lexicon) -> V5HeaderCounts? {
        let counts = V5HeaderCounts(
            words: u32(data, 8), bigrams: u32(data, 12), biContexts: u32(data, 16),
            trigrams: u32(data, 20), triContexts: u32(data, 24), fourgrams: u32(data, 28),
            levels: u32(data, 32), backoffLevels: u32(data, 52)
        )
        let lexEntries = u32(data, 40)
        guard (1 ... 64).contains(counts.levels),
              (1 ... 64).contains(counts.backoffLevels),
              lexicon.entryCount == lexEntries,
              counts.words == lexEntries + 2
        else { return nil }
        return counts
    }

    static func v5Layout(of data: Data, lexicon: Lexicon?) -> Layout? {
        guard data.count >= 64,
              data.prefix(4) == Data("CNG3".utf8),
              u32(data, 4) == 5,
              let lexicon,
              let counts = v5HeaderCounts(of: data, lexicon: lexicon)
        else { return nil }

        var layout = Layout()
        layout.words = counts.words
        layout.contexts = counts.biContexts
        layout.compact = true
        layout.lexicon = lexicon
        layout.step = loadFloat(data, 36)
        layout.unigramNormalizer = loadFloat(data, 48)
        let knStep = loadFloat(data, 56)
        let knNorm = loadFloat(data, 60)

        var offset = 64
        layout.unigrams = offset
        offset += padded(counts.words)
        let knUnigrams = offset
        offset += padded(counts.words)
        guard offset + 12 * counts.levels + 12 * counts.backoffLevels <= data.count else { return nil }
        layout.bigramBook = loadFloats(data, offset, counts.levels)
        offset += 4 * counts.levels
        layout.trigramBook = loadFloats(data, offset, counts.levels)
        offset += 4 * counts.levels
        let quadBook = loadFloats(data, offset, counts.levels)
        offset += 4 * counts.levels
        let bo1Book = loadFloats(data, offset, counts.backoffLevels)
        offset += 4 * counts.backoffLevels
        let bo2Book = loadFloats(data, offset, counts.backoffLevels)
        offset += 4 * counts.backoffLevels
        let bo3Book = loadFloats(data, offset, counts.backoffLevels)
        offset += 4 * counts.backoffLevels
        let uniBackoff = offset
        offset += padded(counts.words)
        guard let v5Body = v5TableOffsets(
            &layout, startOffset: offset, counts: counts, dataCount: data.count,
            knUnigrams: knUnigrams, uniBackoff: uniBackoff,
            books: [quadBook, bo1Book, bo2Book, bo3Book], knStep: knStep, knNorm: knNorm
        ) else { return nil }
        layout.v5Layout = v5Body
        return layout
    }

    // swiftlint:disable:next function_parameter_count
    private static func v5TableOffsets(
        _ layout: inout Layout, startOffset: Int, counts: V5HeaderCounts, dataCount: Int,
        knUnigrams: Int, uniBackoff: Int, books: [[Float]], knStep: Float, knNorm: Float
    ) -> V5Layout? {
        var offset = startOffset
        layout.bigramStart = offset
        offset += 4 * (counts.words + 1)
        layout.bigramWord = offset
        offset += padded(3 * counts.bigrams)
        layout.contextStart = offset
        offset += 4 * (counts.words + 1)
        layout.contextWord = offset
        offset += padded(3 * counts.biContexts)
        layout.trigramStart = offset
        offset += 4 * (counts.biContexts + 1)
        layout.trigramWord = offset
        offset += padded(3 * counts.trigrams)
        let context3Start = offset
        offset += 4 * (counts.biContexts + 1)
        let context3Word = offset
        offset += padded(3 * counts.triContexts)
        let fourgramStart = offset
        offset += 4 * (counts.triContexts + 1)
        let fourgramWord = offset
        offset += padded(3 * counts.fourgrams)
        guard offset <= dataCount else { return nil }
        return V5Layout(
            knUnigrams: knUnigrams, uniBackoff: uniBackoff,
            context3Start: context3Start, context3Word: context3Word,
            fourgramStart: fourgramStart, fourgramWord: fourgramWord,
            quadBook: books[0], bo1Book: books[1], bo2Book: books[2], bo3Book: books[3],
            knStep: knStep, knUnigramNormalizer: knNorm
        )
    }

    func v5ContextIDs(_ context: [String]) -> V5Context {
        let ids = [startID] + context.suffix(3).map { id(for: $0) ?? unknownID }
        let tail = Array(ids.suffix(3))
        switch tail.count {
        case 3:
            return V5Context(zeroth: tail[0], first: tail[1], second: tail[2])
        case 2:
            return V5Context(zeroth: nil, first: tail[0], second: tail[1])
        default:
            return V5Context(zeroth: nil, first: nil, second: tail[0])
        }
    }

    private func v5HigherOrderScore(
        _ raw: UnsafeRawBufferPointer, _ word: Int, context: V5Context, layout: V5Layout
    ) -> (score: Float?, backoff: Float) {
        guard let first = context.first else { return (nil, 0) }
        let c2From = u32(raw, contextStart + 4 * first)
        let c2To = u32(raw, contextStart + 4 * first + 4)
        guard let ctx2 = findEntry(raw, context.second, in: contextWord, from: c2From, to: c2To) else {
            return (nil, 0)
        }
        var backoff: Float = 0
        if let zeroth = context.zeroth {
            let c3From = u32(raw, layout.context3Start + 4 * ctx2.index)
            let c3To = u32(raw, layout.context3Start + 4 * ctx2.index + 4)
            if let ctx3 = findEntry(raw, zeroth, in: layout.context3Word, from: c3From, to: c3To) {
                let qFrom = u32(raw, layout.fourgramStart + 4 * ctx3.index)
                let qTo = u32(raw, layout.fourgramStart + 4 * ctx3.index + 4)
                if let found = findEntry(raw, word, in: layout.fourgramWord, from: qFrom, to: qTo) {
                    return (layout.quadBook[found.code], 0)
                }
                if qFrom < qTo { backoff += layout.bo3Book[ctx3.code] }
            }
        }
        let tFrom = u32(raw, trigramStart + 4 * ctx2.index)
        let tTo = u32(raw, trigramStart + 4 * ctx2.index + 4)
        if let found = findEntry(raw, word, in: trigramWord, from: tFrom, to: tTo) {
            return (backoff + trigramBook[found.code], 0)
        }
        if tFrom < tTo { backoff += layout.bo2Book[ctx2.code] }
        return (nil, backoff)
    }

    func v5LogScore(
        _ raw: UnsafeRawBufferPointer, _ word: Int, context: V5Context, layout: V5Layout
    ) -> Float {
        if word == startID { return -.infinity }
        let higher = v5HigherOrderScore(raw, word, context: context, layout: layout)
        if let score = higher.score { return score }
        var backoff = higher.backoff
        let bFrom = u32(raw, bigramStart + 4 * context.second)
        let bTo = u32(raw, bigramStart + 4 * context.second + 4)
        if let found = findEntry(raw, word, in: bigramWord, from: bFrom, to: bTo) {
            return backoff + bigramBook[found.code]
        }
        if bFrom < bTo {
            backoff += layout.bo1Book[Int(raw[layout.uniBackoff + context.second])]
        }
        return backoff - byte(raw, layout.knUnigrams + word) * layout.knStep - layout.knUnigramNormalizer
    }

    private func insertV5HigherCandidates(
        _ raw: UnsafeRawBufferPointer, context: V5Context, layout: V5Layout, into candidates: inout Set<Int>
    ) {
        guard let first = context.first else { return }
        let c2From = u32(raw, contextStart + 4 * first)
        let c2To = u32(raw, contextStart + 4 * first + 4)
        guard let ctx2 = findEntry(raw, context.second, in: contextWord, from: c2From, to: c2To) else { return }
        if let zeroth = context.zeroth {
            let c3From = u32(raw, layout.context3Start + 4 * ctx2.index)
            let c3To = u32(raw, layout.context3Start + 4 * ctx2.index + 4)
            if let ctx3 = findEntry(raw, zeroth, in: layout.context3Word, from: c3From, to: c3To) {
                let qFrom = u32(raw, layout.fourgramStart + 4 * ctx3.index)
                let qTo = u32(raw, layout.fourgramStart + 4 * ctx3.index + 4)
                for index in qFrom ..< qTo {
                    candidates.insert(entry(raw, layout.fourgramWord, index).word)
                }
            }
        }
        let tFrom = u32(raw, trigramStart + 4 * ctx2.index)
        let tTo = u32(raw, trigramStart + 4 * ctx2.index + 4)
        for index in tFrom ..< tTo {
            candidates.insert(entry(raw, trigramWord, index).word)
        }
    }

    func v5Predictions(after context: [String], limit: Int, layout: V5Layout) -> [String] {
        guard let lexicon, limit > 0, !context.isEmpty else { return [] }
        let ctx = v5ContextIDs(context)
        let ranked: [(Int, Float)] = data.withUnsafeBytes { raw in
            var candidates = Set<Int>()
            insertV5HigherCandidates(raw, context: ctx, layout: layout, into: &candidates)
            let bFrom = u32(raw, bigramStart + 4 * ctx.second)
            let bTo = u32(raw, bigramStart + 4 * ctx.second + 4)
            for index in bFrom ..< bTo {
                candidates.insert(entry(raw, bigramWord, index).word)
            }
            candidates.remove(startID)
            candidates.remove(unknownID)
            return candidates.map { ($0, v5LogScore(raw, $0, context: ctx, layout: layout)) }
                .sorted { $0.1 > $1.1 }
        }
        var seen = Set<String>()
        var result: [String] = []
        for (wordID, _) in ranked {
            guard let word = lexicon.spelling(atEntry: wordID),
                  seen.insert(word.lowercased()).inserted
            else { continue }
            result.append(word)
            if result.count == limit { break }
        }
        return result
    }
}
