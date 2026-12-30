import Foundation

/// Pure-Swift feature extractor for `CoreMLSwipeReranker` (`T2.3b`), matching
/// `training/cursive_train/rerank_rel.py` generalized to arbitrary `0..<64` key slots and
/// homophone-grouped explicit trie keys (Pinyin, Romaji, Hinglish, and `CVLX` v2 scripts).
nonisolated enum SwipeRerankerFeatures {
    struct Span: Equatable {
        var start: Int
        var end: Int
        var peak: Int
    }

    struct Kinematics {
        var points: [(x: Double, y: Double)]
        var relSpeed: [Double]
        var cosTurn: [Double]
    }

    struct CandidateInput {
        var slots: [Int]
        var score: Double
        var rawLM: Float?
    }

    struct FeatureContext {
        var logProbs: [Float]
        var steps: Int
        var classes: Int
        var blankClass: Int
        var kinematics: Kinematics
        var centres: [Float]
        var activeSlots: [Int]
        var pitch: Double
    }

    struct ExtractedBatch {
        var letterFeats: [Float]
        var letterMask: [Float]
        var candFeats: [Float]
        var groupCount: Int
    }

    static func clip(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    /// Mean nearest-neighbor Euclidean key distance among active key centres (`rerank_rel.se2_key_pitch`).
    static func se2KeyPitch(centres: [Float], mask: [Bool]) -> Double {
        var pts: [(x: Double, y: Double)] = []
        pts.reserveCapacity(mask.count)
        for slot in mask.indices where mask[slot] && (slot * 2 + 1) < centres.count {
            pts.append((Double(centres[slot * 2]), Double(centres[slot * 2 + 1])))
        }
        guard pts.count >= 2 else { return 0.10 }
        var sum = 0.0
        var count = 0
        for i in pts.indices {
            var best = Double.infinity
            for j in pts.indices where i != j {
                let dx = pts[i].x - pts[j].x
                let dy = pts[i].y - pts[j].y
                let dist = (dx * dx + dy * dy).squareRoot()
                if dist < best { best = dist }
            }
            if best.isFinite {
                sum += best
                count += 1
            }
        }
        return count > 0 ? max(sum / Double(count), 1e-4) : 0.10
    }

    /// Strictly SE(2)-invariant trajectory kinematics (`rerank_rel._path_kinematics`).
    static func pathKinematics(features: [Float]) -> Kinematics {
        let count = features.count / 2
        let points = (0 ..< count).map { (x: Double(features[$0]), y: Double(features[count + $0])) }
        guard count > 0 else { return Kinematics(points: [], relSpeed: [], cosTurn: []) }
        var diff = [(x: Double, y: Double)](repeating: (0, 0), count: count)
        for i in 1 ..< count {
            diff[i] = (points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        if count > 1 { diff[0] = diff[1] }
        let stepLen = diff.map { ($0.x * $0.x + $0.y * $0.y).squareRoot() }
        let meanSpeed = max(stepLen.reduce(0, +) / Double(count), 1e-6)
        let relSpeed = stepLen.map { clip($0 / meanSpeed, 0.0, 10.0) }
        let unit = zip(diff, stepLen).map { delta, len -> (x: Double, y: Double) in
            let denom = max(len, 1e-8)
            return (delta.x / denom, delta.y / denom)
        }
        var cosTurn = [Double](repeating: 1.0, count: count)
        for i in 1 ..< count {
            cosTurn[i] = clip(unit[i].x * unit[i - 1].x + unit[i].y * unit[i - 1].y, -1.0, 1.0)
        }
        return Kinematics(points: points, relSpeed: relSpeed, cosTurn: cosTurn)
    }

    /// Exact forced-Viterbi CTC alignment (`rerank_rel.forced_ctc_viterbi`).
    static func forcedCTCViterbi(
        logProbs: [Float], steps: Int, classes: Int, slots: [Int], blank: Int
    ) -> (spans: [Span], totalLP: Double) {
        let length = slots.count
        guard length > 0, steps > 0 else { return ([], -30.0) }
        let repeats = (1 ..< length).reduce(0) { $0 + (slots[$1] == slots[$1 - 1] ? 1 : 0) }
        if length + repeats > steps {
            return (uniformFallbackSpans(logProbs: logProbs, steps: steps, classes: classes, slots: slots), -30.0)
        }
        let ext = extendedStates(slots: slots, blank: blank)
        let canSkip = skipFlags(for: ext)
        let (path, totalLP) = viterbiPath(
            logProbs: logProbs, steps: steps, classes: classes, ext: ext, canSkip: canSkip
        )
        let spans = extractSpans(path: path, logProbs: logProbs, steps: steps, classes: classes, slots: slots)
        return (spans, totalLP)
    }

    private static func uniformFallbackSpans(logProbs: [Float], steps: Int, classes: Int, slots: [Int]) -> [Span] {
        let length = slots.count
        return (0 ..< length).map { i in
            let start = min(steps - 1, (i * steps) / length)
            let end = min(steps - 1, max(start, ((i + 1) * steps) / length - 1))
            var peak = start
            var bestLP = logProbs[start * classes + slots[i]]
            for t in start ... end where logProbs[t * classes + slots[i]] > bestLP {
                bestLP = logProbs[t * classes + slots[i]]
                peak = t
            }
            return Span(start: start, end: end, peak: peak)
        }
    }

    private static func extendedStates(slots: [Int], blank: Int) -> [Int] {
        var ext = [Int](repeating: blank, count: 2 * slots.count + 1)
        for (idx, slot) in slots.enumerated() {
            ext[2 * idx + 1] = slot
        }
        return ext
    }

    private static func skipFlags(for ext: [Int]) -> [Bool] {
        var flags = [Bool](repeating: false, count: ext.count)
        guard ext.count > 3 else { return flags }
        for idx in stride(from: 3, to: ext.count, by: 2) where ext[idx] != ext[idx - 2] {
            flags[idx] = true
        }
        return flags
    }

    private static func viterbiPath(
        logProbs: [Float], steps: Int, classes: Int, ext: [Int], canSkip: [Bool]
    ) -> (path: [Int], totalLP: Double) {
        let stateCount = ext.count
        var scores = [Double](repeating: -1e18, count: stateCount)
        var nextScores = [Double](repeating: -1e18, count: stateCount)
        var back = [Int32](repeating: 0, count: steps * stateCount)
        scores[0] = Double(logProbs[ext[0]])
        scores[1] = Double(logProbs[ext[1]])
        for t in 1 ..< steps {
            let row = t * classes
            let bRow = t * stateCount
            for state in 0 ..< stateCount {
                var bestVal = scores[state]
                var bestSrc = state
                if state >= 1, scores[state - 1] > bestVal {
                    bestVal = scores[state - 1]
                    bestSrc = state - 1
                }
                if state >= 2, canSkip[state], scores[state - 2] > bestVal {
                    bestVal = scores[state - 2]
                    bestSrc = state - 2
                }
                nextScores[state] = bestVal + Double(logProbs[row + ext[state]])
                back[bRow + state] = Int32(bestSrc)
            }
            swap(&scores, &nextScores)
        }
        var cur = scores[stateCount - 1] >= scores[stateCount - 2] ? stateCount - 1 : stateCount - 2
        let totalLP = scores[cur]
        var path = [Int](repeating: 0, count: steps)
        for t in stride(from: steps - 1, through: 0, by: -1) {
            path[t] = cur
            if t > 0 { cur = Int(back[t * stateCount + cur]) }
        }
        return (path, totalLP)
    }

    private static func extractSpans(
        path: [Int], logProbs: [Float], steps: Int, classes: Int, slots: [Int]
    ) -> [Span] {
        slots.enumerated().map { idx, slot in
            let stateIdx = 2 * idx + 1
            var firstT = -1
            var lastT = -1
            var peakT = -1
            var peakVal: Float = -.infinity
            for t in 0 ..< steps where path[t] == stateIdx {
                if firstT < 0 { firstT = t }
                lastT = t
                let val = logProbs[t * classes + slot]
                if val > peakVal {
                    peakVal = val
                    peakT = t
                }
            }
            if firstT < 0 {
                let fallback = min(steps - 1, (idx * steps) / slots.count)
                return Span(start: fallback, end: fallback, peak: fallback)
            }
            return Span(start: firstT, end: lastT, peak: peakT)
        }
    }
}

extension SwipeDecoderEngine {
    /// Applies the candidate-relative reranker (`T2.3b`), grouping homophones/casing variants by
    /// unique trie key-slot sequence so they receive the exact same geometric offset.
    func applyReranker(
        _ reranker: CoreMLSwipeReranker,
        to candidates: inout [CTCBeamSearch.Candidate],
        bases: inout [Double],
        rawContextScores: [Float]?,
        emissions: Emissions
    ) {
        guard let grouping = buildRerankerGroups(candidates, rawContextScores: rawContextScores, emissions: emissions),
              grouping.groups.count > 1
        else { return }
        let batch = SwipeRerankerFeatures.extractBatch(
            groups: grouping.groups,
            logProbs: emissions.logProbs,
            steps: emissions.steps,
            classes: emissions.classes,
            blankClass: emissions.blankClass,
            features: emissions.features,
            centres: emissions.keyCentres,
            mask: emissions.keyMask
        )
        guard let logits = reranker.run(
            letterFeats: batch.letterFeats, letterMask: batch.letterMask, candFeats: batch.candFeats
        ) else { return }
        let beta = reranker.beta
        for idx in candidates.indices {
            let groupIdx = grouping.candidateGroup[idx]
            if groupIdx >= 0, groupIdx < batch.groupCount {
                let delta = beta * Double(logits[groupIdx])
                candidates[idx].score += delta
                bases[idx] += delta
            }
        }
    }

    private func buildRerankerGroups(
        _ candidates: [CTCBeamSearch.Candidate],
        rawContextScores: [Float]?,
        emissions: Emissions
    ) -> (groups: [SwipeRerankerFeatures.CandidateInput], candidateGroup: [Int])? {
        guard !candidates.isEmpty, !emissions.keyMask.isEmpty, !emissions.keyCentres.isEmpty else { return nil }
        let sortedIndices = candidates.indices.sorted { candidates[$0].score > candidates[$1].score }
        var groupIndexBySlots: [[Int]: Int] = [:]
        var groups: [SwipeRerankerFeatures.CandidateInput] = []
        var candidateGroup = [Int](repeating: -1, count: candidates.count)
        for idx in sortedIndices {
            guard let slots = keySlots(for: candidates[idx], emissions: emissions),
                  slots.count <= CoreMLSwipeReranker.maxLetters
            else { return nil }
            if let existing = groupIndexBySlots[slots] {
                candidateGroup[idx] = existing
            } else if groups.count < CoreMLSwipeReranker.candidateSlots {
                let groupIdx = groups.count
                groupIndexBySlots[slots] = groupIdx
                let rawLM: Float? = rawContextScores.flatMap { idx < $0.count ? $0[idx] : nil }
                groups.append(.init(slots: slots, score: candidates[idx].score, rawLM: rawLM))
                candidateGroup[idx] = groupIdx
            }
        }
        return (groups, candidateGroup)
    }

    private func keySlots(for candidate: CTCBeamSearch.Candidate, emissions: Emissions) -> [Int]? {
        let keyBytes = !candidate.key.isEmpty
            ? candidate.key
            : LexiconFormat.key(for: candidate.spelling, script: lexicon.script)
        guard let keyBytes, !keyBytes.isEmpty else { return nil }
        var slots: [Int] = []
        slots.reserveCapacity(keyBytes.count)
        for byte in keyBytes {
            let idx = Int(byte)
            guard idx < emissions.letterClass.count, let slot = emissions.letterClass[idx],
                  slot < emissions.keyMask.count, emissions.keyMask[slot]
            else { return nil }
            slots.append(slot)
        }
        return slots
    }
}
