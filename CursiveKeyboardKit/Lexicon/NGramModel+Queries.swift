import Foundation

public extension NGramModel {
    /// The context's last two words as ids, `<s>` first (a sentence start is context too).
    internal func contextIDs(_ context: [String]) -> (first: Int?, second: Int) {
        let ids = [startID] + context.suffix(2).map { id(for: $0) ?? unknownID }
        let words = Array(ids.suffix(2))
        return words.count == 2 ? (words[0], words[1]) : (nil, words[0])
    }

    /// Like `logProbabilities(of:after:)`, nil only for parity with callers that expect a model
    /// that can't use some contexts (this one uses every context, sentence starts included).
    func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        logProbabilities(of: candidates, after: context)
    }

    /// The likeliest next words after the context, best first (`<s>` and `<unk>` never). Only
    /// for tables that share the dictionary's vocabulary (format 3), which can spell their ids.
    /// Candidates come from the context's trigrams, then its last word's bigrams; each is scored
    /// with the full back-off (`logScore`).
    func predictions(after context: [String], limit: Int) -> [String] {
        // None at a sentence start, as before (the bar would offer "The", "I" everywhere).
        if let v5Layout {
            return v5Predictions(after: context, limit: limit, layout: v5Layout)
        }
        guard compact, let lexicon, limit > 0, !context.isEmpty else { return [] }
        let (first, second) = contextIDs(context)
        let ranked: [(Int, Float)] = data.withUnsafeBytes { raw in
            var candidates = Set<Int>()
            if let first {
                let from = u32(raw, contextStart + 4 * first), to = u32(raw, contextStart + 4 * first + 4)
                if let ctx = findEntry(raw, second, in: contextWord, from: from, to: to) {
                    let start = u32(raw, trigramStart + 4 * ctx.index), end = u32(raw, trigramStart + 4 * ctx.index + 4)
                    for index in start ..< end {
                        candidates.insert(entry(raw, trigramWord, index).word)
                    }
                }
            }
            let from = u32(raw, bigramStart + 4 * second), to = u32(raw, bigramStart + 4 * second + 4)
            for index in from ..< to {
                candidates.insert(entry(raw, bigramWord, index).word)
            }
            candidates.remove(startID)
            candidates.remove(unknownID)
            return candidates.map { ($0, logScore(raw, $0, first: first, second: second)) }
                .sorted { $0.1 > $1.1 }
        }
        var seen = Set<String>()
        var result: [String] = []
        for (id, _) in ranked {
            guard let word = lexicon.spelling(atEntry: id), seen.insert(word.lowercased()).inserted else { continue }
            result.append(word)
            if result.count == limit {
                break
            }
        }
        return result
    }

    /// Log score of each candidate after the context (the words before it in the sentence; empty
    /// at a sentence start). Candidates outside the vocabulary score as `<unk>`.
    func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
        if let v5Layout {
            let ctx = v5ContextIDs(context)
            return data.withUnsafeBytes { raw in
                candidates.map {
                    v5LogScore(raw, id(for: $0) ?? unknownID, context: ctx, layout: v5Layout)
                }
            }
        }
        let (first, second) = contextIDs(context)
        return data.withUnsafeBytes { raw in
            candidates.map { logScore(raw, id(for: $0) ?? unknownID, first: first, second: second) }
        }
    }

    /// Normalized background unigram log-probability of `word` in the n-gram table, or nil when
    /// `word` is outside the vocabulary (so callers can distinguish known words from `<unk>`).
    func unigramLogProbability(of word: String) -> Float? {
        guard let wordID = id(for: word), wordID != startID, wordID != unknownID else { return nil }
        return data.withUnsafeBytes { raw in
            -byte(raw, unigrams + wordID) * step - unigramNormalizer
        }
    }

    func unigramLogProbabilities(of candidates: [String]) -> [Float?] {
        data.withUnsafeBytes { raw in
            candidates.map { word in
                guard let wordID = id(for: word), wordID != startID, wordID != unknownID else { return nil }
                return -byte(raw, unigrams + wordID) * step - unigramNormalizer
            }
        }
    }
}

extension NGramModel {
    /// The word's id: lowercased, curly apostrophes made straight.
    func id(for word: String) -> Int? {
        if let lexicon {
            return lexicon.entryIndex(ofLowercased: word)
        }
        return id(exactly: word.lowercased().replacingOccurrences(of: "’", with: "'"))
    }

    func id(exactly word: String) -> Int? {
        let key = Array(word.utf8)
        return data.withUnsafeBytes { raw -> Int? in
            var low = 0, high = vocabularySize
            while low < high {
                let mid = (low + high) / 2
                let start = Int(raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * mid, as: UInt32.self))
                let end = Int(raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * mid + 4, as: UInt32.self))
                let order = compare(raw, from: wordBlob + start, count: end - start, with: key)
                if order == 0 {
                    return mid
                }
                if order < 0 {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            return nil
        }
    }
}
