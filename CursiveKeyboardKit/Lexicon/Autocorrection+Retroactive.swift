import Foundation

/// A typed word autocorrect left alone, looked at again once the next word is finished
/// (user, 2026-11-25: "retroactively autocorrect"): the word after it is evidence too. Scored
/// like a correction as it's typed (`noisyChannelDecision`), with marginalized 2-turn context
/// log P(next | before, reading) added to each reading. Rescores unknown words as well as
/// known words with spatial tap evidence (outside Cautious strength), and only when winning
/// by `retroactiveMargin` (+ `retroactiveKnownExtraMargin` when typed was known) nats.
/// Runs off the main thread.
public extension Autocorrection {
    static let retroactiveMargin: Float = 1
    static let retroactiveKnownExtraMargin: Float = 2
    static let retroactiveMaxNextCandidates = 4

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
        nextAtSentenceStart: Bool = false,
        nextTapContext: TapContext? = nil,
        model: any ContextModel,
        tapContext: TapContext? = nil,
        channel: ChannelModel = .standard
    ) -> String? {
        let lower = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        let typedKnown = isKnown(lower, in: lexicons)
        if typedKnown, strength == .cautious || tapContext == nil {
            return nil
        }
        let floor: Float = -14
        let nextOptions = nextWordOptions(
            for: next, lexicons: lexicons, atSentenceStart: nextAtSentenceStart,
            before: context + [lower], model: model, tapContext: nextTapContext,
            channel: channel, limit: retroactiveMaxNextCandidates
        )
        let baseScores = nextOptions.map {
            max(model.contextualLogProbabilities(of: [$0.word], after: context)?.first ?? floor, floor) + $0.channel
        }
        let baseline = logSumExp(baseScores)
        let hereScores: ([String]) -> [Float]? = { words in
            model.contextualLogProbabilities(of: words, after: context)
        }
        let retroactive = RetroactiveScoring(
            floor: floor,
            baseline: baseline,
            score: { word in
                retroactiveNextScore(word: word, nextOptions: nextOptions, after: context, floor: floor, model: model)
            },
            upperBound: { word in
                retroactiveNextUpperBound(
                    word: word, nextOptions: nextOptions, after: context, floor: floor, model: model
                )
            }
        )
        guard let decision = noisyChannelDecision(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses, atSentenceStart: atSentenceStart,
            contextLogProbabilities: hereScores, pairLogProbability: nil,
            retroactive: retroactive, tapContext: tapContext, model: channel
        ), !decision.text.contains(" ") else { return nil }
        let extraMargin = retroactiveMargin + (typedKnown ? retroactiveKnownExtraMargin : 0)
        guard decision.logOdds >= channel.threshold(
            strength, typedIsWord: decision.typedIsWord,
            isContraction: decision.isContraction, commonRealOverride: decision.commonRealOverride
        ) + extraMargin,
        decision.lead >= channel.lead(strength)
        else { return nil }
        return decision.text
    }

    private static func retroactiveNextScore(
        word: String,
        nextOptions: [(word: String, channel: Float)],
        after context: [String],
        floor: Float,
        model: any ContextModel
    ) -> Float? {
        if nextOptions.count == 1 {
            return model.contextualLogProbabilities(of: [nextOptions[0].word], after: context + [word])?.first
        }
        let words = nextOptions.map(\.word)
        let ctxProbs = model.contextualLogProbabilities(of: words, after: context + [word])
        let combined = nextOptions.indices.map { idx in
            max(ctxProbs?[idx] ?? floor, floor) + nextOptions[idx].channel
        }
        return logSumExp(combined)
    }

    private static func retroactiveNextUpperBound(
        word: String,
        nextOptions: [(word: String, channel: Float)],
        after context: [String],
        floor: Float,
        model: any ContextModel
    ) -> (upper: Float, fallback: Float)? {
        if nextOptions.count == 1 {
            return model.fastUpperBoundLogProbability(of: nextOptions[0].word, after: context + [word])
        }
        let nextCtx = context + [word]
        var uppers: [Float] = []
        var fallbacks: [Float] = []
        uppers.reserveCapacity(nextOptions.count)
        fallbacks.reserveCapacity(nextOptions.count)
        for option in nextOptions {
            guard let bound = model.fastUpperBoundLogProbability(of: option.word, after: nextCtx) else {
                return nil
            }
            uppers.append(max(bound.upper, floor) + option.channel)
            fallbacks.append(max(bound.fallback, floor) + option.channel)
        }
        return (upper: logSumExp(uppers), fallback: logSumExp(fallbacks))
    }

    private static func nextWordOptions( // swiftlint:disable:this function_parameter_count
        for next: String,
        lexicons: [Lexicon],
        atSentenceStart: Bool,
        before context: [String],
        model: any ContextModel,
        tapContext: TapContext?,
        channel: ChannelModel,
        limit: Int
    ) -> [(word: String, channel: Float)] {
        let nextLower = next.lowercased().replacingOccurrences(of: "’", with: "'")
        if tapContext == nil && isKnown(nextLower, in: lexicons) {
            return [(nextLower, 0)]
        }
        guard limit > 1,
              next.count >= minimumLength,
              next.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }),
              let key = LexiconFormat.key(for: next),
              !lexicons.isEmpty
        else { return [(nextLower, 0)] }
        let typedIsWord = isKnown(nextLower, in: lexicons)
        let rareReal = !typedIsWord || isRareRealWord(nextLower, lexicons: lexicons)
        let properOnly = !isCorrectableCasing(next, atSentenceStart: atSentenceStart) && isCapitalized(next)
        let activeTaps = tapContext.flatMap {
            $0.points.count == key.count && !$0.keyCentres.isEmpty
                && $0.keyCentres.count <= LexiconFormat.maxAlphabetSize ? $0 : nil
        }
        let baseTyped = typedReading(next, normalised: nextLower, isWord: typedIsWord, lexicons: lexicons)
        let edits = editReadings(
            next, key: key, normalised: nextLower, lexicons: lexicons,
            flags: .init(
                properOnly: properOnly, typedIsWord: typedIsWord, rareReal: rareReal,
                hasExactSplits: false, hasContext: true
            ),
            isDemoted: { _ in false }, tapContext: activeTaps, model: channel
        )
        var byWord: [String: Float] = [nextLower: baseTyped.channel]
        for reading in edits.readings where reading.words.count == 1 {
            let word = reading.words[0]
            if let existing = byWord[word] {
                if reading.channel > existing { byWord[word] = reading.channel }
            } else {
                byWord[word] = reading.channel
            }
        }
        let words = Array(byWord.keys)
        let floor: Float = -14
        let lmScores = model.contextualLogProbabilities(of: words, after: context)
        let ranked = words.indices.map { idx -> (word: String, total: Float) in
            let channelScore = byWord[words[idx]] ?? floor
            let contextScore = max(lmScores?[idx] ?? floor, floor)
            return (words[idx], contextScore + channelScore)
        }.sorted { $0.total > $1.total }
        let top = ranked.prefix(limit).map { item in
            (item.word, (byWord[item.word] ?? floor) - baseTyped.channel)
        }
        return top.isEmpty ? [(nextLower, Float(0))] : Array(top)
    }
}
