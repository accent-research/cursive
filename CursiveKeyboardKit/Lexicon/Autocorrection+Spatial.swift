import Foundation

/// Motor + orthographic spatial touch scoring for `Autocorrection` (`docs/decisions.md`, 2026-11-29).
///
/// Combines `ChannelModel`'s discrete orthographic channel with a continuous 2D Gaussian key-pitch
/// motor model (`max(orthographic, motor)`). Exact-centre taps reproduce `ChannelModel.standard`
/// identically (including cognitive misspellings such as "definately" → "definitely"), while
/// boundary and multi-slip thumb taps score by their true touch proximity.
extension Autocorrection {
    struct SpatialScore {
        var channel: Float
        var rawDeltaPerDiff: Float
    }

    static func isTokenCharacter(_ char: Character) -> Bool {
        char.isLetter || char == "'" || char == "’"
            || char.unicodeScalars.allSatisfy { CharacterSet.nonBaseCharacters.contains($0) }
    }

    static func motorChannelScore(
        candidateKey: [UInt8],
        typedKey: [UInt8],
        tapContext: TapContext,
        model: ChannelModel
    ) -> SpatialScore {
        let points = tapContext.points
        let centres = tapContext.effectiveCentres
        guard points.count == typedKey.count, !centres.isEmpty,
              centres.count <= LexiconFormat.maxAlphabetSize, !typedKey.isEmpty,
              typedKey.allSatisfy({ Int($0) < centres.count }),
              candidateKey.allSatisfy({ Int($0) < centres.count })
        else {
            return SpatialScore(channel: -.infinity, rawDeltaPerDiff: -99)
        }
        let inv2SigmaX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SigmaY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
        let tailDF = model.motorTailDF
        let typedLogLikes = typedKey.indices.map { idx in
            let letter = Int(typedKey[idx])
            guard letter < centres.count else { return Float(-7.5) }
            return tapLogLikelihood(
                points[idx], centre: centres[letter],
                inv2SigmaX2: inv2SigmaX2, inv2SigmaY2: inv2SigmaY2, muY: muY, tailDF: tailDF
            )
        }
        let typedTotal = typedLogLikes.reduce(0, +)
        if candidateKey.count == typedKey.count {
            return sameLengthMotorScore(
                candidateKey: candidateKey, typedKey: typedKey, tapContext: tapContext,
                typedTotal: typedTotal, model: model
            )
        }
        return variableLengthMotorScore(
            candidateKey: candidateKey, typedKey: typedKey, tapContext: tapContext,
            typedLogLikes: typedLogLikes, model: model
        )
    }

    @inline(__always)
    static func tapLogLikelihood(
        _ point: TapPoint,
        centre: TapPoint,
        inv2SigmaX2: Float,
        inv2SigmaY2: Float,
        muY: Float,
        tailDF: Float = ChannelModel.standard.motorTailDF
    ) -> Float {
        guard !centre.x.isNaN, !centre.y.isNaN else { return -7.5 }
        let dx = point.x - centre.x
        let dy = point.y - centre.y - muY
        let sqDist = dx * dx * inv2SigmaX2 + dy * dy * inv2SigmaY2
        let value: Float = if tailDF > 0 {
            -0.5 * (tailDF + 2) * log(1 + (2 * sqDist) / tailDF)
        } else {
            -sqDist
        }
        return max(value, -7.5)
    }

    private static func sameLengthMotorScore(
        candidateKey: [UInt8],
        typedKey: [UInt8],
        tapContext: TapContext,
        typedTotal: Float,
        model: ChannelModel
    ) -> SpatialScore {
        let count = typedKey.count
        let points = tapContext.points
        let centres = tapContext.effectiveCentres
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
        let tailDF = model.motorTailDF
        let negInf: Float = -1e9
        var bestTotal = [Float](repeating: negInf, count: count + 1)
        var bestRaw = [Float](repeating: negInf, count: count + 1)
        var bestDiffs = [Int](repeating: 0, count: count + 1)
        bestTotal[0] = 0
        bestRaw[0] = 0
        for idx in 0 ..< count where bestTotal[idx] > negInf * 0.5 {
            let directLL = tapLogLikelihood(
                points[idx], centre: centres[Int(candidateKey[idx])],
                inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY, tailDF: tailDF
            )
            let isDiff = candidateKey[idx] == typedKey[idx] ? 0 : 1
            let directTotal = bestTotal[idx] + directLL - model.motorDiffCost * Float(isDiff)
            if directTotal > bestTotal[idx + 1] {
                bestTotal[idx + 1] = directTotal
                bestRaw[idx + 1] = bestRaw[idx] + directLL
                bestDiffs[idx + 1] = bestDiffs[idx] + isDiff
            }
            if idx + 1 < count, candidateKey[idx] != candidateKey[idx + 1] {
                let swapLL = tapLogLikelihood(
                    points[idx], centre: centres[Int(candidateKey[idx + 1])],
                    inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY, tailDF: tailDF
                ) + tapLogLikelihood(
                    points[idx + 1], centre: centres[Int(candidateKey[idx])],
                    inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY, tailDF: tailDF
                )
                let swapTotal = bestTotal[idx] + swapLL - model.motorSwapPenalty
                if swapTotal > bestTotal[idx + 2] {
                    bestTotal[idx + 2] = swapTotal
                    bestRaw[idx + 2] = bestRaw[idx] + swapLL - model.motorSwapPenalty
                    bestDiffs[idx + 2] = bestDiffs[idx] + 1
                }
            }
        }
        let channel = model.motorPrior + (bestTotal[count] - typedTotal)
        let rawDelta = (bestRaw[count] - typedTotal) / Float(max(bestDiffs[count], 1))
        return SpatialScore(channel: channel, rawDeltaPerDiff: rawDelta)
    }

    private static func variableLengthMotorScore(
        candidateKey: [UInt8],
        typedKey: [UInt8],
        tapContext: TapContext,
        typedLogLikes: [Float],
        model: ChannelModel
    ) -> SpatialScore {
        let tapCount = typedKey.count
        let candCount = candidateKey.count
        let points = tapContext.points
        let centres = tapContext.effectiveCentres
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
        let tailDF = model.motorTailDF
        let offCentreThreshold = -(muY * muY * inv2SY2) - 0.30
        let typedTotal = typedLogLikes.reduce(0, +)
        let negInf: Float = -1e9
        var table = Array(repeating: [Float](repeating: negInf, count: candCount + 1), count: tapCount + 1)
        table[0][0] = 0
        for i in 0 ... tapCount {
            let lowJ = max(0, i - 2), highJ = min(candCount, i + 2)
            guard lowJ <= highJ else { continue }
            for j in lowJ ... highJ where table[i][j] > negInf * 0.5 {
                let current = table[i][j]
                if i < tapCount, j < candCount {
                    let subLL = tapLogLikelihood(
                        points[i], centre: centres[Int(candidateKey[j])],
                        inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY, tailDF: tailDF
                    )
                    let diffCost = candidateKey[j] == typedKey[i] ? 0 : model.motorDiffCost
                    table[i + 1][j + 1] = max(table[i + 1][j + 1], current + subLL - diffCost)
                }
                if i < tapCount {
                    let isBrush = typedLogLikes[i] < offCentreThreshold && isAdjacentBrush(
                        at: (tap: i, cand: j), keys: (candidate: candidateKey, typed: typedKey),
                        tapContext: tapContext, model: model
                    )
                    let penalty = isBrush ? model.motorBrushPenalty : model.motorInsertPenalty
                    table[i + 1][j] = max(table[i + 1][j], current + typedLogLikes[i] - penalty)
                }
                if j < candCount {
                    table[i][j + 1] = max(table[i][j + 1], current - model.motorDeletePenalty)
                }
            }
        }
        return SpatialScore(channel: model.motorPrior + (table[tapCount][candCount] - typedTotal), rawDeltaPerDiff: -3)
    }

    private static func isAdjacentBrush(
        at indices: (tap: Int, cand: Int),
        keys: (candidate: [UInt8], typed: [UInt8]),
        tapContext: TapContext,
        model: ChannelModel
    ) -> Bool {
        let point = tapContext.points[indices.tap]
        let centres = tapContext.effectiveCentres
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let typedLetter = keys.typed[indices.tap]
        if indices.cand > 0, typedLetter != keys.candidate[indices.cand - 1],
           tapLogLikelihood(
               point, centre: centres[Int(keys.candidate[indices.cand - 1])],
               inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: model.motorMuY, tailDF: model.motorTailDF
           ) > -2.2
        {
            return true
        }
        if indices.cand < keys.candidate.count, typedLetter != keys.candidate[indices.cand],
           tapLogLikelihood(
               point, centre: centres[Int(keys.candidate[indices.cand])],
               inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: model.motorMuY, tailDF: model.motorTailDF
           ) > -2.2
        {
            return true
        }
        return false
    }

    static func editReadings( // swiftlint:disable:this function_parameter_count
        _ typed: String,
        key: [UInt8],
        normalised: String,
        lexicons: [Lexicon],
        flags: EditFlags,
        isDemoted: (String) -> Bool,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> (readings: [Reading], hasStrongSingleSlip: Bool) {
        let isShort = typed.count <= shortLength
        var found = TypingSuggestions.correctionCandidates(for: key, lexicons: lexicons, slipsOnly: isShort)
        let hasTier1 = found.contains { $0.value.penalty > 0 && $0.key.lowercased() != normalised }
        if !isShort, !hasTier1 {
            found.merge(
                TypingSuggestions.correctionCandidates(for: key, lexicons: lexicons, addsSlipToEdit: true)
            ) { old, _ in old }
            let isPlainCase = typed == typed.lowercased() || isCapitalized(typed) || typed == typed.uppercased()
            if isPlainCase, !flags.properOnly, !flags.typedIsWord, !flags.hasExactSplits, key.count >= 4 {
                for (spelling, item) in discreteSloppyCandidates(for: key, lexicons: lexicons) {
                    let old = found[spelling]
                    found[spelling] = (
                        max(old?.frequency ?? 0, item.frequency), min(old?.penalty ?? .max, item.penalty)
                    )
                }
            }
        }
        if let tapContext {
            for (spelling, item) in spatialPlausibleCandidates(
                for: key, tapContext: tapContext, lexicons: lexicons, model: model
            ) {
                let old = found[spelling]
                found[spelling] = (max(old?.frequency ?? 0, item.frequency), min(old?.penalty ?? .max, item.penalty))
            }
        }
        let hasStrongSingleSlip = found.contains {
            $0.key.lowercased() != normalised && $0.value.penalty <= TypingSuggestions.neighbourSlipPenalty
                && $0.value.frequency >= 140
        }
        let readings = found.compactMap { spelling, value in
            makeEditReading(
                spelling: spelling, value: value, key: key, normalised: normalised,
                isShort: isShort, lexicons: lexicons, flags: flags, isDemoted: isDemoted,
                tapContext: tapContext, model: model
            )
        }
        return (readings, hasStrongSingleSlip)
    }

    private static func makeEditReading( // swiftlint:disable:this function_parameter_count
        spelling: String,
        value: (frequency: Int, penalty: Int),
        key: [UInt8],
        normalised: String,
        isShort: Bool,
        lexicons: [Lexicon],
        flags: EditFlags,
        isDemoted: (String) -> Bool,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> Reading? {
        let plain = spelling.replacingOccurrences(of: "’", with: "'")
        guard plain != normalised, !isDemoted(spelling), let candKey = LexiconFormat.key(for: spelling) else {
            return nil
        }
        let proper = isProperNoun(spelling, in: lexicons)
        let isSameLetters = candKey == key
        if flags.properOnly ? !proper : !(spelling == spelling.lowercased() || proper || isSameLetters) {
            return nil
        }
        let addsAccent = !flags.typedIsWord && !spelling.allSatisfy(\.isASCII)
        if value.penalty == 0, !addsAccent, !spelling.contains(where: { $0 == "'" || $0 == "’" || $0 == "-" }) {
            return nil
        }
        if isShort, value.frequency < Int(shortMinimumScore) {
            return nil
        }
        if flags.typedIsWord, isSameLetters, isPossessiveOfPlural(spelling, typed: normalised) {
            return nil
        }
        let orthChannel = model.typoPrior - Float(value.penalty) * model.natsPerPenaltyPoint
        let spatial = isSameLetters ? nil : tapContext.map {
            motorChannelScore(candidateKey: candKey, typedKey: key, tapContext: $0, model: model)
        }
        let channel: Float = if isSameLetters {
            spelling.contains("-") ? model.hyphenCost : model.apostropheCost
        } else if let spatial {
            max(orthChannel, spatial.channel)
        } else {
            orthChannel
        }
        guard let override = realWordOverride(
            candKey: candKey, typedKey: key, value: value, channel: channel,
            isSameLetters: isSameLetters, flags: flags, spatial: spatial, tapContext: tapContext, model: model
        ) else { return nil }
        return Reading(
            text: spelling, words: [spelling], channel: channel,
            frequencies: [Float(value.frequency)], commonRealOverride: override
        )
    }

    private static func realWordOverride( // swiftlint:disable:this function_parameter_count
        candKey: [UInt8],
        typedKey: [UInt8],
        value: (frequency: Int, penalty: Int),
        channel: Float,
        isSameLetters: Bool,
        flags: EditFlags,
        spatial: SpatialScore?,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> Bool? {
        guard flags.typedIsWord, !isSameLetters else { return false }
        let singleSlipFloor = model.typoPrior
            - Float(TypingSuggestions.neighbourSlipPenalty) * model.natsPerPenaltyPoint
        if flags.rareReal {
            let validLength = tapContext == nil || candKey.count == typedKey.count
                || value.penalty <= TypingSuggestions.neighbourSlipPenalty
            return (channel >= singleSlipFloor && validLength) ? false : nil
        }
        let diffs = zip(candKey, typedKey).count { $0 != $1 }
        guard let spatial, flags.hasContext, candKey.count == typedKey.count,
              value.frequency >= 155, diffs <= 2, spatial.rawDeltaPerDiff >= model.realWordSpatialGate
        else { return nil }
        return true
    }
}
