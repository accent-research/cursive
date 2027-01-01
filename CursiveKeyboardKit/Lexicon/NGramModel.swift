import Foundation

/// An n-gram context model (`training/cursive_train/ngrams.py`, format "CNG1"): stupid-backoff
/// scores for a candidate word given the two words before it, read from a memory-mapped file.
/// The keyboard's context model (phase 6 of `docs/training-plan.md`): it ranks swiped words and
/// makes next-word predictions. Words are lowercased; each sentence starts with `<s>`, so it
/// also scores a sentence's first word.
public final nonisolated class NGramModel: @unchecked Sendable {
    /// log 0.4 per backoff step (stupid backoff).
    static let backoff = Float(log(0.4))

    let data: Data
    let vocabularySize: Int
    let step: Float
    let wordOffsets: Int
    let wordBlob: Int
    let unigrams: Int
    let bigramStart: Int
    let bigramWord: Int
    let bigramScore: Int
    let trigramContexts: Int
    let trigramContextCount: Int
    let trigramStart: Int
    let trigramWord: Int
    let trigramScore: Int
    /// Format 2 (compact): 3-byte entries (18-bit word id, 6-bit score code), score codebooks,
    /// trigram contexts grouped by first word.
    let compact: Bool
    let bigramBook: [Float]
    let trigramBook: [Float]
    let contextStart: Int
    let contextWord: Int
    /// Format 3: word ids are this lexicon's entry indices (no word list in the file).
    let lexicon: Lexicon?
    /// Format 3 version 5: Modified Kneser-Ney 4-gram codebooks and offsets (nil for v1–v4).
    let v5Layout: V5Layout?
    /// Ids of `<s>` and `<unk>`, ordinary entries of the sorted vocabulary.
    private(set) var startID = 0
    private(set) var unknownID = 0
    /// log ∑_{w ∉ {<s>, <unk>}} exp(-q[w] · step), so `unigramLogProbability(of:)` is normalized.
    private(set) var unigramNormalizer: Float = 0

    /// `lexicon`: the dictionary a format-3 table shares its word ids with (must be the one it
    /// was built against: checked by entry count). Ignored for formats 1 and 2.
    public init?(contentsOf url: URL, lexicon: Lexicon? = nil) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 36,
              let layout = Self.v5Layout(of: data, lexicon: lexicon)
              ?? Self.compactLayout(of: data, lexicon: lexicon)
              ?? Self.plainLayout(of: data)
        else { return nil }
        self.data = data
        vocabularySize = layout.words
        step = layout.step
        wordOffsets = layout.wordOffsets
        wordBlob = layout.wordBlob
        unigrams = layout.unigrams
        bigramStart = layout.bigramStart
        bigramWord = layout.bigramWord
        bigramScore = layout.bigramScore
        trigramContexts = layout.trigramContexts
        trigramContextCount = layout.contexts
        trigramStart = layout.trigramStart
        trigramWord = layout.trigramWord
        trigramScore = layout.trigramScore
        compact = layout.compact
        bigramBook = layout.bigramBook
        trigramBook = layout.trigramBook
        contextStart = layout.contextStart
        contextWord = layout.contextWord
        self.lexicon = layout.lexicon
        v5Layout = layout.v5Layout
        if layout.lexicon != nil {
            // Format 3: `<s>` and `<unk>` come after the dictionary's entries.
            startID = layout.words - 2
            unknownID = layout.words - 1
            if let precomputed = layout.unigramNormalizer, precomputed.isFinite, precomputed > 0 {
                unigramNormalizer = precomputed
            } else {
                unigramNormalizer = computeUnigramNormalizer()
            }
            return
        }
        guard let start = id(exactly: "<s>"), let unknown = id(exactly: "<unk>") else { return nil }
        startID = start
        unknownID = unknown
        unigramNormalizer = computeUnigramNormalizer()
    }

    private func computeUnigramNormalizer() -> Float {
        let weights = (0 ..< 256).map { exp(-Double($0) * Double(step)) }
        var total = 0.0
        data.withUnsafeBytes { raw in
            for index in 0 ..< vocabularySize where index != startID && index != unknownID {
                total += weights[Int(raw[unigrams + index])]
            }
        }
        return total > 0 ? Float(log(total)) : 0
    }

    @inline(__always)
    func u32(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> Int {
        Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    @inline(__always)
    func u64(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
        raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
    }

    @inline(__always)
    func byte(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> Float {
        Float(raw[offset])
    }

    func compare(_ raw: UnsafeRawBufferPointer, from offset: Int, count: Int, with key: [UInt8]) -> Int {
        for index in 0 ..< min(count, key.count) {
            let byte = raw[offset + index]
            if byte != key[index] {
                return byte < key[index] ? -1 : 1
            }
        }
        return count == key.count ? 0 : (count < key.count ? -1 : 1)
    }

    /// Index of `word` in the sorted u32 run [from, to), or nil.
    func find(_ raw: UnsafeRawBufferPointer, _ word: Int, in base: Int, from: Int, to: Int) -> Int? {
        var low = from, high = to
        while low < high {
            let mid = (low + high) / 2
            let value = u32(raw, base + 4 * mid)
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

    func trigramContext(_ raw: UnsafeRawBufferPointer, _ first: Int, _ second: Int) -> Int? {
        let key = UInt64(first) << 32 | UInt64(second)
        var low = 0, high = trigramContextCount
        while low < high {
            let mid = (low + high) / 2
            let value = u64(raw, trigramContexts + 8 * mid)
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
    @inline(__always)
    func entry(_ raw: UnsafeRawBufferPointer, _ base: Int, _ index: Int) -> (word: Int, code: Int) {
        let offset = base + 3 * index
        let value = Int(raw[offset]) | Int(raw[offset + 1]) << 8 | Int(raw[offset + 2]) << 16
        return (value & 0x3FFFF, value >> 18)
    }

    /// Index of `word` in the sorted 3-byte entries [from, to), with its code.
    func findEntry(
        _ raw: UnsafeRawBufferPointer, _ word: Int, in base: Int, from: Int, to: Int
    ) -> (index: Int, code: Int)? {
        var low = from, high = to
        while low < high {
            let mid = (low + high) / 2
            let found = entry(raw, base, mid)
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

    func compactLogScore(_ raw: UnsafeRawBufferPointer, _ word: Int, first: Int?, second: Int) -> Float {
        if let first {
            let from = u32(raw, contextStart + 4 * first), to = u32(raw, contextStart + 4 * first + 4)
            if let context = findEntry(raw, second, in: contextWord, from: from, to: to) {
                let start = u32(raw, trigramStart + 4 * context.index)
                let end = u32(raw, trigramStart + 4 * context.index + 4)
                if let found = findEntry(raw, word, in: trigramWord, from: start, to: end) {
                    return trigramBook[found.code]
                }
            }
        }
        let from = u32(raw, bigramStart + 4 * second), to = u32(raw, bigramStart + 4 * second + 4)
        if let found = findEntry(raw, word, in: bigramWord, from: from, to: to) {
            return Self.backoff + bigramBook[found.code]
        }
        return 2 * Self.backoff - byte(raw, unigrams + word) * step
    }

    /// Stupid-backoff log score of `word` after `first second` (ids; `first` may be nil),
    /// reading from a single `withUnsafeBytes` scope.
    func logScore(_ raw: UnsafeRawBufferPointer, _ word: Int, first: Int?, second: Int) -> Float {
        if compact {
            return compactLogScore(raw, word, first: first, second: second)
        }
        if let first, let context = trigramContext(raw, first, second) {
            let from = u32(raw, trigramStart + 4 * context), to = u32(raw, trigramStart + 4 * context + 4)
            if let index = find(raw, word, in: trigramWord, from: from, to: to) {
                return -byte(raw, trigramScore + index) * step
            }
        }
        let from = u32(raw, bigramStart + 4 * second), to = u32(raw, bigramStart + 4 * second + 4)
        if let index = find(raw, word, in: bigramWord, from: from, to: to) {
            return Self.backoff - byte(raw, bigramScore + index) * step
        }
        return 2 * Self.backoff - byte(raw, unigrams + word) * step
    }

    /// Stupid-backoff log score of `word` after `first second` (ids; `first` may be nil).
    func logScore(_ word: Int, first: Int?, second: Int) -> Float {
        data.withUnsafeBytes { logScore($0, word, first: first, second: second) }
    }
}

/// Reading the file's layout, by format.
extension NGramModel {
    /// Where each part of the file starts (byte offsets), and the counts the lookups need.
    struct Layout {
        var words = 0, contexts = 0
        var step: Float = 0
        var wordOffsets = 0, wordBlob = 0, unigrams = 0
        var bigramStart = 0, bigramWord = 0, bigramScore = 0
        var trigramContexts = 0, trigramStart = 0, trigramWord = 0, trigramScore = 0
        var compact = false
        var bigramBook: [Float] = [], trigramBook: [Float] = []
        var contextStart = 0, contextWord = 0
        var lexicon: Lexicon?
        /// Format 3 versions 4 and 5: the unigram normalizer packed in the header (nil for version 3).
        var unigramNormalizer: Float?
        var v5Layout: V5Layout?
    }

    static func u32(_ data: Data, _ offset: Int) -> Int {
        Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
    }

    static func loadFloat(_ data: Data, _ offset: Int) -> Float {
        data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
    }

    static func padded(_ count: Int) -> Int {
        (count + 3) / 4 * 4
    }

    static func loadFloats(_ data: Data, _ offset: Int, _ count: Int) -> [Float] {
        (0 ..< count).map { index in
            data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 4 * index, as: Float.self) }
        }
    }

    /// Formats 2 and 3 (compact; format 3 shares word ids with `lexicon`). Nil for another
    /// format or a file that doesn't fit.
    static func compactLayout(of data: Data, lexicon: Lexicon?) -> Layout? {
        let version = u32(data, 4)
        let shared = data.prefix(4) == Data("CNG3".utf8) && (version == 3 || version == 4)
        guard shared || (data.prefix(4) == Data("CNG2".utf8) && version == 2) else { return nil }
        var layout = Layout()
        let words = u32(data, 8), bigrams = u32(data, 12), contexts = u32(data, 16), trigrams = u32(data, 20)
        let levels = u32(data, 24)
        layout.words = words
        layout.contexts = contexts
        layout.compact = true
        layout.step = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: Float.self) }
        var offset: Int
        if shared {
            guard let lexicon, lexicon.entryCount == u32(data, 32), words == lexicon.entryCount + 2 else { return nil }
            layout.lexicon = lexicon
            if version == 4 {
                guard data.count >= 44 else { return nil }
                layout.unigramNormalizer = data.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: 40, as: Float.self)
                }
                offset = 44
            } else {
                offset = 40
            }
        } else {
            let blobBytes = u32(data, 32)
            offset = 36
            layout.wordOffsets = offset
            offset += 4 * (words + 1)
            layout.wordBlob = offset
            offset += padded(blobBytes)
        }
        layout.unigrams = offset
        offset += padded(words)
        layout.bigramBook = loadFloats(data, offset, levels)
        layout.trigramBook = loadFloats(data, offset + 4 * levels, levels)
        offset += 8 * levels
        layout.bigramStart = offset
        offset += 4 * (words + 1)
        layout.bigramWord = offset
        offset += padded(3 * bigrams)
        layout.contextStart = offset
        offset += 4 * (words + 1)
        layout.contextWord = offset
        offset += padded(3 * contexts)
        layout.trigramStart = offset
        offset += 4 * (contexts + 1)
        layout.trigramWord = offset
        offset += padded(3 * trigrams)
        return offset <= data.count ? layout : nil
    }

    /// Format 1: plain 4-byte entries with a word list.
    static func plainLayout(of data: Data) -> Layout? {
        guard data.prefix(4) == Data("CNG1".utf8), u32(data, 4) == 1 else { return nil }
        var layout = Layout()
        let words = u32(data, 8), bigrams = u32(data, 12), contexts = u32(data, 16), trigrams = u32(data, 20)
        let blobBytes = u32(data, 28)
        layout.words = words
        layout.contexts = contexts
        layout.step = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: Float.self) }
        var offset = 32
        layout.wordOffsets = offset
        offset += 4 * (words + 1)
        layout.wordBlob = offset
        offset += padded(blobBytes)
        layout.unigrams = offset
        offset += padded(words)
        layout.bigramStart = offset
        offset += 4 * (words + 1)
        layout.bigramWord = offset
        offset += 4 * bigrams
        layout.bigramScore = offset
        offset += padded(bigrams)
        layout.trigramContexts = offset
        offset += 8 * contexts
        layout.trigramStart = offset
        offset += 4 * (contexts + 1)
        layout.trigramWord = offset
        offset += 4 * trigrams
        layout.trigramScore = offset
        offset += padded(trigrams)
        return offset <= data.count ? layout : nil
    }
}
