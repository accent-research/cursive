import Foundation

/// Zero-allocation bounded Trie-DFS walker for 1-edit, 2-neighbour-slip, and edit+slip candidate
/// lookups over a `Lexicon` trie. Shared by `TypingSuggestions` and `LearnedWords.isNearMiss`.
nonisolated struct TrieEditWalker {
    private enum State {
        case clean
        case oneSlip
        case oneIndel
    }

    private let key: [UInt8]
    private let lexicon: Lexicon
    private let neighbours: [[UInt8]]
    private let neighbourMasks: [UInt64]
    private let slipsOnly: Bool
    private let allowSlipAfterEdit: Bool
    private let minFrequency: UInt8

    private init(
        key: [UInt8],
        lexicon: Lexicon,
        neighbours: [[UInt8]],
        slipsOnly: Bool,
        allowSlipAfterEdit: Bool,
        minFrequency: UInt8
    ) {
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
        self.slipsOnly = slipsOnly
        self.allowSlipAfterEdit = allowSlipAfterEdit
        self.minFrequency = minFrequency
    }

    /// Walks all trie nodes reachable from `key` within the configured edit budget, invoking
    /// `onNode(node, penalty)` for each word-bearing node. Returning `true` from `onNode` stops
    /// the walk immediately.
    @discardableResult
    static func walk(
        key: [UInt8],
        in lexicon: Lexicon,
        neighbours: [[UInt8]] = TypingLayout.neighbours,
        slipsOnly: Bool = false,
        allowSlipAfterEdit: Bool = false,
        minFrequency: UInt8 = 0,
        onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        let walker = TrieEditWalker(
            key: key, lexicon: lexicon, neighbours: neighbours,
            slipsOnly: slipsOnly, allowSlipAfterEdit: allowSlipAfterEdit, minFrequency: minFrequency
        )
        return walker.visit(node: Lexicon.root, index: 0, state: .clean, penalty: 0, onNode: onNode)
    }

    private func visit(
        node: Lexicon.NodeID, index: Int, state: State, penalty: Int,
        onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        if minFrequency > 0, lexicon.bestFrequency(below: node) < minFrequency {
            return false
        }
        if index == key.count {
            return visitEnd(node: node, state: state, penalty: penalty, onNode: onNode)
        }
        switch state {
        case .clean:
            return visitClean(node: node, index: index, onNode: onNode)
        case .oneSlip:
            return visitOneSlip(node: node, index: index, onNode: onNode)
        case .oneIndel:
            return visitOneIndel(node: node, index: index, onNode: onNode)
        }
    }

    private func visitEnd(
        node: Lexicon.NodeID, state: State, penalty: Int,
        onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        if node != Lexicon.root, lexicon.entryCount(of: node) > 0, onNode(node, penalty) {
            return true
        }
        let trailingPenalty: Int? = if state == .clean, !slipsOnly {
            TypingSuggestions.editPenalty
        } else if state == .oneSlip, allowSlipAfterEdit {
            TypingSuggestions.editPenalty + TypingSuggestions.neighbourSlipPenalty
        } else {
            nil
        }
        if let trailingPenalty {
            for child in lexicon.children(of: node) where lexicon.entryCount(of: child) > 0 {
                if minFrequency == 0 || lexicon.bestFrequency(below: child) >= minFrequency {
                    if onNode(child, trailingPenalty) { return true }
                }
            }
        }
        return false
    }

    private func visitClean(
        node: Lexicon.NodeID, index: Int, onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        let current = key[index]
        if let exact = lexicon.child(of: node, letter: current),
           visit(node: exact, index: index + 1, state: .clean, penalty: 0, onNode: onNode)
        {
            return true
        }
        let nearList = Int(current) < neighbours.count ? neighbours[Int(current)] : []
        for near in nearList {
            guard let child = lexicon.child(of: node, letter: near) else { continue }
            let stopped = slipsOnly
                ? finishExact(
                    from: child, index: index + 1,
                    penalty: TypingSuggestions.neighbourSlipPenalty, onNode: onNode
                )
                : visit(
                    node: child, index: index + 1, state: .oneSlip,
                    penalty: TypingSuggestions.neighbourSlipPenalty, onNode: onNode
                )
            if stopped { return true }
        }
        if index + 1 < key.count, key[index] != key[index + 1],
           let mid = lexicon.child(of: node, letter: key[index + 1]),
           let end = lexicon.child(of: mid, letter: current),
           finishExact(from: end, index: index + 2, penalty: TypingSuggestions.neighbourSlipPenalty, onNode: onNode)
        {
            return true
        }
        guard !slipsOnly else { return false }
        return visitCleanEdits(node: node, index: index, current: current, onNode: onNode)
    }

    private func visitCleanEdits(
        node: Lexicon.NodeID, index: Int, current: UInt8, onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        let editPenalty = TypingSuggestions.editPenalty
        let currentMask: UInt64 = Int(current) < neighbourMasks.count ? neighbourMasks[Int(current)] : 0
        let skipMask = currentMask | (current < LexiconFormat.maxAlphabetSize ? (UInt64(1) << UInt64(current)) : 0)
        for child in lexicon.children(of: node) {
            let letter = lexicon.letter(of: child)
            let letterBit: UInt64 = letter < LexiconFormat.maxAlphabetSize ? (UInt64(1) << UInt64(letter)) : 0
            if (skipMask & letterBit) == 0,
               finishExact(from: child, index: index + 1, penalty: editPenalty, onNode: onNode)
            {
                return true
            }
        }
        let deletedStopped = allowSlipAfterEdit
            ? visit(node: node, index: index + 1, state: .oneIndel, penalty: editPenalty, onNode: onNode)
            : finishExact(from: node, index: index + 1, penalty: editPenalty, onNode: onNode)
        if deletedStopped { return true }
        for child in lexicon.children(of: node) {
            let insertedStopped = allowSlipAfterEdit
                ? visit(node: child, index: index, state: .oneIndel, penalty: editPenalty, onNode: onNode)
                : finishExact(from: child, index: index, penalty: editPenalty, onNode: onNode)
            if insertedStopped { return true }
        }
        return false
    }

    private func visitOneSlip(
        node: Lexicon.NodeID, index: Int, onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        let current = key[index]
        if let exact = lexicon.child(of: node, letter: current),
           visit(
               node: exact, index: index + 1, state: .oneSlip,
               penalty: TypingSuggestions.neighbourSlipPenalty, onNode: onNode
           )
        {
            return true
        }
        let nearList = Int(current) < neighbours.count ? neighbours[Int(current)] : []
        for near in nearList {
            if let child = lexicon.child(of: node, letter: near),
               finishExact(from: child, index: index + 1, penalty: TypingSuggestions.twoSlipPenalty, onNode: onNode)
            {
                return true
            }
        }
        guard allowSlipAfterEdit else { return false }
        let editSlipPenalty = TypingSuggestions.editPenalty + TypingSuggestions.neighbourSlipPenalty
        if finishExact(from: node, index: index + 1, penalty: editSlipPenalty, onNode: onNode) {
            return true
        }
        for child in lexicon.children(of: node)
            where finishExact(from: child, index: index, penalty: editSlipPenalty, onNode: onNode)
        {
            return true
        }
        return false
    }

    private func visitOneIndel(
        node: Lexicon.NodeID, index: Int, onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        let current = key[index]
        if let exact = lexicon.child(of: node, letter: current),
           visit(
               node: exact, index: index + 1, state: .oneIndel,
               penalty: TypingSuggestions.editPenalty, onNode: onNode
           )
        {
            return true
        }
        let editSlipPenalty = TypingSuggestions.editPenalty + TypingSuggestions.neighbourSlipPenalty
        let nearList = Int(current) < neighbours.count ? neighbours[Int(current)] : []
        for near in nearList {
            if let child = lexicon.child(of: node, letter: near),
               finishExact(from: child, index: index + 1, penalty: editSlipPenalty, onNode: onNode)
            {
                return true
            }
        }
        return false
    }

    private func finishExact(
        from start: Lexicon.NodeID, index startIndex: Int, penalty: Int,
        onNode: (Lexicon.NodeID, Int) -> Bool
    ) -> Bool {
        var node = start
        var index = startIndex
        while index < key.count {
            if minFrequency > 0, lexicon.bestFrequency(below: node) < minFrequency {
                return false
            }
            guard let next = lexicon.child(of: node, letter: key[index]) else { return false }
            node = next
            index += 1
        }
        guard node != Lexicon.root, lexicon.entryCount(of: node) > 0 else { return false }
        if minFrequency > 0, lexicon.bestFrequency(below: node) < minFrequency {
            return false
        }
        return onNode(node, penalty)
    }
}
