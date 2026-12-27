import Foundation

/// Autocorrect as one noisy-channel score (2026-11-24, for 0.4; extended 2026-11-29 with motor +
/// orthographic touch scoring and trie-guided sloppy search; `docs/decisions.md`). Every reading
/// of a finished word competes: the word as typed, dictionary words nearby in edits or touch
/// space, the contraction with its apostrophe, and two words (joined up, or a letter by the space
/// bar for the space). Each scores
///
///     log P(reading | the sentence so far) + log P(what was typed | reading)
///
/// in nats: the first from the context model (the dictionary's frequency without one), the
/// second from what each kind of typo costs (`ChannelModel`). The best reading other than the
/// word as typed replaces it when it beats all the other readings together by the strength's
/// margin (`ChannelModel.threshold`) and leads the next correction clearly (`ChannelModel.lead`).
extension Autocorrection {
    /// The costs and margins, in nats. `standard` is fitted on public text with made-up typos
    /// (`AutocorrectEvaluationTests`, `training/cursive_train/typo_eval.py`) and real touchscreen
    /// phone typing (`training/cursive_train/noisy_typing_eval.py`).
    public struct ChannelModel: Equatable, Sendable {
        /// log P(a word is mistyped at all).
        var typoPrior: Float = -3
        /// Nats per penalty point of `TypingSuggestions` (a neighbouring key 25, any other edit
        /// 50, two slips 70, an edit and a slip 75).
        var natsPerPenaltyPoint: Float = 0.06
        /// A contraction typed without its apostrophe ("dont"): often on purpose, so cheap.
        var apostropheCost: Float = -0.5
        /// A compound typed without its hyphen ("xray"): the same letters, so free.
        var hyphenCost: Float = 0
        /// Two words typed with no space between them, with a letter by the space bar for it, or
        /// a space-bar slip plus one neighbouring-key slip into very common words.
        var joinCost: Float = -3
        var spaceSlipCost: Float = -4
        var sloppySpaceSlipCost: Float = -6.2
        /// Continuous 2D key-pitch motor channel parameters (`Autocorrection+Spatial.swift`),
        /// fitted on Vertanen & Kristensson (IUI 2023) `dev` phone taps.
        var motorSigmaX: Float = 0.40
        var motorSigmaY: Float = 0.34
        var motorMuY: Float = 0.14
        /// Degrees of freedom for the 2D Student-`t` motor density (`<= 0` falls back to Gaussian).
        var motorTailDF: Float = 5.0
        var motorPrior: Float = -2.0
        var motorDiffCost: Float = 0.35
        var motorSwapPenalty: Float = 3.2
        var motorDeletePenalty: Float = 4.3
        var motorInsertPenalty: Float = 4.3
        var motorBrushPenalty: Float = 2.8
        var realWordSpatialGate: Float = -1.35
        var realWordSpatialExtra: Float = 2.4
        /// log P(a word the dictionary lacks | the sentence): slang, names, words of the user's
        /// own the keyboard hasn't learned. Per letter beyond four, less (long unknown strings
        /// are mostly typos).
        var unknownWord: Float = -12
        var unknownWordPerLetter: Float = -3.1
        /// Two letters the dictionary lacks are almost never slang or a name ("uo" → "up").
        var unknownTwoLetterWord: Float = -16
        /// A word in the user's own lexicons scores at least this (they're unknown to the
        /// context model).
        var userWord: Float = -7
        /// Nats per ln(1 + learned uses) of a candidate, up to `maximumUseBonus`.
        var useWeight: Float = 0.5
        var maximumUseBonus: Float = 3
        /// Without a context model: log P(word) from the dictionary's 0–255 frequency (about
        /// 18 points a nat; 255 is "the", about e^-3.5).
        var pointsPerNat: Float = 18.2
        var topWordLogProbability: Float = -3.5
        /// Log-odds the correction needs over every other reading together, per strength; more
        /// when the word as typed is a real word. Set by the user's cases (2026-11-24): Cautious
        /// leaves "glowup" and "nkw"; Balanced fixes "hqt" but not "bae" or "yeet".
        var cautious: Float = 1.4
        var balanced: Float = -0.8
        var eager: Float = -0.8
        /// How far the correction must lead the next one (nats), per strength, so a tie ("waht":
        /// what or want) is never guessed; Eager takes "cadrt" → "cadet", not "skrrt" → "skirt".
        var cautiousLead: Float = 2
        var balancedLead: Float = 0.6
        var eagerLead: Float = 0.3
        var realWordExtra: Float = 1.5
        /// The same for a real word's apostrophe ("cant" → "can't"; "its", "were" and "ill" stay).
        var contractionExtra: Float = 1

        public static let standard = ChannelModel()

        func lead(_ strength: CorrectionStrength) -> Float {
            switch strength {
            case .cautious: cautiousLead
            case .balanced: balancedLead
            case .eager: eagerLead
            }
        }

        func threshold(
            _ strength: CorrectionStrength,
            typedIsWord: Bool,
            isContraction: Bool = false,
            commonRealOverride: Bool = false
        ) -> Float {
            let base: Float = switch strength {
            case .cautious: cautious
            case .balanced: balanced
            case .eager: eager
            }
            guard typedIsWord else { return base }
            if commonRealOverride { return base + realWordSpatialExtra }
            return base + (isContraction ? contractionExtra : realWordExtra)
        }
    }

    /// Two words only if each is at least this common (0–255; the 0.3 rules' Balanced score).
    static let splitMinimumFrequency: Float = 120

    /// One way to read what was typed.
    struct Reading {
        var text: String
        var words: [String]
        var channel: Float
        var frequencies: [Float]
        var isTyped = false
        var commonRealOverride = false
        var languageModel: Float = 0

        var score: Float {
            languageModel + channel
        }
    }

    /// The noisy-channel correction (see the extension's comment), cased like `typed`, or nil.
    static func noisyChannelCorrection( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard
    ) -> String? {
        noisyChannelOutcome(
            for: typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
            isDemoted: isDemoted, demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
            endLogProbability: endLogProbability, tapContext: tapContext, model: model
        )?.replacement
    }

    static func noisyChannelOutcome( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard
    ) -> CorrectionOutcome? {
        let strength = strength == .eager && isAcronymOnly(typed.lowercased(), in: lexicons) ? .balanced : strength
        if strength == .cautious, isKnown(typed.lowercased().replacingOccurrences(of: "’", with: "'"), in: lexicons) {
            return nil
        }
        guard let decision = noisyChannelDecision(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
            endLogProbability: endLogProbability, tapContext: tapContext, model: model
        ), decision.logOdds >= model.threshold(
            strength, typedIsWord: decision.typedIsWord,
            isContraction: decision.isContraction, commonRealOverride: decision.commonRealOverride
        ), decision.lead >= model.lead(strength), !decision.isUnweighedSplit || decision.logOdds >= 0
        else { return nil }
        return CorrectionOutcome(
            replacement: decision.text,
            logOdds: decision.logOdds,
            channelPenalty: decision.channelPenalty
        )
    }

    struct Decision {
        var text: String
        var words: [String] = []
        var logOdds: Float
        var typedIsWord: Bool
        var isContraction = false
        var isSameLetters = false
        var commonRealOverride = false
        var isUnweighedSplit = false
        var lead: Float = .infinity
        var channelPenalty: Float = 0
        var bestScore: Float = -.infinity
        var typedScore: Float = -.infinity
    }

    static func noisyChannelDecision( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        retroactive: RetroactiveScoring? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard
    ) -> Decision? {
        noisyChannelEvaluated(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses, atSentenceStart: atSentenceStart,
            contextLogProbabilities: contextLogProbabilities, pairLogProbability: pairLogProbability,
            pairUpperBound: pairUpperBound, chainLogProbability: chainLogProbability,
            chainUpperBound: chainUpperBound, endLogProbability: endLogProbability,
            retroactive: retroactive, tapContext: tapContext, model: model
        ).decision
    }

    static func noisyChannelEvaluated( // swiftlint:disable:this function_parameter_count
        for typed: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        retroactive: RetroactiveScoring? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard
    ) -> (decision: Decision?, readings: [Reading]) {
        let lower = typed.lowercased()
        let normalised = lower.replacingOccurrences(of: "’", with: "'")
        let properOnly = !isCorrectableCasing(typed, atSentenceStart: atSentenceStart) && isCapitalized(typed)
        guard typed.count >= minimumLength, typed.count <= maxSplitTokenLength,
              typed.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }),
              isCorrectableCasing(typed, atSentenceStart: atSentenceStart) || properOnly,
              !isUserWord(typed), !isUserWord(lower),
              let key = LexiconFormat.key(for: typed), !lexicons.isEmpty
        else { return (nil, []) }
        let typedIsWord = isKnown(normalised, in: lexicons)
        let rareReal = !typedIsWord || isRareRealWord(normalised, lexicons: lexicons)
        let activeTaps = tapContext.flatMap {
            $0.points.count == key.count && !$0.keyCentres.isEmpty
                && $0.keyCentres.count <= LexiconFormat.maxAlphabetSize ? $0 : nil
        }

        var readings = [typedReading(typed, normalised: normalised, isWord: typedIsWord, lexicons: lexicons)]
        readings += candidateReadings(
            typed: typed, lower: lower, key: key, normalised: normalised,
            flags: EditFlags(
                properOnly: properOnly, typedIsWord: typedIsWord, rareReal: rareReal,
                hasExactSplits: false, hasContext: contextLogProbabilities != nil
            ),
            lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            tapContext: activeTaps, model: model
        )
        guard readings.count > 1 else { return (nil, readings) }
        scoreLanguage(
            &readings, typedLength: typed.count, lexicons: lexicons, isUserWord: isUserWord,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
            endLogProbability: endLogProbability, retroactive: retroactive, model: model
        )
        let decision = decide(
            readings, typed: typed, key: key, typedIsWord: typedIsWord,
            hasContext: contextLogProbabilities != nil
        )
        return (decision, readings)
    }

    private static func candidateReadings( // swiftlint:disable:this function_parameter_count
        typed: String,
        lower: String,
        key: [UInt8],
        normalised: String,
        flags: EditFlags,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        tapContext: TapContext?,
        model: ChannelModel
    ) -> [Reading] {
        let exactSplits = (!flags.properOnly && !flags.typedIsWord) ? splitReadings(
            lower, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            allowSloppySplit: false, tapContext: tapContext, model: model
        ) : []
        let candidates = key.count <= TypingSuggestions.maxCorrectedLength
            ? editReadings(
                typed, key: key, normalised: normalised, lexicons: lexicons,
                flags: .init(
                    properOnly: flags.properOnly, typedIsWord: flags.typedIsWord, rareReal: flags.rareReal,
                    hasExactSplits: exactSplits.contains {
                        ($0.frequencies.min() ?? 0) >= Self.strongExactSplitMinimumFrequency
                    },
                    hasContext: flags.hasContext
                ),
                isDemoted: isDemoted, tapContext: tapContext, model: model
            )
            : (readings: [], hasStrongSingleSlip: false)
        guard !flags.properOnly, !flags.typedIsWord else { return candidates.readings }
        let allowSloppy = flags.hasContext && !candidates.hasStrongSingleSlip
        let splits = allowSloppy ? splitReadings(
            lower, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            allowSloppySplit: true, tapContext: tapContext, model: model
        ) : exactSplits
        return candidates.readings + splits
    }

    /// Minimum per-word frequency (0–255) for an exact two-word split to suppress sloppy
    /// single-word rescue (avoids rare acronym/word collisions like `"pmd ase"` blocking `"Please"`).
    static let strongExactSplitMinimumFrequency: Float = 150

    struct EditFlags {
        var properOnly: Bool
        var typedIsWord: Bool
        var rareReal: Bool
        var hasExactSplits: Bool
        var hasContext: Bool
    }

    static func isRareRealWord(_ normalised: String, lexicons: [Lexicon]) -> Bool {
        let limit = normalised.count == 2 ? twoLetterRealWordMaximumFrequency : realWordMaximumFrequency
        let frequency = referenceLexicons(in: lexicons).flatMap { $0.lookup(normalised) }
            .filter { $0.spelling.replacingOccurrences(of: "’", with: "'") == normalised }
            .map { Int($0.frequency) }.max()
        return (frequency ?? .max) < limit
            && !userLexicons(in: lexicons).contains(where: { isKnown(normalised, in: [$0]) })
    }

    static func decide(
        _ readings: [Reading], typed: String, key: [UInt8], typedIsWord: Bool, hasContext: Bool
    ) -> Decision? {
        let candidates = readings.filter { !$0.isTyped }
        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        let others = readings.filter { $0.text != best.text || $0.isTyped }.map(\.score)
        let typedScore = readings.first(where: \.isTyped)?.score ?? -.infinity
        let logOdds = best.score - logSumExp(others)
        let text = best.words.count >= 2 && !best.text.contains("-")
            ? casedLike(typed, best.words.map(formatSplitWord).joined(separator: " "))
            : casedLike(typed, best.text)
        let isSameLetters = LexiconFormat.key(for: best.text) == key
        let isContraction = isSameLetters && best.text.contains(where: { $0 == "'" || $0 == "’" })
        let runnerUp = candidates.filter { $0.text != best.text }.map(\.score).max()
        let isUnweighedSplit = !hasContext && best.words.count == 1
            && candidates.contains { $0.words.count >= 2 && !$0.text.contains("-") }
        return Decision(
            text: text, words: best.words, logOdds: logOdds, typedIsWord: typedIsWord,
            isContraction: isContraction, isSameLetters: isSameLetters,
            commonRealOverride: best.commonRealOverride, isUnweighedSplit: isUnweighedSplit,
            lead: runnerUp.map { best.score - $0 } ?? .infinity,
            channelPenalty: best.channel, bestScore: best.score, typedScore: typedScore
        )
    }

    static func typedReading(
        _: String, normalised: String, isWord: Bool, lexicons: [Lexicon]
    ) -> Reading {
        let frequency = lexicons.flatMap { $0.lookup(normalised) }
            .filter { $0.spelling.lowercased().replacingOccurrences(of: "’", with: "'") == normalised }
            .map { Float($0.frequency) }.max()
        return Reading(
            text: normalised, words: [normalised], channel: 0,
            frequencies: [isWord ? frequency ?? 0 : -1], isTyped: true
        )
    }

    static func logSumExp(_ values: [Float]) -> Float {
        guard let top = values.max(), top > -.infinity else { return -.infinity }
        return top + log(values.reduce(0) { $0 + exp($1 - top) })
    }
}
