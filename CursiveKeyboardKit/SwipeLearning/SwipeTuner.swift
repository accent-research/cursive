import Foundation

/// Step 1 of "Adapt to my swiping" (`docs/design-notes.md` → Next steps 11): fits the
/// decoder's ranking weights to the user's confirmed swipes by replaying their stored
/// candidates (`SwipeSample`), separately for swipes ranked with and without the context
/// model. Pure and cheap (milliseconds for a thousand swipes), so it runs in the keyboard.
///
/// Every fifth sample is held out. New weights are kept only if they get more held-out
/// swipes right than FUTO's defaults; otherwise the defaults stay.
public nonisolated enum SwipeTuner {
    /// Samples of one kind (with or without context) needed before tuning that kind.
    public static let minimumSamples = 100
    /// One sample in this many is held out to check the result.
    static let heldOutStride = 5
    static let maxPasses = 4

    /// The search ranges (inclusive) and step counts, around FUTO's values.
    static let gammaRange = (0.0, 1.0)
    static let lambdaRange = (0.0, 0.05)
    static let betaRange = (0.0, 5.0)
    static let alphaRange = (0.0, 1.5)
    static let gridSteps = 20

    /// The outcome for one kind of swipe.
    public struct Outcome: Codable, Equatable, Sendable {
        /// The tuned weights, or nil if they didn't beat the defaults on held-out swipes.
        public var weights: SwipeWeights?
        public var trainingCount: Int
        public var heldOutCount: Int
        /// Held-out swipes ranked right with FUTO's weights, and with the tuned ones.
        public var heldOutCorrectBefore: Int
        public var heldOutCorrectAfter: Int

        public init(
            weights: SwipeWeights?, trainingCount: Int, heldOutCount: Int, heldOutCorrectBefore: Int,
            heldOutCorrectAfter: Int
        ) {
            self.weights = weights
            self.trainingCount = trainingCount
            self.heldOutCount = heldOutCount
            self.heldOutCorrectBefore = heldOutCorrectBefore
            self.heldOutCorrectAfter = heldOutCorrectAfter
        }
    }

    /// The tuning in use, saved next to the samples.
    public struct Result: Codable, Equatable, Sendable {
        public var date: Date
        /// Samples stored when this was computed (tuning reruns as more arrive).
        public var sampleCount: Int
        public var encoderOnly: Outcome?
        public var withContext: Outcome?
        /// Usable samples of each kind then (nil in results saved before 2026-11-11 evening).
        public var encoderOnlyCount: Int?
        public var withContextCount: Int?

        public init(
            date: Date, sampleCount: Int, encoderOnly: Outcome?, withContext: Outcome?,
            encoderOnlyCount: Int? = nil, withContextCount: Int? = nil
        ) {
            self.date = date
            self.sampleCount = sampleCount
            self.encoderOnly = encoderOnly
            self.withContext = withContext
            self.encoderOnlyCount = encoderOnlyCount
            self.withContextCount = withContextCount
        }

        public func weights(usingContext: Bool) -> SwipeWeights? {
            (usingContext ? withContext : encoderOnly)?.weights
        }
    }

    public static func tune(_ samples: [SwipeSample], date: Date = Date()) -> Result {
        let usable = samples.filter { $0.candidates.indices.contains($0.label) }
        let starts = usable.filter { !$0.usedContext }
        let mids = usable.filter(\.usedContext)
        return Result(
            date: date, sampleCount: samples.count,
            encoderOnly: tune(starts, defaults: .encoderOnly, usingContext: false),
            withContext: tune(mids, defaults: .withContextModel, usingContext: true),
            encoderOnlyCount: starts.count, withContextCount: mids.count
        )
    }

    /// Tunes one kind of swipe; nil until there are `minimumSamples`.
    static func tune(_ samples: [SwipeSample], defaults: SwipeWeights, usingContext: Bool) -> Outcome? {
        let usable = samples.filter { $0.candidates.indices.contains($0.label) }
            .sorted { $0.date < $1.date }
        guard usable.count >= minimumSamples else { return nil }
        var training: [SwipeSample] = []
        var heldOut: [SwipeSample] = []
        for (index, sample) in usable.enumerated() {
            if index % heldOutStride == heldOutStride - 1 {
                heldOut.append(sample)
            } else {
                training.append(sample)
            }
        }
        let trainingSet = ReplaySet(training, usingContext: usingContext)
        let heldOutSet = ReplaySet(heldOut, usingContext: usingContext)
        let tuned = search(trainingSet, from: defaults, usingContext: usingContext)
        let before = heldOutSet.evaluate(defaults).correct
        let after = heldOutSet.evaluate(tuned).correct
        return Outcome(
            weights: after > before ? tuned : nil, trainingCount: training.count, heldOutCount: heldOut.count,
            heldOutCorrectBefore: before, heldOutCorrectAfter: after
        )
    }

    /// Coordinate search over a grid: each weight in turn takes the grid value that gets the
    /// most training swipes right (ties broken by the likelihood of the kept words), until a
    /// pass changes nothing.
    static func search(_ set: ReplaySet, from start: SwipeWeights, usingContext: Bool) -> SwipeWeights {
        var best = start
        var bestScore = set.evaluate(start)
        var axes: [(WritableKeyPath<SwipeWeights, Double>, (Double, Double))] = [
            (\.gamma, gammaRange), (\.lambda, lambdaRange), (\.beta, betaRange),
        ]
        if usingContext {
            axes.append((\.alpha, alphaRange))
        }
        for _ in 0 ..< maxPasses {
            var changed = false
            for (axis, range) in axes {
                for step in 0 ... gridSteps {
                    var trial = best
                    trial[keyPath: axis] = range.0 + (range.1 - range.0) * Double(step) / Double(gridSteps)
                    let score = set.evaluate(trial)
                    if score > bestScore {
                        best = trial
                        bestScore = score
                        changed = true
                    }
                }
            }
            if !changed {
                break
            }
        }
        return best
    }

    /// The samples' candidates flattened for fast replay.
    struct ReplaySet {
        // swiftlint:disable:next nesting
        struct Score: Comparable {
            var correct: Int
            /// Sum of log softmax of the kept word's score.
            var logLikelihood: Double

            static func < (lhs: Score, rhs: Score) -> Bool {
                (lhs.correct, lhs.logLikelihood) < (rhs.correct, rhs.logLikelihood)
            }
        }

        private var ctc: [Double] = []
        private var logLength: [Double] = []
        private var length: [Double] = []
        private var frequency: [Double] = []
        private var fixed: [Double] = []
        private var context: [Double] = []
        /// Each sample's candidate range and the kept word's offset in it.
        private var ranges: [(range: Range<Int>, label: Int)] = []

        init(_ samples: [SwipeSample], usingContext: Bool) {
            for sample in samples {
                let start = ctc.count
                for candidate in sample.candidates {
                    let keyLength = max(Double(candidate.keyLength), 1)
                    ctc.append(candidate.ctcLogProb)
                    logLength.append(log(keyLength))
                    length.append(Double(candidate.keyLength))
                    frequency.append(Double(candidate.frequency))
                    fixed.append(candidate.adjustment)
                    context.append(usingContext ? candidate.contextLogProb.map(ContextLanguageModel.swipeScore) ?? 0 : 0)
                }
                ranges.append((start ..< ctc.count, sample.label))
            }
        }

        func evaluate(_ weights: SwipeWeights) -> Score {
            var score = Score(correct: 0, logLikelihood: 0)
            var scores = [Double](repeating: 0, count: ctc.count)
            for index in ctc.indices {
                scores[index] = ctc[index] * exp(-weights.gamma * logLength[index]) + weights.beta * length[index]
                    + weights.lambda * frequency[index] + fixed[index] + weights.alpha * context[index]
            }
            for (range, label) in ranges {
                var bestIndex = range.lowerBound
                var top = -Double.infinity
                for index in range where scores[index] > top {
                    top = scores[index]
                    bestIndex = index
                }
                if bestIndex == range.lowerBound + label {
                    score.correct += 1
                }
                var sum = 0.0
                for index in range {
                    sum += exp(scores[index] - top)
                }
                score.logLikelihood += scores[range.lowerBound + label] - top - log(sum)
            }
            return score
        }
    }
}
