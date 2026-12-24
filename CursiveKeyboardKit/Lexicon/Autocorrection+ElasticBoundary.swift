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

        public init(
            leftWord: String,
            rightWord: String,
            leftTapContext: TapContext? = nil,
            rightTapContext: TapContext? = nil,
            spaceTapPoint: TapPoint? = nil,
            keyCentres: [TapPoint]? = nil
        ) {
            self.leftWord = leftWord
            self.rightWord = rightWord
            self.leftTapContext = leftTapContext
            self.rightTapContext = rightTapContext
            self.spaceTapPoint = spaceTapPoint
            self.keyCentres = keyCentres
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

    private struct BoundaryCandidate {
        var replacement: String
        var kind: ElasticBoundaryKind
        var score: Float
    }

    private static let boundaryFloor: Float = -14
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
        let baseline = boundaryTokenScore(pair.left, after: context, lexicons: lexicons, model: model, channel: channel)
            + boundaryTokenScore(
                pair.right, after: context + [pair.left], lexicons: lexicons, model: model, channel: channel
            )
        var candidates = mergeCandidates(
            pair: pair, boundary: boundary, lexicons: lexicons,
            isDemoted: isDemoted, context: context, model: model, channel: channel
        )
        if !pair.bothKnown, pair.left.count + pair.right.count >= 4 {
            candidates.append(contentsOf: shiftCandidates(
                left: pair.left, right: pair.right, lexicons: lexicons,
                isDemoted: isDemoted, context: context, model: model, channel: channel
            ))
        }
        guard let winner = pickBoundaryCandidate(
            candidates, baseline: baseline, bothKnown: pair.bothKnown, strength: strength, channel: channel
        ) else { return nil }
        let cased = (atSentenceStart && boundary.leftWord.first?.isUppercase == true)
            ? winner.replacement.prefix(1).uppercased() + winner.replacement.dropFirst()
            : winner.replacement
        return ElasticBoundaryRevision(replacement: cased, kind: winner.kind)
    }

    private struct ValidatedPair {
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

    private static func boundaryTokenScore(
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

    private static func mergeCandidates( // swiftlint:disable:this function_parameter_count
        pair: ValidatedPair,
        boundary: ElasticBoundaryContext,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        context: [String],
        model: any ContextModel,
        channel: ChannelModel
    ) -> [BoundaryCandidate] {
        var candidates: [BoundaryCandidate] = []
        let merged = pair.left + pair.right
        if !isDemoted(merged), lowercaseWordFrequency(merged, in: lexicons) != nil {
            let cost = (pair.left.count == 1 || pair.right.count == 1)
                ? boundarySingleSideMergeCost : boundaryMergeCost
            let logProb = max(
                model.contextualLogProbabilities(of: [merged], after: context)?.first ?? boundaryFloor,
                boundaryFloor
            )
            candidates.append(BoundaryCandidate(replacement: merged, kind: .spuriousSpaceMerge, score: logProb + cost))
        }
        let centres = boundary.keyCentres ?? boundary.leftTapContext?.keyCentres ?? boundary.rightTapContext?.keyCentres
        let spaceLetterWords = spaceBarNeighbours.compactMap { letter -> (Character, String)? in
            let word = pair.left + String(letter) + pair.right
            guard !isDemoted(word), lowercaseWordFrequency(word, in: lexicons) != nil else { return nil }
            return (letter, word)
        }
        if !spaceLetterWords.isEmpty {
            let probs = model.contextualLogProbabilities(of: spaceLetterWords.map(\.1), after: context)
            for (idx, item) in spaceLetterWords.enumerated() {
                let logProb = max(probs?[idx] ?? boundaryFloor, boundaryFloor)
                let adj = spaceProximityAdjustment(
                    for: item.0, spaceTap: boundary.spaceTapPoint, centres: centres, model: channel
                )
                candidates.append(BoundaryCandidate(
                    replacement: item.1,
                    kind: .spaceForLetter,
                    score: logProb + boundarySpaceForLetterCost + adj
                ))
            }
        }
        return candidates
    }

    private static func shiftCandidates( // swiftlint:disable:this function_parameter_count
        left: String,
        right: String,
        lexicons: [Lexicon],
        isDemoted: (String) -> Bool,
        context: [String],
        model: any ContextModel,
        channel: ChannelModel
    ) -> [BoundaryCandidate] {
        var pairs: [(String, String)] = []
        if right.count >= 2, let first = right.first {
            pairs.append((left + String(first), String(right.dropFirst())))
        }
        if left.count >= 2, let last = left.last {
            pairs.append((String(left.dropLast()), String(last) + right))
        }
        var seen: Set<String> = []
        var candidates: [BoundaryCandidate] = []
        for (firstWord, secondWord) in pairs {
            let text = firstWord + " " + secondWord
            guard seen.insert(text).inserted,
                  !isDemoted(firstWord), !isDemoted(secondWord),
                  let firstFreq = lowercaseWordFrequency(firstWord, in: lexicons), firstFreq >= splitMinimumFrequency,
                  let secondFreq = lowercaseWordFrequency(secondWord, in: lexicons), secondFreq >= splitMinimumFrequency
            else { continue }
            let score = boundaryTokenScore(
                firstWord, after: context, lexicons: lexicons, model: model, channel: channel
            ) + boundaryTokenScore(
                secondWord, after: context + [firstWord], lexicons: lexicons, model: model, channel: channel
            ) + boundaryShiftCost
            candidates.append(BoundaryCandidate(replacement: text, kind: .boundaryShift, score: score))
        }
        return candidates
    }

    private static func pickBoundaryCandidate(
        _ candidates: [BoundaryCandidate],
        baseline: Float,
        bothKnown: Bool,
        strength: CorrectionStrength,
        channel: ChannelModel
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
        let margin: Float = (bothKnown ? 4.5 : 2.0) + (strength == .cautious ? 1.5 : 0)
        guard best.score - baseline >= margin else { return nil }
        if sorted.count >= 2, best.score - sorted[1].score < channel.lead(strength) {
            return nil
        }
        return best
    }

    private static func spaceProximityAdjustment(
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
