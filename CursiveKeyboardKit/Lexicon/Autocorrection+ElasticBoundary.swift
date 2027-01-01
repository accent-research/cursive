import Foundation

/// Two-turn elastic word-boundary decoding (roadmap §6.2).
///
/// Re-evaluates the boundary between `leftWord` and `rightWord` once `rightWord` finishes:
///   1. Spurious space merge (`"th e"` → `"the"`, `"wi th"` → `"with"`, `"an d"` → `"and"`).
///   2. Space-for-letter substitution (`"a out"` → `"about"`, `"o er"` → `"over"`), weighted by 2D
///      proximity between the `.space` tap and each bottom-row candidate key.
///   3. Cross-thumb 2-word boundary shift (`"an dthe"` → `"and the"`, `"thec at"` → `"the cat"`).
public extension Autocorrection {
    struct ElasticBoundaryContext: Equatable, Sendable {
        public var leftWord: String
        public var rightWord: String
        public var leftTapContext: TapContext?
        public var rightTapContext: TapContext?
        public var spaceTapPoint: TapPoint?
        public var keyCentres: [TapPoint]?
        public var typedLeftWord: String?
        public var typedRightWord: String?
        public var leftChannelPenalty: Float = 0
        public var rightChannelPenalty: Float = 0

        public init(
            leftWord: String,
            rightWord: String,
            leftTapContext: TapContext? = nil,
            rightTapContext: TapContext? = nil,
            spaceTapPoint: TapPoint? = nil,
            keyCentres: [TapPoint]? = nil,
            typedLeftWord: String? = nil,
            typedRightWord: String? = nil,
            leftChannelPenalty: Float = 0,
            rightChannelPenalty: Float = 0
        ) {
            self.leftWord = leftWord
            self.rightWord = rightWord
            self.leftTapContext = leftTapContext
            self.rightTapContext = rightTapContext
            self.spaceTapPoint = spaceTapPoint
            self.keyCentres = keyCentres
            self.typedLeftWord = typedLeftWord
            self.typedRightWord = typedRightWord
            self.leftChannelPenalty = leftChannelPenalty
            self.rightChannelPenalty = rightChannelPenalty
        }
    }

    enum ElasticBoundaryKind: Equatable, Sendable {
        case spuriousSpaceMerge
        case spaceForLetter
        case boundaryShift
    }

    struct ElasticBoundaryRevision: Equatable, Sendable {
        public var replacement: String
        public var kind: ElasticBoundaryKind

        public init(replacement: String, kind: ElasticBoundaryKind) {
            self.replacement = replacement
            self.kind = kind
        }
    }

    struct BoundaryCandidate {
        var replacement: String
        var kind: ElasticBoundaryKind
        var score: Float
    }

    static let boundaryFloor: Float = -14
    private static let boundaryNonWordSinglePenalty: Float = -15.5
    private static let boundaryMergeCost: Float = -3.5
    private static let boundarySingleSideMergeCost: Float = -3.0
    private static let boundarySpaceForLetterCost: Float = -4.8
    private static let boundaryShiftCost: Float = -3.2

    /// Returns a reversible boundary revision for `leftWord rightWord`, or `nil` to keep it.
    static func elasticBoundaryCorrection( // swiftlint:disable:this function_parameter_count
        for boundary: ElasticBoundaryContext,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        atSentenceStart: Bool,
        before context: [String],
        model: any ContextModel,
        channel: ChannelModel = .standard
    ) -> ElasticBoundaryRevision? {
        guard let pair = validatedBoundaryPair(
            boundary, lexicons: lexicons, strength: strength,
            isUserWord: isUserWord, isDemoted: isDemoted, atSentenceStart: atSentenceStart
        ) else { return nil }
        // Pure-lexicon candidate discovery first: zero ContextModel calls on ordinary word pairs.
        let discovered = discoverBoundaryCandidates(pair: pair, lexicons: lexicons, isDemoted: isDemoted)
        let rawLeft = (boundary.typedLeftWord ?? boundary.leftWord).lowercased()
        let rawRight = (boundary.typedRightWord ?? boundary.rightWord).lowercased()
        let rawBothKnown = isValidBoundaryWord(rawLeft, in: lexicons) && isValidBoundaryWord(rawRight, in: lexicons)
        let spatialDiscovered: [SpatialBoundaryCandidate] = (!rawBothKnown && strength != .cautious)
            ? discoverSpatialBoundaryCandidates(
                rawLeft: rawLeft, rawRight: rawRight, boundary: boundary,
                lexicons: lexicons, isDemoted: isDemoted, channel: channel
            )
            : []
        guard !discovered.isEmpty || !spatialDiscovered.isEmpty else { return nil }
        let contextScores = batchContextScores(
            for: pair, discovered: discovered, spatial: spatialDiscovered,
            lexicons: lexicons, context: context, model: model
        )
        let leftScore = preScoredToken(
            pair.left, scores: contextScores, lexicons: lexicons, channel: channel
        )
        let baseline = leftScore + boundaryTokenScore(
            pair.right, after: context + [pair.left], lexicons: lexicons, model: model, channel: channel
        ) + boundary.leftChannelPenalty + boundary.rightChannelPenalty
        let candidates = scoreBoundaryCandidates(
            pair: pair, discovered: discovered, boundary: boundary, scores: contextScores,
            lexicons: lexicons, context: context, model: model, channel: channel
        ) + scoreSpatialBoundaryCandidates(
            spatialDiscovered, scores: contextScores, baseline: baseline,
            lexicons: lexicons, context: context, model: model
        )
        let extraShiftMargin = oneLetterShiftGuard(pair: pair, lexicons: lexicons)
        guard let winner = pickBoundaryCandidate(
            candidates, baseline: baseline, bothKnown: pair.bothKnown && rawBothKnown,
            strength: strength, channel: channel, extraShiftMargin: extraShiftMargin
        ) else { return nil }
        let cased = (atSentenceStart && boundary.leftWord.first?.isUppercase == true)
            ? winner.replacement.prefix(1).uppercased() + winner.replacement.dropFirst()
            : winner.replacement
        return ElasticBoundaryRevision(replacement: cased, kind: winner.kind)
    }

    private struct DiscoveredCandidates {
        var mergedWord: String?
        var spaceLetterWords: [(letter: Character, word: String)] = []
        var shiftPairs: [(first: String, second: String)] = []

        var isEmpty: Bool {
            mergedWord == nil && spaceLetterWords.isEmpty && shiftPairs.isEmpty
        }
    }

    private static func discoverBoundaryCandidates(
        pair: ValidatedPair,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool
    ) -> DiscoveredCandidates {
        var discovered = DiscoveredCandidates()
        let merged = pair.left + pair.right
        if !isDemoted(merged), lowercaseWordFrequency(merged, in: lexicons) != nil {
            discovered.mergedWord = merged
        }
        discovered.spaceLetterWords = spaceBarNeighbours.compactMap { letter in
            let word = pair.left + String(letter) + pair.right
            guard !isDemoted(word), lowercaseWordFrequency(word, in: lexicons) != nil else { return nil }
            return (letter, word)
        }
        guard !pair.bothKnown, pair.left.count + pair.right.count >= 4 else { return discovered }
        var rawPairs: [(String, String)] = []
        if pair.right.count >= 2, let first = pair.right.first {
            rawPairs.append((pair.left + String(first), String(pair.right.dropFirst())))
        }
        if pair.left.count >= 2, let last = pair.left.last {
            rawPairs.append((String(pair.left.dropLast()), String(last) + pair.right))
        }
        var seen: Set<String> = []
        for (firstWord, secondWord) in rawPairs {
            let text = firstWord + " " + secondWord
            guard seen.insert(text).inserted,
                  !isDemoted(firstWord), !isDemoted(secondWord),
                  let firstFreq = lowercaseWordFrequency(firstWord, in: lexicons), firstFreq >= splitMinimumFrequency,
                  let secondFreq = lowercaseWordFrequency(secondWord, in: lexicons), secondFreq >= splitMinimumFrequency
            else { continue }
            discovered.shiftPairs.append((firstWord, secondWord))
        }
        return discovered
    }

    private static func batchContextScores( // swiftlint:disable:this function_parameter_count
        for pair: ValidatedPair,
        discovered: DiscoveredCandidates,
        spatial: [SpatialBoundaryCandidate],
        lexicons: [Lexicon],
        context: [String],
        model: any ContextModel
    ) -> [String: Float] {
        var words: [String] = []
        var seen: Set<String> = []
        func appendWord(_ word: String) {
            if seen.insert(word).inserted { words.append(word) }
        }
        if isValidBoundaryWord(pair.left, in: lexicons) {
            appendWord(pair.left)
        }
        if let merged = discovered.mergedWord {
            appendWord(merged)
        }
        for item in discovered.spaceLetterWords {
            appendWord(item.word)
        }
        for shift in discovered.shiftPairs {
            appendWord(shift.first)
        }
        for item in spatial {
            appendWord(item.firstWord)
        }
        guard !words.isEmpty, let probs = model.contextualLogProbabilities(of: words, after: context) else {
            return [:]
        }
        var scores: [String: Float] = [:]
        scores.reserveCapacity(words.count)
        for (idx, word) in words.enumerated() where idx < probs.count {
            scores[word] = max(probs[idx], boundaryFloor)
        }
        return scores
    }

    private static func preScoredToken(
        _ word: String,
        scores: [String: Float],
        lexicons: [Lexicon],
        channel: ChannelModel
    ) -> Float {
        if word.count == 1, word != "a", word != "i" {
            return boundaryNonWordSinglePenalty
        }
        guard isKnown(word, in: lexicons) else {
            return word.count == 2 ? channel.unknownTwoLetterWord : channel.unknownWord
        }
        return scores[word] ?? boundaryFloor
    }

    private static func scoreBoundaryCandidates( // swiftlint:disable:this function_parameter_count
        pair: ValidatedPair,
        discovered: DiscoveredCandidates,
        boundary: ElasticBoundaryContext,
        scores: [String: Float],
        lexicons: [Lexicon],
        context: [String],
        model: any ContextModel,
        channel: ChannelModel
    ) -> [BoundaryCandidate] {
        var candidates: [BoundaryCandidate] = []
        if let merged = discovered.mergedWord {
            let cost = (pair.left.count == 1 || pair.right.count == 1)
                ? boundarySingleSideMergeCost : boundaryMergeCost
            let logProb = scores[merged] ?? boundaryFloor
            candidates.append(BoundaryCandidate(replacement: merged, kind: .spuriousSpaceMerge, score: logProb + cost))
        }
        let centres = boundary.keyCentres ?? boundary.leftTapContext?.keyCentres ?? boundary.rightTapContext?.keyCentres
        for item in discovered.spaceLetterWords {
            let logProb = scores[item.word] ?? boundaryFloor
            let adj = elasticSpaceProximity(
                for: item.letter, spaceTap: boundary.spaceTapPoint, centres: centres, model: channel
            )
            candidates.append(BoundaryCandidate(
                replacement: item.word,
                kind: .spaceForLetter,
                score: logProb + boundarySpaceForLetterCost + adj
            ))
        }
        for shift in discovered.shiftPairs {
            let firstScore = scores[shift.first] ?? boundaryFloor
            let secondScore = boundaryTokenScore(
                shift.second, after: context + [shift.first], lexicons: lexicons, model: model, channel: channel
            )
            candidates.append(BoundaryCandidate(
                replacement: shift.first + " " + shift.second,
                kind: .boundaryShift,
                score: firstScore + secondScore + boundaryShiftCost
            ))
        }
        return candidates
    }

    struct ValidatedPair {
        var left: String
        var right: String
        var bothKnown: Bool
    }

    private static func validatedBoundaryPair( // swiftlint:disable:this function_parameter_count
        _ boundary: ElasticBoundaryContext,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        atSentenceStart: Bool
    ) -> ValidatedPair? {
        let leftRaw = boundary.leftWord, rightRaw = boundary.rightWord
        guard !leftRaw.isEmpty, !rightRaw.isEmpty,
              leftRaw.allSatisfy(\.isLetter), rightRaw.allSatisfy(\.isLetter),
              rightRaw == rightRaw.lowercased()
        else { return nil }
        let left = leftRaw.lowercased(), right = rightRaw.lowercased()
        let allowedLeftCase = leftRaw == left || (atSentenceStart && isCapitalized(leftRaw))
        guard allowedLeftCase,
              left.count + right.count >= 3,
              left.count + right.count <= TypingSuggestions.maxCorrectedLength,
              !isDemoted(left), !isDemoted(right)
        else { return nil }
        if (left.count >= 2 && isUserWord(left)) || (right.count >= 2 && isUserWord(right)) {
            return nil
        }
        let bothKnown = isValidBoundaryWord(left, in: lexicons) && isValidBoundaryWord(right, in: lexicons)
        if strength == .cautious && bothKnown {
            return nil
        }
        return ValidatedPair(left: left, right: right, bothKnown: bothKnown)
    }

    private static func isValidBoundaryWord(_ word: String, in lexicons: [Lexicon]) -> Bool {
        if word.count == 1 {
            return word == "a" || word == "i"
        }
        return isKnown(word, in: lexicons)
    }

    private static func lowercaseWordFrequency(_ word: String, in lexicons: [Lexicon]) -> Float? {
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

    static func boundaryTokenScore(
        _ word: String,
        after context: [String],
        lexicons: [Lexicon],
        model: any ContextModel,
        channel: ChannelModel
    ) -> Float {
        if word.count == 1, word != "a", word != "i" {
            return boundaryNonWordSinglePenalty
        }
        guard isKnown(word, in: lexicons) else {
            return word.count == 2 ? channel.unknownTwoLetterWord : channel.unknownWord
        }
        return max(model.contextualLogProbabilities(of: [word], after: context)?.first ?? boundaryFloor, boundaryFloor)
    }

    private static func pickBoundaryCandidate(
        _ candidates: [BoundaryCandidate],
        baseline: Float,
        bothKnown: Bool,
        strength: CorrectionStrength,
        channel: ChannelModel,
        extraShiftMargin: Float = 0
    ) -> BoundaryCandidate? {
        guard !candidates.isEmpty else { return nil }
        var bestByText: [String: BoundaryCandidate] = [:]
        for candidate in candidates {
            if let existing = bestByText[candidate.replacement], existing.score >= candidate.score {
                continue
            }
            bestByText[candidate.replacement] = candidate
        }
        let sorted = bestByText.values.sorted { $0.score > $1.score }
        guard let best = sorted.first else { return nil }
        let shiftExtra: Float = best.kind == .boundaryShift ? extraShiftMargin : 0
        let margin: Float = (bothKnown ? 4.5 : 2.0) + (strength == .cautious ? 1.5 : 0) + shiftExtra
        guard best.score - baseline >= margin else { return nil }
        if sorted.count >= 2, best.score - sorted[1].score < channel.lead(strength) {
            return nil
        }
        return best
    }
}
