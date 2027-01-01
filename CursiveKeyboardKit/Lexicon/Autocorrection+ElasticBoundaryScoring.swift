import Foundation

/// Spatial candidate scoring and single-letter boundary-shift guard for `ElasticBoundary`.
extension Autocorrection {
    static func scoreSpatialBoundaryCandidates( // swiftlint:disable:this function_parameter_count
        _ spatial: [SpatialBoundaryCandidate],
        scores: [String: Float],
        baseline: Float,
        lexicons: [Lexicon],
        context: [String],
        model: any ContextModel
    ) -> [BoundaryCandidate] {
        var result: [BoundaryCandidate] = []
        for item in spatial where item.secondWord == nil {
            let logProb = scores[item.firstWord] ?? boundaryFloor
            result.append(BoundaryCandidate(
                replacement: item.replacement, kind: item.kind, score: logProb + item.channel
            ))
        }
        let shifts = spatial.compactMap { item -> (SpatialBoundaryCandidate, Float)? in
            guard let second = item.secondWord else { return nil }
            let firstScore = scores[item.firstWord] ?? boundaryFloor
            let bound = model.fastUpperBoundLogProbability(of: second, after: context + [item.firstWord])
            let upperSecond = bound.map { max($0.upper, boundaryFloor) } ?? 0
            return (item, firstScore + upperSecond + item.channel)
        }.sorted { $0.1 > $1.1 }
        var bestShift = result.map(\.score).max() ?? baseline
        var neuralCalls = 0
        for (item, upperTotal) in shifts {
            guard let second = item.secondWord else { continue }
            if upperTotal < bestShift - 2.0 || neuralCalls >= 6 { continue }
            neuralCalls += 1
            let firstScore = scores[item.firstWord] ?? boundaryFloor
            let secondScore = boundaryTokenScore(
                second, after: context + [item.firstWord], lexicons: lexicons, model: model, channel: .standard
            )
            let total = firstScore + secondScore + item.channel
            bestShift = max(bestShift, total)
            result.append(BoundaryCandidate(replacement: item.replacement, kind: item.kind, score: total))
        }
        return result
    }

    static func oneLetterShiftGuard(pair: ValidatedPair, lexicons: [Lexicon]) -> Float {
        let leftSingleBad = pair.left.count == 1 && pair.left != "a" && pair.left != "i"
        let rightSingleBad = pair.right.count == 1 && pair.right != "a" && pair.right != "i"
        if leftSingleBad, (elasticLowerFreq(pair.right, in: lexicons) ?? 0) >= 210 {
            return elasticShiftOneLetterExtraMargin
        }
        if rightSingleBad, (elasticLowerFreq(pair.left, in: lexicons) ?? 0) >= 210 {
            return elasticShiftOneLetterExtraMargin
        }
        return 0
    }
}
