import Foundation

/// Sloppy prefix and word-family completion search for `TypingSuggestions`: finds longer
/// dictionary words whose prefix is one edit (or two neighbour slips on longer prefixes) from
/// what the user has typed so far (e.g. "microcontri" → "microcontroller", "docube" →
/// "document" family).
extension TypingSuggestions {
    static let sloppyPrefixMinimumLength = 4
    static let sloppyPrefixTwoSlipMinimumLength = 6
    static let maxSloppyPrefixLength = 20
    static let sloppyPrefixExtraPenalty = 20
    static let maxSloppyPrefixNodes = 24
    static let maxSloppyPrefixCandidates = 24

    private struct SloppyPrefixWalker {
        let key: [UInt8]
        let lexicon: Lexicon
        let neighbours: [[UInt8]]
        let neighbourMasks: [UInt64]
        let allowTwoSlips: Bool
        var foundPrefixes: [Lexicon.NodeID: Int] = [:]

        init(key: [UInt8], lexicon: Lexicon, neighbours: [[UInt8]]) {
            self.key = key
            self.lexicon = lexicon
            self.neighbours = neighbours
            self.neighbourMasks = neighbours.map { list in
                var mask: UInt64 = 0
                for letter in list where letter < LexiconFormat.maxAlphabetSize {
                    mask |= UInt64(1) << UInt64(letter)
                }
                return mask
            }
            self.allowTwoSlips = key.count >= sloppyPrefixTwoSlipMinimumLength
        }

        mutating func walk() {
            visitClean(node: Lexicon.root, index: 0)
        }

        private mutating func record(_ node: Lexicon.NodeID, penalty: Int) {
            guard penalty > 0, node != Lexicon.root, !lexicon.children(of: node).isEmpty else { return }
            foundPrefixes[node] = min(foundPrefixes[node] ?? .max, penalty)
        }

        private mutating func visitClean(node: Lexicon.NodeID, index: Int) {
            guard index < key.count else { return }
            let current = key[index]
            if let exact = lexicon.child(of: node, letter: current) {
                visitClean(node: exact, index: index + 1)
            }
            let nearList = Int(current) < neighbours.count ? neighbours[Int(current)] : []
            for near in nearList {
                guard let child = lexicon.child(of: node, letter: near) else { continue }
                if allowTwoSlips {
                    visitOneSlip(node: child, index: index + 1)
                } else {
                    finishExactPrefix(from: child, index: index + 1, penalty: neighbourSlipPenalty)
                }
            }
            if index + 1 < key.count, key[index] != key[index + 1],
               let mid = lexicon.child(of: node, letter: key[index + 1]),
               let end = lexicon.child(of: mid, letter: current)
            {
                finishExactPrefix(from: end, index: index + 2, penalty: neighbourSlipPenalty)
            }
            visitCleanEdits(node: node, index: index, current: current)
        }

        private mutating func visitCleanEdits(node: Lexicon.NodeID, index: Int, current: UInt8) {
            let currentMask: UInt64 = Int(current) < neighbourMasks.count ? neighbourMasks[Int(current)] : 0
            let skipMask = currentMask | (current < LexiconFormat.maxAlphabetSize ? (UInt64(1) << UInt64(current)) : 0)
            for child in lexicon.children(of: node) {
                let letter = lexicon.letter(of: child)
                let letterBit: UInt64 = letter < LexiconFormat.maxAlphabetSize ? (UInt64(1) << UInt64(letter)) : 0
                if (skipMask & letterBit) == 0 {
                    finishExactPrefix(from: child, index: index + 1, penalty: editPenalty)
                }
            }
            finishExactPrefix(from: node, index: index + 1, penalty: editPenalty)
            for child in lexicon.children(of: node) {
                finishExactPrefix(from: child, index: index, penalty: editPenalty)
            }
        }

        private mutating func visitOneSlip(node: Lexicon.NodeID, index: Int) {
            if index == key.count {
                record(node, penalty: neighbourSlipPenalty)
                return
            }
            let current = key[index]
            if let exact = lexicon.child(of: node, letter: current) {
                visitOneSlip(node: exact, index: index + 1)
            }
            let nearList = Int(current) < neighbours.count ? neighbours[Int(current)] : []
            for near in nearList {
                if let child = lexicon.child(of: node, letter: near) {
                    finishExactPrefix(from: child, index: index + 1, penalty: twoSlipPenalty)
                }
            }
        }

        private mutating func finishExactPrefix(from start: Lexicon.NodeID, index startIndex: Int, penalty: Int) {
            var node = start
            var index = startIndex
            while index < key.count {
                guard let next = lexicon.child(of: node, letter: key[index]) else { return }
                node = next
                index += 1
            }
            record(node, penalty: penalty)
        }
    }

    /// Returns longer word-family completions whose prefix is close to `key`, mapped to their
    /// best frequency and effective penalty (prefix edit penalty + `sloppyPrefixExtraPenalty`).
    static func sloppyPrefixCandidates(
        for key: [UInt8],
        lexicons: [Lexicon],
        limit: Int
    ) -> [String: (frequency: Int, penalty: Int)] {
        guard limit > 0,
              key.count >= sloppyPrefixMinimumLength,
              key.count <= maxSloppyPrefixLength,
              !lexicons.isEmpty
        else { return [:] }
        let neighbours = LearnedWords.neighbours
        let perNodeLimit = min(max(limit, 8), 12)
        var found: [String: (frequency: Int, penalty: Int)] = [:]
        for lexicon in lexicons {
            var walker = SloppyPrefixWalker(key: key, lexicon: lexicon, neighbours: neighbours)
            walker.walk()
            let rankedPrefixes = walker.foundPrefixes.sorted { lhs, rhs in
                let leftScore = Int(lexicon.bestFrequency(below: lhs.key)) - lhs.value
                let rightScore = Int(lexicon.bestFrequency(below: rhs.key)) - rhs.value
                if leftScore != rightScore { return leftScore > rightScore }
                return lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key < rhs.key
            }
            for (node, prefixPenalty) in rankedPrefixes.prefix(maxSloppyPrefixNodes) {
                let effectivePenalty = prefixPenalty + sloppyPrefixExtraPenalty
                for (spelling, frequency) in completions(below: node, in: lexicon, limit: perNodeLimit) {
                    if let old = found[spelling] {
                        found[spelling] = (max(old.frequency, frequency), min(old.penalty, effectivePenalty))
                    } else {
                        found[spelling] = (frequency, effectivePenalty)
                    }
                }
            }
        }
        guard found.count > maxSloppyPrefixCandidates else { return found }
        let top = found.sorted { lhs, rhs in
            let leftScore = lhs.value.frequency - lhs.value.penalty
            let rightScore = rhs.value.frequency - rhs.value.penalty
            if leftScore != rightScore { return leftScore > rightScore }
            return lhs.key < rhs.key
        }.prefix(maxSloppyPrefixCandidates)
        return Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
    }

    static func properNounFrequency(for spelling: String, in lexicons: [Lexicon]) -> Int {
        var best = 0
        for lexicon in lexicons {
            for entry in lexicon.lookup(spelling) where entry.spelling == spelling {
                best = max(best, Int(entry.frequency))
            }
        }
        return best > 0 ? best : 200
    }
}
