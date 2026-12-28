import Foundation

/// The neural context model's word vocabulary, binary-packed into one contiguous, mmap-able
/// `Data` buffer (roadmap §3.1.2) instead of a heap `[String]` and `[String: Int32]`: a
/// 20-byte header, `(count + 1)` word offsets, a sorted lookup table of token ids, then the
/// words' UTF-8 bytes. Ids are positions in the word list; ids 0–2 are <pad>, <s> and <unk>
/// (plus ids 3–8 for morphological/casing `<unk-*>` buckets when present) and are never looked up.
///
/// File format (little-endian):
///   header:      magic "CVOC" (0x434F5643), u32 version (1), u32 count, u32 lookupCount, u32 poolSize
///   wordOffsets: u32[count + 1], byte offsets into the pool; word `id` spans
///                [offsets[id], offsets[id + 1])
///   sortedLookup: u32[lookupCount], token ids (ids > 2, non-empty words) sorted by their
///                raw UTF-8 bytes, for the binary search in `id(of:)`
///   pool:        poolSize bytes, the words' UTF-8
public nonisolated struct ContextVocab: Sendable {
    static let magic: UInt32 = 0x434F_5643 // "CVOC" little-endian
    static let version: UInt32 = 1
    static let headerSize = 20

    public static let padID: Int32 = 0
    public static let startID: Int32 = 1
    public static let unknownID: Int32 = 2
    public static let unkCapID: Int32 = 3
    public static let unkIngID: Int32 = 4
    public static let unkEdID: Int32 = 5
    public static let unkLyID: Int32 = 6
    public static let unkSID: Int32 = 7
    public static let unkNumID: Int32 = 8

    let data: Data
    private let countValue: Int
    private let lookupCount: Int
    private let wordOffsets: Int
    private let sortedLookup: Int
    private let pool: Int

    /// The number of words (ids `0 ..< count`).
    public var count: Int { countValue }

    /// First non-special word id (`9` when morphological `<unk-*>` buckets are present, else `3`).
    public var firstWordIndex: Int {
        countValue >= 9 && word(at: 3) == "<unk-cap>" ? 9 : 3
    }

    /// Whether this vocabulary includes the six morphological/casing `<unk-*>` buckets.
    public var hasMorphologicalUnknowns: Bool {
        firstWordIndex == 9
    }

    /// Validates the header and bounds; the buffer is kept as-is (no heap word list).
    public init?(data: Data) {
        guard data.count >= Self.headerSize else { return nil }
        func u32(_ offset: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
        }
        guard u32(0) == Int(Self.magic), u32(4) == Int(Self.version) else { return nil }
        let count = u32(8), lookupCount = u32(12), poolSize = u32(16)
        let wordOffsets = Self.headerSize
        let sortedLookup = wordOffsets + 4 * (count + 1)
        let pool = sortedLookup + 4 * lookupCount
        guard pool + poolSize <= data.count, u32(wordOffsets + 4 * count) <= poolSize else { return nil }
        self.data = data
        countValue = count
        self.lookupCount = lookupCount
        self.wordOffsets = wordOffsets
        self.sortedLookup = sortedLookup
        self.pool = pool
    }

    /// Maps the file when it's already a packed `.cvoc`; otherwise reads it as UTF-8 text
    /// (one word per line, the model's `vocab.txt`) and packs it into one buffer.
    public init?(contentsOf url: URL) {
        guard let loaded = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if loaded.count >= 4, loaded.prefix(4) == Data("CVOC".utf8) {
            self.init(data: loaded)
        } else {
            self.init(data: Self.build(fromTextData: loaded))
        }
    }

    /// Packs UTF-8 text (one word per line) into the binary format.
    public static func build(fromTextData textData: Data) -> Data {
        build(words: (String(bytes: textData, encoding: .utf8) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
    }

    /// Packs `words` (ids are positions) into the binary format.
    public static func build(words: [String]) -> Data {
        let specialCount = words.count >= 9 && words[3] == "<unk-cap>" ? 9 : 3
        var pool = Data()
        var offsets = [UInt32](repeating: 0, count: words.count + 1)
        var lookup: [UInt32] = []
        for (index, word) in words.enumerated() {
            offsets[index] = UInt32(pool.count)
            pool.append(contentsOf: word.utf8)
            if index >= specialCount, !word.isEmpty {
                lookup.append(UInt32(index))
            }
        }
        offsets[words.count] = UInt32(pool.count)
        lookup.sort { words[Int($0)].utf8.lexicographicallyPrecedes(words[Int($1)].utf8) }
        var file = Data(capacity: Self.headerSize + 4 * (2 * words.count + 1 + lookup.count) + pool.count)
        file.appendLE(Self.magic)
        file.appendLE(Self.version)
        file.appendLE(UInt32(words.count))
        file.appendLE(UInt32(lookup.count))
        file.appendLE(UInt32(pool.count))
        for offset in offsets { file.appendLE(offset) }
        for token in lookup { file.appendLE(token) }
        file.append(pool)
        return file
    }

    /// Resolves `rawWord` to its token id, falling back to morphological/casing `<unk-*>` buckets
    /// when present in the vocabulary, or `<unk>` otherwise.
    public func tokenID(of rawWord: String, isSentenceStart: Bool = false) -> Int32 {
        if let known = id(of: rawWord) {
            return known
        }
        if hasMorphologicalUnknowns {
            return Self.classifyMorphologicalUnknown(rawWord, isSentenceStart: isSentenceStart)
        }
        return Self.unknownID
    }

    /// Maps an out-of-vocabulary word to its morphological/casing bucket, matching `lm_data.py`.
    public static func classifyMorphologicalUnknown(_ rawWord: String, isSentenceStart: Bool = false) -> Int32 {
        let normalized = rawWord
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
        let low = normalized.lowercased()
        if low.contains(where: \.isNumber) {
            return unkNumID
        }
        if low.count >= 5, low.hasSuffix("ing") {
            return unkIngID
        }
        if low.count >= 4, low.hasSuffix("ed") {
            return unkEdID
        }
        if low.count >= 4, low.hasSuffix("ly") {
            return unkLyID
        }
        let midSentenceCap = !isSentenceStart && (normalized.first?.isUppercase == true) && !low.hasSuffix("'s")
        let allCapsAlpha = normalized.count >= 2 && normalized.allSatisfy { $0.isLetter && $0.isUppercase }
        if midSentenceCap || allCapsAlpha {
            return unkCapID
        }
        let possessiveS = low.count >= 4 && low.hasSuffix("'s")
        let pluralS = low.count >= 4 && low.hasSuffix("s")
            && !low.hasSuffix("ss") && !low.hasSuffix("us") && !low.hasSuffix("is")
        if possessiveS || pluralS {
            return unkSID
        }
        return unknownID
    }

    /// The word's id: lowercased, curly apostrophes made straight (as the text vocabulary's
    /// dictionary was), then a binary search over the sorted lookup table comparing raw UTF-8
    /// bytes — no `String` is built for any candidate. Nil for <pad>, <s>, <unk> and misses.
    public func id(of word: String) -> Int32? {
        let folded = word.replacingOccurrences(of: "’", with: "'")
        if let found = lookupKey(Array(folded.lowercased().utf8)) {
            return found
        }
        // Turkish / Azerbaijani dotted-I / dotless-I fallback for capitalized sentence starts.
        if folded.contains("İ") || folded.contains("I") {
            let turkic = folded
                .replacingOccurrences(of: "İ", with: "i")
                .replacingOccurrences(of: "I", with: "ı")
                .lowercased()
            return lookupKey(Array(turkic.utf8))
        }
        return nil
    }

    private func lookupKey(_ key: [UInt8]) -> Int32? {
        data.withUnsafeBytes { raw -> Int32? in
            var low = 0, high = lookupCount
            while low < high {
                let mid = (low + high) / 2
                let token = Int(raw.loadUnaligned(fromByteOffset: sortedLookup + 4 * mid, as: UInt32.self))
                let start = pool + Int(raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * token, as: UInt32.self))
                let end = pool + Int(raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * token + 4, as: UInt32.self))
                let order = compare(raw, from: start, count: end - start, with: key)
                if order == 0 { return Int32(token) }
                if order < 0 { low = mid + 1 } else { high = mid }
            }
            return nil
        }
    }

    /// The word at `id`, "" when out of range.
    public func word(at id: Int) -> String {
        guard id >= 0, id < countValue else { return "" }
        return data.withUnsafeBytes { raw -> String in
            let start = pool + Int(raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * id, as: UInt32.self))
            let end = pool + Int(raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * id + 4, as: UInt32.self))
            // swiftlint:disable:next optional_data_string_conversion
            return String(decoding: UnsafeRawBufferPointer(rebasing: raw[start ..< end]), as: UTF8.self)
        }
    }

    /// Whether the word at `id` is empty (the vocabulary's padding slots).
    public func isEmptyWord(at id: Int) -> Bool {
        guard id >= 0, id < countValue else { return true }
        return data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * id, as: UInt32.self)
                == raw.loadUnaligned(fromByteOffset: wordOffsets + 4 * id + 4, as: UInt32.self)
        }
    }

    /// Lexicographic comparison of the pool slice [from, from + count) against `key`.
    private func compare(_ raw: UnsafeRawBufferPointer, from: Int, count: Int, with key: [UInt8]) -> Int {
        for index in 0 ..< min(count, key.count) where raw[from + index] != key[index] {
            return raw[from + index] < key[index] ? -1 : 1
        }
        return count == key.count ? 0 : (count < key.count ? -1 : 1)
    }
}

private extension Data {
    mutating func appendLE(_ value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
