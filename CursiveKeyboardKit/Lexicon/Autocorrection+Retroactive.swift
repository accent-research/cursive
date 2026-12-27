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
    static let retroactiveSplitExtraMargin: Float = 1.0
    static let retroactiveOneLetterExtraMargin: Float = 2.0
    static let retroactiveCommittedMargin: Float = 2.2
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
        if typed.count == 1 {
            return retroactiveOneLetterCorrection(
                for: typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
                atSentenceStart: atSentenceStart, before: context, next: next,
                nextAtSentenceStart: nextAtSentenceStart, nextTapContext: nextTapContext,
                model: model, tapContext: tapContext, channel: channel
            )
        }
        let lower = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        let typedKnown = isKnown(lower, in: lexicons)
        if typedKnown, strength == .cautious || tapContext == nil { return nil }
        let extraMargin = retroactiveMargin + (typedKnown ? retroactiveKnownExtraMargin : 0)
        let reqThreshold = channel.threshold(strength, typedIsWord: typedKnown) + extraMargin
        let retroactive = makeRetroactiveScoring(
            lower: lower, next: next, nextAtSentenceStart: nextAtSentenceStart,
            nextTapContext: nextTapContext, context: context, requiredMargin: reqThreshold,
            lexicons: lexicons, model: model, channel: channel
        )
        guard let decision = noisyChannelDecision(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses, atSentenceStart: atSentenceStart,
            contextLogProbabilities: { model.contextualLogProbabilities(of: $0, after: context) },
            pairLogProbability: { model.contextualLogProbabilities(of: [$1], after: context + [$0])?.first },
            pairUpperBound: { model.fastUpperBoundLogProbability(of: $1, after: context + [$0]) },
            retroactive: retroactive, tapContext: tapContext, model: channel
        ), decision.words.count <= 2 else { return nil }
        let isSplit = decision.words.count == 2 && !decision.text.contains("-")
        if isSplit && typedKnown { return nil }
        let needed = channel.threshold(
            strength, typedIsWord: decision.typedIsWord,
            isContraction: decision.isContraction, commonRealOverride: decision.commonRealOverride
        ) + extraMargin + (isSplit ? retroactiveSplitExtraMargin : 0)
        guard decision.logOdds >= needed, decision.lead >= channel.lead(strength) else { return nil }
        return decision.text
    }

    private static func makeRetroactiveScoring( // swiftlint:disable:this function_parameter_count
        lower: String,
        next: String,
        nextAtSentenceStart: Bool,
        nextTapContext: TapContext?,
        context: [String],
        requiredMargin: Float,
        lexicons: [Lexicon],
        model: any ContextModel,
        channel: ChannelModel
    ) -> RetroactiveScoring {
        let floor: Float = -14
        let nextOptions = nextWordOptions(
            for: next, lexicons: lexicons, atSentenceStart: nextAtSentenceStart,
            before: context + [lower], model: model, tapContext: nextTapContext,
            channel: channel, limit: retroactiveMaxNextCandidates
        )
        let baseScores = nextOptions.map {
            max(model.contextualLogProbabilities(of: [$0.word], after: context)?.first ?? floor, floor) + $0.channel
        }
        return RetroactiveScoring(
            floor: floor,
            baseline: logSumExp(baseScores),
            requiredMargin: requiredMargin,
            score: { words in
                retroactiveNextScore(words: words, nextOptions: nextOptions, after: context, floor: floor, model: model)
            },
            upperBound: { words in
                retroactiveNextUpperBound(
                    words: words, nextOptions: nextOptions, after: context, floor: floor, model: model
                )
            }
        )
    }

    /// Re-evaluates a close-call first-pass correction once the next word is known.
    static func retroactiveCommittedRevision( // swiftlint:disable:this function_parameter_count
        typed: String,
        committed: String,
        firstPassLogOdds: Float,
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
        guard strength != .cautious, !committed.contains(" "), firstPassLogOdds < 3.5 else { return nil }
        let lower = typed.lowercased().replacingOccurrences(of: "’", with: "'")
        let committedLower = committed.lowercased().replacingOccurrences(of: "’", with: "'")
        guard lower != committedLower else { return nil }
        let floor: Float = -14
        let nextOptions = nextWordOptions(
            for: next, lexicons: lexicons, atSentenceStart: nextAtSentenceStart,
            before: context + [committedLower], model: model, tapContext: nextTapContext,
            channel: channel, limit: retroactiveMaxNextCandidates
        )
        let baseScores = nextOptions.map {
            max(model.contextualLogProbabilities(of: [$0.word], after: context)?.first ?? floor, floor) + $0.channel
        }
        let baseline = logSumExp(baseScores)
        let margin = retroactiveCommittedMargin + (strength == .eager ? -0.4 : 0)
        guard let candidate = retroactiveCorrection(
            for: typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
            isDemoted: isDemoted, demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, before: context, next: next,
            nextAtSentenceStart: nextAtSentenceStart, nextTapContext: nextTapContext,
            model: model, tapContext: tapContext, channel: channel
        ) else { return nil }
        let candLower = candidate.lowercased().replacingOccurrences(of: "’", with: "'")
        guard candLower != committedLower else { return nil }
        let committedWords = committedLower.split(separator: " ").map(String.init)
        let candWords = candLower.split(separator: " ").map(String.init)
        let commNext = retroactiveNextScore(
            words: committedWords, nextOptions: nextOptions, after: context, floor: floor, model: model
        ) ?? floor
        let candNext = retroactiveNextScore(
            words: candWords, nextOptions: nextOptions, after: context, floor: floor, model: model
        ) ?? floor
        let commLM = max(model.contextualLogProbabilities(of: [committedLower], after: context)?.first ?? floor, floor)
            + commNext - baseline
        let candLM = max(model.contextualLogProbabilities(of: [candWords[0]], after: context)?.first ?? floor, floor)
            + candNext - baseline
        guard candLM - commLM >= margin else { return nil }
        return candidate
    }

    private static let oneLetterTwoCharTargets: [String] = [
        "on", "in", "to", "of", "is", "it", "as", "at", "an", "me",
    ]

    /// Retroactive rescue for a single lowercase non-word letter (e.g. "o have" -> "I have"),
    /// strictly skipping uppercase initials ("J", "S") and first-pass typing.
    private static func retroactiveOneLetterCorrection( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        atSentenceStart: Bool,
        before context: [String],
        next: String,
        nextAtSentenceStart: Bool,
        nextTapContext: TapContext?,
        model: any ContextModel,
        tapContext: TapContext?,
        channel: ChannelModel
    ) -> String? {
        guard strength != .cautious, typed == typed.lowercased(),
              typed != "a", typed != "i", !isUserWord(typed),
              let typedChar = typed.first, let typedAscii = typedChar.asciiValue,
              typedAscii >= 97, typedAscii <= 122
        else { return nil }
        let candidates = oneLetterCandidates(
            typedChar: typedChar, typedIdx: typedAscii - 97,
            lexicons: lexicons, tapContext: tapContext, channel: channel
        )
        guard !candidates.isEmpty else { return nil }
        let floor: Float = -14
        let nextLower = next.lowercased().replacingOccurrences(of: "’", with: "'")
        let nextOptions = nextWordOptions(
            for: next, lexicons: lexicons, atSentenceStart: nextAtSentenceStart,
            before: context + [nextLower], model: model, tapContext: nextTapContext,
            channel: channel, limit: 2
        )
        let baseLM = model.contextualLogProbabilities(of: candidates.map(\.word), after: context) ?? []
        let baseNext = max(
            model.contextualLogProbabilities(of: [nextOptions[0].word], after: context)?.first ?? floor, floor
        )
        let scored = candidates.enumerated().map { idx, item -> (word: String, total: Float) in
            let here = idx < baseLM.count ? max(baseLM[idx], floor) : floor
            let nextS = retroactiveNextScore(
                words: [item.word], nextOptions: nextOptions, after: context, floor: floor, model: model
            ) ?? floor
            return (item.word, here + (nextS - baseNext) + item.channel)
        }.sorted { $0.total > $1.total }
        guard let best = scored.first else { return nil }
        let req = channel.threshold(strength, typedIsWord: false) + retroactiveMargin + retroactiveOneLetterExtraMargin
        let logOdds = best.total - logSumExp([-16.0] + scored.dropFirst().map(\.total))
        let lead = scored.count >= 2 ? best.total - scored[1].total : .infinity
        guard logOdds >= req, lead >= channel.lead(strength) else { return nil }
        let output = best.word == "i" ? "I" : best.word
        return atSentenceStart ? output.prefix(1).uppercased() + output.dropFirst() : output
    }

    private static func oneLetterCandidates(
        typedChar: Character,
        typedIdx: UInt8,
        lexicons: [Lexicon],
        tapContext: TapContext?,
        channel: ChannelModel
    ) -> [(word: String, channel: Float)] {
        guard Int(typedIdx) < TypingLayout.neighbours.count else { return [] }
        let neighbours = TypingLayout.neighbours[Int(typedIdx)]
        var candidates: [(word: String, channel: Float)] = []
        if neighbours.contains(8) { candidates.append(("i", channel.typoPrior - 1.5)) }
        if neighbours.contains(0) { candidates.append(("a", channel.typoPrior - 1.5)) }
        for target in oneLetterTwoCharTargets where target.first == typedChar || target.last == typedChar {
            if isKnown(target, in: lexicons) {
                candidates.append((target, channel.typoPrior - 3.0))
            }
        }
        guard let taps = tapContext, taps.points.count == 1, Int(typedIdx) < taps.effectiveCentres.count else {
            return candidates
        }
        let centres = taps.effectiveCentres
        let inv2SX2 = 0.5 / (channel.motorSigmaX * channel.motorSigmaX)
        let inv2SY2 = 0.5 / (channel.motorSigmaY * channel.motorSigmaY)
        let typedLL = tapLogLikelihood(
            taps.points[0], centre: centres[Int(typedIdx)],
            inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: channel.motorMuY, tailDF: channel.motorTailDF
        )
        return candidates.map { item in
            guard item.word.count == 1, let asc = item.word.first?.asciiValue,
                  Int(asc - 97) < centres.count
            else { return item }
            let candLL = tapLogLikelihood(
                taps.points[0], centre: centres[Int(asc - 97)],
                inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: channel.motorMuY, tailDF: channel.motorTailDF
            )
            return (item.word, max(item.channel, channel.motorPrior + (candLL - typedLL) - channel.motorDiffCost))
        }
    }

    private static func retroactiveNextScore(
        words: [String],
        nextOptions: [(word: String, channel: Float)],
        after context: [String],
        floor: Float,
        model: any ContextModel
    ) -> Float? {
        if nextOptions.count == 1 {
            return model.contextualLogProbabilities(of: [nextOptions[0].word], after: context + words)?.first
        }
        let nextWords = nextOptions.map(\.word)
        let ctxProbs = model.contextualLogProbabilities(of: nextWords, after: context + words)
        let combined = nextOptions.indices.map { idx in
            max(ctxProbs?[idx] ?? floor, floor) + nextOptions[idx].channel
        }
        return logSumExp(combined)
    }

    private static func retroactiveNextUpperBound(
        words: [String],
        nextOptions: [(word: String, channel: Float)],
        after context: [String],
        floor: Float,
        model: any ContextModel
    ) -> (upper: Float, fallback: Float)? {
        if nextOptions.count == 1 {
            return model.fastUpperBoundLogProbability(of: nextOptions[0].word, after: context + words)
        }
        let nextCtx = context + words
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

    static func nextWordOptions( // swiftlint:disable:this function_parameter_count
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
