import Foundation

/// Multi-word (2–4 word) intra-token split discovery (`T1.3`): unambiguous apostrophe
/// contractions inside splits, exact 3–4-word DP (joined and space-bar-neighbour slips),
/// and discrete joined + 1-slip 2-word splits. Spatial span-lattice splits live in
/// `Autocorrection+SpatialSplits.swift`.
extension Autocorrection {
    static let joinedSlipSplitCost: Float = -5.4
    static let contractionSplitMinimumFrequency: Float = 185
    static let multiWordThreeCharMinFreq: Float = 175
    static let multiWordLongWordMinFreq: Float = 155
    static let multiWordTwoCharMinFreq: Float = 210
    static let spatialSplitMaxWordCost: Float = 3.4
    static let spatialSplitMinFrequency: Float = 175
    static let spatialSplitMaxTwoWord = 8
    static let spatialSplitMaxThreeWord = 6

    struct SplitTokenInfo {
        var text: String
        var frequency: Float
        var isContraction: Bool
    }

    static func splitTokenLookup(
        _ word: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        allowContractions: Bool = true
    ) -> SplitTokenInfo? {
        if word.count == 1 {
            return (word == "a" || word == "i")
                ? SplitTokenInfo(text: word, frequency: 255, isContraction: false) : nil
        }
        guard !isDemoted(word) else { return nil }
        if isUserWord(word) {
            return SplitTokenInfo(text: word, frequency: 255, isContraction: false)
        }
        return lookupSplitLexicon(word, lexicons: lexicons, allowContractions: allowContractions)
    }

    private static func lookupSplitLexicon(
        _ word: String, lexicons: [Lexicon], allowContractions: Bool
    ) -> SplitTokenInfo? {
        var bestPlain: Float?
        var bestContraction: (text: String, freq: Float)?
        for lexicon in lexicons {
            for entry in lexicon.lookup(word) {
                if entry.spelling.lowercased() == word, !isAcronym(entry.spelling, typed: word) {
                    bestPlain = max(bestPlain ?? 0, Float(entry.frequency))
                } else if allowContractions, bestPlain == nil,
                          let contr = contractionCandidate(entry, typed: word),
                          bestContraction.map({ contr.freq > $0.freq }) ?? true
                {
                    bestContraction = contr
                }
            }
        }
        if let bestPlain {
            return (word.count == 2 && bestPlain < shortMinimumScore)
                ? nil : SplitTokenInfo(text: word, frequency: bestPlain, isContraction: false)
        }
        if let contr = bestContraction, !isKnown(word, in: lexicons) {
            return SplitTokenInfo(text: contr.text, frequency: contr.freq, isContraction: true)
        }
        return nil
    }

    private static func contractionCandidate(
        _ entry: Lexicon.Entry, typed: String
    ) -> (text: String, freq: Float)? {
        guard entry.spelling.contains(where: { $0 == "'" || $0 == "’" }),
              !isPossessiveOfPlural(entry.spelling, typed: typed),
              Float(entry.frequency) >= contractionSplitMinimumFrequency
        else { return nil }
        return (entry.spelling.replacingOccurrences(of: "’", with: "'"), Float(entry.frequency))
    }

    /// Formats split words for display, capitalizing standalone pronoun "i" and its contractions.
    static func formatSplitWord(_ word: String) -> String {
        capitalizedPronoun(word.lowercased()) ?? word
    }

    static func multiWordTokenMinFrequency(length: Int) -> Float {
        if length >= 5 { return multiWordLongWordMinFreq }
        if length == 2 { return multiWordTwoCharMinFreq }
        return multiWordThreeCharMinFreq
    }

    private struct MultiDPState {
        var words: [String]
        var freqs: [Float]
        var channel: Float
        var lastLength: Int
    }

    /// Fast forward DP for exact 3–4-word splits (joined or space-bar-neighbour slips).
    static func exactMultiWordSplits(
        _ chars: [Character],
        tokenInfo: (String) -> SplitTokenInfo?,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> [Reading] {
        guard chars.count >= 6, chars.count <= maxSplitTokenLength else { return [] }
        let count = chars.count
        var bestAt: [[Int: MultiDPState]] = Array(repeating: [:], count: count + 1)
        bestAt[0][0] = MultiDPState(words: [], freqs: [], channel: 0, lastLength: 99)
        for start in 0 ..< count where !bestAt[start].isEmpty {
            let skips = start == 0 ? [0] : (
                spaceBarNeighbours.contains(chars[start]) && start + 1 < count ? [0, 1] : [0]
            )
            for wordCount in 0 ... 3 {
                guard let state = bestAt[start][wordCount] else { continue }
                for skip in skips {
                    let boundaryCost: Float = start == 0 ? 0 : (
                        skip == 1 ? seamLift(at: start, chars: chars, tapContext: tapContext, model: model)
                            : model.joinCost
                    )
                    expandMultiDP(
                        state: state, wordCount: wordCount, wordStart: start + skip,
                        boundaryCost: boundaryCost, chars: chars, tokenInfo: tokenInfo,
                        model: model, bestAt: &bestAt
                    )
                }
            }
        }
        return [3, 4].compactMap { wordCount in
            bestAt[count][wordCount].map {
                Reading(
                    text: $0.words.joined(separator: " "), words: $0.words,
                    channel: $0.channel, frequencies: $0.freqs
                )
            }
        }
    }

    private static func expandMultiDP( // swiftlint:disable:this function_parameter_count
        state: MultiDPState,
        wordCount: Int,
        wordStart: Int,
        boundaryCost: Float,
        chars: [Character],
        tokenInfo: (String) -> SplitTokenInfo?,
        model: ChannelModel,
        bestAt: inout [[Int: MultiDPState]]
    ) {
        let maxEnd = min(chars.count, wordStart + 12)
        guard wordStart < maxEnd else { return }
        for end in (wordStart + 1) ... maxEnd {
            let length = end - wordStart
            if length == 1 && wordCount > 0 && state.lastLength < 2 { continue }
            guard let info = tokenInfo(String(chars[wordStart ..< end])) else { continue }
            let minFreq = length == 1 ? 255 : multiWordTokenMinFrequency(length: length)
            guard info.frequency >= minFreq else { continue }
            let nextChannel = state.channel + boundaryCost + (info.isContraction ? model.apostropheCost : 0)
            let nextCount = wordCount + 1
            if let existing = bestAt[end][nextCount], existing.channel >= nextChannel { continue }
            bestAt[end][nextCount] = MultiDPState(
                words: state.words + [info.text], freqs: state.freqs + [info.frequency],
                channel: nextChannel, lastLength: length
            )
        }
    }

    static func seamLift(
        at idx: Int, chars: [Character], tapContext: TapContext?, model: ChannelModel
    ) -> Float {
        guard let tapContext,
              let geom = spaceSeamGeometry(for: tapContext, tapCount: chars.count),
              let ascii = chars[idx].asciiValue, ascii >= 97, ascii <= 122
        else { return model.spaceSlipCost }
        let point = tapContext.points[idx]
        guard point.y > geom.bottomY + spaceSeamActivationY else { return model.spaceSlipCost }
        let inv2SX2 = 0.5 / (model.motorSigmaX * model.motorSigmaX)
        let inv2SY2 = 0.5 / (model.motorSigmaY * model.motorSigmaY)
        let seamCentre = TapPoint(
            x: min(max(point.x, geom.minX - 0.35), geom.maxX + 0.35),
            y: geom.bottomY + spaceSeamOffsetY
        )
        let seamLL = tapLogLikelihood(
            point, centre: seamCentre, inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        let keyLL = tapLogLikelihood(
            point, centre: tapContext.effectiveCentres[Int(ascii - 97)],
            inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        return max(model.spaceSlipCost, min(model.joinCost, model.joinCost + min(0, seamLL - keyLL + 0.35)))
    }

    /// Discrete joined (no space slip) 2-word splits with 1 QWERTY neighbour slip on either side.
    static func sloppyJoinedSplits(
        _ chars: [Character],
        tokenInfo: (String) -> SplitTokenInfo?,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> [Reading] {
        guard chars.count >= 5, chars.count <= 16 else { return [] }
        let neighbours = TypingLayout.neighbours
        var bestByText: [String: Reading] = [:]
        for index in 2 ... (chars.count - 2) {
            let leftChars = Array(chars[..<index]), rightChars = Array(chars[index...])
            if let leftInfo = highSplitInfo(String(leftChars), tokenInfo: tokenInfo, minNormal: 190, minTwo: 215) {
                for cand in splitSlipVariants(of: rightChars, neighbours: neighbours, tokenInfo: tokenInfo) {
                    recordJoinedSlip(left: leftInfo, right: cand, index: index, chars: chars,
                                     tapContext: tapContext, model: model, into: &bestByText)
                }
            }
            if let rightInfo = highSplitInfo(String(rightChars), tokenInfo: tokenInfo, minNormal: 190, minTwo: 215) {
                for cand in splitSlipVariants(of: leftChars, neighbours: neighbours, tokenInfo: tokenInfo) {
                    recordJoinedSlip(left: cand, right: rightInfo, index: index, chars: chars,
                                     tapContext: tapContext, model: model, into: &bestByText)
                }
            }
        }
        return Array(bestByText.values)
    }

    private static func highSplitInfo(
        _ word: String, tokenInfo: (String) -> SplitTokenInfo?, minNormal: Float, minTwo: Float
    ) -> SplitTokenInfo? {
        guard word.count >= 2, let info = tokenInfo(word) else { return nil }
        return info.frequency >= (word.count == 2 ? minTwo : minNormal) ? info : nil
    }

    private static func splitSlipVariants(
        of slice: [Character], neighbours: [[UInt8]], tokenInfo: (String) -> SplitTokenInfo?
    ) -> [SplitTokenInfo] {
        guard slice.count >= 2 else { return [] }
        var out: [SplitTokenInfo] = []
        for pos in slice.indices {
            guard let ascii = slice[pos].asciiValue, ascii >= 97, ascii <= 122 else { continue }
            for near in neighbours[Int(ascii - 97)] {
                var copy = slice
                copy[pos] = Character(UnicodeScalar(near + 97))
                if let info = highSplitInfo(String(copy), tokenInfo: tokenInfo, minNormal: 195, minTwo: 220) {
                    out.append(info)
                }
            }
        }
        return out
    }

    private static func recordJoinedSlip( // swiftlint:disable:this function_parameter_count
        left: SplitTokenInfo, right: SplitTokenInfo, index: Int, chars: [Character],
        tapContext: TapContext?, model: ChannelModel, into map: inout [String: Reading]
    ) {
        let text = left.text + " " + right.text
        let contrCost: Float = (left.isContraction ? model.apostropheCost : 0)
            + (right.isContraction ? model.apostropheCost : 0)
        var channel = joinedSlipSplitCost + contrCost
        if let tapContext, tapContext.points.count == chars.count {
            let centres = tapContext.effectiveCentres
            let leftDelta = sliceMotorDelta(
                candidate: left.text, typedSlice: Array(chars[..<index]),
                points: Array(tapContext.points[..<index]), centres: centres, model: model
            )
            let rightDelta = sliceMotorDelta(
                candidate: right.text, typedSlice: Array(chars[index...]),
                points: Array(tapContext.points[index...]), centres: centres, model: model
            )
            let spatial = min(model.joinCost - 0.6, model.joinCost + leftDelta + rightDelta) + contrCost
            channel = max(channel, spatial)
        }
        if let old = map[text], old.channel >= channel { return }
        map[text] = Reading(
            text: text, words: [left.text, right.text],
            channel: channel, frequencies: [left.frequency, right.frequency]
        )
    }
}
