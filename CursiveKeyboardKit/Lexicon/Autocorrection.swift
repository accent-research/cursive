import Foundation

/// Whether a tapped word, just finished with a space or punctuation, should be replaced by a
/// correction, and by which: one noisy-channel score for every reading of it
/// (`Autocorrection+NoisyChannel.swift`, 0.4), with which words may be touched at all decided by
/// their capitals and the user's own words (`Autocorrection+Casing.swift`). The keyboard offers
/// the original back and undoes the correction on a backspace tap (see `docs/requirements.md`).
public nonisolated enum Autocorrection {
    /// Shorter words have too many plausible corrections.
    static let minimumLength = 2
    /// Upper length limit for multi-word run-on tokens (e.g. "refusedtheformsubmission") and
    /// ephemeral tap coordinate capture (`KeyboardView+TapContext.swift`).
    public static let maxSplitTokenLength = 24
    /// Two-letter words ("tk" for "to") are corrected only by one slip onto a neighbouring key
    /// or a swap, and only to a very common word (`shortMinimumScore`, 0–255): short tokens are
    /// often abbreviations or slang.
    static let shortLength = 2
    static let shortMinimumScore: Float = 200
    /// The frequency a word in the user's own lexicons (personal dictionary, learned and
    /// added words: every lexicon after the first) counts as (user, 2026-11-13: "lkngpeess"
    /// wasn't corrected to the added word "longpress").
    static let userWordFrequency = 200
    /// Dictionary words at least this common (0–255) are never replaced through a slip
    /// (2026-11-17, "inly" → "only"); two-letter words below 160 may be (2026-11-22, "ir" → "it").
    static let realWordMaximumFrequency = 120
    static let twoLetterRealWordMaximumFrequency = 160

    /// The pronoun "I" for a word typed in lowercase: "i" → "I", and its contractions with an
    /// apostrophe ("i'm", "i’ll", "i've", "i'd" → "I'm", …), keeping the apostrophe as typed.
    /// Nil for anything else (including "im", "ill", "id", which are words or typos).
    public static func capitalizedPronoun(_ word: String) -> String? {
        if word == "i" {
            return "I"
        }
        guard word.count >= 3, word.first == "i" else { return nil }
        let rest = word.dropFirst()
        guard let apostrophe = rest.first, apostrophe == "'" || apostrophe == "’",
              ["m", "ll", "ve", "d"].contains(String(rest.dropFirst()))
        else { return nil }
        return "I" + rest
    }

    /// "THe" → "The": two capitals then lowercase, from holding shift a moment too long.
    /// Nil if the word is known as typed (MHz, IDs), or the fix isn't a known word.
    public static func fixedDoubleCapital(_ word: String, isKnown: (String) -> Bool) -> String? {
        let letters = Array(word)
        guard letters.count >= 3, letters.allSatisfy(\.isLetter), letters[0].isUppercase, letters[1].isUppercase,
              letters.dropFirst(2).allSatisfy(\.isLowercase), !isKnown(word)
        else { return nil }
        let fixed = String(letters[0]) + String(letters.dropFirst()).lowercased()
        return isKnown(fixed) || isKnown(fixed.lowercased()) ? fixed : nil
    }

    /// Days and months typed in lowercase. "may", "march" and "august" are left alone: they're
    /// also everyday words.
    static let capitalizedNames: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "april", "june", "july", "september", "october", "november", "december",
    ]

    /// "monday" → "Monday" (see `capitalizedNames`).
    public static func capitalizedName(_ word: String) -> String? {
        capitalizedNames.contains(word) ? word.prefix(1).uppercased() + word.dropFirst() : nil
    }

    /// The replacement for `typed`, cased like it, or nil to leave it: the noisy-channel score
    /// (`Autocorrection+NoisyChannel.swift`; 2026-11-24, replacing the rules of 0.3).
    /// - Parameters:
    ///   - lexicons: the dictionary and the user's own lexicons (personal dictionary, learned
    ///     and added words: every lexicon after the first).
    ///   - strength: how sure a correction must be (`CorrectionStrength`).
    ///   - isUserWord: words the user has typed and kept, or added (never corrected).
    ///   - isDemoted: words the user asked to see less of (never a correction).
    ///   - demotionPenalty: nats off a correction to a word the keyboard turned down by itself
    ///     (the automatic "suggest less"; 2026-11-25: such a word is less likely, not ruled out).
    ///   - learnedUses: how often the user has used a word.
    ///   - atSentenceStart: a leading capital came from the sentence start, not a name.
    ///   - contextLogProbabilities: log P(word | sentence so far) for candidate words, or nil
    ///     without the context model.
    ///   - pairLogProbability: log P(second | sentence so far, first), for two-word readings.
    /// Outcome of first-pass autocorrection, including confidence metadata for 2-turn
    /// `CommittedTapTurn` re-scoring (`T1.3`).
    public struct CorrectionOutcome: Equatable, Sendable {
        public var replacement: String
        public var logOdds: Float
        public var channelPenalty: Float

        public init(replacement: String, logOdds: Float, channelPenalty: Float) {
            self.replacement = replacement
            self.logOdds = logOdds
            self.channelPenalty = channelPenalty
        }
    }

    public static func correction(
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength = .defaultValue,
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int = { _ in 0 },
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)? = nil,
        pairLogProbability: ((String, String) -> Float?)? = nil,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard,
        language: KeyboardLanguage = .enUS
    ) -> String? {
        correctionOutcome(
            for: typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
            isDemoted: isDemoted, demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
            chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
            endLogProbability: endLogProbability, tapContext: tapContext, model: model, language: language
        )?.replacement
    }

    public static func correctionOutcome(
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength = .defaultValue,
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        demotionPenalty: (String) -> Float = { _ in 0 },
        learnedUses: (String) -> Int = { _ in 0 },
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)? = nil,
        pairLogProbability: ((String, String) -> Float?)? = nil,
        pairUpperBound: ((String, String) -> (upper: Float, fallback: Float)?)? = nil,
        chainLogProbability: (([String], String) -> Float?)? = nil,
        chainUpperBound: (([String], String) -> (upper: Float, fallback: Float)?)? = nil,
        endLogProbability: (([String]) -> Float?)? = nil,
        tapContext: TapContext? = nil,
        model: ChannelModel = .standard,
        language: KeyboardLanguage = .enUS
    ) -> CorrectionOutcome? {
        if language.usesApostropheElisions, let split = language.splitElision(typed),
           !referenceLexicons(in: lexicons).contains(where: {
               LearnedWords.isKnown(typed, in: $0) || LearnedWords.isKnown(typed.lowercased(), in: $0)
           })
        {
            if isUserWord(split.stem) || isUserWord(split.stem.lowercased())
                || referenceLexicons(in: lexicons).contains(where: {
                    LearnedWords.isKnown(split.stem, in: $0)
                        || LearnedWords.isKnown(split.stem.lowercased(), in: $0)
                })
            {
                return nil
            }
            let stemTaps = tapContext.flatMap { ctx -> TapContext? in
                guard ctx.points.count == typed.count else { return nil }
                return TapContext(
                    points: Array(ctx.points.dropFirst(split.prefix.count)),
                    keyCentres: ctx.keyCentres,
                    calibratedCentres: ctx.calibratedCentres
                )
            }
            guard var outcome = noisyChannelOutcome(
                for: split.stem, lexicons: lexicons, strength: strength, isUserWord: isUserWord,
                isDemoted: isDemoted, demotionPenalty: demotionPenalty, learnedUses: learnedUses,
                atSentenceStart: false, contextLogProbabilities: contextLogProbabilities,
                pairLogProbability: pairLogProbability, pairUpperBound: pairUpperBound,
                chainLogProbability: chainLogProbability, chainUpperBound: chainUpperBound,
                endLogProbability: endLogProbability, tapContext: stemTaps, model: model
            ) else { return nil }
            outcome.replacement = split.prefix + outcome.replacement
            return outcome
        }
        return noisyChannelOutcome(
            for: typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses, atSentenceStart: atSentenceStart,
            contextLogProbabilities: contextLogProbabilities, pairLogProbability: pairLogProbability,
            pairUpperBound: pairUpperBound, chainLogProbability: chainLogProbability,
            chainUpperBound: chainUpperBound, endLogProbability: endLogProbability,
            tapContext: tapContext, model: model
        )
    }

    /// Reference dictionaries (the built-in dictionary plus any imported dictionary packs).
    static func referenceLexicons(in lexicons: [Lexicon]) -> [Lexicon] {
        guard let first = lexicons.first else { return [] }
        return [first] + lexicons.dropFirst().filter(\.isDictionaryPack)
    }

    /// User-specific lexicons (personal dictionary, contacts, learned and session words).
    static func userLexicons(in lexicons: [Lexicon]) -> [Lexicon] {
        lexicons.dropFirst().filter { !$0.isDictionaryPack }
    }

    /// For words only in the user's lexicons: the frequency they'd need to reach `userWordFrequency`
    /// (the noisy channel uses the keys: those words count as the user's own).
    static func userWordBoosts(_ lexicons: [Lexicon]) -> [String: Int] {
        let user = userLexicons(in: lexicons)
        guard !user.isEmpty else { return [:] }
        let reference = referenceLexicons(in: lexicons)
        var boosts: [String: Int] = [:]
        for lexicon in user {
            for entry in lexicon.allEntries() where !isKnown(entry.spelling.lowercased(), in: reference) {
                boosts[entry.spelling] = max(boosts[entry.spelling] ?? 0, userWordFrequency - Int(entry.frequency))
            }
        }
        return boosts
    }
}
