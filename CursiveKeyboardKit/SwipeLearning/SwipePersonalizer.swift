import Foundation

/// Replaying a kept swipe's ranking with new emissions: each offered word's CTC score is
/// recomputed (`CTCScoring`) and combined with the rest of its stored score, as the decoder
/// would rank it. Used to check touch calibration (step 2) on held-out swipes.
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
                fixed += weights.alpha * ContextLanguageModel.swipeScore(context)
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

/// Step 2 of "Adapt to my swiping": fits touch calibration to the kept swipes and keeps it
/// only if it gets more held-out swipes right. Held-out swipes are of words the fit never saw
/// (about a fifth of the words), so a fit that only works for the words it learned from is
/// caught. Re-runs the encoder (`encode`) on stored paths, so it takes about a second; call
/// it off the main thread. (Step 3, a learned correction to the encoder's letter scores, was
/// tried and removed on 2026-11-11: see `docs/swipe-adaptation-findings.md`.)
public nonisolated enum SwipePersonalizer {
    public static let minimumSamples = 100
    /// Held-out swipes (and distinct words among them) needed before anything is kept.
    static let minimumHeldOut = 20
    static let minimumHeldOutWords = 5
    /// Bumped when the method changes: results saved by an older one are dropped.
    public static let formatVersion = 3

    public struct Outcome: Codable, Equatable, Sendable {
        public var date: Date
        public var sampleCount: Int
        public var trainingCount: Int
        public var heldOutCount: Int
        /// Kept only if it helped; the counts say what was tried either way.
        public var calibration: TouchCalibration?
        /// Held-out swipes ranked right: as the encoder reads them, and with the fitted
        /// calibration.
        public var heldOutCorrectPlain: Int
        public var heldOutCorrectCalibrated: Int
        /// The fitted calibration's largest offset in keys, and mean offset (x, y) in keys.
        public var calibrationLargestOffset: Double
        public var calibrationMeanOffset: [Double]
        /// Distinct words among the held-out swipes, and among all kept swipes.
        public var heldOutWords: Int?
        public var distinctWords: Int?
        /// `SwipePersonalizer.formatVersion` when saved (nil: the first version).
        public var formatVersion: Int?
    }

    /// Held out: every swipe of about a fifth of the words (by a fixed hash of the word, so a
    /// word stays on its side as swipes are added).
    static func split(_ samples: [SwipeSample]) -> (training: [SwipeSample], heldOut: [SwipeSample]) {
        var training: [SwipeSample] = []
        var heldOut: [SwipeSample] = []
        for sample in samples {
            if isHeldOut(sample.labelSpelling ?? "") {
                heldOut.append(sample)
            } else {
                training.append(sample)
            }
        }
        return (training, heldOut)
    }

    /// FNV-1a of the lowercased word, so the split is the same in every process.
    static func isHeldOut(_ word: String) -> Bool {
        var hash: UInt32 = 2_166_136_261
        for byte in word.lowercased().utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return hash % UInt32(SwipeTuner.heldOutStride) == 0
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
        let heldOutWords = Set(heldOut.compactMap { $0.labelSpelling?.lowercased() })
        let distinctWords = Set(usable.compactMap { $0.labelSpelling?.lowercased() }).count
        let enoughHeldOut = heldOut.count >= minimumHeldOut && heldOutWords.count >= minimumHeldOutWords
        let points = { (sample: SwipeSample) in SwipeSample.unpack(sample.points) }

        // Fit on the training swipes, check on the held-out ones.
        let calibration = TouchCalibration.fit(
            training.compactMap { sample in sample.labelSpelling.map { (points(sample), $0) } },
            keyCentres: keyCentres
        )
        let plain = heldOut.map { encode(points($0)) }
        let calibrated = heldOut.map { encode(calibration.apply(to: points($0), keyCentres: keyCentres)) }
        let plainCorrect = correct(heldOut, emissions: plain, tuning: tuning)
        let calibratedCorrect = correct(heldOut, emissions: calibrated, tuning: tuning)
        let mean = calibration.meanOffset
        return Outcome(
            date: date, sampleCount: samples.count, trainingCount: training.count, heldOutCount: heldOut.count,
            calibration: enoughHeldOut && calibratedCorrect > plainCorrect ? calibration : nil,
            heldOutCorrectPlain: plainCorrect, heldOutCorrectCalibrated: calibratedCorrect,
            calibrationLargestOffset: calibration.largestOffset, calibrationMeanOffset: [mean.x, mean.y],
            heldOutWords: heldOutWords.count, distinctWords: distinctWords, formatVersion: formatVersion
        )
    }

    /// The ranking weights in use for a sample's kind.
    static func weights(_ sample: SwipeSample, tuning: SwipeTuner.Result?) -> SwipeWeights {
        tuning?.weights(usingContext: sample.usedContext) ?? (sample.usedContext ? .withContextModel : .encoderOnly)
    }

    /// Samples whose kept word ranks first with these emissions.
    static func correct(_ samples: [SwipeSample], emissions: [[Float]?], tuning: SwipeTuner.Result?) -> Int {
        zip(samples, emissions).count { sample, emissions in
            guard let emissions else { return false }
            return SwipeReplay.example(sample, emissions: emissions, weights: weights(sample, tuning: tuning))?
                .isCorrect() ?? false
        }
    }
}
