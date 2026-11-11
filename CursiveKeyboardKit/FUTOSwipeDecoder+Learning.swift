import ExecuTorch
import Foundation

/// "Adapt to my swiping": learning samples (see `SwipeSample`) and re-running the encoder
/// for training (`SwipePersonalizer`), split from `FUTOSwipeDecoder.swift`.
extension FUTOSwipeDecoder {
    /// The encoder's output with the output adapter applied, and (when recording samples)
    /// the encoder's own output for the sample: the adapter is reapplied when training.
    func encodeAndAdapt(_ path: SwipePath, keys: [SwipeKey], timing: inout Timing)
        -> (emissions: Emissions, sample: [Float])?
    {
        guard var emissions = encode(path, keys: keys, timing: &timing) else { return nil }
        let sample = recordsSamples ? emissions.lettersAndBlank : []
        if let outputAdapter {
            emissions.adapt(with: outputAdapter)
        }
        return (emissions, sample)
    }

    /// Learned-word boosts and demotion penalties.
    func applyPersonalAdjustments(to candidates: inout [CTCBeamSearch.Candidate]) {
        for index in candidates.indices {
            let uses = boostUses(of: candidates[index].spelling)
            if uses > 0 {
                candidates[index].score += Self.learnedBoost * log1p(Double(uses))
            }
            if let penalty = demotionPenalties[candidates[index].spelling] {
                candidates[index].score -= penalty
            }
        }
    }

    /// Uses that boost a candidate: its learned count (while learning is in use), and at
    /// least the new-word threshold for a personal-dictionary word.
    func boostUses(of spelling: String) -> Int {
        let learned = learnedWords?.count(of: spelling) ?? 0
        return personalWords.contains(spelling) ? max(learned, LearnedWords.newWordThreshold) : learned
    }

    struct KeyInputs {
        var centres: [Float]
        var mask: [Bool]
        var letterClass: [Int?]
        /// a–z centres in the letter frame.
        var letterCentres: [SIMD2<Double>?]
    }

    /// The model itself. Call with `encoderLock` held.
    struct EncoderOutput {
        var logProbs: [Float]
        var steps: Int
        var classes: Int
    }

    func runEncoder(_ features: [Float], _ inputs: KeyInputs) -> EncoderOutput? {
        guard let outputs = try? module.forward(
            Tensor<Float>(features, shape: [1, 2, Self.pointCount]),
            Tensor<Float>(inputs.centres, shape: [1, Self.maxKeys, 2]),
            Tensor<Bool>(inputs.mask, shape: [1, Self.maxKeys])
        ), let emissions: Tensor<Float> = outputs.first?.tensor(), emissions.shape.count == 3 else {
            return nil
        }
        return EncoderOutput(logProbs: emissions.scalars(), steps: emissions.shape[1], classes: emissions.shape[2])
    }

    /// The a–z key centres in the encoder's letter frame, once a swipe has been decoded.
    public var letterCentres: [SIMD2<Double>?]? {
        encoderLock.withLock { keyInputs?.letterCentres }
    }

    /// Runs the encoder on stored input points (64 x then 64 y, as in `SwipeSample.points`)
    /// with the current layout, no calibration and no adapter: steps × 27 (a–z, blank).
    /// Safe to call from a background thread; nil before the first swipe.
    public func reencode(_ features: [Float]) -> [Float]? {
        encoderLock.withLock {
            guard let inputs = keyInputs, features.count == 2 * Self.pointCount,
                  let output = runEncoder(features, inputs)
            else { return nil }
            let classes = output.classes
            return Emissions(
                logProbs: output.logProbs, steps: output.steps, classes: classes,
                letterClass: inputs.letterClass, blankClass: classes - 1, features: features
            ).lettersAndBlank
        }
    }

    /// The swipe as a learning sample, labelled with the top candidate for now.
    /// `letters`: the encoder's output (steps × 27) before any adapter.
    func sample(
        _ candidates: [SwipeSample.Candidate], usedContext: Bool, emissions: Emissions, letters: [Float]
    ) -> SwipeSample? {
        guard !candidates.isEmpty else { return nil }
        return SwipeSample(
            date: Date(), usedContext: usedContext, candidates: candidates, label: 0,
            emissions: SwipeSample.pack(letters), steps: emissions.steps,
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
    /// Applies the output adapter to the letter and blank classes, in place.
    mutating func adapt(with adapter: OutputAdapter) {
        let adapted = adapter.apply(to: lettersAndBlank, steps: steps)
        for step in 0 ..< steps {
            let row = step * classes
            for (letter, cls) in letterClass.enumerated() {
                if let cls {
                    logProbs[row + cls] = adapted[step * 27 + letter]
                }
            }
            logProbs[row + blankClass] = adapted[step * 27 + 26]
        }
    }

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
