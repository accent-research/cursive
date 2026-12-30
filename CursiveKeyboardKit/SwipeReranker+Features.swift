import Foundation

extension SwipeRerankerFeatures {
    // swiftlint:disable:next function_parameter_count
    static func extractBatch(
        groups: [CandidateInput],
        logProbs: [Float],
        steps: Int,
        classes: Int,
        blankClass: Int,
        features: [Float],
        centres: [Float],
        mask: [Bool]
    ) -> ExtractedBatch {
        let cap = CoreMLSwipeReranker.candidateSlots
        let maxL = CoreMLSwipeReranker.maxLetters
        let lDim = CoreMLSwipeReranker.letterFeatureCount
        let cDim = CoreMLSwipeReranker.candidateFeatureCount
        var letterFeats = [Float](repeating: 0, count: cap * maxL * lDim)
        var letterMask = [Float](repeating: 0, count: cap * maxL)
        var candFeats = [Float](repeating: 0, count: cap * cDim)
        let count = min(groups.count, cap)
        guard count > 0 else {
            return ExtractedBatch(letterFeats: letterFeats, letterMask: letterMask, candFeats: candFeats, groupCount: 0)
        }
        let ctx = FeatureContext(
            logProbs: logProbs,
            steps: steps,
            classes: classes,
            blankClass: blankClass,
            kinematics: pathKinematics(features: features),
            centres: centres,
            activeSlots: mask.indices.filter { mask[$0] },
            pitch: se2KeyPitch(centres: centres, mask: mask)
        )
        var viterbiTotals = [Double](repeating: -30.0, count: count)
        for j in 0 ..< count {
            viterbiTotals[j] = writeLetterFeatures(
                candIndex: j, slots: groups[j].slots, context: ctx,
                letterFeats: &letterFeats, letterMask: &letterMask
            )
        }
        let bestBeam = groups[0].score
        let bestLM = groups.prefix(count).compactMap { $0.rawLM.map(Double.init) }.max() ?? 0.0
        let bestVit = viterbiTotals.max() ?? -30.0
        for j in 0 ..< count {
            let group = groups[j]
            let off = j * cDim
            candFeats[off + 0] = Float(max(group.score - bestBeam, -30.0) / 10.0)
            candFeats[off + 1] = group.rawLM.map { Float(max(Double($0) - bestLM, -30.0) / 10.0) } ?? 0.0
            candFeats[off + 2] = group.rawLM != nil ? 1.0 : 0.0
            candFeats[off + 3] = Float(Double(j) / Double(cap))
            candFeats[off + 4] = Float(Double(min(group.slots.count, maxL)) / 16.0)
            candFeats[off + 5] = Float(max(viterbiTotals[j] - bestVit, -30.0) / 10.0)
        }
        return ExtractedBatch(letterFeats: letterFeats, letterMask: letterMask, candFeats: candFeats, groupCount: count)
    }

    static func writeLetterFeatures(
        candIndex: Int,
        slots: [Int],
        context: FeatureContext,
        letterFeats: inout [Float],
        letterMask: inout [Float]
    ) -> Double {
        let maxL = CoreMLSwipeReranker.maxLetters
        let limit = min(slots.count, maxL)
        guard limit > 0, !context.kinematics.points.isEmpty else { return -30.0 }
        let usedSlots = limit == slots.count ? slots : Array(slots.prefix(limit))
        let (spans, totalLP) = forcedCTCViterbi(
            logProbs: context.logProbs, steps: context.steps, classes: context.classes,
            slots: usedSlots, blank: context.blankClass
        )
        let maxPt = context.kinematics.points.count - 1
        let peaksXY = spans.map { context.kinematics.points[min(maxPt, 2 * $0.peak + 1)] }
        for idx in 0 ..< limit {
            let row = letterFeatureVector(
                index: idx, usedSlots: usedSlots, spans: spans, peaksXY: peaksXY, context: context
            )
            let base = (candIndex * maxL + idx) * CoreMLSwipeReranker.letterFeatureCount
            for offset in 0 ..< row.count {
                letterFeats[base + offset] = row[offset]
            }
            letterMask[candIndex * maxL + idx] = 1.0
        }
        return totalLP
    }

    private static func letterFeatureVector(
        index: Int,
        usedSlots: [Int],
        spans: [Span],
        peaksXY: [(x: Double, y: Double)],
        context: FeatureContext
    ) -> [Float] {
        let slot = usedSlots[index]
        let span = spans[index]
        let classes = context.classes
        let spanSum = (span.start ... span.end).reduce(0.0) { $0 + Double(context.logProbs[$1 * classes + slot]) }
        let peakLP = Double(context.logProbs[span.peak * classes + slot])
        let meanSpanLP = spanSum / Double(span.end - span.start + 1)
        let spanFrac = Double(span.end - span.start + 1) / Double(context.steps)
        let blankLP = Double(context.logProbs[span.peak * classes + context.blankClass])
        let margin = peakMargin(slot: slot, peakRow: span.peak * classes, peakLP: peakLP, context: context)
        let isDouble = (index > 0 && usedSlots[index] == usedSlots[index - 1]) ? 1.0 : 0.0
        let geom = relativeGeometry(index: index, usedSlots: usedSlots, span: span, peaksXY: peaksXY, context: context)
        return [
            Float(clip(peakLP, -20.0, 0.0) / 10.0),
            Float(clip(meanSpanLP, -20.0, 0.0) / 10.0),
            Float(spanFrac),
            Float(clip(blankLP, -20.0, 0.0) / 10.0),
            Float(clip(margin, -20.0, 20.0) / 10.0),
            Float(isDouble),
            Float(clip(geom.dStart, 0.0, 10.0)),
            Float(clip(geom.dPeak, 0.0, 10.0)),
            Float(clip(geom.dEnd, 0.0, 10.0)),
            Float(clip(geom.dPar, -10.0, 10.0)),
            Float(clip(geom.dPerp, -10.0, 10.0)),
            Float(geom.relSpeed),
            Float(geom.cosTurn),
            Float(geom.segCos),
        ]
    }

    private static func peakMargin(slot: Int, peakRow: Int, peakLP: Double, context: FeatureContext) -> Double {
        var otherBest = -1e4
        for other in context.activeSlots where other != slot {
            let val = Double(context.logProbs[peakRow + other])
            if val > otherBest { otherBest = val }
        }
        return peakLP - (otherBest > -1e3 ? otherBest : peakLP)
    }

    private struct RelativeGeometry {
        var dStart: Double
        var dPeak: Double
        var dEnd: Double
        var dPar: Double
        var dPerp: Double
        var relSpeed: Double
        var cosTurn: Double
        var segCos: Double
    }

    private static func relativeGeometry(
        index: Int,
        usedSlots: [Int],
        span: Span,
        peaksXY: [(x: Double, y: Double)],
        context: FeatureContext
    ) -> RelativeGeometry {
        let points = context.kinematics.points
        let maxPt = points.count - 1
        let kCur = keyPoint(usedSlots[index], centres: context.centres)
        let pStart = points[min(maxPt, 2 * span.start)]
        let pPeak = peaksXY[index]
        let pEnd = points[min(maxPt, 2 * span.end + 1)]
        let pitch = context.pitch
        let (chord, pVec) = chordPair(index: index, usedSlots: usedSlots, peaksXY: peaksXY, centres: context.centres)
        let chordNorm = (chord.x * chord.x + chord.y * chord.y).squareRoot()
        let delta = (x: pPeak.x - kCur.x, y: pPeak.y - kCur.y)
        var dPar = 0.0
        var dPerp = 0.0
        if chordNorm > 1e-6 {
            let unitX = chord.x / chordNorm
            let unitY = chord.y / chordNorm
            dPar = (delta.x * unitX + delta.y * unitY) / pitch
            dPerp = (delta.x * (-unitY) + delta.y * unitX) / pitch
        }
        let ptIdx = min(maxPt, 2 * span.peak + 1)
        let pNorm = (pVec.x * pVec.x + pVec.y * pVec.y).squareRoot()
        let segCos = (chordNorm > 1e-6 && pNorm > 1e-6)
            ? clip((chord.x * pVec.x + chord.y * pVec.y) / (chordNorm * pNorm), -1.0, 1.0)
            : 0.0
        return RelativeGeometry(
            dStart: distance(pStart, kCur) / pitch,
            dPeak: distance(pPeak, kCur) / pitch,
            dEnd: distance(pEnd, kCur) / pitch,
            dPar: dPar,
            dPerp: dPerp,
            relSpeed: context.kinematics.relSpeed[ptIdx],
            cosTurn: context.kinematics.cosTurn[ptIdx],
            segCos: segCos
        )
    }

    private static func chordPair(
        index: Int,
        usedSlots: [Int],
        peaksXY: [(x: Double, y: Double)],
        centres: [Float]
    ) -> (chord: (x: Double, y: Double), path: (x: Double, y: Double)) {
        let kCur = keyPoint(usedSlots[index], centres: centres)
        if index + 1 < usedSlots.count {
            let kNext = keyPoint(usedSlots[index + 1], centres: centres)
            return ((kNext.x - kCur.x, kNext.y - kCur.y),
                    (peaksXY[index + 1].x - peaksXY[index].x, peaksXY[index + 1].y - peaksXY[index].y))
        }
        if index > 0 {
            let kPrev = keyPoint(usedSlots[index - 1], centres: centres)
            return ((kCur.x - kPrev.x, kCur.y - kPrev.y),
                    (peaksXY[index].x - peaksXY[index - 1].x, peaksXY[index].y - peaksXY[index - 1].y))
        }
        return ((0, 0), (0, 0))
    }

    private static func keyPoint(_ slot: Int, centres: [Float]) -> (x: Double, y: Double) {
        (Double(centres[slot * 2]), Double(centres[slot * 2 + 1]))
    }

    private static func distance(_ lhs: (x: Double, y: Double), _ rhs: (x: Double, y: Double)) -> Double {
        let dx = lhs.x - rhs.x
        let dy = lhs.y - rhs.y
        return (dx * dx + dy * dy).squareRoot()
    }
}
