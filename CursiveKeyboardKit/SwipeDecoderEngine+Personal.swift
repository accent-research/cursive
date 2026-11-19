import Foundation

/// Learned-word boosts and demotions in swipe ranking, and the encoder call, split from
/// `SwipeDecoderEngine.swift`.
extension SwipeDecoderEngine {
    /// Learned-word boosts and demotion penalties.
    func applyPersonalAdjustments(to candidates: inout [CTCBeamSearch.Candidate]) {
        for index in candidates.indices {
            let uses = boostUses(of: candidates[index].spelling)
            if uses > 0 {
                candidates[index].score += Self.learnedBoost * log1p(Double(uses))
            }
            if let penalty = demotionPenalties[candidates[index].spelling] {
                candidates[index].score -= penalty
            }
        }
    }

    /// Uses that boost a candidate: its learned count (while learning is in use), and at
    /// least the new-word threshold for a personal-dictionary word.
    func boostUses(of spelling: String) -> Int {
        let learned = learnedWords?.count(of: spelling) ?? 0
        return personalWords.contains(spelling) ? max(learned, LearnedWords.newWordThreshold) : learned
    }

    struct KeyInputs {
        var centres: [Float]
        var mask: [Bool]
        var letterClass: [Int?]
    }

    typealias EncoderOutput = CursiveKeyboardKit.EncoderOutput

    /// The model itself. Call with `encoderLock` held.
    func runEncoder(_ features: [Float], _ inputs: KeyInputs) -> EncoderOutput? {
        encoder.run(features: features, centres: inputs.centres, used: inputs.mask)
    }
}

extension SwipeDecoderEngine {
    /// Replaces the personal dictionary's words and rebuilds its lexicon (a few thousand
    /// words at most: milliseconds). Call when the app has changed the list.
    public func setPersonalWords(_ words: [String]) {
        queue.sync { rebuildPersonalLexicon(words) }
    }

    func rebuildPersonalLexicon(_ words: [String]) {
        personalWords = Set(words)
        // Words the main lexicon already has are boosted there (`boostUses`); searching them
        // twice filled candidate slots with duplicates (device data, 2026-11-11).
        let missing = words.filter { !LearnedWords.isKnown($0, in: lexicon) }
        personalLexicon = missing.isEmpty ? nil : (try? LexiconBuilder.build(
            missing.map { LexiconBuilder.Word(spelling: $0, count: 1) },
            fixedFrequency: Self.personalWordFrequency
        ))
        .flatMap { Lexicon(data: $0) }
    }

    /// Rebuilds the small lexicon of learned new words. Call after learning changes which
    /// words pass `LearnedWords.newWordThreshold` (cheap: a few hundred words at most).
    public func refreshLearnedWords() {
        queue.sync { rebuildLearnedLexicon() }
    }

    func rebuildLearnedLexicon() {
        guard let learnedWords = storedLearnedWords else {
            learnedLexicon = nil
            return
        }
        let words = learnedWords.newWords(notIn: lexicon).map { LexiconBuilder.Word(spelling: $0, count: 1) }
        learnedLexicon = words.isEmpty ? nil : (try? LexiconBuilder.build(
            words,
            fixedFrequency: Self.learnedWordFrequency
        ))
        .flatMap { Lexicon(data: $0) }
    }
}
