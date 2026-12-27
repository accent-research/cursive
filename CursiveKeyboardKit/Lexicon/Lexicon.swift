import Foundation

/// A read-only lexicon (see `LexiconFormat`), memory-mapped from a file so its pages stay
/// clean and evictable instead of counting against the keyboard's memory limit.
public final nonisolated class Lexicon: @unchecked Sendable {
    public typealias NodeID = UInt32

    public struct Entry: Equatable, Sendable {
        public var spelling: String
        /// 0–255, log scale.
        public var frequency: UInt8
    }

    public let nodeCount: Int
    public let entryCount: Int
    public let isDictionaryPack: Bool
    public let script: ScriptAlphabet
    let bytes: UnsafeRawBufferPointer
    private let release: () -> Void
    private let nodesOffset: Int
    let entriesOffset: Int
    let poolOffset: Int
    let reverseIndex = ReverseSpellingIndex()

    public static let root: NodeID = 0

    /// Maps the file read-only. Nil if it's missing or not a valid lexicon.
    public convenience init?(contentsOf url: URL, isDictionaryPack: Bool = false) {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size > 0 else { return nil }
        let size = Int(info.st_size)
        guard let address = mmap(nil, size, PROT_READ, MAP_PRIVATE, descriptor, 0), address != MAP_FAILED else {
            return nil
        }
        let buffer = UnsafeRawBufferPointer(start: address, count: size)
        self.init(bytes: buffer, isDictionaryPack: isDictionaryPack) { munmap(address, size) }
    }

    /// Copies the data (tests, freshly built lexicons).
    public convenience init?(data: Data, isDictionaryPack: Bool = false) {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: max(data.count, 1), alignment: 16)
        data.copyBytes(to: buffer)
        self.init(bytes: UnsafeRawBufferPointer(buffer), isDictionaryPack: isDictionaryPack) { buffer.deallocate() }
    }

    private init?(bytes: UnsafeRawBufferPointer, isDictionaryPack: Bool, release: @escaping () -> Void) {
        func header(_ index: Int) -> Int {
            Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)))
        }
        guard bytes.count >= LexiconFormat.headerSize,
              UInt32(header(0)) == LexiconFormat.magic
        else {
            release()
            return nil
        }
        let formatVersion = UInt32(header(1))
        let script: ScriptAlphabet
        if formatVersion == LexiconFormat.version {
            script = .latin
        } else if formatVersion == LexiconFormat.versionV2,
                  let parsed = ScriptAlphabet(rawValue: UInt32(header(5)))
        {
            script = parsed
        } else {
            release()
            return nil
        }
        let nodeCount = header(2)
        let entryCount = header(3)
        let poolSize = header(4)
        let nodesOffset = LexiconFormat.headerSize
        let entriesOffset = nodesOffset + nodeCount * LexiconFormat.nodeSize
        let poolOffset = entriesOffset + entryCount * LexiconFormat.entrySize
        guard nodeCount > 0, poolOffset + poolSize <= bytes.count else {
            release()
            return nil
        }
        self.bytes = bytes
        self.isDictionaryPack = isDictionaryPack
        self.script = script
        self.release = release
        self.nodeCount = nodeCount
        self.entryCount = entryCount
        self.nodesOffset = nodesOffset
        self.entriesOffset = entriesOffset
        self.poolOffset = poolOffset
    }

    deinit {
        release()
    }

    /// Drops lazily constructed transient caches (such as the reverse spelling index built for
    /// explicit-key CJK/Indic lexicons) to lower idle dirty memory.
    public func clearTransientCaches() {
        reverseIndex.clearCache()
    }

    var isReverseIndexBuilt: Bool {
        reverseIndex.isBuilt
    }

    // MARK: - Nodes

    @inline(__always)
    private func u32(_ offset: Int) -> UInt32 {
        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    @inline(__always)
    private func nodeBase(_ node: NodeID) -> Int {
        nodesOffset + Int(node) * LexiconFormat.nodeSize
    }

    /// The node's children, contiguous and in letter order.
    @inline(__always)
    public func children(of node: NodeID) -> Range<NodeID> {
        let base = nodeBase(node)
        let first = u32(base)
        return first ..< first + NodeID(bytes[base + 8])
    }

    /// 0–25 for a–z (255 for the root).
    @inline(__always)
    public func letter(of node: NodeID) -> UInt8 {
        bytes[nodeBase(node) + 9]
    }

    @inline(__always)
    public func entryCount(of node: NodeID) -> Int {
        Int(bytes[nodeBase(node) + 10])
    }

    /// The highest frequency of any word at or below this node.
    @inline(__always)
    public func bestFrequency(below node: NodeID) -> UInt8 {
        bytes[nodeBase(node) + 11]
    }

    /// Spellings ending at this node, most frequent first.
    public func entries(of node: NodeID) -> [Entry] {
        let base = nodeBase(node)
        let first = Int(u32(base + 4))
        return (0 ..< Int(bytes[base + 10])).map { entry(at: first + $0) }
    }

    /// Every entry, in storage order. For the small user lexicons (a few hundred words).
    public func allEntries() -> [Entry] {
        (0 ..< entryCount).map(entry(at:))
    }

    private func entry(at index: Int) -> Entry {
        let base = entriesOffset + index * LexiconFormat.entrySize
        let start = poolOffset + Int(u32(base))
        let length = Int(bytes[base + 4])
        let utf8 = UnsafeRawBufferPointer(rebasing: bytes[start ..< start + length])
        // swiftlint:disable:next optional_data_string_conversion
        let spelling = String(decoding: utf8, as: UTF8.self) // the builder only writes valid UTF-8
        return Entry(spelling: spelling, frequency: bytes[base + 5])
    }

    /// The child for a letter (0–25), if any. Children are stored in ascending letter order.
    @inline(__always)
    public func child(of node: NodeID, letter: UInt8) -> NodeID? {
        for child in children(of: node) {
            let childLetter = self.letter(of: child)
            if childLetter == letter { return child }
            if childLetter > letter { return nil }
        }
        return nil
    }

    /// The node reached by a whole key, if it exists.
    public func node(forKey key: [UInt8]) -> NodeID? {
        var node = Self.root
        for letter in key {
            guard let next = child(of: node, letter: letter) else { return nil }
            node = next
        }
        return node
    }

    /// The spelling of the entry at a global index (an n-gram table's word id), nil if out of range.
    public func spelling(atEntry index: Int) -> String? {
        guard index >= 0, index < entryCount else { return nil }
        return entry(at: index).spelling
    }

    /// The global index of an exact `spelling` stored under an explicit trie `key` (O(key.count),
    /// zero reverse-index build). Used by `JapaneseComposer` to look up `CCON` POS classes.
    public func entryIndex(forKey key: String, spelling: String) -> Int? {
        guard let encoded = LexiconFormat.key(for: key, script: script),
              let node = node(forKey: encoded)
        else { return nil }
        let base = nodeBase(node)
        let first = Int(u32(base + 4))
        let count = Int(bytes[base + 10])
        for index in first ..< first + count where entry(at: index).spelling == spelling {
            return index
        }
        return nil
    }

    /// The global index of the first entry (in file order) whose spelling, lowercased with
    /// straight apostrophes, is `word` lowercased: the word's id in an n-gram table that shares
    /// this lexicon's vocabulary (`NGramModel`, format CNG3). "Hill" and "hill" share one id.
    public func entryIndex(ofLowercased word: String) -> Int? {
        guard let key = LexiconFormat.key(for: word, script: script) else {
            return entryIndexBySpelling(word)
        }
        guard let node = node(forKey: key) else { return nil }
        let base = nodeBase(node)
        let first = Int(u32(base + 4))
        let count = Int(bytes[base + 10])
        guard count > 0 else { return nil }
        if word.utf8.allSatisfy({ $0 < 0x80 }) {
            let wordUTF8 = word.utf8
            let wordLen = wordUTF8.count
            var wanted: String?
            for index in first ..< first + count {
                let entryBase = entriesOffset + index * LexiconFormat.entrySize
                let start = poolOffset + Int(u32(entryBase))
                let length = Int(bytes[entryBase + 4])
                if let asciiMatch = asciiCaseInsensitiveEquals(
                    poolStart: start, length: length, wordUTF8: wordUTF8, wordLen: wordLen
                ) {
                    if asciiMatch { return index }
                    continue
                }
                let normalizedWanted = wanted ?? word.lowercased()
                wanted = normalizedWanted
                if entry(at: index).spelling.lowercased().replacingOccurrences(of: "’", with: "'") == normalizedWanted {
                    return index
                }
            }
            return nil
        }
        let wanted = word.lowercased().replacingOccurrences(of: "’", with: "'")
        for index in first ..< first + count
            where entry(at: index).spelling.lowercased().replacingOccurrences(of: "’", with: "'") == wanted
        {
            return index
        }
        return nil
    }

    /// Compares a pool UTF-8 slice against an all-ASCII `wordUTF8` case-insensitively without
    /// allocating a `String`. Returns `nil` if the pool slice contains non-ASCII bytes.
    @inline(__always)
    private func asciiCaseInsensitiveEquals(
        poolStart: Int, length: Int, wordUTF8: String.UTF8View, wordLen: Int
    ) -> Bool? {
        var allASCII = true
        for offset in 0 ..< length where bytes[poolStart + offset] >= 0x80 {
            allASCII = false
            break
        }
        guard allASCII else { return nil }
        guard length == wordLen else { return false }
        var poolIndex = poolStart
        for byte in wordUTF8 {
            let lhs = byte >= 65 && byte <= 90 ? byte &+ 32 : byte
            let raw = bytes[poolIndex]
            let rhs = raw >= 65 && raw <= 90 ? raw &+ 32 : raw
            if lhs != rhs { return false }
            poolIndex += 1
        }
        return true
    }

    /// Spellings for a word as typed (e.g. "dont" → ["don't", "dont"?]), most frequent first.
    public func lookup(_ word: String) -> [Entry] {
        guard let key = LexiconFormat.key(for: word, script: script), let node = node(forKey: key) else { return [] }
        return entries(of: node)
    }
}
