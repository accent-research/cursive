import Foundation

/// Sparse ancestor-path bias table for user-boost shallow fusion inside `CTCBeamSearch`.
///
/// Tracks the maximum positive user bias along every trie node leading to boosted in-lexicon or
/// `DictionaryPack` words so they survive `beamWidth` pruning (`32` preview / `100` final) and
/// the `rankedCandidates` `limit` (`16`) cutoff without mutating `Candidate.score`.
nonisolated struct SubtreeBiasTable: Sendable {
    static let minimumBias: Float = 0.08
    static let maxWords = 512
    private static let emptyKey = UInt32.max
    private static let maxTableCapacity = 4096

    private var nodeKeys: [UInt32]
    private var nodeBiases: [Float]
    private var mask: Int
    private(set) var nodeEntryCount = 0
    private var exactBiases: [String: Float]
    /// Folded lookup entries for spellings whose lowercased/straight-apostrophe key differs.
    private var foldedBiases: [String: Float]

    /// Approximate heap footprint in bytes (used by tests and benchmarks to verify `< 64 KB`).
    var approximateByteSize: Int {
        nodeKeys.count * 4 + nodeBiases.count * 4 + (exactBiases.count + foldedBiases.count) * 48
    }

    private init(capacity: Int, exactBiases: [String: Float], foldedBiases: [String: Float]) {
        let cap = Self.clampedPowerOfTwo(capacity)
        nodeKeys = [UInt32](repeating: Self.emptyKey, count: cap)
        nodeBiases = [Float](repeating: 0, count: cap)
        mask = cap - 1
        self.exactBiases = exactBiases
        self.foldedBiases = foldedBiases
    }

    /// Builds a bias table for `lexicon` from `(spelling, bias)` pairs. Returns `nil` when no
    /// entry reaches `minimumBias` or resolves to a complete word in `lexicon` (OOV words never
    /// inject partial-prefix boosts).
    static func build(
        for lexicon: Lexicon,
        entries: [(spelling: String, bias: Float)],
        maxWords: Int = Self.maxWords
    ) -> SubtreeBiasTable? {
        guard maxWords > 0, !entries.isEmpty else { return nil }
        var dedup: [String: Float] = [:]
        for item in entries where item.bias >= minimumBias && item.bias.isFinite {
            if let existing = dedup[item.spelling], existing >= item.bias {
                continue
            }
            dedup[item.spelling] = item.bias
        }
        guard !dedup.isEmpty else { return nil }
        let selected: [(spelling: String, bias: Float)]
        if dedup.count > maxWords {
            selected = dedup.sorted { lhs, rhs in
                lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
            }
            .prefix(maxWords)
            .map { (spelling: $0.key, bias: $0.value) }
        } else {
            selected = dedup.map { (spelling: $0.key, bias: $0.value) }
        }
        let matched = resolvedPaths(in: lexicon, for: selected)
        guard !matched.isEmpty else { return nil }

        var uniqueNodes = Set<Lexicon.NodeID>()
        for item in matched {
            for nodeID in item.path {
                uniqueNodes.insert(nodeID)
            }
        }
        let targetCap = min(max(16, uniqueNodes.count * 2), maxTableCapacity)
        var exact: [String: Float] = [:]
        var folded: [String: Float] = [:]
        exact.reserveCapacity(matched.count)
        var table = SubtreeBiasTable(capacity: targetCap, exactBiases: exact, foldedBiases: folded)
        for item in matched {
            table.apply(spelling: item.spelling, bias: item.bias, path: item.path)
        }
        return table
    }

    /// Returns a copy augmented with dynamic per-swipe entries (session or context-pair words)
    /// that resolve to complete words in `lexicon`, or `self` unchanged if none match.
    func merging(_ extraEntries: [(spelling: String, bias: Float)], in lexicon: Lexicon) -> SubtreeBiasTable {
        guard !extraEntries.isEmpty else { return self }
        let filtered = extraEntries.filter { $0.bias >= Self.minimumBias && $0.bias.isFinite }
        guard !filtered.isEmpty else { return self }
        let matched = Self.resolvedPaths(in: lexicon, for: filtered)
        guard !matched.isEmpty else { return self }
        var copy = self
        for item in matched {
            copy.apply(spelling: item.spelling, bias: item.bias, path: item.path)
        }
        return copy
    }

    @inline(__always)
    func subtreeBoost(at node: Lexicon.NodeID) -> Float {
        var slot = (Int(node &* 0x9E37_79B1)) & mask
        while true {
            let key = nodeKeys[slot]
            if key == node {
                return nodeBiases[slot]
            }
            if key == Self.emptyKey {
                return 0
            }
            slot = (slot + 1) & mask
        }
    }

    @inline(__always)
    func terminalBoost(for spelling: String) -> Float {
        if let exact = exactBiases[spelling] {
            return exact
        }
        let folded = UserUnigramTable.key(for: spelling)
        return foldedBiases[folded] ?? exactBiases[folded] ?? 0
    }

    private mutating func apply(spelling: String, bias: Float, path: [Lexicon.NodeID]) {
        for nodeID in path {
            upsertNode(nodeID, bias: bias)
        }
        exactBiases[spelling] = max(exactBiases[spelling] ?? 0, bias)
        let folded = UserUnigramTable.key(for: spelling)
        if folded != spelling {
            foldedBiases[folded] = max(foldedBiases[folded] ?? 0, bias)
        }
    }

    private mutating func upsertNode(_ node: Lexicon.NodeID, bias: Float) {
        if node == Self.emptyKey {
            return
        }
        if (nodeEntryCount + 1) * 4 >= nodeKeys.count * 3, nodeKeys.count < Self.maxTableCapacity {
            rehash(newCapacity: nodeKeys.count * 2)
        }
        var slot = (Int(node &* 0x9E37_79B1)) & mask
        while true {
            let key = nodeKeys[slot]
            if key == node {
                if bias > nodeBiases[slot] {
                    nodeBiases[slot] = bias
                }
                return
            }
            if key == Self.emptyKey {
                guard nodeEntryCount < nodeKeys.count - 1 else { return }
                nodeKeys[slot] = node
                nodeBiases[slot] = bias
                nodeEntryCount += 1
                return
            }
            slot = (slot + 1) & mask
        }
    }

    private mutating func rehash(newCapacity: Int) {
        let cap = Self.clampedPowerOfTwo(newCapacity)
        let oldKeys = nodeKeys
        let oldBiases = nodeBiases
        nodeKeys = [UInt32](repeating: Self.emptyKey, count: cap)
        nodeBiases = [Float](repeating: 0, count: cap)
        mask = cap - 1
        nodeEntryCount = 0
        for index in oldKeys.indices where oldKeys[index] != Self.emptyKey {
            upsertNode(oldKeys[index], bias: oldBiases[index])
        }
    }

    private struct ResolvedWord {
        var spelling: String
        var bias: Float
        var path: [Lexicon.NodeID]
    }

    private static func resolvedPaths(
        in lexicon: Lexicon,
        for entries: [(spelling: String, bias: Float)]
    ) -> [ResolvedWord] {
        var matched: [ResolvedWord] = []
        matched.reserveCapacity(entries.count)
        for item in entries {
            guard let key = LexiconFormat.key(for: item.spelling, script: lexicon.script), !key.isEmpty else {
                continue
            }
            var node = Lexicon.root
            var path: [Lexicon.NodeID] = []
            path.reserveCapacity(key.count)
            var found = true
            for letter in key {
                guard let next = lexicon.child(of: node, letter: letter) else {
                    found = false
                    break
                }
                path.append(next)
                node = next
            }
            guard found, lexicon.entryCount(of: node) > 0 else { continue }
            matched.append(ResolvedWord(spelling: item.spelling, bias: item.bias, path: path))
        }
        return matched
    }

    private static func clampedPowerOfTwo(_ value: Int) -> Int {
        var power = 16
        while power < value, power < maxTableCapacity {
            power <<= 1
        }
        return power
    }
}
