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
        var beams = [Beam(node: Lexicon.root, depth: 0, blank: 0, letter: -.infinity)]
        var next = NextBeams(capacity: parameters.beamWidth * 8)
        var parentEdge: [Lexicon.NodeID: (parent: Lexicon.NodeID, letter: UInt8)] = [:]
        let emissions = Emissions(logProbs: logProbs, letterClass: letterClass, blankClass: blankClass)
        for step in 0 ..< steps {
            if let isCancelled, isCancelled() {
                return []
            }
            let row = step * classes
            next.reset()
            for beam in beams {
                extend(beam, row: row, emissions, into: &next, parentEdge: &parentEdge)
            }
            if next.beams.count > parameters.beamWidth {
                let ranked = next.beams.map { ($0, pruneScore($0)) }.sorted { $0.1 > $1.1 }
                beams = ranked.prefix(parameters.beamWidth).map(\.0)
            } else {
                beams = next.beams
            }
        }
        return rankedCandidates(beams, limit: limit, parentEdge: parentEdge)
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

        init(capacity: Int) {
            slots.reserveCapacity(capacity)
            beams.reserveCapacity(capacity)
        }

        mutating func reset() {
            slots.removeAll(keepingCapacity: true)
            beams.removeAll(keepingCapacity: true)
        }

        @inline(__always)
        mutating func add(_ node: Lexicon.NodeID, depth: Int, doubles: Int, blank: Float, letter: Float) {
            if let slot = slots[node] {
                if beams[slot].doubles != doubles, logAdd(blank, letter) > beams[slot].total {
                    beams[slot].doubles = doubles
                }
                beams[slot].blank = logAdd(beams[slot].blank, blank)
                beams[slot].letter = logAdd(beams[slot].letter, letter)
            } else {
                slots[node] = beams.count
                beams.append(Beam(node: node, depth: depth, doubles: doubles, blank: blank, letter: letter))
            }
        }
    }

    /// One beam through one time step: a blank, staying on its last letter, or a new letter
    /// (and maybe a double letter from one emission).
    @inline(__always)
    private func extend(
        _ beam: Beam, row: Int, _ emissions: Emissions, into next: inout NextBeams,
        parentEdge: inout [Lexicon.NodeID: (parent: Lexicon.NodeID, letter: UInt8)]
    ) {
        let logProbs = emissions.logProbs, letterClass = emissions.letterClass
        let total = beam.total
        // Blank: the prefix stays, now ending in blank.
        next.add(
            beam.node, depth: beam.depth, doubles: beam.doubles, blank: total + logProbs[row + emissions.blankClass],
            letter: -.infinity
        )
        // Staying on the last letter extends it without adding a new one.
        let lastLetter = beam.node == Lexicon.root ? nil : lexicon.letter(of: beam.node)
        if let lastLetter, let cls = letterClass[Int(lastLetter)] {
            next.add(
                beam.node, depth: beam.depth, doubles: beam.doubles, blank: -.infinity,
                letter: beam.letter + logProbs[row + cls]
            )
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
            next.add(child, depth: beam.depth + 1, doubles: beam.doubles, blank: -.infinity, letter: probability)
            if parentEdge[child] == nil {
                parentEdge[child] = (beam.node, letter)
            }
            // One emission may also stand for a double letter ("l" → "ll"), at a cost.
            if letter != lastLetter, let penalty = parameters.doubleLetterPenalty,
               let double = lexicon.child(of: child, letter: letter)
            {
                next.add(
                    double, depth: beam.depth + 2, doubles: beam.doubles + 1, blank: -.infinity,
                    letter: probability + penalty
                )
                if parentEdge[double] == nil {
                    parentEdge[double] = (child, letter)
                }
            }
        }
    }

    /// The words at the final beams' nodes, scored (CTC, length, frequency), best first.
    private func rankedCandidates(
        _ beams: [Beam], limit: Int,
        parentEdge: [Lexicon.NodeID: (parent: Lexicon.NodeID, letter: UInt8)]
    ) -> [Candidate] {
        var candidates: [Candidate] = []
        for beam in beams where lexicon.entryCount(of: beam.node) > 0 {
            let ctc = Double(beam.total)
            guard ctc.isFinite else { continue }
            let length = Double(beam.scoringLength)
            let base = ctc / pow(max(length, 1), parameters.gamma) + parameters.beta * length
            let key = keyBytes(for: beam.node, parentEdge: parentEdge)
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
        candidates.sort { $0.score > $1.score }
        return Array(candidates.prefix(limit))
    }

    private func keyBytes(
        for node: Lexicon.NodeID,
        parentEdge: [Lexicon.NodeID: (parent: Lexicon.NodeID, letter: UInt8)]
    ) -> [UInt8] {
        var reversed: [UInt8] = []
        var current = node
        while current != Lexicon.root, let edge = parentEdge[current] {
            reversed.append(edge.letter)
            current = edge.parent
        }
        reversed.reverse()
        return reversed
    }

    private func pruneScore(_ beam: Beam) -> Double {
        let depth = Double(beam.scoringLength)
        let base = Double(beam.total) / pow(max(depth, 1), parameters.gammaPrune) + parameters.betaPrune * depth
        guard parameters.usesFrequencyLookahead else { return base }
        return base + parameters.lookaheadLambda * Double(lexicon.bestFrequency(below: beam.node))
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
