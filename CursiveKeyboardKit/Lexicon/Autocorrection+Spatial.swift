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

    static func motorChannelScore(
        candidateKey: [UInt8],
        typedKey: [UInt8],
        tapContext: TapContext,
        model: ChannelModel
    ) -> SpatialScore {
        let points = tapContext.points
        let centres = tapContext.keyCentres
        guard points.count == typedKey.count, centres.count == 26, !typedKey.isEmpty else {
            return SpatialScore(channel: -.infinity, rawDeltaPerDiff: -99)
        }
        let inv2SigmaX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SigmaY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
        let typedLogLikes = typedKey.indices.map { idx in
            tapLogLikelihood(
                points[idx], centre: centres[Int(typedKey[idx])],
                inv2SigmaX2: inv2SigmaX2, inv2SigmaY2: inv2SigmaY2, muY: muY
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
        muY: Float
    ) -> Float {
        let dx = point.x - centre.x
        let dy = point.y - centre.y - muY
        let value = -(dx * dx * inv2SigmaX2 + dy * dy * inv2SigmaY2)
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
        let centres = tapContext.keyCentres
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
        let negInf: Float = -1e9
        var bestTotal = [Float](repeating: negInf, count: count + 1)
        var bestRaw = [Float](repeating: negInf, count: count + 1)
        var bestDiffs = [Int](repeating: 0, count: count + 1)
        bestTotal[0] = 0
        bestRaw[0] = 0
        for idx in 0 ..< count where bestTotal[idx] > negInf * 0.5 {
            let directLL = tapLogLikelihood(
                points[idx], centre: centres[Int(candidateKey[idx])],
                inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY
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
                    inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY
                ) + tapLogLikelihood(
                    points[idx + 1], centre: centres[Int(candidateKey[idx])],
                    inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY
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
        let centres = tapContext.keyCentres
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let muY = model.motorMuY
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
                        inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: muY
                    )
                    let diffCost = candidateKey[j] == typedKey[i] ? 0 : model.motorDiffCost
                    table[i + 1][j + 1] = max(table[i + 1][j + 1], current + subLL - diffCost)
                }
                if i < tapCount {
                    let isBrush = typedLogLikes[i] < offCentreThreshold && isAdjacentBrush(
                        tapIndex: i, candIndex: j, candidateKey: candidateKey, typedKey: typedKey,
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
        tapIndex: Int,
        candIndex: Int,
        candidateKey: [UInt8],
        typedKey: [UInt8],
        tapContext: TapContext,
        model: ChannelModel
    ) -> Bool {
        let point = tapContext.points[tapIndex]
        let centres = tapContext.keyCentres
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        if candIndex > 0, typedKey[tapIndex] != candidateKey[candIndex - 1],
           tapLogLikelihood(
               point, centre: centres[Int(candidateKey[candIndex - 1])],
               inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: model.motorMuY
           ) > -2.2
        {
            return true
        }
        if candIndex < candidateKey.count, typedKey[tapIndex] != candidateKey[candIndex],
           tapLogLikelihood(
               point, centre: centres[Int(candidateKey[candIndex])],
               inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: model.motorMuY
           ) > -2.2
        {
            return true
        }
        return false
    }
}
