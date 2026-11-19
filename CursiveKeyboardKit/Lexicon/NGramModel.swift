import Foundation

/// An n-gram context model (`training/cursive_train/ngrams.py`, format "CNG1"): stupid-backoff
/// scores for a candidate word given the two words before it, read from a memory-mapped file.
/// The keyboard's context model (phase 6 of `docs/training-plan.md`): it ranks swiped words and
/// makes next-word predictions. Words are lowercased; each sentence starts with `<s>`, so it
/// also scores a sentence's first word.
public final nonisolated class NGramModel: @unchecked Sendable {
    /// log 0.4 per backoff step (stupid backoff).
    static let backoff = Float(log(0.4))

    private let data: Data
    let vocabularySize: Int
    private let step: Float
    private let wordOffsets: Int
    private let wordBlob: Int
    private let unigrams: Int
    private let bigramStart: Int
    private let bigramWord: Int
    private let bigramScore: Int
    private let trigramContexts: Int
    private let trigramContextCount: Int
    private let trigramStart: Int
    private let trigramWord: Int
    private let trigramScore: Int
    /// Format 2 (compact): 3-byte entries (18-bit word id, 6-bit score code), score codebooks,
    /// trigram contexts grouped by first word.
    private let compact: Bool
    private let bigramBook: [Float]
    private let trigramBook: [Float]
    private let contextStart: Int
    private let contextWord: Int
    /// Format 3: word ids are this lexicon's entry indices (no word list in the file).
    private let lexicon: Lexicon?
    /// Ids of `<s>` and `<unk>`, ordinary entries of the sorted vocabulary.
    private(set) var startID = 0
    private(set) var unknownID = 0

    /// `lexicon`: the dictionary a format-3 table shares its word ids with (must be the one it
    /// was built against: checked by entry count). Ignored for formats 1 and 2.
    public init?(contentsOf url: URL, lexicon: Lexicon? = nil) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 36 else { return nil }
        func u32(_ offset: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
        }
        func floats(_ offset: Int, _ count: Int) -> [Float] {
            (0 ..< count).map { index in data.withUnsafeBytes { $0.loadUnaligned(
                fromByteOffset: offset + 4 * index,
                as: Float.self
            ) } }
        }
        func padded(_ n: Int) -> Int {
            (n + 3) / 4 * 4
        }
        let shared = data.prefix(4) == Data("CNG3".utf8) && u32(4) == 3
        if shared || (data.prefix(4) == Data("CNG2".utf8) && u32(4) == 2) {
            let words = u32(8), bigrams = u32(12), contexts = u32(16), trigrams = u32(20), levels = u32(24)
            step = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: Float.self) }
            var offset: Int
            if shared {
                guard let lexicon, lexicon.entryCount == u32(32), words == lexicon.entryCount + 2 else { return nil }
                self.lexicon = lexicon
                offset = 40
                wordOffsets = 0
                wordBlob = 0
            } else {
                self.lexicon = nil
                let blobBytes = u32(32)
                offset = 36
                wordOffsets = offset
                offset += 4 * (words + 1)
                wordBlob = offset
                offset += padded(blobBytes)
            }
            unigrams = offset
            offset += padded(words)
            bigramBook = floats(offset, levels)
            trigramBook = floats(offset + 4 * levels, levels)
            offset += 8 * levels
            bigramStart = offset
            offset += 4 * (words + 1)
            bigramWord = offset
            offset += padded(3 * bigrams)
            contextStart = offset
            offset += 4 * (words + 1)
            contextWord = offset
            offset += padded(3 * contexts)
            trigramStart = offset
            offset += 4 * (contexts + 1)
            trigramWord = offset
            offset += padded(3 * trigrams)
            guard offset <= data.count else { return nil }
            compact = true
            bigramScore = 0
            trigramContexts = 0
            trigramScore = 0
            self.data = data
            vocabularySize = words
            trigramContextCount = contexts
            if shared {
                startID = words - 2
                unknownID = words - 1
                return
            }
            guard let start = id(exactly: "<s>"), let unknown = id(exactly: "<unk>") else { return nil }
            startID = start
            unknownID = unknown
            return
        }
        self.lexicon = nil
        guard data.prefix(4) == Data("CNG1".utf8), u32(4) == 1 else { return nil }
        compact = false
        bigramBook = []
        trigramBook = []
        contextStart = 0
        contextWord = 0
        let words = u32(8), bigrams = u32(12), contexts = u32(16), trigrams = u32(20), blobBytes = u32(28)
        step = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: Float.self) }
        var offset = 32
        wordOffsets = offset
        offset += 4 * (words + 1)
        wordBlob = offset
        offset += padded(blobBytes)
        unigrams = offset
        offset += padded(words)
        bigramStart = offset
        offset += 4 * (words + 1)
        bigramWord = offset
        offset += 4 * bigrams
        bigramScore = offset
        offset += padded(bigrams)
        trigramContexts = offset
        offset += 8 * contexts
        trigramStart = offset
        offset += 4 * (contexts + 1)
        trigramWord = offset
        offset += 4 * trigrams
        trigramScore = offset
        offset += padded(trigrams)
        guard offset <= data.count else { return nil }
        self.data = data
        vocabularySize = words
        trigramContextCount = contexts
        guard let start = id(exactly: "<s>"), let unknown = id(exactly: "<unk>") else { return nil }
        startID = start
        unknownID = unknown
    }

    private func u32(_ offset: Int) -> Int {
        Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
    }

    private func u64(_ offset: Int) -> UInt64 {
        data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }
    }

    private func byte(_ offset: Int) -> Float {
        Float(data[data.startIndex + offset])
    }

    /// The word's id: lowercased, curly apostrophes made straight.
    func id(for word: String) -> Int? {
        if let lexicon {
            return lexicon.entryIndex(ofLowercased: word)
        }
        return id(exactly: word.lowercased().replacingOccurrences(of: "’", with: "'"))
    }

    private func id(exactly word: String) -> Int? {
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

    private func compare(_ raw: UnsafeRawBufferPointer, from offset: Int, count: Int, with key: [UInt8]) -> Int {
        for index in 0 ..< min(count, key.count) {
            let byte = raw[offset + index]
            if byte != key[index] {
                return byte < key[index] ? -1 : 1
            }
        }
        return count == key.count ? 0 : (count < key.count ? -1 : 1)
    }

    /// Index of `word` in the sorted u32 run [from, to), or nil.
    private func find(_ word: Int, in base: Int, from: Int, to: Int) -> Int? {
        var low = from, high = to
        while low < high {
            let mid = (low + high) / 2
            let value = u32(base + 4 * mid)
            if value == word {
                return mid
            }
            if value < word {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return nil
    }

    private func trigramContext(_ first: Int, _ second: Int) -> Int? {
        let key = UInt64(first) << 32 | UInt64(second)
        var low = 0, high = trigramContextCount
        while low < high {
            let mid = (low + high) / 2
            let value = u64(trigramContexts + 8 * mid)
            if value == key {
                return mid
            }
            if value < key {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return nil
    }

    /// A 3-byte entry: (word id, score code).
    private func entry(_ base: Int, _ index: Int) -> (word: Int, code: Int) {
        let offset = data.startIndex + base + 3 * index
        let value = Int(data[offset]) | Int(data[offset + 1]) << 8 | Int(data[offset + 2]) << 16
        return (value & 0x3FFFF, value >> 18)
    }

    /// Index of `word` in the sorted 3-byte entries [from, to), with its code.
    private func findEntry(_ word: Int, in base: Int, from: Int, to: Int) -> (index: Int, code: Int)? {
        var low = from, high = to
        while low < high {
            let mid = (low + high) / 2
            let found = entry(base, mid)
            if found.word == word {
                return (mid, found.code)
            }
            if found.word < word {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return nil
    }

    private func compactLogScore(_ word: Int, first: Int?, second: Int) -> Float {
        if let first {
            let from = u32(contextStart + 4 * first), to = u32(contextStart + 4 * first + 4)
            if let context = findEntry(second, in: contextWord, from: from, to: to) {
                let start = u32(trigramStart + 4 * context.index), end = u32(trigramStart + 4 * context.index + 4)
                if let found = findEntry(word, in: trigramWord, from: start, to: end) {
                    return trigramBook[found.code]
                }
            }
        }
        let from = u32(bigramStart + 4 * second), to = u32(bigramStart + 4 * second + 4)
        if let found = findEntry(word, in: bigramWord, from: from, to: to) {
            return Self.backoff + bigramBook[found.code]
        }
        return 2 * Self.backoff - byte(unigrams + word) * step
    }

    /// Stupid-backoff log score of `word` after `first second` (ids; `first` may be nil).
    func logScore(_ word: Int, first: Int?, second: Int) -> Float {
        if compact {
            return compactLogScore(word, first: first, second: second)
        }
        if let first, let context = trigramContext(first, second) {
            let from = u32(trigramStart + 4 * context), to = u32(trigramStart + 4 * context + 4)
            if let index = find(word, in: trigramWord, from: from, to: to) {
                return -byte(trigramScore + index) * step
            }
        }
        let from = u32(bigramStart + 4 * second), to = u32(bigramStart + 4 * second + 4)
        if let index = find(word, in: bigramWord, from: from, to: to) {
            return Self.backoff - byte(bigramScore + index) * step
        }
        return 2 * Self.backoff - byte(unigrams + word) * step
    }

    /// The context's last two words as ids, `<s>` first (a sentence start is context too).
    func contextIDs(_ context: [String]) -> (first: Int?, second: Int) {
        let ids = [startID] + context.suffix(2).map { id(for: $0) ?? unknownID }
        let words = Array(ids.suffix(2))
        return words.count == 2 ? (words[0], words[1]) : (nil, words[0])
    }

    /// Like `logProbabilities(of:after:)`, nil only for parity with callers that expect a model
    /// that can't use some contexts (this one uses every context, sentence starts included).
    public func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        logProbabilities(of: candidates, after: context)
    }

    /// The likeliest next words after the context, best first (`<s>` and `<unk>` never). Only
    /// for tables that share the dictionary's vocabulary (format 3), which can spell their ids.
    /// Candidates come from the context's trigrams, then its last word's bigrams; each is scored
    /// with the full back-off (`logScore`).
    public func predictions(after context: [String], limit: Int) -> [String] {
        // None at a sentence start, as before (the bar would offer "The", "I" everywhere).
        guard compact, let lexicon, limit > 0, !context.isEmpty else { return [] }
        let (first, second) = contextIDs(context)
        var candidates = Set<Int>()
        if let first {
            let from = u32(contextStart + 4 * first), to = u32(contextStart + 4 * first + 4)
            if let ctx = findEntry(second, in: contextWord, from: from, to: to) {
                let start = u32(trigramStart + 4 * ctx.index), end = u32(trigramStart + 4 * ctx.index + 4)
                for index in start ..< end {
                    candidates.insert(entry(trigramWord, index).word)
                }
            }
        }
        let from = u32(bigramStart + 4 * second), to = u32(bigramStart + 4 * second + 4)
        for index in from ..< to {
            candidates.insert(entry(bigramWord, index).word)
        }
        candidates.remove(startID)
        candidates.remove(unknownID)
        let ranked = candidates.map { ($0, logScore($0, first: first, second: second)) }
            .sorted { $0.1 > $1.1 }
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
    public func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
        let (first, second) = contextIDs(context)
        return candidates.map { logScore(id(for: $0) ?? unknownID, first: first, second: second) }
    }
}
