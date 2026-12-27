import Foundation

/// Bounded trie-guided sloppy candidate search (`Autocorrection+NoisyChannel.swift`; 2026-11-29).
///
/// Finds multi-slip, diagonal-neighbour, swap+slip, and edit+slip words directly in `Lexicon`'s
/// trie using `bestFrequency(below:)` pruning:
///   1. `discreteSloppyCandidates`: fallback for 4–14-letter unknown words when standard 1-edit /
///      2-slip search found nothing (rescues 3–6-slip words without touching 1-edit precision).
///   2. `spatialPlausibleCandidates`: branches only on off-centre taps when `TapContext` is present.
extension Autocorrection {
    static let spatialFallbackPenalty = 120

    private struct DiscreteSloppyWalker {
        let key: [UInt8]
        let lexicon: Lexicon
        let standardNeighbours: [[UInt8]]
        let diagonalNeighbours: [[UInt8]]
        let maxPenalty: Int
        let maxEdits: Int
        var bestByState: [UInt64: Int] = [:]
        var foundNodes: [Lexicon.NodeID: (penalty: Int, edits: Int)] = [:]

        init(key: [UInt8], lexicon: Lexicon, standardNeighbours: [[UInt8]], diagonalNeighbours: [[UInt8]]) {
            self.key = key
            self.lexicon = lexicon
            self.standardNeighbours = standardNeighbours
            self.diagonalNeighbours = diagonalNeighbours
            maxPenalty = key.count <= 5 ? 105 : (key.count <= 7 ? 135 : 195)
            maxEdits = key.count >= 6 ? 2 : 1
        }

        static func minFrequency(for penalty: Int, edits: Int = 0) -> UInt8 {
            if edits >= 2 { return 120 }
            if penalty <= 75 { return 1 }
            if penalty <= 110 { return 85 }
            if penalty <= 140 { return 105 }
            return 120
        }

        mutating func visit(node: Lexicon.NodeID, index: Int, penalty: Int, slips: Int, edits: Int) {
            guard penalty <= maxPenalty,
                  lexicon.bestFrequency(below: node) >= Self.minFrequency(for: penalty, edits: edits)
            else { return }
            let stateKey = UInt64(node) << 8 | UInt64(index) << 2 | UInt64(edits)
            if let best = bestByState[stateKey], best <= penalty { return }
            bestByState[stateKey] = penalty

            if index == key.count {
                recordEnd(node: node, penalty: penalty, slips: slips, edits: edits)
                return
            }
            stepSubstitutions(node: node, index: index, penalty: penalty, slips: slips, edits: edits)
            stepSwaps(node: node, index: index, penalty: penalty, slips: slips, edits: edits)
            let editCost = edits == 0 ? 50 : 55
            if edits < maxEdits, slips == 0 || (edits == 0 && slips <= 1), penalty + editCost <= maxPenalty {
                visit(node: node, index: index + 1, penalty: penalty + editCost, slips: slips, edits: edits + 1)
                for child in lexicon.children(of: node) {
                    visit(node: child, index: index, penalty: penalty + editCost, slips: slips, edits: edits + 1)
                }
            }
        }

        private mutating func recordEnd(node: Lexicon.NodeID, penalty: Int, slips: Int, edits: Int) {
            if lexicon.entryCount(of: node) > 0 {
                if let old = foundNodes[node] {
                    if penalty < old.penalty || (penalty == old.penalty && edits < old.edits) {
                        foundNodes[node] = (penalty, edits)
                    }
                } else {
                    foundNodes[node] = (penalty, edits)
                }
            }
            let editCost = edits == 0 ? 50 : 55
            if edits < maxEdits, slips == 0 || (edits == 0 && slips <= 1), penalty + editCost <= maxPenalty {
                for child in lexicon.children(of: node) {
                    visit(node: child, index: key.count, penalty: penalty + editCost, slips: slips, edits: edits + 1)
                }
            }
        }

        private mutating func stepSubstitutions(
            node: Lexicon.NodeID, index: Int, penalty: Int, slips: Int, edits: Int
        ) {
            let current = key[index]
            if let exact = lexicon.child(of: node, letter: current) {
                visit(node: exact, index: index + 1, penalty: penalty, slips: slips, edits: edits)
            }
            guard edits == 0 || slips == 0 else { return }
            let slipCost: Int = if slips == 0, edits == 0 {
                25
            } else if slips == 1, edits == 0 {
                45
            } else {
                edits == 1 ? 25 : 30
            }
            if penalty + slipCost <= maxPenalty, Int(current) < standardNeighbours.count {
                for near in standardNeighbours[Int(current)] {
                    if let child = lexicon.child(of: node, letter: near) {
                        visit(
                            node: child, index: index + 1,
                            penalty: penalty + slipCost, slips: slips + 1, edits: edits
                        )
                    }
                }
            }
            let diagCost = slipCost + 10
            if edits == 0, penalty + diagCost <= maxPenalty, Int(current) < diagonalNeighbours.count {
                for diag in diagonalNeighbours[Int(current)] {
                    if let child = lexicon.child(of: node, letter: diag) {
                        visit(node: child, index: index + 1, penalty: penalty + diagCost, slips: slips + 1, edits: 0)
                    }
                }
            }
        }

        private mutating func stepSwaps(
            node: Lexicon.NodeID, index: Int, penalty: Int, slips: Int, edits: Int
        ) {
            guard index + 1 < key.count, key[index] != key[index + 1], edits == 0 else { return }
            let first = key[index], second = key[index + 1]
            if let mid = lexicon.child(of: node, letter: second) {
                let exactSwap = penalty + (slips == 0 ? 25 : 35)
                if exactSwap <= maxPenalty, let end = lexicon.child(of: mid, letter: first) {
                    visit(node: end, index: index + 2, penalty: exactSwap, slips: slips + 1, edits: 0)
                }
                if slips <= 1, penalty + 70 <= maxPenalty, Int(first) < standardNeighbours.count {
                    for near in standardNeighbours[Int(first)] {
                        if let end = lexicon.child(of: mid, letter: near) {
                            visit(node: end, index: index + 2, penalty: penalty + 70, slips: slips + 2, edits: 0)
                        }
                    }
                }
            }
            if slips <= 1, penalty + 70 <= maxPenalty, Int(second) < standardNeighbours.count {
                for near in standardNeighbours[Int(second)] {
                    if let mid = lexicon.child(of: node, letter: near),
                       let end = lexicon.child(of: mid, letter: first)
                    {
                        visit(node: end, index: index + 2, penalty: penalty + 70, slips: slips + 2, edits: 0)
                    }
                }
            }
        }
    }

    static func discreteSloppyCandidates(
        for key: [UInt8],
        lexicons: [Lexicon]
    ) -> [String: (frequency: Int, penalty: Int)] {
        guard key.count >= 4, key.count <= TypingSuggestions.maxCorrectedLength else { return [:] }
        let standard = TypingLayout.neighbours
        let diagonal = TypingLayout.diagonalNeighbours
        var found: [String: (frequency: Int, penalty: Int)] = [:]
        for lexicon in lexicons {
            var walker = DiscreteSloppyWalker(
                key: key, lexicon: lexicon, standardNeighbours: standard, diagonalNeighbours: diagonal
            )
            walker.visit(node: Lexicon.root, index: 0, penalty: 0, slips: 0, edits: 0)
            for (node, result) in walker.foundNodes {
                let req = Int(DiscreteSloppyWalker.minFrequency(for: result.penalty, edits: result.edits))
                for entry in lexicon.entries(of: node)
                    where Int(entry.frequency) >= req && entry.spelling == entry.spelling.lowercased()
                {
                    let old = found[entry.spelling]
                    found[entry.spelling] = (
                        max(old?.frequency ?? 0, Int(entry.frequency)), min(old?.penalty ?? .max, result.penalty)
                    )
                }
            }
        }
        return found
    }

    private struct SpatialTrieWalker {
        let perTap: [[(cost: Float, letter: UInt8)]]
        let lexicon: Lexicon
        let maxCost: Float
        let maxEdits: Int
        var bestByState: [UInt64: Float] = [:]
        var foundNodes: [Lexicon.NodeID: (cost: Float, edits: Int)] = [:]

        mutating func visit(node: Lexicon.NodeID, index: Int, cost: Float, edits: Int) {
            guard cost <= maxCost,
                  !(edits >= 2 && lexicon.bestFrequency(below: node) < 120),
                  !(cost > 4.5 && lexicon.bestFrequency(below: node) < 80)
            else { return }
            let stateKey = UInt64(node) << 8 | UInt64(index) << 2 | UInt64(edits)
            if let best = bestByState[stateKey], best <= cost { return }
            bestByState[stateKey] = cost

            if index == perTap.count {
                if lexicon.entryCount(of: node) > 0 {
                    if let old = foundNodes[node] {
                        if cost < old.cost || (cost == old.cost && edits < old.edits) {
                            foundNodes[node] = (cost, edits)
                        }
                    } else {
                        foundNodes[node] = (cost, edits)
                    }
                }
                let insertCost: Float = edits == 0 ? 2.8 : 3.0
                if edits < maxEdits, cost + insertCost <= maxCost,
                   !(edits >= 1 && lexicon.bestFrequency(below: node) < 120)
                {
                    for child in lexicon.children(of: node) {
                        visit(node: child, index: index, cost: cost + insertCost, edits: edits + 1)
                    }
                }
                return
            }
            for option in perTap[index] {
                if let child = lexicon.child(of: node, letter: option.letter) {
                    visit(node: child, index: index + 1, cost: cost + option.cost, edits: edits)
                }
            }
            stepSwapsAndEdits(node: node, index: index, cost: cost, edits: edits)
        }

        private mutating func stepSwapsAndEdits(node: Lexicon.NodeID, index: Int, cost: Float, edits: Int) {
            if edits == 0, index + 1 < perTap.count {
                for firstOpt in perTap[index + 1].prefix(3) {
                    guard let mid = lexicon.child(of: node, letter: firstOpt.letter) else { continue }
                    for secondOpt in perTap[index].prefix(3) where firstOpt.letter != secondOpt.letter {
                        if let end = lexicon.child(of: mid, letter: secondOpt.letter) {
                            visit(
                                node: end, index: index + 2,
                                cost: cost + firstOpt.cost + secondOpt.cost + 1.5, edits: 1
                            )
                        }
                    }
                }
            }
            guard edits < maxEdits, !(edits >= 1 && lexicon.bestFrequency(below: node) < 120) else { return }
            let deleteCost: Float = edits == 0 ? 2.6 : 3.0
            if cost + deleteCost <= maxCost {
                visit(node: node, index: index + 1, cost: cost + deleteCost, edits: edits + 1)
            }
            let insertCost: Float = edits == 0 ? 2.8 : 3.0
            if cost + insertCost <= maxCost {
                for child in lexicon.children(of: node) {
                    visit(node: child, index: index, cost: cost + insertCost, edits: edits + 1)
                }
            }
        }
    }

    static func spatialPlausibleCandidates(
        for typedKey: [UInt8],
        tapContext: TapContext,
        lexicons: [Lexicon],
        model: ChannelModel
    ) -> [String: (frequency: Int, penalty: Int)] {
        let count = tapContext.points.count
        guard count == typedKey.count, count >= 2, count <= TypingSuggestions.maxCorrectedLength,
              !tapContext.effectiveCentres.isEmpty,
              tapContext.effectiveCentres.count <= LexiconFormat.maxAlphabetSize,
              let perTap = plausibleLettersPerTap(typedKey: typedKey, tapContext: tapContext, model: model)
        else { return [:] }
        if count == 2 {
            return twoLetterSpatialCandidates(perTap: perTap, lexicons: lexicons)
        }
        let maxCost = 2.8 + 0.95 * Float(count)
        let maxEdits = count >= 6 ? 2 : 1
        var found: [String: (frequency: Int, penalty: Int)] = [:]
        for lexicon in lexicons {
            var walker = SpatialTrieWalker(perTap: perTap, lexicon: lexicon, maxCost: maxCost, maxEdits: maxEdits)
            walker.visit(node: Lexicon.root, index: 0, cost: 0, edits: 0)
            for (node, result) in walker.foundNodes {
                let minFreq = result.edits >= 2 ? 120 : (result.cost > 4.5 ? 80 : 1)
                for entry in lexicon.entries(of: node) where Int(entry.frequency) >= minFreq {
                    let old = found[entry.spelling]
                    found[entry.spelling] = (
                        max(old?.frequency ?? 0, Int(entry.frequency)),
                        min(old?.penalty ?? .max, spatialFallbackPenalty)
                    )
                }
            }
        }
        return found
    }

    static func plausibleLettersPerTap(
        typedKey: [UInt8],
        tapContext: TapContext,
        model: ChannelModel,
        includeAllWhenCentred: Bool = false
    ) -> [[(cost: Float, letter: UInt8)]]? {
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
        let tailDF = model.motorTailDF
        let offCentreLimit = -(muY * muY * inv2SY2) - 0.20
        let centres = tapContext.effectiveCentres
        let candidateLimit = UInt8(min(centres.count, LexiconFormat.maxAlphabetSize))
        var anyOffCentre = false
        var perTap: [[(cost: Float, letter: UInt8)]] = []
        perTap.reserveCapacity(typedKey.count)
        for (idx, point) in tapContext.points.enumerated() {
            let typedLetter = typedKey[idx]
            guard Int(typedLetter) < centres.count,
                  !centres[Int(typedLetter)].x.isNaN,
                  !centres[Int(typedLetter)].y.isNaN
            else { return nil }
            let typedLL = tapLogLikelihood(
                point, centre: centres[Int(typedLetter)],
                inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY, tailDF: tailDF
            )
            if typedLL < offCentreLimit {
                anyOffCentre = true
            }
            var options: [(cost: Float, letter: UInt8)] = [(0, typedLetter)]
            for candidate in UInt8(0) ..< candidateLimit where candidate != typedLetter {
                let candCentre = centres[Int(candidate)]
                guard !candCentre.x.isNaN, !candCentre.y.isNaN else { continue }
                let candLL = tapLogLikelihood(
                    point, centre: candCentre,
                    inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY, tailDF: tailDF
                )
                let relative = max(0, typedLL - candLL)
                if relative <= 2.35 || candLL >= -2.8 {
                    options.append((relative + 0.25, candidate))
                }
            }
            options.sort { $0.cost < $1.cost }
            perTap.append(Array(options.prefix(5)))
        }
        return (anyOffCentre || includeAllWhenCentred) ? perTap : nil
    }

    private static func twoLetterSpatialCandidates(
        perTap: [[(cost: Float, letter: UInt8)]],
        lexicons: [Lexicon]
    ) -> [String: (frequency: Int, penalty: Int)] {
        var found: [String: (frequency: Int, penalty: Int)] = [:]
        for lexicon in lexicons {
            for first in perTap[0] {
                guard let mid = lexicon.child(of: Lexicon.root, letter: first.letter) else { continue }
                for second in perTap[1] {
                    guard let end = lexicon.child(of: mid, letter: second.letter) else { continue }
                    for entry in lexicon.entries(of: end) where Float(entry.frequency) >= shortMinimumScore {
                        let old = found[entry.spelling]
                        found[entry.spelling] = (
                            max(old?.frequency ?? 0, Int(entry.frequency)),
                            min(old?.penalty ?? .max, TypingSuggestions.twoSlipPenalty)
                        )
                    }
                }
            }
        }
        return found
    }
}
