import Foundation

/// Lexicon-constrained CTC prefix beam search over the swipe encoder's emissions, with the
/// scoring recipe from the FUTO Swipe report (arXiv 2606.25247): length-aware pruning while
/// searching, then a rescore of every word the surviving beams spell,
///
///     score = log P_ctc(word) / L^γ + λ·frequency + β·L  (+ α·log P_lm(word | context))
///
/// where L is the word's key length and frequency is the lexicon's 0–255 value. Our own
/// implementation from the published description (FUTO's `swipe-library` is GPL and wasn't
/// used).
///
/// Each beam is a lexicon node, so beams that spell the same prefix merge automatically.
/// A repeated letter ("ll" in "hello") normally needs a blank between its two emissions, as
/// in standard CTC; `doubleLetterPenalty` also lets one emission count as both.
nonisolated struct CTCBeamSearch {
    struct Parameters: Equatable, Sendable {
        var gamma: Double
        var lambda: Double
        var beta: Double
        var alpha: Double
        var gammaPrune: Double
        var betaPrune: Double
        var beamWidth = 100
        /// Letter emissions below this log probability aren't expanded (speed only).
        var minLetterLogProb: Float = -14
        /// Log-probability cost of reading a double letter ("ll") from a single emission. The
        /// encoder's output is peaky (one frame per key passed, blank elsewhere) and people
        /// pass over a key once for a double letter, so strict CTC prefers "helo" to "hello".
        /// Nil keeps strict CTC.
        var doubleLetterPenalty: Float? = -1.5
        /// Score cost of a capitalised spelling when the same key also has a lowercase one
        /// ("Hill" vs "hill"): book counts favour names, but typing mostly wants the plain
        /// word, and sentence starts are capitalised by shift anyway.
        var capitalizedPenalty = 1.5
        var usesFrequencyLookahead = true
        /// Admissible subtree frequency look-ahead weight for beam pruning (1.5×λ, tuned on
        /// swipe-1 dev, 2026-12-13).
        var lookaheadLambda = 0.0264
        /// Ceiling on per-node / per-candidate personal shallow-fusion prune bias (nats).
        var maxSubtreePruneBias = 2.4

        /// FUTO's tuned values for its encoder alone (`scoring.json`), which also suit Cursive's
        /// (checked on swipe-1 dev, 2026-11-12).
        static let encoderOnly = Parameters(
            gamma: 0.4056, lambda: 0.0176, beta: 0.9866, alpha: 0, gammaPrune: 0.4234, betaPrune: 1.0382
        )
        /// With the n-gram context model: the encoder-only values plus its weight, tuned on
        /// swipe-1 dev with Cursive's encoder (α 0.4; 0.4–0.5 flat, 2026-11-12). FUTO's own set for
        /// its neural context model did worse with n-grams.
        static let withContextModel = Parameters(
            gamma: 0.4056, lambda: 0.0176, beta: 0.9866, alpha: 0.4, gammaPrune: 0.4234, betaPrune: 1.0382
        )
    }

    struct Candidate: Equatable, Sendable {
        var spelling: String
        var frequency: UInt8
        /// log P_ctc(word): how well the swipe matches the word's letters.
        var ctcLogProb: Double
        /// Everything but the context model's term.
        var score: Double
        /// Matched trie key bytes (populated during search so explicit-key lexicons like Pinyin
        /// can score `SwipeTemplate` against Latin key positions instead of Hanzi spellings).
        var key: [UInt8] = []
    }

    let lexicon: Lexicon
    var parameters: Parameters
    /// Optional sparse ancestor-path table for user-boost shallow fusion (zero overhead when nil).
    var biasTable: SubtreeBiasTable?

    private struct TraceNode {
        var parent: Int32
        var letter: UInt8
    }

    private struct Beam {
        var node: Lexicon.NodeID
        var depth: Int
        /// Double letters read from a single emission on the beam's most likely path. They don't
        /// count towards the scoring length: otherwise the length bonus (β per letter) outweighs
        /// `doubleLetterPenalty`, and "latter" beat "later", "soon" beat "son" (FUTO's swipe-1
        /// test set, 2026-11-12: "later" missed 79 of 79 times).
        var doubles: Int = 0
        var blank: Float // log P(prefix, path ends in blank)
        var letter: Float // log P(prefix, path ends in the prefix's last letter)
        var traceIndex: Int32 = 0
        var total: Float {
            logAdd(blank, letter)
        }

        /// Letters actually emitted: the length that scoring rewards.
        var scoringLength: Int {
            depth - doubles
        }
    }

    /// - Parameters:
    ///   - output: the encoder's steps × classes log probabilities, row-major.
    ///   - letterClass: the class index for each letter a–z (nil if the layout lacks it).
    ///   - blankClass: the CTC blank's class index.
    ///   - limit: how many candidates to return, best first.
    /// `isCancelled`: checked at each time step; true stops the search with no candidates (a
    /// live preview giving way to the finished swipe, `SwipeDecoderEngine`).
    func search(
        _ output: EncoderOutput, letterClass: [Int?], blankClass: Int, limit: Int, isCancelled: (() -> Bool)? = nil
    ) -> [Candidate] {
        let logProbs = output.logProbs, steps = output.steps, classes = output.classes
        guard steps > 0, logProbs.count >= steps * classes, letterClass.count == lexicon.script.alphabetSize else {
            return []
        }
        let invPrunePow = (0 ... 64).map { 1.0 / pow(max(Double($0), 1), parameters.gammaPrune) }
        var beams = [Beam(node: Lexicon.root, depth: 0, blank: 0, letter: -.infinity, traceIndex: 0)]
        let traceCapacity = min(parameters.beamWidth * steps * 2, 8192)
        var next = NextBeams(capacity: parameters.beamWidth * 8, traceCapacity: traceCapacity)
        let emissions = Emissions(logProbs: logProbs, letterClass: letterClass, blankClass: blankClass)
        for step in 0 ..< steps {
            if let isCancelled, isCancelled() {
                return []
            }
            let row = step * classes
            next.reset()
            for beam in beams {
                extend(beam, row: row, emissions, into: &next)
            }
            if next.beams.count > parameters.beamWidth {
                let ranked = next.beams.map { ($0, pruneScore($0, invPrunePow: invPrunePow)) }
                    .sorted { $0.1 > $1.1 }
                beams = ranked.prefix(parameters.beamWidth).map(\.0)
            } else {
                beams = next.beams
            }
        }
        return rankedCandidates(beams, limit: limit, trace: next.trace)
    }

    /// The encoder's output as the search reads it.
    private struct Emissions {
        let logProbs: [Float]
        let letterClass: [Int?]
        let blankClass: Int
    }

    /// The beams after a time step, one per trie node, merging paths that reach the same node.
    private struct NextBeams {
        var slots: [Lexicon.NodeID: Int] = [:]
        var beams: [Beam] = []
        var trace: [TraceNode] = [TraceNode(parent: -1, letter: 0)]

        init(capacity: Int, traceCapacity: Int) {
            slots.reserveCapacity(capacity)
            beams.reserveCapacity(capacity)
            trace.reserveCapacity(traceCapacity)
        }

        mutating func reset() {
            slots.removeAll(keepingCapacity: true)
            beams.removeAll(keepingCapacity: true)
        }

        @inline(__always)
        mutating func addSame(_ beam: Beam, blank: Float, letter: Float) {
            if let slot = slots[beam.node] {
                if beams[slot].doubles != beam.doubles, logAdd(blank, letter) > beams[slot].total {
                    beams[slot].doubles = beam.doubles
                }
                beams[slot].blank = logAdd(beams[slot].blank, blank)
                beams[slot].letter = logAdd(beams[slot].letter, letter)
            } else {
                slots[beam.node] = beams.count
                beams.append(Beam(
                    node: beam.node, depth: beam.depth, doubles: beam.doubles,
                    blank: blank, letter: letter, traceIndex: beam.traceIndex
                ))
            }
        }

        @inline(__always)
        mutating func addChild(
            _ node: Lexicon.NodeID, depth: Int, doubles: Int, letter: Float, edge: TraceNode
        ) -> Int32 {
            if let slot = slots[node] {
                if beams[slot].doubles != doubles, letter > beams[slot].total {
                    beams[slot].doubles = doubles
                }
                beams[slot].letter = logAdd(beams[slot].letter, letter)
                return beams[slot].traceIndex
            }
            let newTrace = Int32(trace.count)
            trace.append(edge)
            slots[node] = beams.count
            beams.append(Beam(
                node: node, depth: depth, doubles: doubles,
                blank: -.infinity, letter: letter, traceIndex: newTrace
            ))
            return newTrace
        }
    }

    /// One beam through one time step: a blank, staying on its last letter, or a new letter
    /// (and maybe a double letter from one emission).
    @inline(__always)
    private func extend(
        _ beam: Beam, row: Int, _ emissions: Emissions, into next: inout NextBeams
    ) {
        let logProbs = emissions.logProbs, letterClass = emissions.letterClass
        let total = beam.total
        // Blank: the prefix stays, now ending in blank.
        next.addSame(beam, blank: total + logProbs[row + emissions.blankClass], letter: -.infinity)
        // Staying on the last letter extends it without adding a new one.
        let lastLetter = beam.node == Lexicon.root ? nil : lexicon.letter(of: beam.node)
        if let lastLetter, let cls = letterClass[Int(lastLetter)] {
            next.addSame(beam, blank: -.infinity, letter: beam.letter + logProbs[row + cls])
        }
        // A new letter.
        for child in lexicon.children(of: beam.node) {
            let letter = lexicon.letter(of: child)
            guard let cls = letterClass[Int(letter)] else { continue }
            let emission = logProbs[row + cls]
            guard emission > parameters.minLetterLogProb else { continue }
            // Strict CTC: the same letter twice needs a blank in between.
            let from = letter == lastLetter ? beam.blank : total
            let probability = from + emission
            let childTrace = next.addChild(
                child, depth: beam.depth + 1, doubles: beam.doubles, letter: probability,
                edge: TraceNode(parent: beam.traceIndex, letter: letter)
            )
            // One emission may also stand for a double letter ("l" → "ll"), at a cost.
            if letter != lastLetter, let penalty = parameters.doubleLetterPenalty,
               let double = lexicon.child(of: child, letter: letter)
            {
                _ = next.addChild(
                    double, depth: beam.depth + 2, doubles: beam.doubles + 1, letter: probability + penalty,
                    edge: TraceNode(parent: childTrace, letter: letter)
                )
            }
        }
    }

    /// The words at the final beams' nodes, scored (CTC, length, frequency), best first.
    private func rankedCandidates(_ beams: [Beam], limit: Int, trace: [TraceNode]) -> [Candidate] {
        var candidates: [Candidate] = []
        for beam in beams where lexicon.entryCount(of: beam.node) > 0 {
            let ctc = Double(beam.total)
            guard ctc.isFinite else { continue }
            let length = Double(beam.scoringLength)
            let base = ctc / pow(max(length, 1), parameters.gamma) + parameters.beta * length
            let key = keyBytes(for: beam.traceIndex, trace: trace)
            let entries = lexicon.entries(of: beam.node)
            let hasLowercase = entries.contains { $0.spelling.first?.isLowercase == true }
            for entry in entries {
                var score = base + parameters.lambda * Double(entry.frequency)
                if hasLowercase, entry.spelling.first?.isUppercase == true {
                    score -= parameters.capitalizedPenalty
                }
                candidates.append(Candidate(
                    spelling: entry.spelling, frequency: entry.frequency, ctcLogProb: ctc, score: score, key: key
                ))
            }
        }
        if let biasTable {
            let cap = parameters.maxSubtreePruneBias
            candidates.sort { lhs, rhs in
                let lhsRank = lhs.score + min(Double(biasTable.terminalBoost(for: lhs.spelling)), cap)
                let rhsRank = rhs.score + min(Double(biasTable.terminalBoost(for: rhs.spelling)), cap)
                return lhsRank != rhsRank ? lhsRank > rhsRank : lhs.score > rhs.score
            }
            var survivors = Array(candidates.prefix(limit))
            survivors.sort { $0.score > $1.score }
            return survivors
        }
        candidates.sort { $0.score > $1.score }
        return Array(candidates.prefix(limit))
    }

    private func keyBytes(for traceIndex: Int32, trace: [TraceNode]) -> [UInt8] {
        var reversed: [UInt8] = []
        var current = traceIndex
        while current > 0 {
            let edge = trace[Int(current)]
            reversed.append(edge.letter)
            current = edge.parent
        }
        reversed.reverse()
        return reversed
    }

    private func pruneScore(_ beam: Beam, invPrunePow: [Double]) -> Double {
        let depthIdx = beam.scoringLength
        let inv = depthIdx >= 0 && depthIdx < invPrunePow.count
            ? invPrunePow[depthIdx]
            : 1.0 / pow(max(Double(depthIdx), 1), parameters.gammaPrune)
        var score = Double(beam.total) * inv + parameters.betaPrune * Double(depthIdx)
        if parameters.usesFrequencyLookahead {
            score += parameters.lookaheadLambda * Double(lexicon.bestFrequency(below: beam.node))
        }
        if let biasTable {
            score += min(Double(biasTable.subtreeBoost(at: beam.node)), parameters.maxSubtreePruneBias)
        }
        return score
    }
}

@inline(__always)
nonisolated func logAdd(_ lhs: Float, _ rhs: Float) -> Float {
    if lhs == -.infinity {
        return rhs
    }
    if rhs == -.infinity {
        return lhs
    }
    let high = max(lhs, rhs)
    return high + log1p(exp(-abs(lhs - rhs)))
}

/// How a context model's log score enters swipe ranking.
public nonisolated enum ContextScore {
    /// The lowest context score a swipe candidate gets. A context model sometimes rules a common
    /// word all but impossible (device data, 2026-11-11, FUTO's model: "about" at −25.9 after a
    /// word that expects a noun, while unknown words got −12), which buried a clean swipe.
    /// Replaying 899 kept swipes: best at −14. Used for swipe ranking only, and applied to stored
    /// samples too, so tuning and replays score the way the decoder does.
    public static let swipeFloor = -14.0

    /// A context log score as swipe ranking uses it (`swipeFloor`).
    public static func swipeScore(_ logProb: Double) -> Double {
        max(logProb, swipeFloor)
    }
}
