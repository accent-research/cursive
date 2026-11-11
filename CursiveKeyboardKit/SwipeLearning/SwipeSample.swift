import Foundation

/// One confirmed swipe for "Adapt to my swiping" (`docs/design-notes.md` → Next steps 11):
/// what the decoder weighed for it and which word the user kept. Never recorded in private
/// mode or sensitive fields; see `docs/privacy.md`.
///
/// The candidates carry the numbers the final ranking is built from, so the ranking can be
/// replayed with other weights (`SwipeTuner`) without the encoder, the search or the text
/// around the swipe. The encoder's input and output are kept compactly for later steps
/// (touch calibration, an output adapter), which need to re-run or correct them.
public nonisolated struct SwipeSample: Codable, Equatable, Sendable {
    /// A word the decoder offered, with the parts of its score.
    public struct Candidate: Codable, Equatable, Sendable {
        public var spelling: String
        /// The lexicon's 0–255 frequency.
        public var frequency: UInt8
        /// Letters the word takes on the keys.
        public var keyLength: Int
        /// log P_ctc(word): how well the swipe matches the word's letters.
        public var ctcLogProb: Double
        /// Everything in the score that tuning doesn't touch (capitalised-spelling penalty,
        /// learned boost, demotion), as it was when the swipe was made.
        public var adjustment: Double
        /// The context model's log probability for the word, if it was used.
        public var contextLogProb: Double?

        public init(
            spelling: String, frequency: UInt8, keyLength: Int, ctcLogProb: Double, adjustment: Double,
            contextLogProb: Double?
        ) {
            self.spelling = spelling
            self.frequency = frequency
            self.keyLength = keyLength
            self.ctcLogProb = ctcLogProb
            self.adjustment = adjustment
            self.contextLogProb = contextLogProb
        }

        /// The final ranking score under `weights` (see `CTCBeamSearch`).
        public func score(with weights: SwipeWeights, usingContext: Bool) -> Double {
            let length = Double(keyLength)
            var score = ctcLogProb / pow(max(length, 1), weights.gamma) + weights.beta * length
                + weights.lambda * Double(frequency) + adjustment
            if usingContext, let contextLogProb {
                score += weights.alpha * contextLogProb
            }
            return score
        }

        // swiftlint:disable:next nesting
        private enum CodingKeys: String, CodingKey {
            case spelling = "w", frequency = "f", keyLength = "n", ctcLogProb = "c", adjustment = "a"
            case contextLogProb = "l"
        }
    }

    public var date: Date
    /// The context model ranked the words (there were words before the cursor).
    public var usedContext: Bool
    /// The decoder's candidates, best first as it ranked them.
    public var candidates: [Candidate]
    /// Index in `candidates` of the word the user kept.
    public var label: Int
    /// The encoder's output, `steps` × 27 (a–z, then blank) log probabilities as Float16
    /// (with any touch calibration then in use, before the output adapter).
    public var emissions: Data
    public var steps: Int
    /// The encoder's input: the path resampled to 64 points in its letter frame (64 x, then
    /// 64 y) as Float16, before touch calibration.
    public var points: Data

    public init(
        date: Date, usedContext: Bool, candidates: [Candidate], label: Int, emissions: Data, steps: Int,
        points: Data
    ) {
        self.date = date
        self.usedContext = usedContext
        self.candidates = candidates
        self.label = label
        self.emissions = emissions
        self.steps = steps
        self.points = points
    }

    /// The kept word's spelling.
    public var labelSpelling: String? {
        candidates.indices.contains(label) ? candidates[label].spelling : nil
    }

    /// Index of the best candidate under `weights` (the first on a tie, as the decoder's
    /// stable order keeps it).
    public func best(with weights: SwipeWeights) -> Int? {
        var best: (index: Int, score: Double)?
        for (index, candidate) in candidates.enumerated() {
            let score = candidate.score(with: weights, usingContext: usedContext)
            if best.map({ score > $0.score }) ?? true {
                best = (index, score)
            }
        }
        return best?.index
    }

    /// Where a swiped word sits: the end of the text before it, spaces dropped, so the
    /// keyboard can tell when the word has been deleted and what replaced it.
    public static func position(before text: String) -> String {
        String(text.replacing(/\s+$/, with: "").suffix(24))
    }

    /// `text` (spaces at the end ignored) ends right where `position` does.
    public static func text(_ text: String, endsAt position: String) -> Bool {
        let trimmed = text.replacing(/\s+$/, with: "")
        guard !position.isEmpty else { return trimmed.isEmpty }
        return trimmed.hasSuffix(position)
    }

    /// Packs floats as little-endian Float16 (half the size; plenty for log probabilities).
    public static func pack(_ values: [Float]) -> Data {
        var data = Data(capacity: values.count * 2)
        for value in values {
            let bits = Float16(value).bitPattern.littleEndian
            withUnsafeBytes(of: bits) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func unpack(_ data: Data) -> [Float] {
        stride(from: 0, to: data.count - 1, by: 2).map { offset in
            let bits = UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
            return Float(Float16(bitPattern: bits))
        }
    }

    private enum CodingKeys: String, CodingKey {
        case date, usedContext = "ctx", candidates = "cand", label, emissions = "em", steps, points = "pts"
    }
}

/// The decoder's ranking weights that "Adapt to my swiping" tunes (the rest of
/// `CTCBeamSearch.Parameters` stays as FUTO tuned it).
public nonisolated struct SwipeWeights: Codable, Equatable, Sendable {
    /// Length normalisation of the CTC log probability.
    public var gamma: Double
    /// Weight of the word's frequency.
    public var lambda: Double
    /// Bonus per letter.
    public var beta: Double
    /// Weight of the context model (unused without context).
    public var alpha: Double

    public init(gamma: Double, lambda: Double, beta: Double, alpha: Double) {
        self.gamma = gamma
        self.lambda = lambda
        self.beta = beta
        self.alpha = alpha
    }

    init(_ parameters: CTCBeamSearch.Parameters) {
        self.init(gamma: parameters.gamma, lambda: parameters.lambda, beta: parameters.beta, alpha: parameters.alpha)
    }

    /// FUTO's weights without and with the context model.
    public static let encoderOnly = SwipeWeights(CTCBeamSearch.Parameters.encoderOnly)
    public static let withContextModel = SwipeWeights(CTCBeamSearch.Parameters.withContextModel)

    func applied(to parameters: CTCBeamSearch.Parameters) -> CTCBeamSearch.Parameters {
        var result = parameters
        result.gamma = gamma
        result.lambda = lambda
        result.beta = beta
        result.alpha = alpha
        return result
    }
}
