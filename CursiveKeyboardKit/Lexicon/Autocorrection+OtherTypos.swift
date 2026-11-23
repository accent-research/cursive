import Foundation

extension Autocorrection {
    /// Dictionary words rarer than this may be corrected as typos (`realWordCorrection`).
    static let realWordMaximumFrequency = 120
    /// How far a correction of a real word must lead it (frequency less the slip, plus
    /// `contextWeight` per nat of context).
    static let realWordLead: Float = 60
    /// Two-letter words (user report 2026-11-22: "ir" wasn't corrected to "it"): a rarer word
    /// than this, one slip from a very common one (`twoLetterRealWordMinimumScore`: "it", "in",
    /// "is", "or", "to" …), same lead with the sentence's say. Words that fit stay ("your id",
    /// "an ox", "is it ok").
    static let twoLetterRealWordMaximumFrequency = 160
    static let twoLetterRealWordMinimumScore = 200

    /// A rare dictionary word typed where a far likelier word is one slip away (user,
    /// 2026-11-17: "inly" for "only"). Only lowercase (or a sentence-start capital) words of
    /// 3+ letters in the main dictionary, not the user's own; the correction must be one
    /// neighbouring-key slip or a swap, lead the typed word by `realWordLead` with the
    /// sentence model's say, and lead the other such corrections by the step's margin.
    /// Needs the context model: without the sentence, a real word is left alone.
    /// (Seven parameters: the predicates can't go in a struct without escaping them.)
    static func realWordCorrection( // swiftlint:disable:this function_parameter_count
        _ typed: String,
        lexicons: [Lexicon],
        strength: CorrectionStrength,
        isUserWord: (String) -> Bool,
        isDemoted: (String) -> Bool,
        atSentenceStart: Bool,
        contextLogProbabilities: (([String]) -> [Float]?)?
    ) -> String? {
        let lower = typed.lowercased()
        guard typed.count >= 2, typed.allSatisfy(\.isLetter),
              isCorrectableCasing(typed, atSentenceStart: atSentenceStart),
              !isUserWord(typed), !isUserWord(lower), let main = lexicons.first,
              !lexicons.dropFirst().contains(where: { isKnown(lower, in: [$0]) }),
              let typedFrequency = main.lookup(lower).filter({ $0.spelling == lower }).map({ Int($0.frequency) }).max(),
              typedFrequency < (typed.count == 2 ? twoLetterRealWordMaximumFrequency : realWordMaximumFrequency),
              let key = LexiconFormat.key(for: lower), let contextLogProbabilities
        else { return nil }
        let candidates = TypingSuggestions.correctionScores(for: key, lexicons: [main], slipsOnly: true)
            .filter { spelling, score in
                spelling != lower && spelling == spelling.lowercased() && !isDemoted(spelling)
                    && score > typedFrequency && (typed.count > 2 || score >= twoLetterRealWordMinimumScore)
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
    ) -> SpaceSlip? {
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
        let splits = Self.splits(of: Array(lower), frequency: frequency)
        func weight(_ split: SlipSplit) -> Float {
            pairLogProbability?(split.left, split.right) ?? split.frequency
        }
        guard let best = splits.max(by: { weight($0) < weight($1) }) else { return nil }
        let words = [best.left, best.right].map { $0 == "i" ? "I" : $0 }
        return SpaceSlip(
            text: TypingSuggestions.cased(words.joined(separator: " "), like: typed),
            score: best.frequency, isSlip: best.isSlip
        )
    }
}

extension Autocorrection {
    /// Two words typed as one: joined up, or with a letter by the space bar in place of the
    /// space (`isSlip`), and how sure (`score`).
    /// One way to read a word as two.
    struct SlipSplit {
        var left: String
        var right: String
        var frequency: Float
        var isSlip: Bool
    }

    /// Every way to read `letters` as two words: joined up, or with a letter by the space bar
    /// standing for the space. `frequency` is nil for a word that can't be one of the two.
    private static func splits(of letters: [Character], frequency: (String) -> Float?) -> [SlipSplit] {
        var splits: [SlipSplit] = []
        for index in 1 ..< letters.count {
            // Joined up: the two words with nothing between them.
            let left = String(letters[..<index])
            if index <= letters.count - 2, let leftCount = frequency(left),
               let rightCount = frequency(String(letters[index...]))
            {
                splits.append(SlipSplit(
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
                splits.append(SlipSplit(
                    left: left, right: String(letters[(index + 1)...]),
                    frequency: min(leftCount, rightCount), isSlip: true
                ))
            }
        }
        return splits
    }

    struct SpaceSlip {
        let text: String
        let score: Float
        let isSlip: Bool
    }
}
