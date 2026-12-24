import Foundation

/// Builds a lexicon file (see `LexiconFormat`) from spellings and raw counts.
nonisolated enum LexiconBuilder {
    struct Word {
        var spelling: String
        var count: Double
        var explicitKey: String?

        init(spelling: String, count: Double, explicitKey: String? = nil) {
            self.spelling = spelling
            self.count = count
            self.explicitKey = explicitKey
        }
    }

    enum BuildError: Error, Equatable {
        case empty
        case tooManyEntries(key: String)
    }

    private struct KeyedSpelling: Hashable {
        var key: [UInt8]
        var spelling: String
    }

    private final class Node {
        var children: [UInt8: Node] = [:]
        var entries: [(spelling: String, frequency: UInt8)] = []
        var bestFrequency: UInt8 = 0
    }

    /// Words whose key can't be swiped (see `LexiconFormat.key(for:)`) are skipped; duplicate
    /// `(key, spelling)` entries keep the larger count. With `fixedFrequency`, every word gets
    /// that frequency instead of one scaled from the counts (small lexicons, such as learned
    /// words, where relative scaling would be meaningless).
    static func build(_ words: [Word], fixedFrequency: UInt8? = nil, script: ScriptAlphabet = .latin) throws -> Data {
        var bestCount: [KeyedSpelling: Double] = [:]
        for word in words {
            guard let keyBytes = LexiconFormat.key(for: word.explicitKey ?? word.spelling, script: script) else {
                continue
            }
            let entryKey = KeyedSpelling(key: keyBytes, spelling: word.spelling)
            bestCount[entryKey] = max(bestCount[entryKey] ?? 0, word.count)
        }
        guard !bestCount.isEmpty else { throw BuildError.empty }
        let items = bestCount.keys.sorted { lhs, rhs in
            if lhs.spelling != rhs.spelling { return lhs.spelling < rhs.spelling }
            return lhs.key.lexicographicallyPrecedes(rhs.key)
        }
        let frequencies = fixedFrequency.map { fixed in items.map { _ in fixed } }
            ?? LexiconFormat.frequencies(for: items.map { bestCount[$0] ?? 1 })

        let order = breadthFirst(trie(items, frequencies))
        return try encode(order, script: script)
    }

    /// The words in a trie by their swipe keys, each node with the best frequency below it.
    private static func trie(_ items: [KeyedSpelling], _ frequencies: [UInt8]) -> Node {
        let root = Node()
        for (item, frequency) in zip(items, frequencies) {
            var node = root
            node.bestFrequency = max(node.bestFrequency, frequency)
            for letter in item.key {
                let next = node.children[letter] ?? Node()
                node.children[letter] = next
                node = next
                node.bestFrequency = max(node.bestFrequency, frequency)
            }
            node.entries.append((item.spelling, frequency))
        }
        return root
    }

    /// The nodes in breadth-first order, which keeps each node's children contiguous.
    private static func breadthFirst(_ root: Node) -> [(node: Node, letter: UInt8)] {
        var order: [(node: Node, letter: UInt8)] = [(root, LexiconFormat.rootLetter)]
        var cursor = 0
        while cursor < order.count {
            let node = order[cursor].node
            for letter in node.children.keys.sorted() {
                if let child = node.children[letter] {
                    order.append((child, letter))
                }
            }
            cursor += 1
        }
        return order
    }

    /// The file: a header, then the nodes, the entries and the spellings' bytes.
    private static func encode(_ order: [(node: Node, letter: UInt8)], script: ScriptAlphabet) throws -> Data {
        var nodes = Data(capacity: order.count * LexiconFormat.nodeSize)
        var entries = Data()
        var pool = Data()
        var nextChild = 1
        var entryCount = 0
        for (node, letter) in order {
            let sortedEntries = node.entries.sorted { lhs, rhs in
                lhs.frequency != rhs.frequency ? lhs.frequency > rhs.frequency : lhs.spelling < rhs.spelling
            }
            guard sortedEntries.count <= Int(UInt8.max) else {
                throw BuildError.tooManyEntries(key: sortedEntries.first?.spelling ?? "")
            }
            nodes.appendLE(UInt32(node.children.isEmpty ? 0 : nextChild))
            nodes.appendLE(UInt32(entryCount))
            nodes.append(UInt8(node.children.count))
            nodes.append(letter)
            nodes.append(UInt8(sortedEntries.count))
            nodes.append(node.bestFrequency)
            nextChild += node.children.count
            for entry in sortedEntries {
                let bytes = Data(entry.spelling.utf8.prefix(Int(UInt8.max)))
                entries.appendLE(UInt32(pool.count))
                entries.append(UInt8(bytes.count))
                entries.append(entry.frequency)
                entries.appendLE(UInt16(0))
                pool.append(bytes)
            }
            entryCount += sortedEntries.count
        }

        var file = Data(capacity: LexiconFormat.headerSize + nodes.count + entries.count + pool.count)
        file.appendLE(LexiconFormat.magic)
        if script == .latin {
            file.appendLE(LexiconFormat.version)
            file.appendLE(UInt32(order.count))
            file.appendLE(UInt32(entryCount))
            file.appendLE(UInt32(pool.count))
            file.append(Data(count: LexiconFormat.headerSize - 20))
        } else {
            file.appendLE(LexiconFormat.versionV2)
            file.appendLE(UInt32(order.count))
            file.appendLE(UInt32(entryCount))
            file.appendLE(UInt32(pool.count))
            file.appendLE(script.rawValue)
            file.append(Data(count: LexiconFormat.headerSize - 24))
        }
        file.append(nodes)
        file.append(entries)
        file.append(pool)
        return file
    }
}

private extension Data {
    mutating func appendLE(_ value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
