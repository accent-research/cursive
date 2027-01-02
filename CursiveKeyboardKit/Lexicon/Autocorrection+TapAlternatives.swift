import Foundation

/// Outcome and ranked single-word spatial/noisy-channel alternatives extracted when a tapped
/// word commits, powering recallable tapped-turn history (`T1.5`).
public nonisolated extension Autocorrection {
    struct TapTurnEvaluation: Equatable, Sendable {
        public var outcome: CorrectionOutcome?
        public var alternatives: [String]

        public init(outcome: CorrectionOutcome? = nil, alternatives: [String] = []) {
            self.outcome = outcome
            self.alternatives = alternatives
        }
    }

    static func evaluateTapTurn(
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength = .defaultValue,
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int = { _ in 0 },
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)? = nil,
        pairLogProbability: ((String, String) -> Float?)? = nil,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard,
        language: KeyboardLanguage = .enUS,
        maxAlternatives: Int = SuggestionBarView.maxSlots - 1
    ) -> TapTurnEvaluation {
        if language.usesApostropheElisions, let split = language.splitElision(typed),
           !referenceLexicons(in: lexicons).contains(where: {
               LearnedWords.isKnown(typed, in: $0) || LearnedWords.isKnown(typed.lowercased(), in: $0)
           })
        {
            if isUserWord(split.stem) || isUserWord(split.stem.lowercased())
                || referenceLexicons(in: lexicons).contains(where: {
                    LearnedWords.isKnown(split.stem, in: $0)
                        || LearnedWords.isKnown(split.stem.lowercased(), in: $0)
                })
            {
                return TapTurnEvaluation()
            }
            let stemTaps = tapContext.flatMap { ctx -> TapContext? in
                guard ctx.points.count == typed.count else { return nil }
                return TapContext(
                    points: Array(ctx.points.dropFirst(split.prefix.count)),
                    keyCentres: ctx.keyCentres,
                    calibratedCentres: ctx.calibratedCentres
                )
            }
            var evaluation = evaluateTapTurnCore(
                for: split.stem, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
                isDemoted: isDemoted, demotionPenalty: demotionPenalty, learnedUses: learnedUses,
                atSentenceStart: false, contextLogProbabilities: contextLogProbabilities,
                pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
                chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
                endLogProbability: endLogProbability, tapContext: stemTaps, model: model,
                maxAlternatives: maxAlternatives
            )
            if var outcome = evaluation.outcome {
                outcome.replacement = split.prefix + outcome.replacement
                evaluation.outcome = outcome
            }
            evaluation.alternatives = evaluation.alternatives.map { split.prefix + $0 }
            return evaluation
        }
        return evaluateTapTurnCore(
            for: typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
            isDemoted: isDemoted, demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
            endLogProbability: endLogProbability, tapContext: tapContext, model: model,
            maxAlternatives: maxAlternatives
        )
    }

    private static func evaluateTapTurnCore( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        demotionPenalty: (String) -> Float,
        learnedUses: (String) -> Int,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?,
        chainLogProbability: (([String], String) -> Float?)?,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)?,
        endLogProbability: (([String]) -> Float?)?,
        tapContext: TapContext?,
        model: ChannelModel,
        maxAlternatives: Int
    ) -> TapTurnEvaluation {
        let effective = strength == .eager && isAcronymOnly(typed.lowercased(), in: lexicons) ? .balanced : strength
        let evaluated = noisyChannelEvaluated(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses, atSentenceStart: atSentenceStart,
            contextLogProbabilities: contextLogProbabilities, pairLogProbability: pairLogProbability,
            pairUpperBound: pairUpperBound, chainLogProbability: chainLogProbability,
            chainUpperBound: chainUpperBound, endLogProbability: endLogProbability,
            tapContext: tapContext, model: model
        )
        let outcome = acceptedOutcome(
            from: evaluated.decision, typed: typed, lexicons: lexicons, strength: effective, model: model
        )
        let committed = outcome?.replacement ?? typed
        let alternatives = rankedTapAlternatives(
            typed: typed, committed: committed, readings: evaluated.readings,
            isDemoted: isDemoted, limit: maxAlternatives
        )
        return TapTurnEvaluation(outcome: outcome, alternatives: alternatives)
    }

    private static func acceptedOutcome(
        from decision: Decision?,
        typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        model: ChannelModel
    ) -> CorrectionOutcome? {
        if strength == .cautious, isKnown(typed.lowercased().replacingOccurrences(of: "’", with: "'"), in: lexicons) {
            return nil
        }
        guard let decision,
              decision.logOdds >= model.threshold(
                  strength, typedIsWord: decision.typedIsWord,
                  isContraction: decision.isContraction, commonRealOverride: decision.commonRealOverride
              ),
              decision.lead >= model.lead(strength),
              !decision.isUnweighedSplit || decision.logOdds >= 0
        else { return nil }
        return CorrectionOutcome(
            replacement: decision.text, logOdds: decision.logOdds, channelPenalty: decision.channelPenalty
        )
    }

    private static func rankedTapAlternatives(
        typed: String,
        committed: String,
        readings: [Reading],
        isDemoted: (String) -> Bool,
        limit: Int
    ) -> [String] {
        guard limit > 0 else { return [] }
        var result: [String] = []
        var seen: Set<String> = [committed]
        if committed != typed {
            result.append(typed)
            seen.insert(typed)
        }
        let sorted = readings
            .filter { !$0.isTyped && ($0.words.count <= 1 || $0.text.contains("-")) }
            .sorted { $0.score > $1.score }
        for reading in sorted where result.count < limit {
            let candidate = casedLike(typed, reading.text)
            guard !candidate.contains(" "),
                  !isDemoted(candidate),
                  !isDemoted(candidate.lowercased()),
                  seen.insert(candidate).inserted
            else { continue }
            result.append(candidate)
        }
        return result
    }
}
