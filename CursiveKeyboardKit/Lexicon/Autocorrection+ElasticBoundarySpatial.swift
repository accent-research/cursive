import Foundation

/// Spatial-edit and multi-character elastic word-boundary discovery (`T1.3`), invoked only when
/// at least one of the originally typed sides is unknown (or a non-word single letter) and
/// `strength != .cautious`, preserving clean-pair invariance.
extension Autocorrection {
    static let elasticSloppyMergeMinFreq: Float = 145
    static let elasticSpatialMergeMinFreq: Float = 155
    static let elasticSpaceSlipMergeMinFreq: Float = 160
    static let elasticMultiShiftMinFreq: Float = 165
    static let elasticSloppyShiftMinFreq: Float = 180
    static let elasticShiftOneLetterExtraMargin: Float = 1.8

    struct SpatialBoundaryCandidate {
        var replacement: String
        var kind: ElasticBoundaryKind
        var channel: Float
        var firstWord: String
        var secondWord: String?
    }

    private struct SpatialMergeQuery {
        var rawLeft: String
        var rawRight: String
        var committedLeft: String
        var committedRight: String
        var rawConcat: String
        var concatKey: [UInt8]
        var concatTaps: TapContext?
        var lexicons: [Lexicon]
        var channel: ChannelModel
    }

    static func discoverSpatialBoundaryCandidates( // swiftlint:disable:this function_parameter_count
        rawLeft: String,
        rawRight: String,
        boundary: ElasticBoundaryContext,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        channel: ChannelModel
    ) -> [SpatialBoundaryCandidate] {
        let rawConcat = rawLeft + rawRight
        guard rawConcat.count >= 4, rawConcat.count <= maxSplitTokenLength,
              rawLeft.allSatisfy(\.isLetter), rawRight.allSatisfy(\.isLetter),
              let concatKey = LexiconFormat.key(for: rawConcat)
        else { return [] }
        var byText: [String: SpatialBoundaryCandidate] = [:]
        let offer: (SpatialBoundaryCandidate) -> Void = { cand in
            if let old = byText[cand.replacement], old.channel >= cand.channel { return }
            byText[cand.replacement] = cand
        }
        let concatTaps = concatenatedTapContext(
            left: boundary.leftTapContext, right: boundary.rightTapContext,
            leftCount: rawLeft.count, rightCount: rawRight.count
        )
        let centres = boundary.keyCentres ?? boundary.leftTapContext?.keyCentres ?? boundary.rightTapContext?.keyCentres
        if rawConcat.count >= 5, concatKey.count <= TypingSuggestions.maxCorrectedLength {
            let query = SpatialMergeQuery(
                rawLeft: rawLeft, rawRight: rawRight,
                committedLeft: boundary.leftWord.lowercased(), committedRight: boundary.rightWord.lowercased(),
                rawConcat: rawConcat, concatKey: concatKey, concatTaps: concatTaps,
                lexicons: lexicons, channel: channel
            )
            collectSpuriousMergeCandidates(query, isDemoted: isDemoted, offer: offer)
        }
        collectSpaceForLetterSpatialCandidates(
            rawLeft: rawLeft, rawRight: rawRight, boundary: boundary, centres: centres,
            lexicons: lexicons, isDemoted: isDemoted, channel: channel, offer: offer
        )
        if rawConcat.count >= 5 {
            collectMultiAndSloppyShiftCandidates(
                rawLeft: rawLeft, rawRight: rawRight, rawConcat: rawConcat,
                boundary: boundary, lexicons: lexicons, isDemoted: isDemoted,
                channel: channel, offer: offer
            )
        }
        return Array(byText.values)
    }

    private static func concatenatedTapContext(
        left: TapContext?, right: TapContext?, leftCount: Int, rightCount: Int
    ) -> TapContext? {
        guard let left, let right,
              left.points.count == leftCount, right.points.count == rightCount,
              !left.keyCentres.isEmpty
        else { return nil }
        return TapContext(
            points: left.points + right.points,
            keyCentres: left.keyCentres,
            calibratedCentres: left.calibratedCentres ?? right.calibratedCentres
        )
    }

    private static func collectSpuriousMergeCandidates(
        _ query: SpatialMergeQuery,
        isDemoted: (String) -> Bool,
        offer: (SpatialBoundaryCandidate) -> Void
    ) {
        let baseCost: Float = (query.rawLeft.count == 1 || query.rawRight.count == 1) ? -3.0 : -3.5
        var found = TypingSuggestions.correctionCandidates(
            for: query.concatKey, lexicons: query.lexicons, slipsOnly: true
        )
        if let concatTaps = query.concatTaps {
            for (spelling, item) in spatialPlausibleCandidates(
                for: query.concatKey, tapContext: concatTaps, lexicons: query.lexicons, model: query.channel
            ) where item.frequency >= Int(elasticSpatialMergeMinFreq) {
                let old = found[spelling]
                found[spelling] = (max(old?.frequency ?? 0, item.frequency), min(old?.penalty ?? .max, item.penalty))
            }
        }
        for (spelling, item) in found where spelling == spelling.lowercased() && !isDemoted(spelling) {
            guard isValidSpuriousMerge(spelling: spelling, item: item, query: query),
                  let candKey = LexiconFormat.key(for: spelling)
            else { continue }
            let orthDelta = -Float(item.penalty) * query.channel.natsPerPenaltyPoint
            let motorDelta: Float = query.concatTaps.map {
                motorChannelScore(
                    candidateKey: candKey, typedKey: query.concatKey, tapContext: $0, model: query.channel
                ).channel - query.channel.motorPrior
            } ?? -.infinity
            let penalty = max(orthDelta, motorDelta)
            guard penalty >= -4.8 else { continue }
            offer(SpatialBoundaryCandidate(
                replacement: spelling, kind: .spuriousSpaceMerge,
                channel: baseCost + penalty, firstWord: spelling, secondWord: nil
            ))
        }
    }

    private static func isValidSpuriousMerge(
        spelling: String, item: (frequency: Int, penalty: Int), query: SpatialMergeQuery
    ) -> Bool {
        guard spelling != query.rawConcat, abs(spelling.count - query.rawConcat.count) <= 1,
              spelling.count >= query.rawConcat.count || (query.rawLeft.count >= 2 && query.rawRight.count >= 2),
              item.frequency >= Int(elasticSloppyMergeMinFreq)
        else { return false }
        // Never swallow a stray 1-letter word ("o want" -> "want", "j have" -> "have", "z hour" -> "hour").
        if (query.rawLeft.count == 1 && (spelling == query.rawRight || spelling == query.committedRight))
            || (query.rawRight.count == 1 && (spelling == query.rawLeft || spelling == query.committedLeft))
        {
            return false
        }
        return true
    }

    private static func collectSpaceForLetterSpatialCandidates( // swiftlint:disable:this function_parameter_count
        rawLeft: String,
        rawRight: String,
        boundary: ElasticBoundaryContext,
        centres: [TapPoint]?,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        channel: ChannelModel,
        offer: (SpatialBoundaryCandidate) -> Void
    ) {
        let combinedLen = rawLeft.count + 1 + rawRight.count
        guard combinedLen >= 4, combinedLen <= TypingSuggestions.maxCorrectedLength else { return }
        let ordered = Array(rankedSpaceLetters(spaceTap: boundary.spaceTapPoint, centres: centres).prefix(
            boundary.spaceTapPoint != nil ? 3 : 6
        ))
        let mergedTaps = mergedSpaceTapContext(
            rawLeft: rawLeft, rawRight: rawRight, boundary: boundary, centres: centres
        )
        for letter in ordered {
            let word = rawLeft + String(letter) + rawRight
            guard let wordKey = LexiconFormat.key(for: word) else { continue }
            let proxAdj = elasticSpaceProximity(
                for: letter, spaceTap: boundary.spaceTapPoint, centres: centres, model: channel
            )
            if !isDemoted(word), let freq = elasticLowerFreq(word, in: lexicons),
               freq >= elasticSpaceSlipMergeMinFreq
            {
                offer(SpatialBoundaryCandidate(
                    replacement: word, kind: .spaceForLetter,
                    channel: -4.8 + proxAdj, firstWord: word, secondWord: nil
                ))
            }
            let useSpatial = mergedTaps != nil && (letter == ordered.first || proxAdj > -0.4)
            collectSpaceLetterSlips(
                word: word, wordKey: wordKey, mergedTaps: useSpatial ? mergedTaps : nil,
                proxAdj: proxAdj, lexicons: lexicons, isDemoted: isDemoted, channel: channel, offer: offer
            )
        }
    }

    private static func mergedSpaceTapContext(
        rawLeft: String, rawRight: String, boundary: ElasticBoundaryContext, centres: [TapPoint]?
    ) -> TapContext? {
        guard let left = boundary.leftTapContext, let right = boundary.rightTapContext,
              let spaceTap = boundary.spaceTapPoint, let centres,
              left.points.count == rawLeft.count, right.points.count == rawRight.count
        else { return nil }
        return TapContext(
            points: left.points + [spaceTap] + right.points,
            keyCentres: centres,
            calibratedCentres: left.calibratedCentres ?? right.calibratedCentres
        )
    }

    private static func collectSpaceLetterSlips( // swiftlint:disable:this function_parameter_count
        word: String,
        wordKey: [UInt8],
        mergedTaps: TapContext?,
        proxAdj: Float,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        channel: ChannelModel,
        offer: (SpatialBoundaryCandidate) -> Void
    ) {
        var found = TypingSuggestions.correctionCandidates(for: wordKey, lexicons: lexicons, slipsOnly: true)
        if let mergedTaps {
            for (spelling, item) in spatialPlausibleCandidates(
                for: wordKey, tapContext: mergedTaps, lexicons: lexicons, model: channel
            ) where item.frequency >= Int(elasticSpaceSlipMergeMinFreq) {
                let old = found[spelling]
                found[spelling] = (max(old?.frequency ?? 0, item.frequency), min(old?.penalty ?? .max, item.penalty))
            }
        }
        for (spelling, item) in found where spelling == spelling.lowercased() && !isDemoted(spelling) {
            guard spelling != word, spelling.count == word.count,
                  item.frequency >= Int(elasticSpaceSlipMergeMinFreq),
                  let candKey = LexiconFormat.key(for: spelling)
            else { continue }
            let orthDelta = -Float(item.penalty) * channel.natsPerPenaltyPoint
            let motorDelta: Float = mergedTaps.map {
                motorChannelScore(candidateKey: candKey, typedKey: wordKey, tapContext: $0, model: channel).channel
                    - channel.motorPrior
            } ?? -.infinity
            let delta = max(orthDelta, motorDelta)
            guard delta >= -4.2 else { continue }
            offer(SpatialBoundaryCandidate(
                replacement: spelling, kind: .spaceForLetter,
                channel: -4.8 + proxAdj + delta, firstWord: spelling, secondWord: nil
            ))
        }
    }

    private static func rankedSpaceLetters(spaceTap: TapPoint?, centres: [TapPoint]?) -> [Character] {
        let base = Array(spaceBarNeighbours)
        guard let spaceTap, let centres, !centres.isEmpty else { return base.sorted() }
        return base.sorted { lhs, rhs in
            let dist: (Character) -> Float = { letter in
                guard let ascii = letter.asciiValue, ascii >= 97, ascii <= 122,
                      Int(ascii - 97) < centres.count
                else { return .infinity }
                let centre = centres[Int(ascii - 97)]
                let deltaX = spaceTap.x - centre.x, deltaY = spaceTap.y - centre.y
                return deltaX * deltaX + deltaY * deltaY
            }
            return dist(lhs) < dist(rhs)
        }
    }

    private static func collectMultiAndSloppyShiftCandidates( // swiftlint:disable:this function_parameter_count
        rawLeft: String,
        rawRight: String,
        rawConcat: String,
        boundary: ElasticBoundaryContext,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        channel: ChannelModel,
        offer: (SpatialBoundaryCandidate) -> Void
    ) {
        let chars = Array(rawConcat)
        let concatTaps = concatenatedTapContext(
            left: boundary.leftTapContext, right: boundary.rightTapContext,
            leftCount: rawLeft.count, rightCount: rawRight.count
        )
        for split in 1 ..< chars.count where split != rawLeft.count {
            let left = String(chars[..<split]), right = String(chars[split...])
            let isOneCharShift = abs(split - rawLeft.count) == 1
            let minFreq: Float = isOneCharShift ? splitMinimumFrequency : elasticMultiShiftMinFreq
            let leftFreq = elasticLowerFreq(left, in: lexicons)
            let rightFreq = elasticLowerFreq(right, in: lexicons)
            if let lFreq = leftFreq, let rFreq = rightFreq, lFreq >= minFreq, rFreq >= minFreq,
               !isDemoted(left), !isDemoted(right)
            {
                offer(SpatialBoundaryCandidate(
                    replacement: left + " " + right, kind: .boundaryShift,
                    channel: isOneCharShift ? -3.2 : -3.8, firstWord: left, secondWord: right
                ))
            }
            guard isOneCharShift,
                  (leftFreq ?? 0) < minFreq || (rightFreq ?? 0) < minFreq
            else { continue }
            offerSloppyShiftSide(
                anchor: left, anchorFreq: leftFreq, noisy: right, slice: concatTaps.map {
                    Array($0.points[min(split, $0.points.count)...])
                }, centres: concatTaps?.effectiveCentres, isRight: true,
                lexicons: lexicons, isDemoted: isDemoted, channel: channel, offer: offer
            )
            offerSloppyShiftSide(
                anchor: right, anchorFreq: rightFreq, noisy: left, slice: concatTaps.map {
                    Array($0.points[..<min(split, $0.points.count)])
                }, centres: concatTaps?.effectiveCentres, isRight: false,
                lexicons: lexicons, isDemoted: isDemoted, channel: channel, offer: offer
            )
        }
    }

    private static func offerSloppyShiftSide( // swiftlint:disable:this function_parameter_count
        anchor: String, anchorFreq: Float?, noisy: String, slice: [TapPoint]?, centres: [TapPoint]?,
        isRight: Bool, lexicons: [Lexicon], isDemoted: (String) -> Bool,
        channel: ChannelModel, offer: (SpatialBoundaryCandidate) -> Void
    ) {
        guard let anchorFreq, anchorFreq >= elasticSloppyShiftMinFreq, !isDemoted(anchor),
              noisy.count >= 2, noisy.count <= 10, let noisyKey = LexiconFormat.key(for: noisy)
        else { return }
        for (cand, info) in TypingSuggestions.correctionCandidates(for: noisyKey, lexicons: lexicons, slipsOnly: true)
            where cand == cand.lowercased() && cand != noisy && !isDemoted(cand)
            && info.frequency >= Int(elasticSloppyShiftMinFreq)
        {
            let orthDelta = -Float(info.penalty) * channel.natsPerPenaltyPoint
            let motorDelta: Float
            if let points = slice, let keyCentres = centres,
               points.count == noisyKey.count, let cKey = LexiconFormat.key(for: cand)
            {
                let tapSlice = TapContext(points: points, keyCentres: keyCentres)
                motorDelta = motorChannelScore(
                    candidateKey: cKey, typedKey: noisyKey, tapContext: tapSlice, model: channel
                ).channel - channel.motorPrior
            } else {
                motorDelta = -.infinity
            }
            let delta = max(orthDelta, motorDelta)
            guard delta >= -3.0 else { continue }
            let first = isRight ? anchor : cand, second = isRight ? cand : anchor
            offer(SpatialBoundaryCandidate(
                replacement: first + " " + second, kind: .boundaryShift,
                channel: -3.2 + delta, firstWord: first, secondWord: second
            ))
        }
    }

    static func elasticLowerFreq(_ word: String, in lexicons: [Lexicon]) -> Float? {
        if word.count == 1, word != "a", word != "i" {
            return nil
        }
        var best: Float?
        for lexicon in lexicons {
            for entry in lexicon.lookup(word) where entry.spelling == word && !isAcronym(entry.spelling, typed: word) {
                best = max(best ?? 0, Float(entry.frequency))
            }
        }
        return best
    }

    static func elasticSpaceProximity(
        for letter: Character,
        spaceTap: TapPoint?,
        centres: [TapPoint]?,
        model: ChannelModel
    ) -> Float {
        guard let spaceTap, let centres, !centres.isEmpty,
              let ascii = letter.asciiValue, ascii >= 97, ascii <= 122,
              Int(ascii - 97) < centres.count
        else { return 0 }
        let letterCentre = centres[Int(ascii - 97)]
        guard !letterCentre.x.isNaN, !letterCentre.y.isNaN else { return 0 }
        let seamCentre = TapPoint(x: spaceTap.x, y: letterCentre.y + spaceSeamOffsetY)
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let keyLL = tapLogLikelihood(
            spaceTap, centre: letterCentre,
            inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: model.motorMuY, tailDF: model.motorTailDF
        )
        let seamLL = tapLogLikelihood(
            spaceTap, centre: seamCentre,
            inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2, muY: model.motorMuY, tailDF: model.motorTailDF
        )
        return min(max(keyLL - seamLL + 0.65, -1.5), 1.2)
    }
}
