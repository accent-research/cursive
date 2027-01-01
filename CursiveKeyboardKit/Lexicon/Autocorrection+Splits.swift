import Foundation

/// Two words typed as one (`Autocorrection+NoisyChannel.swift` scores them): joined up, with a
/// letter by the space bar in place of the space (user, 2026-11-13 and 2026-11-14), or a space-bar
/// slip combined with neighbouring-key slips into very common words (`sloppySpaceSlipCost`),
/// weighted by continuous space-bar top-edge motor density when `TapContext` is present
/// (roadmap §4 Priority 1).
extension Autocorrection {
    /// The letters on the row above the space bar, which a thumb aiming for it hits.
    static var spaceBarNeighbours: Set<Character> {
        TypingLayout.current.spaceBarNeighbours
    }

    static let sloppySplitMinimumFrequency: Float = 195
    static let sloppySplitTwoLetterMinimumFrequency: Float = 215
    static let dualSlipSplitPenalty: Float = 2.2
    static let spaceSeamOffsetY: Float = 0.68
    static let spaceSeamActivationY: Float = 0.22
}

extension Autocorrection {
    /// One way to read a word as two: joined up, or with a letter by the space bar for the
    /// space (`isSlip`); `letterSlipCount` counts additional neighbouring-key slips (`0`, `1`, `2`).
    struct SlipSplit {
        var left: String
        var right: String
        var frequency: Float
        var isSlip: Bool
        var splitIndex: Int = 0
        var letterSlipCount: Int = 0

        var hasLetterSlip: Bool { letterSlipCount > 0 }
    }

    /// Every way to read `letters` as two words: joined up, or with a letter by the space bar
    /// standing for the space. `frequency` is nil for a word that can't be one of the two.
    static func splits(of letters: [Character], frequency: (String) -> Float?) -> [SlipSplit] {
        var splits: [SlipSplit] = []
        for index in 1 ..< letters.count {
            let left = String(letters[..<index])
            if index <= letters.count - 2, let leftCount = frequency(left),
               let rightCount = frequency(String(letters[index...]))
            {
                splits.append(SlipSplit(
                    left: left,
                    right: String(letters[index...]),
                    frequency: min(leftCount, rightCount),
                    isSlip: false,
                    splitIndex: index
                ))
            }
            if index < letters.count - 1, spaceBarNeighbours.contains(letters[index]),
               let leftCount = frequency(left), let rightCount = frequency(String(letters[(index + 1)...]))
            {
                splits.append(SlipSplit(
                    left: left, right: String(letters[(index + 1)...]),
                    frequency: min(leftCount, rightCount), isSlip: true,
                    splitIndex: index
                ))
            }
        }
        return splits
    }

    struct SeamGeometry {
        var bottomY: Float
        var minX: Float
        var maxX: Float
    }

    private static func highFrequencyVariants(
        of chars: [Character],
        neighbours: [[UInt8]],
        highFrequency: (String) -> Float?
    ) -> [(word: String, freq: Float)] {
        guard chars.count >= 2 else { return [] }
        var list: [(word: String, freq: Float)] = []
        for pos in chars.indices {
            guard let ascii = chars[pos].asciiValue, ascii >= 97, ascii <= 122 else { continue }
            for near in neighbours[Int(ascii - 97)] {
                var copy = chars
                copy[pos] = Character(UnicodeScalar(near + 97))
                let word = String(copy)
                if let freq = highFrequency(word) {
                    list.append((word, freq))
                }
            }
        }
        return list
    }

    /// Space-bar slip (`xcvbnm`) plus neighbouring-key slip(s) in the left and/or right word,
    /// restricted to very common words ("withbthr" → "with the", and with downward space-bar
    /// seam touch evidence, dual-side "wuthbthr" → "with the").
    static func sloppySpaceSplits(
        of letters: [Character],
        tapContext: TapContext? = nil,
        frequency: (String) -> Float?
    ) -> [SlipSplit] {
        guard letters.count >= 5 else { return [] }
        let neighbours = TypingLayout.neighbours
        let seamGeom = tapContext.flatMap { spaceSeamGeometry(for: $0, tapCount: letters.count) }
        func highFrequency(_ word: String) -> Float? {
            guard let freq = frequency(word) else { return nil }
            let minimum = word.count == 2 ? sloppySplitTwoLetterMinimumFrequency : sloppySplitMinimumFrequency
            return freq >= minimum ? freq : nil
        }
        var bestByPair: [String: SlipSplit] = [:]
        func offer(_ candidate: SlipSplit) {
            let key = candidate.left + " " + candidate.right
            if let old = bestByPair[key],
               old.letterSlipCount < candidate.letterSlipCount
               || (old.letterSlipCount == candidate.letterSlipCount && old.frequency >= candidate.frequency)
            {
                return
            }
            bestByPair[key] = candidate
        }
        for index in 1 ..< (letters.count - 1) where spaceBarNeighbours.contains(letters[index]) {
            let leftChars = Array(letters[..<index]), rightChars = Array(letters[(index + 1)...])
            let leftExact = String(leftChars), rightExact = String(rightChars)
            let rightVars = highFrequencyVariants(of: rightChars, neighbours: neighbours, highFrequency: highFrequency)
            let leftVars = highFrequencyVariants(of: leftChars, neighbours: neighbours, highFrequency: highFrequency)
            if let leftFreq = highFrequency(leftExact) {
                for cand in rightVars {
                    offer(.init(left: leftExact, right: cand.word, frequency: min(leftFreq, cand.freq),
                                isSlip: true, splitIndex: index, letterSlipCount: 1))
                }
            }
            if let rightFreq = highFrequency(rightExact) {
                for cand in leftVars {
                    offer(.init(left: cand.word, right: rightExact, frequency: min(cand.freq, rightFreq),
                                isSlip: true, splitIndex: index, letterSlipCount: 1))
                }
            }
            if let geom = seamGeom, let taps = tapContext, taps.points[index].y > geom.bottomY + spaceSeamActivationY {
                for leftCand in leftVars.sorted(by: { $0.freq > $1.freq }).prefix(6) {
                    for rightCand in rightVars.sorted(by: { $0.freq > $1.freq }).prefix(6) {
                        offer(.init(left: leftCand.word, right: rightCand.word,
                                    frequency: min(leftCand.freq, rightCand.freq),
                                    isSlip: true, splitIndex: index, letterSlipCount: 2))
                    }
                }
            }
        }
        return Array(bestByPair.values)
    }

    /// Two-word (and 3–4-word) readings: joined up, a letter by the space bar for the space,
    /// contraction-aware splits, or (in context when no strong single-slip word exists)
    /// space-bar/joined slips and bounded spatial span-lattice splits.
    static func splitReadings(
        _ lower: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        allowSloppySplit: Bool = false,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard
    ) -> [Reading] {
        guard lower.count >= 4, lower.count <= maxSplitTokenLength, lower.allSatisfy(\.isLetter) else { return [] }
        let tokenInfo: (String) -> SplitTokenInfo? = {
            splitTokenLookup($0, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted)
        }
        let chars = Array(lower)
        var byText: [String: Reading] = [:]
        func offer(_ reading: Reading) {
            if let old = byText[reading.text], old.channel >= reading.channel { return }
            byText[reading.text] = reading
        }
        for reading in twoWordSplitReadings(
            chars, tokenInfo: tokenInfo, isUserWord: isUserWord,
            allowSloppySplit: allowSloppySplit, tapContext: tapContext, model: model
        ) {
            offer(reading)
        }
        for reading in exactMultiWordSplits(chars, tokenInfo: tokenInfo, tapContext: tapContext, model: model) {
            offer(reading)
        }
        if allowSloppySplit {
            for reading in sloppyJoinedSplits(chars, tokenInfo: tokenInfo, tapContext: tapContext, model: model) {
                offer(reading)
            }
            if let tapContext, let typedKey = LexiconFormat.key(for: lower) {
                for reading in spatialSplitReadings(
                    chars, typedKey: typedKey, lexicons: lexicons, isDemoted: isDemoted,
                    tapContext: tapContext, model: model
                ) {
                    offer(reading)
                }
            }
        }
        return Array(byText.values)
    }

    private static func twoWordSplitReadings( // swiftlint:disable:this function_parameter_count
        _ chars: [Character],
        tokenInfo: (String) -> SplitTokenInfo?,
        isUserWord: (String) -> Bool,
        allowSloppySplit: Bool,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> [Reading] {
        func frequency(_ word: String) -> Float? {
            tokenInfo(word)?.frequency
        }
        var exact = splits(of: chars, frequency: frequency).filter { split in
            min(frequency(split.left) ?? 0, frequency(split.right) ?? 0) >= splitMinimumFrequency
                || isUserWord(split.left) || isUserWord(split.right)
        }
        var seenPairs = Set(exact.map { $0.left + " " + $0.right })
        if allowSloppySplit {
            for slip in sloppySpaceSplits(of: chars, tapContext: tapContext, frequency: frequency)
                where seenPairs.insert(slip.left + " " + slip.right).inserted
            {
                exact.append(slip)
            }
        }
        return exact.compactMap { split in
            guard let lInfo = tokenInfo(split.left), let rInfo = tokenInfo(split.right) else { return nil }
            let contrCost: Float = (lInfo.isContraction ? model.apostropheCost : 0)
                + (rInfo.isContraction ? model.apostropheCost : 0)
            let discrete = discreteSplitChannel(for: split, model: model) + contrCost
            let channel = tapContext.map {
                spatialSplitChannel(
                    for: split, typedChars: chars, tapContext: $0, discrete: discrete, model: model
                )
            } ?? discrete
            return Reading(
                text: lInfo.text + " " + rInfo.text, words: [lInfo.text, rInfo.text],
                channel: channel, frequencies: [lInfo.frequency, rInfo.frequency]
            )
        }
    }

    static func discreteSplitChannel(for split: SlipSplit, model: ChannelModel) -> Float {
        switch split.letterSlipCount {
        case 2...:
            model.sloppySpaceSlipCost - dualSlipSplitPenalty
        case 1:
            model.sloppySpaceSlipCost
        default:
            split.isSlip ? model.spaceSlipCost : model.joinCost
        }
    }

    static func spaceSeamGeometry(for tapContext: TapContext, tapCount: Int) -> SeamGeometry? {
        guard tapContext.points.count == tapCount,
              !tapContext.keyCentres.isEmpty,
              tapContext.keyCentres.count <= LexiconFormat.maxAlphabetSize
        else { return nil }
        var coords = spaceBarNeighbours.compactMap { char -> TapPoint? in
            guard let key = LexiconFormat.key(for: String(char)), key.count == 1,
                  Int(key[0]) < tapContext.keyCentres.count
            else { return nil }
            let point = tapContext.keyCentres[Int(key[0])]
            return (!point.x.isNaN && !point.y.isNaN) ? point : nil
        }
        if coords.isEmpty {
            let valid = tapContext.keyCentres.filter { !$0.x.isNaN && !$0.y.isNaN }
            if let maxY = valid.map(\.y).max() {
                coords = valid.filter { $0.y >= maxY - 0.5 }
            }
        }
        guard let bottomY = coords.map(\.y).max(),
              let minX = coords.map(\.x).min(),
              let maxX = coords.map(\.x).max()
        else { return nil }
        return SeamGeometry(bottomY: bottomY, minX: minX, maxX: maxX)
    }

    private static func spatialSplitChannel(
        for split: SlipSplit,
        typedChars: [Character],
        tapContext: TapContext,
        discrete: Float,
        model: ChannelModel
    ) -> Float {
        let idx = split.splitIndex
        guard split.isSlip, idx > 0, idx < typedChars.count - 1,
              let geom = spaceSeamGeometry(for: tapContext, tapCount: typedChars.count),
              let typedKey = LexiconFormat.key(for: String(typedChars[idx])), typedKey.count == 1,
              Int(typedKey[0]) < tapContext.effectiveCentres.count
        else { return discrete }
        let typedIndex = Int(typedKey[0])
        let point = tapContext.points[idx]
        // Exact-centre invariance: only activate continuous space-bar seam lift when the middle tap
        // landed distinctly below the bottom-row key centre toward the space bar.
        guard point.y > geom.bottomY + spaceSeamActivationY else { return discrete }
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
        let effective = tapContext.effectiveCentres
        let keyLL = tapLogLikelihood(
            point, centre: effective[typedIndex],
            inv2SigmaX2: inv2SX2, inv2SigmaY2: inv2SY2,
            muY: model.motorMuY, tailDF: model.motorTailDF
        )
        let seamTerm = min(0, seamLL - keyLL + 0.35)
        let leftDelta = sliceMotorDelta(
            candidate: split.left, typedSlice: Array(typedChars[..<idx]),
            points: Array(tapContext.points[..<idx]), centres: effective, model: model
        )
        let rightDelta = sliceMotorDelta(
            candidate: split.right, typedSlice: Array(typedChars[(idx + 1)...]),
            points: Array(tapContext.points[(idx + 1)...]), centres: effective, model: model
        )
        let spatial = min(model.joinCost, model.joinCost + seamTerm + leftDelta + rightDelta)
        return max(discrete, spatial)
    }

    static func sliceMotorDelta(
        candidate: String,
        typedSlice: [Character],
        points: [TapPoint],
        centres: [TapPoint],
        model: ChannelModel
    ) -> Float {
        let typedWord = String(typedSlice)
        if candidate == typedWord { return 0 }
        guard let candKey = LexiconFormat.key(for: candidate),
              let typedKey = LexiconFormat.key(for: typedWord)
        else { return -10 }
        let sliceContext = TapContext(points: points, keyCentres: centres)
        return motorChannelScore(
            candidateKey: candKey, typedKey: typedKey, tapContext: sliceContext, model: model
        ).channel - model.motorPrior
    }

    /// The context model has no hyphenated words: "built-in" scores as "built" then "in".
    static func splitHyphenated(_ readings: inout [Reading]) {
        for index in readings.indices where readings[index].words.count == 1 && readings[index].text.contains("-") {
            let parts = readings[index].text.lowercased().split(separator: "-").map(String.init)
            if parts.count == 2 {
                readings[index].words = parts
                readings[index].frequencies.append(0)
            }
        }
    }
}
