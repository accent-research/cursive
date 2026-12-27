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
        var score: (String) -> Float?
        var upperBound: ((String) -> (upper: Float, fallback: Float)?)?
    }

    private struct RankedPairCandidate {
        var index: Int
        var upperTotal: Float
        var bound: (upper: Float, fallback: Float)?
    }

    private struct RankedRetroCandidate {
        var index: Int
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
        endLogProbability: (([String]) -> Float?)? = nil,
        retroactive: RetroactiveScoring?, model: ChannelModel
    ) {
        splitHyphenated(&readings)
        let firstWords = readings.map { $0.words[0] }
        let context = contextLogProbabilities?(firstWords).flatMap { $0.count == firstWords.count ? $0 : nil }
        let adjust: (Float, Reading) -> Float = { rawLM, reading in
            var logProbability = rawLM
            let isSplit = reading.words.count == 2 && !reading.text.contains("-")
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
        if let retroactive, let context {
            scoreRetroactive(
                &readings, typedLength: typedLength, context: context,
                retroactive: retroactive, adjust: adjust, model: model
            )
            return
        }
        scoreStandard(
            &readings, typedLength: typedLength, context: context,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            endLogProbability: endLogProbability, adjust: adjust, model: model
        )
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
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)?,
        endLogProbability: (([String]) -> Float?)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        var bestLeader: Float = -.infinity
        var deferredPairs: [Int] = []
        for index in readings.indices {
            let reading = readings[index]
            if reading.isTyped, reading.frequencies[0] < 0 {
                readings[index].languageModel = unknownTypedLM(typedLength: typedLength, model: model)
                bestLeader = max(bestLeader, readings[index].score)
                continue
            }
            if reading.words.count == 2, context != nil, pairLogProbability != nil {
                deferredPairs.append(index)
                continue
            }
            var logProbability = context?[index] ?? fromFrequency(reading.frequencies[0], model: model)
            if reading.words.count == 2 {
                if !reading.text.contains("-") {
                    logProbability += fromFrequency(reading.frequencies[1], model: model)
                } else {
                    logProbability = fromFrequency(reading.frequencies[0], model: model)
                }
            }
            readings[index].languageModel = adjust(logProbability, reading)
            bestLeader = max(bestLeader, readings[index].score)
        }
        guard !deferredPairs.isEmpty, let context, let pairLogProbability else {
            if let endLogProbability {
                applySentenceEndScoring(&readings, endLogProbability: endLogProbability)
            }
            return
        }
        if let pairUpperBound {
            scorePrunedPairs(
                &readings, indices: deferredPairs, context: context, bestLeader: &bestLeader,
                pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
                adjust: adjust, model: model
            )
        } else {
            for index in deferredPairs {
                let reading = readings[index]
                let second = pairLogProbability(reading.words[0], reading.words[1])
                let rawLM = pairLM(base: context[index], second: second, reading: reading, model: model)
                readings[index].languageModel = adjust(rawLM, reading)
            }
        }
        if let endLogProbability {
            applySentenceEndScoring(&readings, endLogProbability: endLogProbability)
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

    private static func scorePrunedPairs( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], indices: [Int], context: [Float], bestLeader: inout Float,
        pairLogProbability: (String, String) -> Float?,
        pairUpperBound: (String, String) -> (upper: Float, fallback: Float)?,
        adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        let ranked: [RankedPairCandidate] = indices.map { index in
            let reading = readings[index]
            let bound = pairUpperBound(reading.words[0], reading.words[1])
            let upperSecond = bound?.upper ?? 0
            let upperLM = adjust(context[index] + upperSecond, reading)
            return RankedPairCandidate(index: index, upperTotal: upperLM + reading.channel, bound: bound)
        }.sorted { $0.upperTotal > $1.upperTotal }
        for item in ranked {
            let reading = readings[item.index]
            let second: Float? = if let bound = item.bound, item.upperTotal < bestLeader - neuralPruneMargin {
                bound.fallback
            } else {
                pairLogProbability(reading.words[0], reading.words[1])
            }
            let rawLM = pairLM(base: context[item.index], second: second, reading: reading, model: model)
            readings[item.index].languageModel = adjust(rawLM, reading)
            bestLeader = max(bestLeader, readings[item.index].score)
        }
    }

    private static func pairLM(base: Float, second: Float?, reading: Reading, model: ChannelModel) -> Float {
        if let second {
            return base + second
        }
        return reading.text.contains("-")
            ? fromFrequency(reading.frequencies[0], model: model)
            : base + fromFrequency(reading.frequencies[1], model: model)
    }

    private static func scoreRetroactive( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], typedLength: Int, context: [Float],
        retroactive: RetroactiveScoring, adjust: (Float, Reading) -> Float, model: ChannelModel
    ) {
        var candidates: [RankedRetroCandidate] = []
        candidates.reserveCapacity(readings.count)
        for index in readings.indices {
            let reading = readings[index]
            if reading.isTyped, reading.frequencies[0] < 0 {
                readings[index].languageModel = unknownTypedLM(typedLength: typedLength, model: model)
                continue
            }
            var baseLM = context[index]
            if reading.words.count == 2 {
                if !reading.text.contains("-") {
                    baseLM += fromFrequency(reading.frequencies[1], model: model)
                } else {
                    baseLM = fromFrequency(reading.frequencies[0], model: model)
                }
            }
            let bound = retroactive.upperBound?(reading.words[0])
            let upperDelta = bound.map { max($0.upper, retroactive.floor) - retroactive.baseline } ?? 0
            let upperTotal = adjust(baseLM + upperDelta, reading) + reading.channel
            let fallback = bound.map { max($0.fallback, retroactive.floor) - retroactive.baseline }
            candidates.append(
                RankedRetroCandidate(index: index, baseLM: baseLM, upperTotal: upperTotal, fallback: fallback)
            )
        }
        if retroactive.upperBound != nil {
            candidates.sort { $0.upperTotal > $1.upperTotal }
        }
        var bestCandidateScore: Float = -.infinity
        var evaluated: [String: Float] = [:]
        for item in candidates {
            let reading = readings[item.index]
            let word = reading.words[0]
            let delta: Float
            if let cached = evaluated[word] {
                delta = cached
            } else if let fallback = item.fallback, item.upperTotal < bestCandidateScore - neuralPruneMargin {
                delta = fallback
            } else {
                let raw = retroactive.score(word) ?? retroactive.floor
                let computed = max(raw, retroactive.floor) - retroactive.baseline
                evaluated[word] = computed
                delta = computed
            }
            readings[item.index].languageModel = adjust(item.baseLM + delta, reading)
            if !reading.isTyped {
                bestCandidateScore = max(bestCandidateScore, readings[item.index].score)
            }
        }
    }
}
