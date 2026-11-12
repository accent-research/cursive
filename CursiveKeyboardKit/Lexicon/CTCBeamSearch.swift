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

        /// FUTO's tuned values for `honorable_sturgeon` alone (`scoring.json`).
        static let encoderOnly = Parameters(
            gamma: 0.4056, lambda: 0.0176, beta: 0.9866, alpha: 0, gammaPrune: 0.4234, betaPrune: 1.0382
        )
        /// FUTO's tuned values for `honorable_sturgeon` with the `chosen_planarian` context LM.
        static let withContextModel = Parameters(
            gamma: 0.0422, lambda: 0.0244, beta: 3.049, alpha: 0.6638, gammaPrune: 0.2566, betaPrune: 1.0054
        )
    }

    struct Candidate: Equatable, Sendable {
        var spelling: String
        var frequency: UInt8
        /// The scoring length: letters, not counting double letters read from one emission.
        var keyLength: Int
        /// log P_ctc(word): how well the swipe matches the word's letters.
        var ctcLogProb: Double
        /// Everything but the context model's term.
        var score: Double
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
    ///   - logProbs: T × classes log probabilities, row-major.
    ///   - letterClass: the class index for each letter a–z (nil if the layout lacks it).
    ///   - blankClass: the CTC blank's class index.
    ///   - limit: how many candidates to return, best first.
    func search(
        logProbs: [Float], steps: Int, classes: Int, letterClass: [Int?], blankClass: Int, limit: Int
    ) -> [Candidate] {
        guard steps > 0, logProbs.count >= steps * classes, letterClass.count == LexiconFormat.alphabetSize else {
            return []
        }
        var beams = [Beam(node: Lexicon.root, depth: 0, blank: 0, letter: -.infinity)]
        var slots: [Lexicon.NodeID: Int] = [:]
        var next: [Beam] = []
        slots.reserveCapacity(parameters.beamWidth * 8)
        next.reserveCapacity(parameters.beamWidth * 8)

        for step in 0 ..< steps {
            let row = step * classes
            let blankLogProb = logProbs[row + blankClass]
            slots.removeAll(keepingCapacity: true)
            next.removeAll(keepingCapacity: true)

            func add(_ node: Lexicon.NodeID, depth: Int, doubles: Int, blank: Float, letter: Float) {
                if let slot = slots[node] {
                    if next[slot].doubles != doubles, logAdd(blank, letter) > next[slot].total {
                        next[slot].doubles = doubles
                    }
                    next[slot].blank = logAdd(next[slot].blank, blank)
                    next[slot].letter = logAdd(next[slot].letter, letter)
                } else {
                    slots[node] = next.count
                    next.append(Beam(node: node, depth: depth, doubles: doubles, blank: blank, letter: letter))
                }
            }

            for beam in beams {
                let total = beam.total
                // Blank: the prefix stays, now ending in blank.
                add(beam.node, depth: beam.depth, doubles: beam.doubles, blank: total + blankLogProb, letter: -.infinity)
                // Staying on the last letter extends it without adding a new one.
                let lastLetter = beam.node == Lexicon.root ? nil : lexicon.letter(of: beam.node)
                if let lastLetter, let cls = letterClass[Int(lastLetter)] {
                    add(beam.node, depth: beam.depth, doubles: beam.doubles, blank: -.infinity,
                        letter: beam.letter + logProbs[row + cls])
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
                    add(child, depth: beam.depth + 1, doubles: beam.doubles, blank: -.infinity, letter: probability)
                    // One emission may also stand for a double letter ("l" → "ll"), at a cost.
                    if letter != lastLetter, let penalty = parameters.doubleLetterPenalty,
                       let double = lexicon.child(of: child, letter: letter)
                    {
                        add(double, depth: beam.depth + 2, doubles: beam.doubles + 1, blank: -.infinity,
                            letter: probability + penalty)
                    }
                }
            }

            if next.count > parameters.beamWidth {
                let ranked = next.map { ($0, pruneScore($0)) }.sorted { $0.1 > $1.1 }
                beams = ranked.prefix(parameters.beamWidth).map(\.0)
            } else {
                beams = next
            }
        }

        var candidates: [Candidate] = []
        for beam in beams where lexicon.entryCount(of: beam.node) > 0 {
            let ctc = Double(beam.total)
            guard ctc.isFinite else { continue }
            let length = Double(beam.scoringLength)
            let base = ctc / pow(max(length, 1), parameters.gamma) + parameters.beta * length
            let entries = lexicon.entries(of: beam.node)
            let hasLowercase = entries.contains { $0.spelling.first?.isLowercase == true }
            for entry in entries {
                var score = base + parameters.lambda * Double(entry.frequency)
                if hasLowercase, entry.spelling.first?.isUppercase == true {
                    score -= parameters.capitalizedPenalty
                }
                candidates.append(Candidate(
                    spelling: entry.spelling, frequency: entry.frequency, keyLength: beam.scoringLength,
                    ctcLogProb: ctc, score: score
                ))
            }
        }
        candidates.sort { $0.score > $1.score }
        return Array(candidates.prefix(limit))
    }

    private func pruneScore(_ beam: Beam) -> Double {
        let depth = Double(beam.scoringLength)
        return Double(beam.total) / pow(max(depth, 1), parameters.gammaPrune) + parameters.betaPrune * depth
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
