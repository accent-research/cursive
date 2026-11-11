import Foundation

/// Replaying a kept swipe's ranking with new emissions: each offered word's CTC score is
/// recomputed (`CTCScoring`) and combined with the rest of its stored score, as the decoder
/// would rank it. Used to train the output adapter and to check steps 2–3 on held-out swipes.
public nonisolated enum SwipeReplay {
    public struct Candidate: Sendable {
        public var spelling: String
        /// L^γ: the CTC score is divided by this.
        public var divisor: Double
        /// β·L + λ·frequency + α·context + the untuned remainder.
        public var fixed: Double
    }

    public struct Example: Sendable {
        public var emissions: [Float]
        public var steps: Int
        public var candidates: [Candidate]
        public var label: Int

        public func score(_ candidate: Int, ctc: Double) -> Double {
            ctc / candidates[candidate].divisor + candidates[candidate].fixed
        }

        /// Whether the kept word ranks first.
        public func isCorrect() -> Bool {
            var best: (index: Int, score: Double)?
            for index in candidates.indices {
                guard let ctc = CTCScoring.logProbability(
                    of: candidates[index].spelling, emissions: emissions, steps: steps
                ), ctc.isFinite else { continue }
                let score = score(index, ctc: Double(ctc))
                if best.map({ score > $0.score }) ?? true {
                    best = (index, score)
                }
            }
            return best?.index == label
        }
    }

    /// Candidates considered: the kept word plus the decoder's best others (distinct spellings).
    static let maxCandidates = 8

    /// The sample replayed with `emissions` (steps × 27) and the ranking weights in use.
    public static func example(_ sample: SwipeSample, emissions: [Float], weights: SwipeWeights) -> Example? {
        guard let labelSpelling = sample.labelSpelling else { return nil }
        var seen = Set<String>()
        var candidates: [Candidate] = []
        var label = -1
        for (index, candidate) in sample.candidates.enumerated() where seen.insert(candidate.spelling).inserted {
            guard candidates.count < maxCandidates || candidate.spelling == labelSpelling else { continue }
            let length = Double(candidate.keyLength)
            var fixed = weights.beta * length + weights.lambda * Double(candidate.frequency) + candidate.adjustment
            if sample.usedContext, let context = candidate.contextLogProb {
                fixed += weights.alpha * context
            }
            if index == sample.label || candidate.spelling == labelSpelling, label < 0 {
                label = candidates.count
            }
            candidates.append(Candidate(
                spelling: candidate.spelling, divisor: pow(max(length, 1), weights.gamma), fixed: fixed
            ))
        }
        guard label >= 0, candidates.count > 1 else { return nil }
        return Example(emissions: emissions, steps: sample.steps, candidates: candidates, label: label)
    }
}

/// Steps 2 and 3 of "Adapt to my swiping": fits touch calibration and the output adapter to
/// the kept swipes, and keeps each only if it gets more held-out swipes right (every fifth,
/// as in `SwipeTuner`). Re-runs the encoder (`encode`) on stored paths, so it takes seconds;
/// call it off the main thread.
public nonisolated enum SwipePersonalizer {
    public static let minimumSamples = 100

    public struct Outcome: Codable, Equatable, Sendable {
        public var date: Date
        public var sampleCount: Int
        public var trainingCount: Int
        public var heldOutCount: Int
        /// Kept only if it helped; the counts say what was tried either way.
        public var calibration: TouchCalibration?
        public var adapter: OutputAdapter?
        /// Held-out swipes ranked right: as the encoder reads them, with the fitted
        /// calibration, and with the adapter on top of the calibration kept (or none).
        public var heldOutCorrectPlain: Int
        public var heldOutCorrectCalibrated: Int
        public var heldOutCorrectAdapted: Int
        /// The fitted calibration's largest offset in keys, and mean offset (x, y) in keys.
        public var calibrationLargestOffset: Double
        public var calibrationMeanOffset: [Double]
        /// The fitted adapter's distance from identity.
        public var adapterChange: Float
    }

    /// Every fifth sample (by date) held out, as in `SwipeTuner`.
    static func split(_ samples: [SwipeSample]) -> (training: [SwipeSample], heldOut: [SwipeSample]) {
        var training: [SwipeSample] = []
        var heldOut: [SwipeSample] = []
        for (index, sample) in samples.enumerated() {
            if index % SwipeTuner.heldOutStride == SwipeTuner.heldOutStride - 1 {
                heldOut.append(sample)
            } else {
                training.append(sample)
            }
        }
        return (training, heldOut)
    }

    /// - Parameters:
    ///   - tuning: step 1's result, for the ranking weights the decoder uses.
    ///   - keyCentres: a–z centres in the encoder's letter frame.
    ///   - encode: the encoder on 64 x then 64 y points, giving steps × 27 emissions.
    public static func run(
        _ samples: [SwipeSample], tuning: SwipeTuner.Result?, keyCentres: [SIMD2<Double>?],
        date: Date = Date(), encode: ([Float]) -> [Float]?
    ) -> Outcome? {
        let usable = samples.filter { $0.labelSpelling != nil }.sorted { $0.date < $1.date }
        guard usable.count >= minimumSamples else { return nil }
        let (training, heldOut) = split(usable)
        func weights(_ sample: SwipeSample) -> SwipeWeights {
            tuning?.weights(usingContext: sample.usedContext)
                ?? (sample.usedContext ? .withContextModel : .encoderOnly)
        }
        func points(_ sample: SwipeSample) -> [Float] {
            SwipeSample.unpack(sample.points)
        }

        // Step 2: fit on the training swipes, check on the held-out ones.
        let calibration = TouchCalibration.fit(
            training.compactMap { sample in sample.labelSpelling.map { (points(sample), $0) } },
            keyCentres: keyCentres
        )
        func correct(_ samples: [SwipeSample], emissions: [[Float]?], adapter: OutputAdapter? = nil) -> Int {
            zip(samples, emissions).count { sample, emissions in
                guard let emissions else { return false }
                let adapted = adapter?.apply(to: emissions, steps: sample.steps) ?? emissions
                return SwipeReplay.example(sample, emissions: adapted, weights: weights(sample))?.isCorrect() ?? false
            }
        }
        let plain = heldOut.map { encode(points($0)) }
        let calibrated = heldOut.map { encode(calibration.apply(to: points($0), keyCentres: keyCentres)) }
        let plainCorrect = correct(heldOut, emissions: plain)
        let calibratedCorrect = correct(heldOut, emissions: calibrated)
        let keptCalibration = calibratedCorrect > plainCorrect ? calibration : nil
        let heldOutEmissions = keptCalibration == nil ? plain : calibrated
        let baseCorrect = max(plainCorrect, calibratedCorrect)

        // Step 3: train on the training swipes as the kept calibration reads them.
        let examples = training.compactMap { sample -> SwipeReplay.Example? in
            let input = keptCalibration?.apply(to: points(sample), keyCentres: keyCentres) ?? points(sample)
            guard let emissions = encode(input) else { return nil }
            return SwipeReplay.example(sample, emissions: emissions, weights: weights(sample))
        }
        let adapter = OutputAdapter.train(examples)
        let adaptedCorrect = correct(heldOut, emissions: heldOutEmissions, adapter: adapter)

        let mean = calibration.meanOffset
        return Outcome(
            date: date, sampleCount: samples.count, trainingCount: training.count, heldOutCount: heldOut.count,
            calibration: keptCalibration, adapter: adaptedCorrect > baseCorrect ? adapter : nil,
            heldOutCorrectPlain: plainCorrect, heldOutCorrectCalibrated: calibratedCorrect,
            heldOutCorrectAdapted: adaptedCorrect, calibrationLargestOffset: calibration.largestOffset,
            calibrationMeanOffset: [mean.x, mean.y], adapterChange: adapter.distanceFromIdentity
        )
    }
}
