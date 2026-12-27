import CursiveKeyboardKit
import UIKit

/// Automatic correction of tapped words (see `Autocorrection`), offered back in the bar and
/// undone by a backspace tap right after it.
extension KeyboardViewController {
    /// A correction just made: `original` was replaced by `replacement`, then `separator`
    /// (a space or punctuation) was typed.
    struct LastCorrection: Equatable {
        var original: String
        var replacement: String
        var separator: String
    }

    /// Punctuation that finishes a word and triggers a correction (not hyphens, slashes and
    /// the like, which join words and names).
    static let correctingPunctuation: Set<String> = [
        ".", ",", "!", "?", ";", ":", ")", "\"", "”",
        "،", "؛", "؟", "۔", "։", "՞", "՜", "՛", "·",
    ]

    /// On in the app, the field allows it, and nothing private is going on.
    var isAutocorrectActive: Bool {
        keyboardView.settings.autocorrectEnabled && !isPrivateModeOn && !isFieldBlind
            && !activeLanguage.usesComposition
            && activeLanguage.usesWordSpaces
            && textDocumentProxy.autocorrectionType != .no
    }

    /// The last correction, if the text still ends with it.
    var currentCorrection: LastCorrection? {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard let lastCorrection, before.hasSuffix(lastCorrection.replacement + lastCorrection.separator)
        else { return nil }
        return lastCorrection
    }

    /// The correction part of a key tap, before the key's own text goes in: a backspace tap
    /// right after a correction undoes it (`undid`, and the tap is used up); a space or
    /// punctuation may correct the tapped word before the cursor (`correction`, to record as
    /// `lastCorrection` once the key's text is in). Shift and layer keys leave it be.
    func handleCorrection(for action: KeyAction) -> (undid: Bool, correction: LastCorrection?) {
        let current = currentCorrection
        switch action {
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard, .emoji:
            return (false, nil)
        case .backspace:
            lastCorrection = nil
            guard let current else { return (false, nil) }
            undoCorrection(current, keepSeparator: false)
            return (true, nil)
        case .space:
            lastCorrection = nil
            return (false, correctFinishedWord(before: " "))
        case let .character(char):
            lastCorrection = nil
            return (false, Self.correctingPunctuation.contains(char) ? correctFinishedWord(before: char) : nil)
        case .returnKey:
            // Like the system keyboard: the last word of a line is corrected too.
            lastCorrection = nil
            return (false, correctFinishedWord(before: "\n"))
        case .tab:
            lastCorrection = nil
            return (false, nil)
        }
    }

    /// The finished word's own correction, then (in the background) another look at the word
    /// before it, if that one was left as typed.
    private func correctFinishedWord(before separator: String) -> LastCorrection? {
        let previous = takeUncorrectedWord()
        let result = autocorrectWordResult(before: separator)
        scheduleRetroactiveCorrection(
            of: previous,
            nextTapContext: result.nextTapContext,
            nextAtSentenceStart: result.nextAtSentenceStart
        )
        return result.correction
    }

    private struct AutocorrectTurn {
        var correction: LastCorrection?
        var nextTapContext: TapContext?
        var nextAtSentenceStart: Bool = false
    }

    /// Called as `separator` is typed, before it's inserted: replaces the tapped word before
    /// the cursor with a confident correction. Returns what was done, to be recorded as
    /// `lastCorrection` once the separator is in.
    func autocorrectWord(before separator: String) -> LastCorrection? {
        autocorrectWordResult(before: separator).correction
    }

    private func autocorrectWordResult(before separator: String) -> AutocorrectTurn {
        if let early = preAutocorrectFix(before: separator) {
            keyboardView.clearWordTaps()
            return AutocorrectTurn(correction: early)
        }
        guard isAutocorrectActive, let decoder = decoderEngine else {
            keyboardView.clearWordTaps()
            return AutocorrectTurn()
        }
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        guard before.last?.isLetter == true, !wordContinuesPastCursor,
              let finished = FinishedWord(textBeforeCursor: before), before.hasSuffix(finished.word),
              !keptOriginals.contains(finished.word.lowercased())
        else {
            keyboardView.clearWordTaps()
            return AutocorrectTurn()
        }
        let typed = finished.word, stem = String(before.dropLast(typed.count))
        let spaceTap = separator == " " ? keyboardView.takeLastSpaceTap() : nil
        let taps = takeCalibratedTapContext(for: typed, stem: stem), context = SwipeContext.words(before: stem)
        let learned = learnedWords, active = isLearningActive, suggestedLess = manualSuggestedLessWords
        let supplementary = supplementaryLexicon, penalties = active ? learnedWords.rejectionPenalties() : [:]
        let endsSentence = !isSensitiveField && !context.isEmpty && PunctuationSpacing.endsSentence(before + separator)
        let scorers = Self.contextScores(decoder, after: context, endsSentence: endsSentence)
        guard let replacement = Autocorrection.correction(
            for: typed, lexicons: decoder.lexiconsForTyping, strength: keyboardView.settings.correctionStrength,
            isUserWord: { learned.count(of: $0) >= LearnedWords.newWordThreshold || supplementary.containsWord($0) },
            isDemoted: { suggestedLess.contains($0) }, demotionPenalty: { Float(penalties[$0] ?? 0) },
            learnedUses: { active ? learned.count(of: $0) : 0 },
            atSentenceStart: finished.atSentenceStart, contextLogProbabilities: scorers.words,
            pairLogProbability: scorers.pair, pairUpperBound: scorers.pairBound,
            endLogProbability: scorers.end, tapContext: taps.calibrated, language: activeLanguage
        ) else {
            return recordUncorrectedTurn(
                typed: typed, stem: stem, finished: finished, context: context,
                taps: taps, spaceTap: spaceTap, lexicons: decoder.lexiconsForTyping
            )
        }
        return commitAutocorrection(
            typed: typed, replacement: replacement, stem: stem, separator: separator,
            finished: finished, taps: taps, lexicons: decoder.lexiconsForTyping
        )
    }

    private func commitAutocorrection( // swiftlint:disable:this function_parameter_count
        typed: String,
        replacement: String,
        stem: String,
        separator: String,
        finished: FinishedWord,
        taps: (raw: TapContext?, calibrated: TapContext?),
        lexicons: [Lexicon]
    ) -> AutocorrectTurn {
        stagePendingTouchTurn(word: replacement, raw: taps.raw, lexicons: lexicons, corrected: true)
        for _ in 0 ..< typed.count {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(replacement)
        let turn = capitalizePrecedingProperNounPhrase(
            stem: stem, typed: typed, replacement: replacement, separator: separator
        )
        return AutocorrectTurn(
            correction: turn, nextTapContext: taps.calibrated, nextAtSentenceStart: finished.atSentenceStart
        )
    }

    private func recordUncorrectedTurn( // swiftlint:disable:this function_parameter_count
        typed: String,
        stem: String,
        finished: FinishedWord,
        context: [String],
        taps: (raw: TapContext?, calibrated: TapContext?),
        spaceTap: (point: TapPoint, keyCentres: [TapPoint])?,
        lexicons: [Lexicon]
    ) -> AutocorrectTurn {
        stagePendingTouchTurn(word: typed, raw: taps.raw, lexicons: lexicons, corrected: false)
        uncorrectedWord = .init(
            word: typed, before: stem, atSentenceStart: finished.atSentenceStart, context: context,
            tapContext: taps.calibrated, spaceTapPoint: spaceTap?.point, spaceKeyCentres: spaceTap?.keyCentres
        )
        return AutocorrectTurn(nextTapContext: taps.calibrated, nextAtSentenceStart: finished.atSentenceStart)
    }

    private func takeCalibratedTapContext(
        for typed: String, stem: String
    ) -> (raw: TapContext?, calibrated: TapContext?) {
        confirmPendingTouchTurn(stemBeforeCurrentWord: stem)
        let raw = keyboardView.takeWordTapContext(for: typed)
        let calibrated = raw.map { isTouchCalibrationActive ? touchCalibration.calibrated($0) : $0 }
        return (raw, calibrated)
    }

    private func stagePendingTouchTurn(
        word: String, raw: TapContext?, lexicons: [Lexicon], corrected: Bool
    ) {
        guard isTouchCalibrationActive, let raw, !word.isEmpty, !word.contains(" ") else {
            pendingTouchTurn = nil
            return
        }
        if !corrected {
            let known = lexicons.contains { LearnedWords.isKnown(word, in: $0) } || learnedWords.count(of: word) > 0
            guard known else {
                pendingTouchTurn = nil
                return
            }
        }
        pendingTouchTurn = PendingTouchTurn(word: word, tapContext: raw)
    }

    private func preAutocorrectFix(before separator: String) -> LastCorrection? {
        if let expansion = expandTextReplacement(before: separator) {
            return expansion
        }
        if let pronoun = capitalizePronoun(before: separator) {
            return pronoun
        }
        guard isAutocorrectActive, allowsPronounFix, let decoder = decoderEngine else { return nil }
        return fixProperNounCapitals(before: separator, lexicons: decoder.lexiconsForTyping)
    }

    private struct ContextScorers {
        var words: (([String]) -> [Float]?)?
        var pair: ((String, String) -> Float?)?
        var pairBound: ((String, String) -> (upper: Float, fallback: Float)?)?
        var end: (([String]) -> Float?)?
    }

    /// The context model's scores for candidate words after `context` (blended with the phrase
    /// table), and for a split's second word after its first. Nil without a context model.
    private static func contextScores(
        _ decoder: SwipeDecoderEngine, after context: [String], endsSentence: Bool = false
    ) -> ContextScorers {
        guard let model = decoder.contextModel else { return ContextScorers() }
        let phrases = decoder.phraseTable
        let session = decoder.sessionCache
        let unigrams = decoder.unigramTable
        let words: ([String]) -> [Float]? = { words in
            guard let base = model.contextualLogProbabilities(of: words, after: context) else { return nil }
            guard !phrases.isEmpty || !session.isEmpty else { return base }
            let priors = model.unigramLogProbabilities(of: words)
            let withPhrases = phrases.blend(base, of: words, after: context) { index in
                priors[index] == nil && !unigrams.contains(words[index]) && !session.contains(words[index])
            }
            return session.blend(
                withPhrases, of: words, after: context, unigramLogProbabilities: priors,
                knownInUnigrams: { unigrams.contains($0) }
            )
        }
        // Learned pairs aren't blended into two-word splits (2026-11-25, `docs/decisions.md`):
        // a wrong split learned earlier ("not mal") must not lift the split past the one word.
        let pair: (String, String) -> Float? = { first, second in
            model.contextualLogProbabilities(of: [second], after: context + [first])?.first
        }
        let pairBound: (String, String) -> (upper: Float, fallback: Float)? = { first, second in
            model.fastUpperBoundLogProbability(of: second, after: context + [first])
        }
        let end: (([String]) -> Float?)? = endsSentence && !context.isEmpty
            ? { words in model.endOfSentenceLogProbability(after: context + words) }
            : nil
        return ContextScorers(words: words, pair: pair, pairBound: pairBound, end: end)
    }

    /// "i" → "I" (and "i'm" → "I'm", …) as the word is finished, as part of automatic
    /// capitalisation rather than typo correction: it applies with "Correct typos
    /// automatically" off, but not where the field turns capitalisation off, nor in sensitive
    /// fields (addresses, usernames). Undone like a correction.
    func capitalizePronoun(before separator: String) -> LastCorrection? {
        let proxy = textDocumentProxy
        guard activeLanguage.isEnglish, allowsPronounFix else { return nil }
        let before = proxy.documentContextBeforeInput ?? ""
        guard !wordContinuesPastCursor else { return nil }
        let typed = String(before.reversed().prefix(while: FinishedWord.isWordCharacter).reversed())
        guard let replacement = Autocorrection.capitalizedPronoun(typed), !keptOriginals.contains(typed.lowercased()),
              !keepsOwnCasing(typed)
        else { return nil }
        if keptLowercaseAt == before {
            keptLowercaseBeingFinished = true
            return nil
        }
        for _ in 0 ..< typed.count {
            proxy.deleteBackward()
        }
        proxy.insertText(replacement)
        return LastCorrection(original: typed, replacement: replacement, separator: separator)
    }

    /// Fields where "i" becomes "I": any that capitalises or corrects, like Apple's keyboard
    /// (user report 2026-11-14: not in Safari, whose search fields and many web fields turn
    /// capitalisation off but leave correction on). Never in passwords, codes, user names, web
    /// or email addresses, or number fields. Nothing is learned here, so search fields qualify.
    var allowsPronounFix: Bool {
        let proxy = textDocumentProxy
        guard proxy.isSecureTextEntry != true else { return false }
        switch proxy.keyboardType ?? .default {
        case .emailAddress, .URL, .numberPad, .phonePad, .numbersAndPunctuation, .decimalPad,
             .namePhonePad, .asciiCapableNumberPad:
            return false
        default:
            break
        }
        let excluded: Set<UITextContentType> = [
            .oneTimeCode, .creditCardNumber, .creditCardSecurityCode, .username, .password,
            .newPassword, .emailAddress, .URL,
        ]
        let contentType: UITextContentType? = proxy.textContentType ?? nil
        if let contentType, excluded.contains(contentType) {
            return false
        }
        return proxy.autocapitalizationType != UITextAutocapitalizationType.none
            || proxy.autocorrectionType != UITextAutocorrectionType.no
    }

    /// The user keeps this spelling as typed: they put its capital back down on purpose more
    /// than once ("I" → "i"), so the keyboard stops capitalising it. No rule overrides what the
    /// user does (user, 2026-11-14); one keep alone isn't enough, and ordinary uses of the
    /// lowercase word (typed where the fix is off) don't count.
    func keepsOwnCasing(_ typed: String) -> Bool {
        isLearningActive && learnedWords.keptCasings[typed, default: 0] >= LearnedWords.newWordThreshold
    }

    /// Puts the original back. A backspace tap drops the separator too (the user is
    /// editing the word); picking the original in the bar keeps it. Either way the original
    /// isn't corrected again while the keyboard is open, and is learned as a word, not a typo.
    func undoCorrection(_ correction: LastCorrection, keepSeparator: Bool) {
        keyboardView.clearWordTaps()
        pendingTouchTurn = nil
        automaticSpace = nil
        pendingPunctuationSpace = nil
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        for _ in 0 ..< correction.replacement.count + correction.separator.count {
            proxy.deleteBackward()
        }
        proxy.insertText(correction.original + (keepSeparator ? correction.separator : ""))
        lastCorrection = nil
        let restored = String(before.dropLast(correction.replacement.count + correction.separator.count))
            + correction.original
        let isCasingKeep = correction.original.lowercased() == correction.replacement.lowercased()
        // A capital put back down ("I" → "i", "Monday" → "monday") is kept for this one word
        // only and isn't a turned-down word; once confirmed by the word after, keeping it
        // lowercase again and again makes it stick (`keepsOwnCasing`; user, 2026-11-14).
        if isCasingKeep {
            keptLowercaseAt = restored
        } else {
            keptOriginals.insert(correction.original.lowercased())
            rejectWord(dictionarySpelling(of: correction.replacement))
        }
        // Kept with its separator, the original is a finished word waiting to be learned.
        if keepSeparator, learnsInThisField, let finished = FinishedWord(textBeforeCursor: restored) {
            pendingWord = (finished.word, finished.atSentenceStart)
            pendingWordKeptCasing = isCasingKeep
        }
        // Picked in the bar, the space after it counts as the keyboard's own, like after any
        // picked word: punctuation goes before it ("teh" picked, then "." → "teh.").
        if keepSeparator, correction.separator == " " {
            noteAutomaticSpace(expectedBefore: restored + " ")
        } else if keepSeparator, !correction.separator.isEmpty,
                  addsSpaceAfter(correction.separator, before: restored)
        {
            notePendingPunctuationSpace(expectedBefore: restored + correction.separator)
        }
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    /// Bar after a correction: the original on the left, the correction in the middle.
    func showCorrectionBar(_ correction: LastCorrection) {
        predictions = []
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
        suggestionBar.showTyping(correction.replacement, suggestions: [correction.original])
    }

    /// A word tapped in the bar while it shows a correction. Returns false if it isn't one.
    func selectInCorrectionBar(_ word: String) -> Bool {
        guard let correction = currentCorrection else { return false }
        if word == correction.original {
            undoCorrection(correction, keepSeparator: true)
        } else if word == correction.replacement {
            lastCorrection = nil
            if correction.separator == " " {
                noteAutomaticSpace()
            } else if !correction.separator.isEmpty, isAfterPendingPunctuationSpace {
                // Keep deferred post-punctuation spacing armed when accepting the correction.
            }
            updatePredictions()
        } else {
            return false
        }
        return true
    }
}
