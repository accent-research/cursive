import Foundation

/// Step 3 of "Adapt to my swiping" (`docs/design-notes.md` → item 11): a small learned
/// correction to the encoder's per-step letter scores, for letters it confuses in this
/// user's swipes (say, reading "o" as "i").
///
/// Each step's 27 log probabilities x (a–z, blank) become log_softmax(W·x + b), with W
/// starting as the identity and b as zero (no change). Trained on kept swipes to rank the
/// kept word above the other words offered (`SwipeReplay`), with a pull back towards the
/// identity so a few hundred swipes can't push it far.
public nonisolated struct OutputAdapter: Codable, Equatable, Sendable {
    static let size = 27
    /// W, row-major (output × input).
    public var weights: [Float]
    public var bias: [Float]

    public static let identity: OutputAdapter = {
        var weights = [Float](repeating: 0, count: size * size)
        for index in 0 ..< size {
            weights[index * size + index] = 1
        }
        return OutputAdapter(weights: weights, bias: [Float](repeating: 0, count: size))
    }()

    public init(weights: [Float], bias: [Float]) {
        self.weights = weights
        self.bias = bias
    }

    /// Size of the change: ‖W − I‖ + ‖b‖ (Frobenius), for the readout.
    public var distanceFromIdentity: Float {
        var sum: Float = 0
        for index in weights.indices {
            let difference = weights[index] - Self.identity.weights[index]
            sum += difference * difference
        }
        return sum.squareRoot() + bias.reduce(0) { $0 + $1 * $1 }.squareRoot()
    }

    /// One weight's change: class `input` counts towards class `output` by `delta` more than
    /// before (classes 0–25 are a–z, 26 is blank).
    public struct Change: Equatable, Sendable {
        public var input: Int
        public var output: Int
        public var delta: Float
    }

    /// The weight that moved most, for the readout.
    public var largestChange: Change? {
        var best: Change?
        for output in 0 ..< Self.size {
            for input in 0 ..< Self.size {
                let delta = weights[output * Self.size + input] - (output == input ? 1 : 0)
                if abs(delta) > abs(best?.delta ?? 0) {
                    best = Change(input: input, output: output, delta: delta)
                }
            }
        }
        return best
    }

    /// Adapts emissions (steps × 27).
    public func apply(to emissions: [Float], steps: Int) -> [Float] {
        var result = [Float](repeating: 0, count: steps * Self.size)
        for step in 0 ..< steps {
            let input = Array(emissions[(step * Self.size) ..< ((step + 1) * Self.size)])
                .map { max($0, CTCScoring.floor) }
            let output = logSoftmax(logits(input))
            result.replaceSubrange((step * Self.size) ..< ((step + 1) * Self.size), with: output)
        }
        return result
    }

    func logits(_ input: [Float]) -> [Float] {
        (0 ..< Self.size).map { output in
            var value = bias[output]
            let row = output * Self.size
            for index in 0 ..< Self.size {
                value += weights[row + index] * input[index]
            }
            return value
        }
    }

    func logSoftmax(_ values: [Float]) -> [Float] {
        let top = values.max() ?? 0
        let total = top + log(values.reduce(0) { $0 + exp($1 - top) })
        return values.map { $0 - total }
    }

    // MARK: - Training

    /// Pull towards the identity (per parameter, against the mean loss per swipe).
    static let regularization: Float = 0.02
    static let epochs = 40
    static let learningRate: Float = 0.01

    /// Trains on replayed swipes (full batch, Adam). Swipes whose kept word has no score are
    /// skipped.
    public static func train(_ examples: [SwipeReplay.Example]) -> OutputAdapter {
        var adapter = OutputAdapter.identity
        let parameterCount = size * size + size
        var firstMoment = [Float](repeating: 0, count: parameterCount)
        var secondMoment = [Float](repeating: 0, count: parameterCount)
        guard !examples.isEmpty else { return adapter }
        for epoch in 1 ... epochs {
            var gradient = [Float](repeating: 0, count: parameterCount)
            for example in examples {
                adapter.accumulateGradient(for: example, into: &gradient)
            }
            let scale = 1 / Float(examples.count)
            for index in 0 ..< parameterCount {
                let isWeight = index < size * size
                let current = isWeight ? adapter.weights[index] : adapter.bias[index - size * size]
                let target: Float = isWeight && index / size == index % size ? 1 : 0
                let step = adamStep(
                    gradient[index] * scale + regularization * (current - target), epoch: epoch,
                    first: &firstMoment[index], second: &secondMoment[index]
                )
                if isWeight {
                    adapter.weights[index] -= step
                } else {
                    adapter.bias[index - size * size] -= step
                }
            }
        }
        return adapter
    }

    private static func adamStep(_ gradient: Float, epoch: Int, first: inout Float, second: inout Float) -> Float {
        first = 0.9 * first + 0.1 * gradient
        second = 0.999 * second + 0.001 * gradient * gradient
        let corrected = first / (1 - pow(0.9, Float(epoch)))
        let variance = second / (1 - pow(0.999, Float(epoch)))
        return learningRate * corrected / (variance.squareRoot() + 1e-8)
    }

    /// Adds d(loss)/d(parameters) for one swipe, where loss = −log softmax over the offered
    /// words' scores of the kept word's score.
    private func accumulateGradient(for example: SwipeReplay.Example, into gradient: inout [Float]) {
        let steps = example.steps
        let inputs = (0 ..< steps).map { step in
            Array(example.emissions[(step * Self.size) ..< ((step + 1) * Self.size)]).map { max($0, CTCScoring.floor) }
        }
        let outputs = inputs.map { logSoftmax(logits($0)) }
        let adapted = outputs.flatMap(\.self)
        var results: [(score: Double, gradient: [Float])?] = []
        for candidate in example.candidates.indices {
            guard let scored = CTCScoring.logProbabilityAndGradient(
                of: example.candidates[candidate].spelling, emissions: adapted, steps: steps
            ), scored.logProb.isFinite else {
                results.append(nil)
                continue
            }
            results.append((example.score(candidate, ctc: Double(scored.logProb)), scored.gradient))
        }
        guard results[example.label] != nil else { return }
        let valid = results.compactMap(\.self)
        let top = valid.map(\.score).max() ?? 0
        let normaliser = valid.reduce(0) { $0 + exp($1.score - top) }
        // d(loss)/d(adapted emission) = Σ_c (p_c − [c = label]) / divisor_c · d(ctc_c)/d(emission).
        var outputGradient = [Float](repeating: 0, count: steps * Self.size)
        for (candidate, result) in results.enumerated() {
            guard let result else { continue }
            let probability = exp(result.score - top) / normaliser
            let coefficient = Float((probability - (candidate == example.label ? 1 : 0))
                / example.candidates[candidate].divisor)
            guard coefficient != 0 else { continue }
            for index in outputGradient.indices {
                outputGradient[index] += coefficient * result.gradient[index]
            }
        }
        backpropagate(outputGradient, inputs: inputs, outputs: outputs, into: &gradient)
    }

    /// Back through log_softmax and the linear map, into d(loss)/d(W, b).
    private func backpropagate(
        _ outputGradient: [Float], inputs: [[Float]], outputs: [[Float]], into gradient: inout [Float]
    ) {
        for step in inputs.indices {
            let output = outputs[step]
            let upstream = outputGradient[(step * Self.size) ..< ((step + 1) * Self.size)]
            let upstreamSum = upstream.reduce(0, +)
            for row in 0 ..< Self.size {
                let logitGradient = upstream[step * Self.size + row] - exp(output[row]) * upstreamSum
                guard logitGradient != 0 else { continue }
                gradient[Self.size * Self.size + row] += logitGradient
                let base = row * Self.size
                for column in 0 ..< Self.size {
                    gradient[base + column] += logitGradient * inputs[step][column]
                }
            }
        }
    }
}
