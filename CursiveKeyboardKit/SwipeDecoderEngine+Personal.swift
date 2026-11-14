import Foundation

/// Learned-word boosts and demotions in swipe ranking, and the encoder call, split from
/// `SwipeDecoderEngine.swift`.
extension SwipeDecoderEngine {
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
    }

    struct EncoderOutput {
        var logProbs: [Float]
        var steps: Int
        var classes: Int
    }

    /// The model itself. Call with `encoderLock` held.
    func runEncoder(_ features: [Float], _ inputs: KeyInputs) -> EncoderOutput? {
        encoder.run(features: features, centres: inputs.centres, used: inputs.mask)
            .map { EncoderOutput(logProbs: $0.logProbs, steps: $0.steps, classes: $0.classes) }
    }
}
