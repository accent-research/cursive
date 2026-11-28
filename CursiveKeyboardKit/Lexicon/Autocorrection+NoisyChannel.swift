import Foundation

/// Autocorrect as one noisy-channel score (2026-11-24, for 0.4; `docs/decisions.md`). Every
/// reading of a finished word competes: the word as typed, each dictionary word one or two
/// edits away, the contraction with its apostrophe, and two words (joined up, or a letter by
/// the space bar for the space). Each scores
///
///     log P(reading | the sentence so far) + log P(what was typed | reading)
///
/// in nats: the first from the context model (the dictionary's frequency without one), the
/// second from what each kind of typo costs (`ChannelModel`). The best reading other than the
/// word as typed replaces it when it beats all the other readings together by the strength's
/// margin (`ChannelModel.threshold`) and leads the next correction clearly (`ChannelModel.lead`). Which words may be
/// corrected at all (casing,
/// the user's own words, acronyms) is decided as before (`Autocorrection+Casing.swift`).
extension Autocorrection {
    /// The costs and margins, in nats. `standard` is fitted on public text with made-up typos
    /// (`AutocorrectEvaluationTests`, `training/cursive_train/typo_eval.py`).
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
        /// Two words typed with no space between them, and with a letter by the space bar for it.
        var joinCost: Float = -3
        var spaceSlipCost: Float = -4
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

        func threshold(_ strength: CorrectionStrength, typedIsWord: Bool, isContraction: Bool = false) -> Float {
            let base: Float = switch strength {
            case .cautious: cautious
            case .balanced: balanced
            case .eager: eager
            }
            guard typedIsWord else { return base }
            return base + (isContraction ? contractionExtra : realWordExtra)
        }
    }

    /// Two words only if each is at least this common (0–255; the 0.3 rules' Balanced score).
    static let splitMinimumFrequency: Float = 120

    /// One way to read what was typed.
    struct Reading {
        /// Lowercase (or the dictionary's spelling: "don't", "Tuesday"); two words with a space.
        var text: String
        var words: [String]
        /// log P(what was typed | this reading).
        var channel: Float
        /// Dictionary frequencies of the words (0–255), for scoring without a context model.
        var frequencies: [Float]
        var isTyped = false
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
        model: ChannelModel = .standard
    ) -> String? {
        // A word the dictionaries have only as an acronym ("abd": ABD): Eager acts as Balanced.
        let strength = strength == .eager && isAcronymOnly(typed.lowercased(), in: lexicons) ? .balanced : strength
        // Cautious never replaces a real word (its calibration of 2026-11-12).
        if strength == .cautious, isKnown(typed.lowercased().replacingOccurrences(of: "’", with: "'"), in: lexicons) {
            return nil
        }
        guard let decision = noisyChannelDecision(
            for: typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, model: model
        ), decision.logOdds >= model.threshold(
            strength, typedIsWord: decision.typedIsWord, isContraction: decision.isContraction
        ), decision.lead >= model.lead(strength), !decision.isUnweighedSplit || decision.logOdds >= 0
        else { return nil }
        return decision.text
    }

    /// The best reading other than the word as typed (cased like it), how much likelier it is
    /// than all the others together (nats), and whether the word as typed is a real word. Nil
    /// if the word can't be corrected or nothing comes near.
    struct Decision {
        var text: String
        var logOdds: Float
        var typedIsWord: Bool
        /// The same letters with an apostrophe.
        var isContraction = false
        /// The same letters with an apostrophe or a hyphen: no typo, only how it's written.
        var isSameLetters = false
        /// One word chosen over two without the context model to weigh them (2026-11-14:
        /// "seemless" is "seamless" or "seem less" only with the sentence).
        var isUnweighedSplit = false
        /// How far (nats) it leads the next correction (infinity if it's the only one).
        var lead: Float = .infinity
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
        model: ChannelModel = .standard
    ) -> Decision? {
        let lower = typed.lowercased()
        let normalised = lower.replacingOccurrences(of: "’", with: "'")
        // A name mid-sentence is left alone unless it's a slip of a word the dictionary has
        // only capitalised ("Tuesdsy"); then only those count.
        let properOnly = !isCorrectableCasing(typed, atSentenceStart: atSentenceStart) && isCapitalized(typed)
        guard typed.count >= minimumLength, typed.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }),
              isCorrectableCasing(typed, atSentenceStart: atSentenceStart) || properOnly,
              !isUserWord(typed), !isUserWord(lower),
              let key = LexiconFormat.key(for: typed), !lexicons.isEmpty
        else { return nil }
        let typedIsWord = isKnown(normalised, in: lexicons)
        let slipsAllowed = !typedIsWord || isRareRealWord(normalised, lexicons: lexicons)
        let userWords = Set(userWordBoosts(lexicons).keys)

        var readings = [typedReading(typed, normalised: normalised, isWord: typedIsWord, lexicons: lexicons)]
        readings += editReadings(
            typed, key: key, normalised: normalised, lexicons: lexicons, properOnly: properOnly,
            isDemoted: isDemoted, model: model
        ).filter { reading in
            // A real word is only replaced through one slip or swap, or its apostrophe (2026-11-17,
            // "inly" → "only"; "inky" stays).
            let isApostrophe = reading.channel == model.apostropheCost || reading.channel == model.hyphenCost
            guard typedIsWord, !isApostrophe else { return true }
            return slipsAllowed && reading.channel >= model.typoPrior
                - Float(TypingSuggestions.neighbourSlipPenalty) * model.natsPerPenaltyPoint
        }
        if !properOnly, !typedIsWord {
            readings += splitReadings(
                lower, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted, model: model
            )
        }
        guard readings.count > 1 else { return nil }
        scoreLanguage(
            &readings, typedLength: typed.count, userWords: userWords, isUserWord: isUserWord,
            demotionPenalty: demotionPenalty, learnedUses: learnedUses,
            contextLogProbabilities: contextLogProbabilities,
            pairLogProbability: pairLogProbability, model: model
        )
        return decide(
            readings, typed: typed, key: key, typedIsWord: typedIsWord,
            hasContext: contextLogProbabilities != nil
        )
    }

    /// A real word is replaced through a slip only if it's rare (2026-11-17, 2026-11-22): below
    /// 120, or 160 for two letters ("ir" → "it"; "um" and "id" stay), and not the user's own.
    /// Its apostrophe can go in whatever its frequency, if the sentence wants it ("im").
    private static func isRareRealWord(_ normalised: String, lexicons: [Lexicon]) -> Bool {
        let limit = normalised.count == 2 ? twoLetterRealWordMaximumFrequency : realWordMaximumFrequency
        let frequency = lexicons.first?.lookup(normalised)
            .filter { $0.spelling.replacingOccurrences(of: "’", with: "'") == normalised }
            .map { Int($0.frequency) }.max()
        return (frequency ?? .max) < limit
            && !lexicons.dropFirst().contains(where: { isKnown(normalised, in: [$0]) })
    }

    /// The best reading other than the word as typed, and how sure it is.
    private static func decide(
        _ readings: [Reading], typed: String, key: [UInt8], typedIsWord: Bool, hasContext: Bool
    ) -> Decision? {
        let candidates = readings.filter { !$0.isTyped }
        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        let others = readings.filter { $0.text != best.text || $0.isTyped }.map(\.score)
        let logOdds = best.score - logSumExp(others)
        let text = best.words.count == 2 && !best.text.contains("-")
            ? casedLike(typed, best.words.map { $0 == "i" ? "I" : $0 }.joined(separator: " "))
            : casedLike(typed, best.text)
        let isSameLetters = LexiconFormat.key(for: best.text) == key
        let isContraction = isSameLetters && best.text.contains(where: { $0 == "'" || $0 == "’" })
        let runnerUp = candidates.filter { $0.text != best.text }.map(\.score).max()
        let isUnweighedSplit = !hasContext && best.words.count == 1
            && candidates.contains { $0.words.count == 2 && !$0.text.contains("-") }
        return Decision(
            text: text, logOdds: logOdds, typedIsWord: typedIsWord, isContraction: isContraction,
            isSameLetters: isSameLetters, isUnweighedSplit: isUnweighedSplit,
            lead: runnerUp.map { best.score - $0 } ?? .infinity
        )
    }

    /// The word as typed: kept, at no cost.
    private static func typedReading(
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

    /// Dictionary words one or two edits away (as `TypingSuggestions` finds them).
    private static func editReadings( // swiftlint:disable:this function_parameter_count
        _ typed: String, key: [UInt8], normalised: String, lexicons: [Lexicon], properOnly: Bool,
        isDemoted: (String) -> Bool, model: ChannelModel
    ) -> [Reading] {
        let isShort = typed.count <= shortLength
        var found = TypingSuggestions.correctionCandidates(for: key, lexicons: lexicons, slipsOnly: isShort)
        if !isShort, !found.contains(where: { $0.value.penalty > 0 && $0.key.lowercased() != normalised }) {
            found.merge(
                TypingSuggestions.correctionCandidates(for: key, lexicons: lexicons, addsSlipToEdit: true)
            ) { old, _ in old }
        }
        return found.compactMap { spelling, value in
            let plain = spelling.replacingOccurrences(of: "’", with: "'")
            guard plain != normalised, !isDemoted(spelling) else { return nil }
            let proper = isProperNoun(spelling, in: lexicons)
            if properOnly ? !proper : !(spelling == spelling.lowercased() || proper
                || LexiconFormat.key(for: spelling) == key)
            {
                return nil
            }
            // The same letters only for an apostrophe or a hyphen ("dont" → "don't", "xray" →
            // "x-ray"), never capitals or periods alone ("ok" isn't "OK", "pm" isn't "P.M.").
            if value.penalty == 0, !spelling.contains(where: { $0 == "'" || $0 == "’" || $0 == "-" }) {
                return nil
            }
            // Two-letter words only become very common words ("tk" → "to"), never "jk" → "mk".
            if isShort, value.frequency < Int(shortMinimumScore) {
                return nil
            }
            // The same letters with an apostrophe ("dont" → "don't") or a hyphen ("xray" → "x-ray").
            let channel = value.penalty == 0
                ? (spelling.contains("-") ? model.hyphenCost : model.apostropheCost)
                : model.typoPrior - Float(value.penalty) * model.natsPerPenaltyPoint
            return Reading(text: spelling, words: [spelling], channel: channel, frequencies: [Float(value.frequency)])
        }
    }

    /// Two words: joined up, or a letter by the space bar for the space.
    private static func splitReadings(
        _ lower: String, lexicons: [Lexicon], isUserWord: (String) -> Bool, isDemoted: (String) -> Bool,
        model: ChannelModel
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
            let found = lexicons.flatMap { $0.lookup(word) }.filter { $0.spelling.lowercased() == word }
            guard let best = found.map({ Float($0.frequency) }).max() else { return nil }
            // Two-letter words only if very common ("is", "to", "my"), not "nb" in "airbnb".
            return word.count == 2 && best < shortMinimumScore ? nil : best
        }
        // Only into common words (each side at least `splitMinimumFrequency`): "ofcquokka" stays.
        return splits(of: Array(lower), frequency: frequency).filter { split in
            min(frequency(split.left) ?? 0, frequency(split.right) ?? 0) >= splitMinimumFrequency
                || isUserWord(split.left) || isUserWord(split.right)
        }.map { split in
            Reading(
                text: split.left + " " + split.right, words: [split.left, split.right],
                channel: split.isSlip ? model.spaceSlipCost : model.joinCost,
                frequencies: [frequency(split.left) ?? 0, frequency(split.right) ?? 0]
            )
        }
    }

    /// log P(reading | sentence): the context model's when there is one, else the dictionary
    /// frequency's; the user's own words and uses on top; the word as typed, if unknown, as
    /// likely as an unknown word of its length.
    private static func scoreLanguage( // swiftlint:disable:this function_parameter_count
        _ readings: inout [Reading], typedLength: Int, userWords: Set<String>, isUserWord: (String) -> Bool,
        demotionPenalty: (String) -> Float, learnedUses: (String) -> Int,
        contextLogProbabilities: (([String]) -> [Float]?)?,
        pairLogProbability: ((String, String) -> Float?)?, model: ChannelModel
    ) {
        func fromFrequency(_ frequency: Float) -> Float {
            model.topWordLogProbability - (255 - frequency) / model.pointsPerNat
        }
        // The context model has no hyphenated words: "built-in" scores as "built" then "in".
        for index in readings.indices where readings[index].words.count == 1 && readings[index].text.contains("-") {
            let parts = readings[index].text.lowercased().split(separator: "-").map(String.init)
            if parts.count == 2 {
                readings[index].words = parts
                readings[index].frequencies.append(0)
            }
        }
        let firstWords = readings.map { $0.words[0] }
        let context = contextLogProbabilities?(firstWords).flatMap { $0.count == firstWords.count ? $0 : nil }
        for index in readings.indices {
            var reading = readings[index]
            if reading.isTyped, reading.frequencies[0] < 0 {
                let extra = Float(max(typedLength - 4, 0)) * model.unknownWordPerLetter
                reading.languageModel = typedLength <= 2 ? model.unknownTwoLetterWord : model.unknownWord + extra
                readings[index] = reading
                continue
            }
            var logProbability = context?[index] ?? fromFrequency(reading.frequencies[0])
            if reading.words.count == 2 {
                let isCompound = reading.text.contains("-")
                if let second = pairLogProbability?(reading.words[0], reading.words[1]), context != nil {
                    logProbability += second
                } else if !isCompound {
                    logProbability += fromFrequency(reading.frequencies[1])
                } else {
                    // Without the context model a compound is one word, at its own frequency.
                    logProbability = fromFrequency(reading.frequencies[0])
                }
            }
            // What the user has learned never lifts a split: the keyboard's own wrong splits were
            // learned as uses ("not mal", user report 2026-11-25), and much-used short words
            // carried splits past the one word ("to fay"). One-word readings (and hyphenated
            // compounds) get the user-word floor and the use bonus, as far as their least
            // familiar word goes.
            let isSplit = reading.words.count == 2 && !reading.text.contains("-")
            if !isSplit {
                if reading.words.allSatisfy({ userWords.contains($0) || isUserWord($0) }) {
                    logProbability = max(logProbability, model.userWord)
                }
                let uses = reading.words.map(learnedUses).min() ?? 0
                if uses > 0 {
                    logProbability += min(model.useWeight * log(1 + Float(uses)), model.maximumUseBonus)
                }
            }
            if !reading.isTyped {
                logProbability -= reading.words.map(demotionPenalty).reduce(0, +)
            }
            reading.languageModel = logProbability
            readings[index] = reading
        }
    }

    static func logSumExp(_ values: [Float]) -> Float {
        guard let top = values.max(), top > -.infinity else { return -.infinity }
        return top + log(values.reduce(0) { $0 + exp($1 - top) })
    }
}
