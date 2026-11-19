import Foundation

/// Whether a tapped word, just finished with a space or punctuation, should be replaced by a
/// correction, and by which. Conservative on purpose: only words no dictionary knows, only
/// lowercase words (or a capital from a sentence start, so names and acronyms are left
/// alone), and only when one correction clearly beats the rest. The keyboard offers the
/// original back and undoes the correction on a backspace tap (see `docs/requirements.md`).
public nonisolated enum Autocorrection {
    /// Shorter words have too many plausible corrections.
    static let minimumLength = 2
    /// Two-letter words ("tk" for "to") are corrected only by one slip onto a neighbouring key
    /// or a swap, never by adding or dropping a letter, and only to a very common word that
    /// clearly wins: short tokens are often abbreviations or slang. The same at every
    /// `CorrectionStrength`.
    static let shortLength = 2
    static let shortMinimumScore: Float = 200
    static let shortMinimumMargin: Float = 40
    /// The frequency a word in the user's own lexicons (personal dictionary, learned and
    /// added words: every lexicon after the first) counts as when correcting: as common as a
    /// frequent dictionary word, so a typo of one is fixed like a typo of "people" (user,
    /// 2026-11-13: "lkngpeess" wasn't corrected to the added word "longpress").
    static let userWordFrequency = 200

    /// Score points per nat of a candidate's learned uses, ln(1 + uses), up to `maximumUseBonus`:
    /// how often the user writes a word is the best evidence of what they meant (user report
    /// 2026-11-17: "uo" stayed, "ui" with 6 uses counting the same as "up" with 66).
    static let useWeight: Float = 10
    static let maximumUseBonus: Float = 50

    static func useBonus(_ uses: Int) -> Float {
        uses > 0 ? min(useWeight * log(1 + Float(uses)), maximumUseBonus) : 0
    }

    /// Score points per nat of the context model's log-probability, when it has context.
    static let contextWeight: Float = 4
    /// How many of the best corrections the context model reranks.
    static let rerankCount = 4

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

    /// The best correction for `typed` and how sure it is, before any strength's thresholds
    /// apply; nil if `typed` isn't a candidate for correction at all or nothing comes near.
    struct Assessment: Equatable {
        /// Lowercase (or the dictionary's spelling with the typed letters, like "don't").
        var spelling: String
        /// Its score without context: frequency less the edit's penalty.
        var score: Float
        /// How far it leads the runner-up, after any context reranking (infinity if alone).
        var margin: Float
        var isShort: Bool
        /// Reached only by slips onto neighbouring keys or swapped letters (no added or
        /// dropped letters), which is how thumbs mistype.
        var isSlip = false
        /// Letters typed, for `lengthCredit`.
        var length = 0
    }

    /// How much a correction's lead over the runner-up beyond the step's minimum lowers the
    /// score it needs, point for point, up to this (user, 2026-11-17: "uo" wasn't "up", and
    /// rare words with nothing else near weren't corrected). A correction nothing else comes
    /// near (margin infinite) gets all of it.
    static let maximumLeadCredit: Float = 40
    /// Score points per letter typed beyond `lengthCreditFrom`: a longer word has more letters
    /// to slip on, and fewer words lie near it, so a match is likelier the word meant.
    static let lengthCreditPerLetter: Float = 10
    static let lengthCreditFrom = 6

    /// The score a correction can lack for its lead (see `maximumLeadCredit`).
    static func leadCredit(margin: Float, minimumMargin: Float) -> Float {
        min(max(margin - minimumMargin, 0), maximumLeadCredit)
    }

    /// The score a correction can lack for the length of the typed word.
    static func lengthCredit(_ length: Int) -> Float {
        Float(max(length - lengthCreditFrom, 0)) * lengthCreditPerLetter
    }

    /// The replacement for `typed`, cased like it, or nil to leave it.
    /// - Parameters:
    ///   - lexicons: the dictionary and the learned-word lexicon.
    ///   - strength: how sure a correction must be (`CorrectionStrength`).
    ///   - isUserWord: words the user has typed and kept, or added (never corrected).
    ///   - isDemoted: words the user asked to see less of (never a correction).
    ///   - learnedUses: how often the user has used a word (`useBonus`).
    ///   - atSentenceStart: a leading capital came from the sentence start, not a name.
    ///   - contextLogProbabilities: log P(word | sentence so far) for candidate words, or nil
    ///     without usable context.
    public static func correction(
        for typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength = .defaultValue,
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        learnedUses: (String) -> Int = { _ in 0 },
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)? = nil,
        pairLogProbability: ((String, String) -> Float?)? = nil
    ) -> String? {
        // A word the dictionaries have only as an acronym ("abd": ABD) is a typo of a word near
        // it, but on Balanced's evidence even when Eager: "lol" is no slip for "low".
        let lower = typed.lowercased()
        let strength = strength == .eager && isAcronymOnly(lower, in: lexicons) ? .balanced : strength
        if let contraction = missingApostrophe(
            typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities
        ) {
            return contraction
        }
        if isKnown(lower, in: lexicons) {
            guard strength.givesCredit else { return nil }
            return realWordCorrection(
                typed, lexicons: lexicons, strength: strength, isUserWord: isUserWord, isDemoted: isDemoted,
                atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities
            )
        }
        let raw = assess(
            typed, lexicons: lexicons, isUserWord: isUserWord, isDemoted: isDemoted, learnedUses: learnedUses,
            atSentenceStart: atSentenceStart, contextLogProbabilities: contextLogProbabilities
        )
        let accepted = raw.flatMap { strength.accepts($0) ? $0 : nil }
        // A letter tapped for the space bar, or two words typed joined.
        let slip = spaceSlip(
            typed,
            lexicons: lexicons,
            isUserWord: isUserWord,
            isDemoted: isDemoted,
            atSentenceStart: atSentenceStart,
            pairLogProbability: pairLogProbability
        )
        .flatMap { $0.score >= strength.minimumScore ? $0 : nil }
        guard let slip else {
            return accepted.map { TypingSuggestions.cased($0.spelling, like: typed) }
        }
        guard let near = raw else { return slip.text }
        // The same letters as typed, only punctuation added ("builtin" → "built-in"): that's the
        // word, not two.
        if LexiconFormat.key(for: near.spelling) == LexiconFormat.key(for: typed) {
            return TypingSuggestions.cased(near.spelling, like: typed)
        }
        // Both two words and one ("seemless": "seem less" or "seamless"; "forthe": "for the"
        // or "forth"; user, 2026-11-14). The sentence decides: the two words against the one
        // by the context model, a clear winner taken. Without the model, or no clear winner:
        // the one word if it was sure enough on its own, otherwise nothing.
        let words = slip.text.lowercased().split(separator: " ").map(String.init)
        if words.count == 2, let pairLogProbability, let contextLogProbabilities,
           let pair = pairLogProbability(words[0], words[1]),
           let singles = contextLogProbabilities([words[0], near.spelling]), singles.count == 2
        {
            let split = singles[0] + pair
            let single = singles[1]
            if split > single + Self.splitDecisionMargin {
                return slip.text
            }
            if single > split + Self.splitDecisionMargin {
                return TypingSuggestions.cased(near.spelling, like: typed)
            }
            return nil
        }
        // No model to weigh the two words against the one: the one only if sure enough on the
        // plain thresholds ("seemless" is left as typed).
        return strength.accepts(near, allowingCredit: false) ? TypingSuggestions.cased(near.spelling, like: typed) : nil
    }

    /// Dictionary words rarer than this may be corrected as typos (`realWordCorrection`).
    static let realWordMaximumFrequency = 120
    /// How far a correction of a real word must lead it (frequency less the slip, plus
    /// `contextWeight` per nat of context).
    static let realWordLead: Float = 60

    /// A rare dictionary word typed where a far likelier word is one slip away (user,
    /// 2026-11-17: "inly" for "only"). Only lowercase (or a sentence-start capital) words of
    /// 3+ letters in the main dictionary, not the user's own; the correction must be one
    /// neighbouring-key slip or a swap, lead the typed word by `realWordLead` with the
    /// sentence model's say, and lead the other such corrections by the step's margin.
    /// Needs the context model: without the sentence, a real word is left alone.
    static func realWordCorrection(
        _ typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?
    ) -> String? {
        let lower = typed.lowercased()
        guard typed.count >= 3, typed.allSatisfy(\.isLetter),
              isCorrectableCasing(typed, atSentenceStart: atSentenceStart),
              !isUserWord(typed), !isUserWord(lower), let main = lexicons.first,
              !lexicons.dropFirst().contains(where: { isKnown(lower, in: [$0]) }),
              let typedFrequency = main.lookup(lower).filter({ $0.spelling == lower }).map({ Int($0.frequency) }).max(),
              typedFrequency < realWordMaximumFrequency,
              let key = LexiconFormat.key(for: lower), let contextLogProbabilities
        else { return nil }
        let candidates = TypingSuggestions.correctionScores(for: key, lexicons: [main], slipsOnly: true)
            .filter { spelling, score in
                spelling != lower && spelling == spelling.lowercased() && !isDemoted(spelling)
                    && score > typedFrequency
            }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(rerankCount)
        guard !candidates.isEmpty,
              let logProbs = contextLogProbabilities([lower] + candidates.map(\.key)),
              logProbs.count == candidates.count + 1
        else { return nil }
        let typedScore = Float(typedFrequency) + contextWeight * logProbs[0]
        let scored = zip(candidates, logProbs.dropFirst())
            .map { (spelling: $0.key, score: Float($0.value) + contextWeight * $1) }
            .sorted { $0.score > $1.score }
        let best = scored[0]
        let runnerUp = scored.count > 1 ? scored[1].score : -.infinity
        guard best.score - typedScore >= realWordLead, best.score - runnerUp >= strength.minimumMargin else {
            return nil
        }
        return TypingSuggestions.cased(best.spelling, like: typed)
    }

    /// How far (frequency points, plus `contextWeight` per nat of context) a contraction must
    /// lead the word typed for its apostrophe to go in when the typed word is a word too.
    static let contractionLead: Float = 30

    /// A contraction typed without its apostrophe (user, 2026-11-14): "thats" → "that's",
    /// "hes" → "he's"; and where the letters are a word too, only if the contraction is far
    /// more likely there: "im" → "I'm", "cant" → "can't", "wont" → "won't", but not "its",
    /// "were", "ill" or "lets". Nil otherwise.
    static func missingApostrophe(
        _ typed: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)? = nil
    ) -> String? {
        let lower = typed.lowercased()
        guard typed.count >= 2, typed.allSatisfy(\.isLetter), isCorrectableCasing(
                  typed,
                  atSentenceStart: atSentenceStart
              ),
              !isUserWord(typed), !isUserWord(lower)
        else { return nil }
        let entries = lexicons.flatMap { $0.lookup(lower) }
        let contractions = entries.filter { entry in
            let spelling = entry.spelling
            return (spelling.contains("'") || spelling.contains("’"))
                && spelling.filter { $0 != "'" && $0 != "’" }.lowercased() == lower
                && (spelling == spelling.lowercased() || spelling.hasPrefix("I'") || spelling.hasPrefix("I’"))
                && !isDemoted(spelling)
        }
        guard let best = contractions.max(by: { $0.frequency < $1.frequency }) else { return nil }
        let plain = entries.filter { $0.spelling.lowercased() == lower && !isAcronym($0.spelling, typed: lower) }
            .map { Int($0.frequency) }.max()
        if let plain {
            var lead = Float(Int(best.frequency) - plain)
            if let probabilities = contextLogProbabilities?([best.spelling, lower]), probabilities.count == 2 {
                lead += contextWeight * (probabilities[0] - probabilities[1])
            }
            guard lead >= contractionLead else { return nil }
        }
        return TypingSuggestions.cased(best.spelling, like: typed)
    }

    /// Nats by which two words must beat one word (or the reverse) for a split to be decided.
    static let splitDecisionMargin: Float = 1

    /// The letters on the row above the space bar, which a thumb aiming for it hits.
    static var spaceBarNeighbours: Set<Character> {
        TypingLayout.current.spaceBarNeighbours
    }

    /// A letter tapped instead of the space bar between two words (user, 2026-11-13):
    /// "hellonworld" → "hello world", "ofcthe" → "of the". The letter must be one above the
    /// space bar and both sides must be words, each at least two letters except "a" and "I".
    /// `score` is the less common side's frequency (0–255; a user's own word counts as 255),
    /// so a split is only made into common words.
    ///
    /// Two words typed joined up are split too ("ofwhat" → "of what"; user, 2026-11-14):
    /// real compounds ("nevermind") are in the dictionary and never get here, so an unknown
    /// join is a missed space. Every split is weighed, with and without a slip, so a join
    /// isn't read as a slip that drops a letter ("never ind", "next loud").
    /// With `pairLogProbability` (log P(second word | first word), from the context model)
    /// they're weighed by how likely the two words are together ("it is" over "it bis");
    /// without it by their frequencies. Nil if `typed` is a known word, not correctable
    /// casing, or nothing fits.
    static func spaceSlip(
        _ typed: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        atSentenceStart: Bool,
        pairLogProbability: ((String, String) -> Float?)? = nil
    ) -> (text: String, score: Float, isSlip: Bool)? {
        let lower = typed.lowercased()
        guard typed.count >= 4, typed.allSatisfy(\.isLetter),
              isCorrectableCasing(typed, atSentenceStart: atSentenceStart),
              !isUserWord(typed), !isUserWord(lower), !isKnown(lower, in: lexicons)
        else { return nil }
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
        let letters = Array(lower)
        struct Split {
            var left: String
            var right: String
            var frequency: Float
            var isSlip: Bool
        }
        var splits: [Split] = []
        for index in 1 ..< letters.count {
            // Joined up: the two words with nothing between them.
            let left = String(letters[..<index])
            if index <= letters.count - 2, let leftCount = frequency(left),
               let rightCount = frequency(String(letters[index...]))
            {
                splits.append(Split(
                    left: left,
                    right: String(letters[index...]),
                    frequency: min(leftCount, rightCount),
                    isSlip: false
                ))
            }
            // A slip: the letter at `index` stood for the space.
            if index < letters.count - 1, spaceBarNeighbours.contains(letters[index]),
               let leftCount = frequency(left), let rightCount = frequency(String(letters[(index + 1)...]))
            {
                splits.append(Split(
                    left: left, right: String(letters[(index + 1)...]),
                    frequency: min(leftCount, rightCount), isSlip: true
                ))
            }
        }
        func weight(_ split: Split) -> Float {
            pairLogProbability?(split.left, split.right) ?? split.frequency
        }
        guard let best = splits.max(by: { weight($0) < weight($1) }) else { return nil }
        let words = [best.left, best.right].map { $0 == "i" ? "I" : $0 }
        return (TypingSuggestions.cased(words.joined(separator: " "), like: typed), best.frequency, best.isSlip)
    }

    static func assess(
        _ typed: String,
        lexicons: [Lexicon],
        isUserWord: (String) -> Bool = { _ in false },
        isDemoted: (String) -> Bool = { _ in false },
        learnedUses: (String) -> Int = { _ in 0 },
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)? = nil
    ) -> Assessment? {
        guard typed.count >= minimumLength, typed.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }),
              isCorrectableCasing(typed, atSentenceStart: atSentenceStart),
              let key = LexiconFormat.key(for: typed), !lexicons.isEmpty
        else { return nil }
        let lower = typed.lowercased()
        let normalised = lower.replacingOccurrences(of: "’", with: "'")
        guard !isUserWord(typed), !isUserWord(lower), !isKnown(normalised, in: lexicons) else { return nil }

        // Lowercase spellings only, except ones with the typed letters ("dont" → "don't").
        // Hyphenated words count (user, 2026-11-14: "builtin" should become "built-in"; it
        // was left as typed since 2026-11-11, then split into "built in").
        let isShort = typed.count <= shortLength
        let userBoost = userWordBoosts(lexicons)
        // A letter added or dropped plus a slip only when nothing is one edit away: it's
        // thousands more lookups (about 10 ms for a long word).
        var near = TypingSuggestions.correctionScores(for: key, lexicons: lexicons, slipsOnly: isShort)
        if near.isEmpty, !isShort {
            near = TypingSuggestions.correctionScores(for: key, lexicons: lexicons, addsSlipToEdit: true)
        }
        var scored = near
            .reduce(into: [String: Int]()) { result, item in
                result[item.key] = item.value + (userBoost[item.key] ?? 0)
            }
            .filter { spelling, _ in
                spelling != normalised && !isDemoted(spelling)
                    && (spelling == spelling.lowercased() || LexiconFormat.key(for: spelling) == key)
            }.map { (spelling: $0.key, score: Float($0.value) + useBonus(learnedUses($0.key))) }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.spelling < $1.spelling }
        guard !scored.isEmpty else { return nil }

        let raw = Dictionary(uniqueKeysWithValues: scored.map { ($0.spelling, $0.score) })
        let top = Array(scored.prefix(rerankCount))
        if let logProbs = contextLogProbabilities?(top.map(\.spelling)), logProbs.count == top.count {
            for index in top.indices {
                scored[index].score += contextWeight * logProbs[index]
            }
            scored[..<top.count].sort { $0.score != $1.score ? $0.score > $1.score : $0.spelling < $1.spelling }
            // Anything below the reranked ones had no context score: compare with the top only.
            scored = Array(scored.prefix(top.count))
        }
        let best = scored[0]
        guard let bestRaw = raw[best.spelling] else { return nil }
        let margin = scored.count > 1 ? best.score - scored[1].score : .infinity
        let slips = TypingSuggestions.slipScores(for: key, lexicons: lexicons)
        let bonus = useBonus(learnedUses(best.spelling))
        let isSlip = slips[best.spelling]
            .map { Float($0 + (userBoost[best.spelling] ?? 0)) + bonus >= bestRaw } ?? false
        return Assessment(
            spelling: best.spelling, score: bestRaw, margin: margin, isShort: isShort, isSlip: isSlip,
            length: typed.count
        )
    }

    /// For words only in the user's lexicons (every lexicon after the first), how much to add
    /// to their frequency to reach `userWordFrequency`.
    static func userWordBoosts(_ lexicons: [Lexicon]) -> [String: Int] {
        guard lexicons.count > 1 else { return [:] }
        var boosts: [String: Int] = [:]
        for lexicon in lexicons.dropFirst() {
            for entry in lexicon.allEntries() where !isKnown(entry.spelling.lowercased(), in: [lexicons[0]]) {
                boosts[entry.spelling] = max(boosts[entry.spelling] ?? 0, userWordFrequency - Int(entry.frequency))
            }
        }
        return boosts
    }

    /// Lowercase, or capitalised at a sentence start. Not names mid-sentence, acronyms or
    /// mixed case ("iPhone").
    static func isCorrectableCasing(_ typed: String, atSentenceStart: Bool) -> Bool {
        if typed == typed.lowercased() {
            return true
        }
        guard atSentenceStart, let first = typed.first, first.isUppercase else { return false }
        return typed.dropFirst() == typed.dropFirst().lowercased()
    }

    /// In a dictionary as typed (lowercase), so rare real words are kept.
    /// Whether the dictionaries have the word. An acronym alone doesn't make its lowercase
    /// spelling a word (user report, 2026-11-14: "abd" wasn't corrected to "and" because of
    /// "ABD"); typed lowercase, it's a typo of a word unless nothing better is near.
    static func isKnown(_ lower: String, in lexicons: [Lexicon]) -> Bool {
        lexicons.contains { lexicon in
            lexicon.lookup(lower)
                .contains { $0.spelling.lowercased() == lower && !isAcronym($0.spelling, typed: lower) }
        }
    }

    /// The dictionaries have `lower` in capitals only ("LOL", "ABD").
    static func isAcronymOnly(_ lower: String, in lexicons: [Lexicon]) -> Bool {
        let entries = lexicons.flatMap { $0.lookup(lower) }.filter { $0.spelling.lowercased() == lower }
        return !entries.isEmpty && entries.allSatisfy { isAcronym($0.spelling, typed: lower) }
    }

    private static func isAcronym(_ spelling: String, typed: String) -> Bool {
        spelling.count > 1 && spelling == spelling.uppercased() && spelling != typed
    }
}

/// How sure an automatic correction must be: one choice in the app instead of separate
/// thresholds (`docs/design-notes.md` item 8). The correction's score (dictionary frequency
/// 0–255 less the edit's penalty; see `TypingSuggestions`) must reach `minimumScore`, so rare
/// words are never forced on the user, and lead the runner-up by `minimumMargin` (42 points ≈
/// ten times as frequent). Calibrated on the real dictionary (2026-11-12, `docs/decisions.md`).
public extension CorrectionStrength {
    var minimumScore: Float {
        switch self {
        case .cautious, .balanced: 120
        case .eager: 100
        }
    }

    var minimumMargin: Float {
        switch self {
        case .cautious: 30
        case .balanced: 15
        case .eager: 5
        }
    }

    /// For a word reached only by thumb slips (`Assessment.isSlip`) that clearly leads: a
    /// lower score is enough, so less common words are fixed too ("oftrntimes" → "oftentimes",
    /// "boticinf" → "noticing"; user, 2026-11-13). The lead must be large, since it's what
    /// keeps slang ("omw", "rn") from being forced into a word.
    var slipMinimumScore: Float {
        switch self {
        case .cautious: 100
        case .balanced: 80
        case .eager: 60
        }
    }

    var slipMinimumMargin: Float {
        switch self {
        case .cautious: 40
        case .balanced: 30
        case .eager: 20
        }
    }

    /// Whether a lead and a long word lower the score needed (`accepts`): from Balanced up;
    /// Cautious keeps the calibration of 2026-11-12.
    var givesCredit: Bool {
        self != .cautious
    }

    /// A correction must lead the runner-up by the step's margin and reach its score. From
    /// Balanced (`givesCredit`), a lead beyond that margin and a long typed word lower the
    /// score needed (`leadCredit`, `lengthCredit`; user, 2026-11-17: rare words with nothing
    /// else near weren't corrected), but it must stay above zero (likelier than its edits
    /// cost). For two-letter words only a slip's lead counts ("uo" → "up", but "tv" stays).
    /// `allowingCredit: false` asks for the plain thresholds.
    internal func accepts(_ assessment: Autocorrection.Assessment, allowingCredit: Bool = true) -> Bool {
        let score = assessment.score
        let margin = assessment.margin
        let credits = allowingCredit && givesCredit
        guard score > 0 else { return false }
        if assessment.isShort {
            let minimumMargin = Autocorrection.shortMinimumMargin
            let lead = credits && assessment.isSlip
                ? Autocorrection.leadCredit(margin: margin, minimumMargin: minimumMargin) : 0
            return margin >= minimumMargin && score + lead >= Autocorrection.shortMinimumScore
        }
        let credit = credits
            ? Autocorrection.leadCredit(margin: margin, minimumMargin: minimumMargin)
            + Autocorrection.lengthCredit(assessment.length)
            : 0
        if margin >= minimumMargin, score + credit >= minimumScore {
            return true
        }
        // Thumb slips already need less: no credit on top.
        return assessment.isSlip && score >= slipMinimumScore && margin >= slipMinimumMargin
    }
}
