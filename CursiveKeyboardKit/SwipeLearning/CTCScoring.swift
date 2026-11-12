import Foundation

/// Forced CTC scoring of one word against a swipe's emissions, for checking touch
/// calibration ("Adapt to my swiping" step 2; `docs/swipe-adaptation-findings.md`).
///
/// Emissions are `steps` × 27 log probabilities: a–z, then blank (`SwipeSample.emissions`).
/// Like `CTCBeamSearch`, a double letter ("ll") may also be read from a single emission at
/// `doubleLetterPenalty`; the score sums over those readings. Unlike the beam search there's
/// no pruning, so the numbers differ slightly from `SwipeSample.Candidate.ctcLogProb`: compare
/// scores from this type only with each other.
public nonisolated enum CTCScoring {
    static let classes = 27
    static let blank = 26
    /// Floor for log probabilities (keeps −∞ out of the arithmetic).
    static let floor: Float = -30
    /// The beam search's cost of reading a double letter from one emission.
    public static let doubleLetterPenalty: Float = CTCBeamSearch.Parameters.encoderOnly.doubleLetterPenalty ?? -1.5

    /// log P(word | emissions), or nil if the word has no letter key.
    public static func logProbability(
        of spelling: String, emissions: [Float], steps: Int,
        doubleLetterPenalty: Float = CTCScoring.doubleLetterPenalty
    ) -> Float? {
        guard let key = LexiconFormat.key(for: spelling) else { return nil }
        var total: Float = -.infinity
        for variant in variants(of: key) {
            let score = forward(variant.labels, emissions, steps: steps)
                + Float(variant.merges) * doubleLetterPenalty
            total = logAdd(total, score)
        }
        return total
    }

    /// The word's letters, plus readings with double letters merged (each merge costs the
    /// penalty). All subsets for up to two doubles; otherwise none or all merged.
    static func variants(of key: [UInt8]) -> [(labels: [UInt8], merges: Int)] {
        let doubles = key.indices.dropFirst().filter { key[$0] == key[$0 - 1] }
        let subsets: [[Int]] = switch doubles.count {
        case 0: [[]]
        case 1, 2: (0 ..< (1 << doubles.count)).map { mask in
                doubles.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            }
        default: [[], Array(doubles)]
        }
        return subsets.map { merged in
            let drop = Set(merged)
            return (key.indices.filter { !drop.contains($0) }.map { key[$0] }, merged.count)
        }
    }

    /// Standard CTC over the extended sequence blank, l1, blank, l2, …, blank.
    static func forward(_ labels: [UInt8], _ emissions: [Float], steps: Int) -> Float {
        alphas(labels, emissions, steps: steps).logProb
    }

    private static func symbol(_ state: Int, _ labels: [UInt8]) -> Int {
        state.isMultiple(of: 2) ? blank : Int(labels[state / 2])
    }

    private static func emission(_ emissions: [Float], _ step: Int, _ cls: Int) -> Float {
        max(emissions[step * classes + cls], floor)
    }

    /// Whether state `state` may be entered from `state - 2` (skipping a blank).
    private static func canSkip(_ state: Int, _ labels: [UInt8]) -> Bool {
        state >= 2 && !state.isMultiple(of: 2) && labels[state / 2] != labels[state / 2 - 1]
    }

    private static func alphas(_ labels: [UInt8], _ emissions: [Float], steps: Int)
        -> (alpha: [Float], logProb: Float)
    {
        let states = 2 * labels.count + 1
        guard steps > 0, !labels.isEmpty, emissions.count >= steps * classes else {
            return ([], -.infinity)
        }
        var alpha = [Float](repeating: -.infinity, count: steps * states)
        alpha[0] = emission(emissions, 0, blank)
        alpha[1] = emission(emissions, 0, symbol(1, labels))
        for step in 1 ..< steps {
            let row = step * states
            let previous = row - states
            for state in 0 ..< states {
                var value = alpha[previous + state]
                if state >= 1 {
                    value = logAdd(value, alpha[previous + state - 1])
                }
                if canSkip(state, labels) {
                    value = logAdd(value, alpha[previous + state - 2])
                }
                alpha[row + state] = value + emission(emissions, step, symbol(state, labels))
            }
        }
        let last = (steps - 1) * states
        return (alpha, logAdd(alpha[last + states - 1], alpha[last + states - 2]))
    }
}
