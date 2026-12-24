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

    private struct SeamGeometry {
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

    /// Two-word readings: joined up, a letter by the space bar for the space, or (in context when
    /// no strong single-slip word exists) a space-bar slip plus neighbouring-key slip(s).
    static func splitReadings(
        _ lower: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        allowSloppySplit: Bool = false,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard
    ) -> [Reading] {
        guard lower.count >= 4, lower.allSatisfy(\.isLetter) else { return [] }
        func frequency(_ word: String) -> Float? {
            if word.count == 1 {
                guard word == "a" || word == "i" else { return nil }
            }
            guard !isDemoted(word) else { return nil }
            if isUserWord(word) {
                return 255
            }
            let found = lexicons.flatMap { $0.lookup(word) }
                .filter { $0.spelling.lowercased() == word && !isAcronym($0.spelling, typed: word) }
            guard let best = found.map({ Float($0.frequency) }).max() else { return nil }
            return word.count == 2 && best < shortMinimumScore ? nil : best
        }
        let chars = Array(lower)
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
        return exact.map { split in
            let discrete = discreteSplitChannel(for: split, model: model)
            let channel = tapContext.map {
                spatialSplitChannel(
                    for: split, typedChars: chars, tapContext: $0, discrete: discrete, model: model
                )
            } ?? discrete
            return Reading(
                text: split.left + " " + split.right, words: [split.left, split.right],
                channel: channel,
                frequencies: [frequency(split.left) ?? 0, frequency(split.right) ?? 0]
            )
        }
    }

    private static func discreteSplitChannel(for split: SlipSplit, model: ChannelModel) -> Float {
        switch split.letterSlipCount {
        case 2...:
            model.sloppySpaceSlipCost - dualSlipSplitPenalty
        case 1:
            model.sloppySpaceSlipCost
        default:
            split.isSlip ? model.spaceSlipCost : model.joinCost
        }
    }

    private static func spaceSeamGeometry(for tapContext: TapContext, tapCount: Int) -> SeamGeometry? {
        guard tapContext.points.count == tapCount,
              !tapContext.keyCentres.isEmpty,
              tapContext.keyCentres.count <= LexiconFormat.maxAlphabetSize
        else { return nil }
        let coords = spaceBarNeighbours.compactMap(\.asciiValue)
            .filter { $0 >= 97 && $0 <= 122 }
            .map { tapContext.keyCentres[Int($0 - 97)] }
            .filter { !$0.x.isNaN && !$0.y.isNaN }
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
              let typedAscii = typedChars[idx].asciiValue, typedAscii >= 97, typedAscii <= 122
        else { return discrete }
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
            point, centre: effective[Int(typedAscii - 97)],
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

    private static func sliceMotorDelta(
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
