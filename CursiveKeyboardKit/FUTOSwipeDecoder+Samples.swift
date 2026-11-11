import Foundation

/// Learning samples for "Adapt to my swiping" (see `SwipeSample`), split from
/// `FUTOSwipeDecoder.swift`.
extension FUTOSwipeDecoder {
    /// The swipe as a learning sample, labelled with the top candidate for now.
    func sample(_ candidates: [SwipeSample.Candidate], usedContext: Bool, emissions: Emissions)
        -> SwipeSample?
    {
        guard !candidates.isEmpty else { return nil }
        return SwipeSample(
            date: Date(), usedContext: usedContext, candidates: candidates, label: 0,
            emissions: SwipeSample.pack(emissions.lettersAndBlank), steps: emissions.steps,
            points: SwipeSample.pack(emissions.features)
        )
    }

    /// A candidate as a learning sample: its score split into the parts tuning weighs and the
    /// rest (`adjustment`).
    func sampleCandidate(_ candidate: CTCBeamSearch.Candidate) -> SwipeSample.Candidate {
        var sample = SwipeSample.Candidate(
            spelling: candidate.spelling, frequency: candidate.frequency, keyLength: candidate.keyLength,
            ctcLogProb: candidate.ctcLogProb, adjustment: 0, contextLogProb: nil
        )
        sample.adjustment = candidate.score - sample.score(with: SwipeWeights(search.parameters), usingContext: false)
        return sample
    }
}

extension FUTOSwipeDecoder.Emissions {
    /// steps × 27: a–z (−∞ for a missing key), then blank.
    var lettersAndBlank: [Float] {
        var result: [Float] = []
        result.reserveCapacity(steps * 27)
        for step in 0 ..< steps {
            let row = step * classes
            for cls in letterClass {
                result.append(cls.map { logProbs[row + $0] } ?? -.infinity)
            }
            result.append(logProbs[row + blankClass])
        }
        return result
    }
}
