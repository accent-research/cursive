import Foundation

/// A typed word autocorrect left alone, looked at again once the next word is finished
/// (user, 2026-11-25: "retroactively autocorrect"): the word after it is evidence too. Scored
/// like a correction as it's typed (`noisyChannelDecision`), with log P(next | before, reading)
/// added to each reading. Conservative: only a word no dictionary knows, only into one word
/// (no splits), and only when it wins by `margin` nats more than a correction as it's typed.
/// Runs off the main thread (one context-model call per reading).
public extension Autocorrection {
    static let retroactiveMargin: Float = 1

    static func retroactiveCorrection( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        demotionPenalty: (String) -> Float,
        learnedUses: (String) -> Int,
        atSentenceStart: Bool,
        before context: [String],
        next: String,
        model: any ContextModel,
        tapContext: TapContext? = nil,
        channel: ChannelModel = .standard
    ) -> String? {
        let lower = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        guard !isKnown(lower, in: lexicons) else { return nil }
        let floor: Float = -14
        // How much better each reading predicts the next word than the sentence without it does:
        // the word as typed (unknown to the models) is scored without context, so the gain is
        // what's added, not the raw log-probability.
        let baseline = max(model.contextualLogProbabilities(of: [next], after: context)?.first ?? floor, floor)
        let hereScores: ([String]) -> [Float]? = { words in
            model.contextualLogProbabilities(of: words, after: context)
        }
        let retroactive = RetroactiveScoring(
            floor: floor,
            baseline: baseline,
            score: { word in
                model.contextualLogProbabilities(of: [next], after: context + [word])?.first
            },
            upperBound: { word in
                model.fastUpperBoundLogProbability(of: next, after: context + [word])
            }
        )
        guard let decision = noisyChannelDecision(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses, atSentenceStart: atSentenceStart,
            contextLogProbabilities: hereScores, pairLogProbability: nil,
            retroactive: retroactive, tapContext: tapContext, model: channel
        ), !decision.text.contains(" "),
        decision.logOdds >= channel.threshold(
            strength, typedIsWord: decision.typedIsWord, isContraction: decision.isContraction
        ) + retroactiveMargin,
        decision.lead >= channel.lead(strength)
        else { return nil }
        return decision.text
    }
}
