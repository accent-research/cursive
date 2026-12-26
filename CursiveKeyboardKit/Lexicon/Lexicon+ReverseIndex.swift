import Foundation

/// Lazy, thread-safe reverse index mapping entry UTF-8 spellings back to their first global
/// entry index. Used only when `LexiconFormat.key(for:script:)` returns `nil` (explicit-key
/// `CVLX` v1 lexicons such as Simplified Chinese Pinyin, where trie keys are Latin readings
/// while spellings and `CNG3` n-gram vocabulary entries are Hanzi).
final nonisolated class ReverseSpellingIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var sortedEntries: [UInt32]?

    var isBuilt: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sortedEntries != nil
    }

    func clearCache() {
        lock.lock()
        sortedEntries = nil
        lock.unlock()
    }

    func lookup(in lexicon: Lexicon, word: String) -> Int? {
        let entries = index(for: lexicon)
        guard !entries.isEmpty else { return nil }
        let matched = word.utf8.withContiguousStorageIfAvailable { target in
            binarySearch(entries: entries, in: lexicon, target: target)
        }
        if let matched {
            return matched
        }
        let target = Array(word.utf8)
        return target.withUnsafeBufferPointer { buffer in
            binarySearch(entries: entries, in: lexicon, target: buffer)
        }
    }

    private func binarySearch(
        entries: [UInt32],
        in lexicon: Lexicon,
        target: UnsafeBufferPointer<UInt8>
    ) -> Int? {
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            let entryID = Int(entries[mid])
            let cmp = lexicon.comparePoolSpelling(ofEntry: entryID, with: target)
            if cmp < 0 {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < entries.count else { return nil }
        let candidateID = Int(entries[low])
        return lexicon.comparePoolSpelling(ofEntry: candidateID, with: target) == 0 ? candidateID : nil
    }

    private func index(for lexicon: Lexicon) -> [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        if let sortedEntries {
            return sortedEntries
        }
        var entries = [UInt32](0 ..< UInt32(lexicon.entryCount))
        entries.sort { lhs, rhs in
            let cmp = lexicon.comparePoolSpellings(Int(lhs), Int(rhs))
            return cmp != 0 ? cmp < 0 : lhs < rhs
        }
        sortedEntries = entries
        return entries
    }
}

extension Lexicon {
    func entryIndexBySpelling(_ word: String) -> Int? {
        reverseIndex.lookup(in: self, word: word)
    }

    private func poolRange(ofEntry index: Int) -> (start: Int, length: Int) {
        let base = entriesOffset + index * LexiconFormat.entrySize
        let offset = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: base, as: UInt32.self)))
        let length = Int(bytes[base + 4])
        return (poolOffset + offset, length)
    }

    fileprivate func comparePoolSpellings(_ lhs: Int, _ rhs: Int) -> Int {
        let left = poolRange(ofEntry: lhs)
        let right = poolRange(ofEntry: rhs)
        let shared = min(left.length, right.length)
        for offset in 0 ..< shared {
            let aByte = bytes[left.start + offset]
            let bByte = bytes[right.start + offset]
            if aByte != bByte { return aByte < bByte ? -1 : 1 }
        }
        return left.length == right.length ? 0 : (left.length < right.length ? -1 : 1)
    }

    fileprivate func comparePoolSpelling(ofEntry index: Int, with target: UnsafeBufferPointer<UInt8>) -> Int {
        let range = poolRange(ofEntry: index)
        let shared = min(range.length, target.count)
        for offset in 0 ..< shared {
            let aByte = bytes[range.start + offset]
            let bByte = target[offset]
            if aByte != bByte { return aByte < bByte ? -1 : 1 }
        }
        return range.length == target.count ? 0 : (range.length < target.count ? -1 : 1)
    }
}
