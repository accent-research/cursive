import Foundation

/// An n-gram context model (`training/cursive_train/ngrams.py`, format "CNG1"): stupid-backoff
/// scores for a candidate word given the two words before it, read from a memory-mapped file.
/// R&D for our own context model (phase 6 of `docs/training-plan.md`); not used by the keyboard
/// yet. Words are lowercased; each sentence starts with `<s>`, so unlike FUTO's model it also
/// scores a sentence's first word.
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
    /// Ids of `<s>` and `<unk>`, ordinary entries of the sorted vocabulary.
    private(set) var startID = 0
    private(set) var unknownID = 0

    public init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 32,
              data.prefix(4) == Data("CNG1".utf8)
        else { return nil }
        func u32(_ offset: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
        }
        guard u32(4) == 1 else { return nil }
        let words = u32(8), bigrams = u32(12), contexts = u32(16), trigrams = u32(20), blobBytes = u32(28)
        step = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: Float.self) }
        func padded(_ n: Int) -> Int {
            (n + 3) / 4 * 4
        }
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
        id(exactly: word.lowercased().replacingOccurrences(of: "’", with: "'"))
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

    /// Stupid-backoff log score of `word` after `first second` (ids; `first` may be nil).
    func logScore(_ word: Int, first: Int?, second: Int) -> Float {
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

    /// Log score of each candidate after the context (the words before it in the sentence; empty
    /// at a sentence start). Candidates outside the vocabulary score as `<unk>`.
    public func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
        let (first, second) = contextIDs(context)
        return candidates.map { logScore(id(for: $0) ?? unknownID, first: first, second: second) }
    }
}
