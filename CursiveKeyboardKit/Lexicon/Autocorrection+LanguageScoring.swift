import Foundation

/// Language-model scoring and upper-bound neural LM pruning for `Autocorrection` readings
/// (split from `Autocorrection+NoisyChannel.swift`).
extension Autocorrection {
    /// Margin (nats) below the best candidate's exact score at which a candidate's fast upper
    /// bound safely prunes a neural context-model call (`exp(-8) ≈ 0.00033`).
    static let neuralPruneMargin: Float = 8
    static let sentenceEndWeight: Float = 0.7
    static let sentenceEndFloor: Float = -14
    static let maxSentenceEndCandidates = 6

    struct RetroactiveScoring {
        var floor: Float
        var baseline: Float
        var requiredMargin: Float = -.infinity
        var score: ([String]) -> Float?
        var upperBound: (([String]) -> (upper: Float, fallback: Float)?)?
    }

    private struct RankedPairCandidate {
        var index: Int
        var upperTotal: Float
        var bounds: [(upper: Float, fallback: Float)?]
    }

    private struct RankedRetroCandidate {
        var index: Int
        var isTyped: Bool
        var baseLM: Float
        var upperTotal: Float
        var fallback: Float?
    }

    /// O(1) membership check replacing `Set(userWordBoosts(lexicons).keys)`: true when `word`
    /// appears in a user lexicon and is not known in the main or pack reference dictionaries.
    private static func isUserLexiconOnlyWord(_ word: String, lexicons: [Lexicon]) -> Bool {
        let user = userLexicons(in: lexicons)
        guard !user.isEmpty else { return false }
        let inUser = user.contains { lexicon in
            lexicon.lookup(word).contains { $0.spelling == word }
        }
        guard inUser else { return false }
        return !isKnown(word.lowercased(), in: referenceLexicons(in: lexicons))
    }

    static func scoreLanguage( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], typedLength: Int, lexicons: [Lexicon], isUserWord: (String) -> Bool,
        demotionPenalty: (String) -> Float, learnedUses: (String) -> Int,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        retroactive: RetroactiveScoring?, model: ChannelModel
    ) {
        splitHyphenated(&readings)
        let firstWords = readings.map { $0.words[0] }
        let context = contextLogProbabilities?(firstWords).flatMap { $0.count == firstWords.count ? $0 : nil }
        let adjust: (Float, Reading) -> Float = { rawLM, reading in
            var logProbability = rawLM
            let isSplit = reading.words.count >= 2 && !reading.text.contains("-")
            if !isSplit {
                if reading.words.allSatisfy({ isUserWord($0) || isUserLexiconOnlyWord($0, lexicons: lexicons) }) {
                    logProbability = max(logProbability, model.userWord)
                }
                let uses = reading.words.map(learnedUses).min() ?? 0
                if uses > 0 {
                    logProbability += min(model.useWeight * log(1 + Float(uses)), model.maximumUseBonus)
                }
            }
            if !reading.isTyped {
                logProbability -= reading.words.map(demotionPenalty).reduce(0, +)
            }
            return logProbability
        }
        let stepScore = makeStepScore(pair: pairLogProbability, chain: chainLogProbability)
        let stepBound = makeStepBound(pair: pairUpperBound, chain: chainUpperBound)
        if let retroactive, let context {
            scoreRetroactive(
                &readings, typedLength: typedLength, context: context,
                retroactive: retroactive, pairLogProbability: pairLogProbability,
                pairUpperBound: pairUpperBound, adjust: adjust, model: model
            )
            return
        }
        scoreStandard(
            &readings, typedLength: typedLength, context: context,
            hasPairScorer: pairLogProbability != nil || chainLogProbability != nil,
            stepScore: stepScore, stepBound: stepBound,
            endLogProbability: endLogProbability, adjust: adjust, model: model
        )
    }

    private static func makeStepScore(
        pair: ((String, String) -> Float?)?, chain: (([String], String) -> Float?)?
    ) -> ([String], String) -> Float? {
        { prefix, next in prefix.count == 1 ? (pair?(prefix[0], next) ?? chain?(prefix, next)) : chain?(prefix, next) }
    }
    private static func makeStepBound(
        pair: ((String, String) -> (upper: Float, fallback: Float)?)?,
        chain: (([String], String) -> (upper: Float, fallback: Float)?)?
    ) -> (([String], String) -> (upper: Float, fallback: Float)?)? {
        guard pair != nil || chain != nil else { return nil }
        return { prefix, next in
            if prefix.count == 1, let pair { return pair(prefix[0], next) }
            return chain?(prefix, next)
        }
    }

    private static func fromFrequency(_ frequency: Float, model: ChannelModel) -> Float {
        model.topWordLogProbability - (255 - frequency) / model.pointsPerNat
    }

    private static func unknownTypedLM(typedLength: Int, model: ChannelModel) -> Float {
        let extra = Float(max(typedLength - 4, 0)) * model.unknownWordPerLetter
        return typedLength <= 2 ? model.unknownTwoLetterWord : model.unknownWord + extra
    }

    private static func scoreStandard( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], typedLength: Int, context: [Float]?,
        hasPairScorer: Bool,
        stepScore: ([String], String) -> Float?,
        stepBound: (([String], String) -> (upper: Float, fallback: Float)?)?,
        endLogProbability: (([String]) -> Float?)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        var bestLeader: Float = -.infinity
        var deferredMulti: [Int] = []
        for index in readings.indices {
            let reading = readings[index]
            if reading.isTyped, reading.frequencies[0] < 0 {
                readings[index].languageModel = unknownTypedLM(typedLength: typedLength, model: model)
                bestLeader = max(bestLeader, readings[index].score)
                continue
            }
            if reading.words.count >= 2, context != nil, hasPairScorer {
                deferredMulti.append(index)
                continue
            }
            let rawLM = unigramOrFrequencyLM(index: index, reading: reading, context: context, model: model)
            readings[index].languageModel = adjust(rawLM, reading)
            bestLeader = max(bestLeader, readings[index].score)
        }
        if !deferredMulti.isEmpty, let context {
            scoreDeferredMulti(
                &readings, indices: deferredMulti, context: context, bestLeader: &bestLeader,
                stepScore: stepScore, stepBound: stepBound, adjust: adjust, model: model
            )
        }
        if let endLogProbability {
            applySentenceEndScoring(&readings, endLogProbability: endLogProbability)
        }
    }

    private static func unigramOrFrequencyLM(
        index: Int, reading: Reading, context: [Float]?, model: ChannelModel
    ) -> Float {
        var logProbability = context?[index] ?? fromFrequency(reading.frequencies[0], model: model)
        guard reading.words.count >= 2 else { return logProbability }
        guard !reading.text.contains("-") else { return fromFrequency(reading.frequencies[0], model: model) }
        for freq in reading.frequencies.dropFirst() {
            logProbability += fromFrequency(freq, model: model)
        }
        return logProbability
    }

    private static func scoreDeferredMulti( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], indices: [Int], context: [Float], bestLeader: inout Float,
        stepScore: ([String], String) -> Float?,
        stepBound: (([String], String) -> (upper: Float, fallback: Float)?)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        if let stepBound {
            scorePrunedMulti(
                &readings, indices: indices, context: context, bestLeader: &bestLeader,
                stepScore: stepScore, stepBound: stepBound, adjust: adjust, model: model
            )
            return
        }
        for index in indices {
            let reading = readings[index]
            let rawLM = multiWordLM(base: context[index], reading: reading, stepScore: stepScore, model: model)
            readings[index].languageModel = adjust(rawLM, reading)
        }
    }

    private static func applySentenceEndScoring(
        _ readings: inout [Reading],
        endLogProbability: ([String]) -> Float?
    ) {
        guard let typedIndex = readings.firstIndex(where: \.isTyped),
              let rawTypedEnd = endLogProbability(readings[typedIndex].words)
        else { return }
        let flooredEnd: (Float) -> Float = { sentenceEndWeight * max($0, sentenceEndFloor) }
        let minEndTerm = sentenceEndWeight * sentenceEndFloor
        let typedEndTerm = flooredEnd(rawTypedEnd)
        readings[typedIndex].languageModel += typedEndTerm
        var cache: [[String]: Float] = [readings[typedIndex].words: typedEndTerm]
        var neuralCalls = 0
        var bestPostScore = readings[typedIndex].score
        let nonTyped = readings.indices
            .filter { $0 != typedIndex }
            .sorted { readings[$0].score > readings[$1].score }
        for index in nonTyped {
            let words = readings[index].words
            let term: Float
            if let cached = cache[words] {
                term = cached
            } else if neuralCalls < maxSentenceEndCandidates,
                      readings[index].score >= bestPostScore - neuralPruneMargin
            {
                neuralCalls += 1
                let computed = endLogProbability(words).map(flooredEnd) ?? minEndTerm
                cache[words] = computed
                term = computed
            } else {
                term = minEndTerm
            }
            readings[index].languageModel += term
            bestPostScore = max(bestPostScore, readings[index].score)
        }
    }

    private static func scorePrunedMulti( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], indices: [Int], context: [Float], bestLeader: inout Float,
        stepScore: ([String], String) -> Float?,
        stepBound: ([String], String) -> (upper: Float, fallback: Float)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        let ranked: [RankedPairCandidate] = indices.map { index in
            let reading = readings[index]
            var upperTail: Float = 0
            var bounds: [(upper: Float, fallback: Float)?] = []
            bounds.reserveCapacity(max(0, reading.words.count - 1))
            for step in 1 ..< reading.words.count {
                let bound = stepBound(Array(reading.words[..<step]), reading.words[step])
                bounds.append(bound)
                upperTail += bound?.upper ?? 0
            }
            let upperLM = adjust(context[index] + upperTail, reading)
            return RankedPairCandidate(index: index, upperTotal: upperLM + reading.channel, bounds: bounds)
        }.sorted { $0.upperTotal > $1.upperTotal }
        var neuralCalls = 0
        for item in ranked {
            let reading = readings[item.index]
            let allBounded = !item.bounds.isEmpty && item.bounds.allSatisfy { $0 != nil }
            let rawLM: Float
            if allBounded && (item.upperTotal < bestLeader - neuralPruneMargin || neuralCalls >= 10) {
                rawLM = context[item.index] + item.bounds.reduce(Float(0)) { $0 + ($1?.fallback ?? 0) }
            } else {
                neuralCalls += 1
                rawLM = multiWordLM(
                    base: context[item.index], reading: reading, stepScore: stepScore, model: model
                )
            }
            readings[item.index].languageModel = adjust(rawLM, reading)
            bestLeader = max(bestLeader, readings[item.index].score)
        }
    }

    private static func multiWordLM(
        base: Float, reading: Reading, stepScore: ([String], String) -> Float?, model: ChannelModel
    ) -> Float {
        if reading.words.count == 2 && reading.text.contains("-") {
            if let second = stepScore([reading.words[0]], reading.words[1]) {
                return base + second
            }
            return fromFrequency(reading.frequencies[0], model: model)
        }
        var total = base
        for step in 1 ..< reading.words.count {
            if let scored = stepScore(Array(reading.words[..<step]), reading.words[step]) {
                total += scored
            } else if step < reading.frequencies.count {
                total += fromFrequency(reading.frequencies[step], model: model)
            }
        }
        return total
    }

    private static func scoreRetroactive( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], typedLength: Int, context: [Float], retroactive: RetroactiveScoring,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        var typedScore: Float = -.infinity
        var candidates = buildRetroCandidates(
            &readings, typedLength: typedLength, context: context, retroactive: retroactive,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            adjust: adjust, model: model, typedScore: &typedScore
        )
        if retroactive.upperBound != nil {
            candidates.sort { $0.isTyped != $1.isTyped ? $0.isTyped : $0.upperTotal > $1.upperTotal }
        }
        evaluateRetroCandidates(
            &readings, candidates: candidates, retroactive: retroactive,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            adjust: adjust, model: model, typedScore: &typedScore
        )
    }
    private static func buildRetroCandidates( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], typedLength: Int, context: [Float], retroactive: RetroactiveScoring,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel, typedScore: inout Float
    ) -> [RankedRetroCandidate] {
        var candidates: [RankedRetroCandidate] = []
        candidates.reserveCapacity(readings.count)
        for index in readings.indices {
            let reading = readings[index]
            if reading.isTyped, reading.frequencies[0] < 0 {
                let typedLM = unknownTypedLM(typedLength: typedLength, model: model)
                readings[index].languageModel = typedLM
                typedScore = typedLM + reading.channel
                continue
            }
            var baseLM = context[index]
            let pairUpperExtra = retroPairBase(
                reading: reading, baseLM: &baseLM,
                pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound, model: model
            )
            let bound = retroactive.upperBound?(reading.words)
            let upperDelta = bound.map { max($0.upper, retroactive.floor) - retroactive.baseline } ?? 0
            let upperTotal = adjust(baseLM + pairUpperExtra + upperDelta, reading) + reading.channel
            let fallback = bound.map { max($0.fallback, retroactive.floor) - retroactive.baseline }
            candidates.append(RankedRetroCandidate(
                index: index, isTyped: reading.isTyped, baseLM: baseLM,
                upperTotal: upperTotal, fallback: fallback
            ))
        }
        return candidates
    }
    private static func retroPairBase(
        reading: Reading, baseLM: inout Float,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?, model: ChannelModel
    ) -> Float {
        guard reading.words.count == 2 else { return 0 }
        guard !reading.text.contains("-") else {
            baseLM = fromFrequency(reading.frequencies[0], model: model)
            return 0
        }
        if let bound = pairUpperBound?(reading.words[0], reading.words[1]) { return bound.upper }
        baseLM += pairLogProbability?(reading.words[0], reading.words[1])
            ?? fromFrequency(reading.frequencies[1], model: model)
        return 0
    }
    private static func evaluateRetroCandidates( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], candidates: [RankedRetroCandidate], retroactive: RetroactiveScoring,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel, typedScore: inout Float
    ) {
        var bestCandidateScore: Float = -.infinity
        var evaluated: [[String]: Float] = [:]
        var neuralCalls = 0
        for item in candidates {
            let reading = readings[item.index]
            var baseLM = item.baseLM
            let pruneFloor = max(bestCandidateScore - neuralPruneMargin, typedScore + retroactive.requiredMargin - 0.5)
            let canPrune = !item.isTyped && (item.upperTotal < pruneFloor || neuralCalls >= 8)
            if reading.words.count == 2 && !reading.text.contains("-"), let pairUpperBound, let pairLogProbability {
                if canPrune, let fallback = item.fallback {
                    let pairFB = pairUpperBound(reading.words[0], reading.words[1])?.fallback
                        ?? fromFrequency(reading.frequencies[1], model: model)
                    readings[item.index].languageModel = adjust(baseLM + pairFB + fallback, reading)
                    continue
                }
                baseLM += pairLogProbability(reading.words[0], reading.words[1])
                    ?? fromFrequency(reading.frequencies[1], model: model)
            }
            let delta = retroDelta(words: reading.words, item: item, canPrune: canPrune,
                                   retroactive: retroactive, evaluated: &evaluated, neuralCalls: &neuralCalls)
            readings[item.index].languageModel = adjust(baseLM + delta, reading)
            if item.isTyped {
                typedScore = readings[item.index].score
            } else {
                bestCandidateScore = max(bestCandidateScore, readings[item.index].score)
            }
        }
    }
    private static func retroDelta( // swiftlint:disable:this function_parameter_count
        words: [String], item: RankedRetroCandidate, canPrune: Bool,
        retroactive: RetroactiveScoring, evaluated: inout [[String]: Float], neuralCalls: inout Int
    ) -> Float {
        if let cached = evaluated[words] { return cached }
        if canPrune, let fallback = item.fallback { return fallback }
        if !item.isTyped { neuralCalls += 1 }
        let computed = max(retroactive.score(words) ?? retroactive.floor, retroactive.floor) - retroactive.baseline
        evaluated[words] = computed
        return computed
    }
}
