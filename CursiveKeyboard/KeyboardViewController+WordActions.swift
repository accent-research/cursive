import CursiveKeyboardKit
import UIKit

/// Adding and forgetting words from the suggestions bar. Moved out of
/// `KeyboardViewController+Suggestions.swift` for SwiftLint's size limits (2026-11-28).
extension KeyboardViewController {
    /// The word just finished (only spaces or punctuation after it), if it can't be swiped
    /// yet and learning is on. A capital from the start of a sentence is dropped, as in
    /// learning. `learnsHere`: `learnsInThisField`, if already read (work that lands
    /// later mustn't read the field; see `isOnScreen`).
    func addableWord(before text: String, learnsHere: Bool? = nil) -> String? {
        guard learnsHere ?? learnsInThisField, let last = text.last, !(last.isLetter || last.isNumber)
        else { return nil }
        let trimmed = String(text.reversed().drop { !($0.isLetter || $0.isNumber) }.reversed())
        guard let finished = FinishedWord(textBeforeCursor: trimmed), finished.word.count >= 2,
              !isForeign(finished.word)
        else { return nil }
        let word = learnedWords.spellingToLearn(
            finished.word, capitalizedByShift: finished.atSentenceStart, lexicon: lexicon
        )
        guard !learnedWords.isSwipeable(word, lexicon: lexicon),
              !learnedWords.isSwipeable(finished.word, lexicon: lexicon),
              !supplementaryLexicon.containsWord(word),
              !supplementaryLexicon.containsWord(finished.word)
        else { return nil }
        return word
    }

    func addWord(_ word: String) {
        guard learnsInThisField else { return }
        learnedWords.addDeliberately(word)
        decoderEngine?.refreshLearnedWords()
        let currentPredictions = predictions
        discardPendingBarWork()
        let addedTitle = String(localized: "Added “\(word)”", bundle: KeyboardStrings.bundle)
        suggestionBar.showActions(
            predictionFlankedActions(
                center: .init(title: addedTitle, style: .done) {}, predictions: currentPredictions
            ),
            keepRevisionPill: true
        )
    }

    /// Confirms the active swiped word without inserting a trailing space, clearing its swipe
    /// scores against retroactive overwrites and advancing the bar to next-word predictions.
    func confirmCurrentSwipe(_ current: SwipeSuggestions, before: String, proxy: UITextDocumentProxy) {
        guard current.isStillCurrent(textBeforeCursor: before) else { return }
        if recalledAfterCount > 0 {
            proxy.adjustTextPosition(byCharacterOffset: recalledAfterCount)
            recalledAfterCount = 0
        }
        let position = WordPosition.before(String(before.dropLast(current.current.count)))
        confirmSwipedWordRecord(at: position, word: current.current)
        rememberSwipe(current)
        typingSession.bar.confirmSwipe()
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    func predictionFlankedActions(
        center: SuggestionBarView.Action, predictions: [String]
    ) -> [SuggestionBarView.Action?] {
        let makePred = { [weak self] (pred: String) in
            SuggestionBarView.Action(title: pred, style: .prediction) { [weak self] in
                self?.insertPrediction(pred)
            }
        }
        let left = predictions.first.map(makePred)
        let right = predictions.dropFirst().first.map(makePred)
        let more = predictions.dropFirst(2).prefix(SuggestionBarView.maxSlots - 3).map {
            Optional.some(makePred($0))
        }
        return [left, center, right] + more
    }

    /// Shows `Add “word”` in the center slot, flanked by next-word predictions (and any beyond
    /// three scrolled to the right) so neural `<unk>` predictions no longer shadow adding a new
    /// word after Space.
    func showAddWordBar(_ word: String, predictions: [String]) {
        let addTitle = String(localized: "Add “\(word)”", bundle: KeyboardStrings.bundle)
        suggestionBar.showActions(
            predictionFlankedActions(
                center: .init(title: addTitle) { [weak self] in self?.addWord(word) },
                predictions: predictions
            ),
            keepRevisionPill: true
        )
    }

    nonisolated static func formatSentenceStartPredictions(
        _ words: [String], capitalize: Bool, keptCasings: Set<String>, language: KeyboardLanguage
    ) -> [String] {
        guard capitalize else { return words }
        return words.map { word in
            guard word == word.lowercased(), !keptCasings.contains(word) else { return word }
            return capitalizeFirstLetter(of: word, language: language)
        }
    }

    private nonisolated static func capitalizeFirstLetter(of word: String, language: KeyboardLanguage) -> String {
        guard let first = word.first else { return word }
        let head: String = if (language == .tr || language == .az) && first == "i" {
            "İ"
        } else {
            String(first).uppercased()
        }
        return head + word.dropFirst()
    }

    /// Shows the word being typed with the completions and corrections found for it.
    func showTypingSuggestions(for word: String, tail: Int, found: [String]) {
        // Words the user asked to see less of go last.
        let demoted = suggestedLessWords
        let isDemoted = { (word: String) in demoted.contains(word) || demoted.contains(word.lowercased()) }
        let changes = dictionaryChanges
        let shown = found.filter { !changes.isTurnedOff($0) }
        var ranked = shown.filter { !isDemoted($0) } + shown.filter(isDemoted)
        if let recalled = recentCorrection(for: word), recalled.original != word {
            ranked.removeAll { $0 == recalled.original }
            ranked.insert(recalled.original, at: 0)
        }
        let recalledTap = recalledTappedRecord(for: word, before: cachedTextBefore, after: cachedTextAfter, tail: tail)
        if let recalledTap {
            let tapAlts = recalledTap.alternatives.filter { !changes.isTurnedOff($0) && $0 != word }
            let ordered = tapAlts.filter { !isDemoted($0) } + tapAlts.filter(isDemoted)
            ranked = ordered + ranked.filter { !ordered.contains($0) }
        }
        if tail == 0, let hit = supplementaryReplacement(for: cachedTextBefore),
           hit.shortcut.lowercased() == word.lowercased(), hit.replacement != word
        {
            ranked.removeAll { $0 == hit.replacement }
            ranked.insert(hit.replacement, at: 0)
        }
        let limit = SuggestionBarView.maxSlots - 1
        let top = Array(SwipeSuggestions.withoutAbbreviationVariants(ranked, shown: [word]).prefix(limit))
        typingSession.bar.showTyping(word: word, tail: tail, suggestions: top)
        let isKnown = decoderEngine.map { engine in
            // "Hello" at a sentence start is the word "hello".
            let spellings = Set([word, word.lowercased()])
            return engine.permanentLexicons.contains { lexicon in
                spellings.contains { LearnedWords.isKnown($0, in: lexicon) }
            }
        } ?? true
        suggestionBar.showTyping(word, suggestions: top, isKnown: isKnown)
    }

    /// Long-press on a word in the bar: forget it if the keyboard learned it, and for a
    /// dictionary word, suggest it less (or normally again).
    func offerWordActions(_ shown: String) {
        guard !isSensitiveField else { return }
        let spellings = [shown, shown.lowercased()]
        let learned = spellings.first { learnedWords.knows($0) }
        let suggestedLess = suggestedLessWords
        let demoted = spellings.first { suggestedLess.contains($0) }
        // Personal-dictionary words can be suggested less too (user, 2026-11-11).
        let inDictionary = spellings.first { spelling in
            lexicon?.lookup(spelling).contains { $0.spelling == spelling } == true
                || decoderEngine?.personalWords.contains(spelling) == true
        }
        var actions: [SuggestionBarView.Action] = []
        if let learned {
            let forgetTitle = String(localized: "Forget “\(learned)”", bundle: KeyboardStrings.bundle)
            actions.append(.init(title: forgetTitle, style: .destructive) { [weak self] in
                guard let self else { return }
                learnedWords.forget(learned)
                learnedPhrases.forget(learned)
                forgetInSession(learned)
                updatePersonalization()
                decoderEngine?.refreshLearnedWords()
                restoreBar()
            })
        }
        if let demoted {
            let restoreTitle = String(localized: "Suggest normally", bundle: KeyboardStrings.bundle)
            actions.append(.init(title: restoreTitle) { [weak self] in
                self?.learnedWords.restore(demoted)
                self?.updatePersonalization()
                self?.restoreBar()
            })
        } else if let inDictionary {
            let lessTitle = String(localized: "Suggest “\(inDictionary)” less", bundle: KeyboardStrings.bundle)
            actions.append(.init(title: lessTitle) { [weak self] in
                self?.learnedWords.demote(inDictionary)
                self?.updatePersonalization()
                self?.restoreBar()
            })
        }
        guard !actions.isEmpty else { return }
        discardPendingBarWork()
        isConfirmingForget = true
        let cancelTitle = String(localized: "Cancel", bundle: KeyboardStrings.bundle)
        let cancel = SuggestionBarView.Action(title: cancelTitle) { [weak self] in self?.restoreBar() }
        suggestionBar.showActions([cancel] + actions.map(\.self))
    }

    private func restoreBar() {
        isConfirmingForget = false
        if let suggestions {
            predictions = []
            suggestionBar.show(suggestions)
        }
        updatePredictions()
    }

    func applyBarReplacement(
        _ word: String, for typed: String, preReplaceBefore: String, isTextReplacement: Bool
    ) {
        let proxy = textDocumentProxy
        restoreRecentCorrectionIfNeeded(replaced: typed, with: word)
        if !isTextReplacement, typingSuggestions.count > 1, let best = typingSuggestions.first, word != best,
           typingSuggestions.contains(word)
        {
            rejectWord(dictionarySpelling(of: best), weight: LearnedWords.weakRejection)
        }
        for _ in 0 ..< typed.count {
            proxy.deleteBackward()
        }
        proxy.insertText(word)
        if !isTextReplacement {
            learnPickedSuggestion(word, casing: .asIs)
        }
    }

    func finishTypedBarReplacementSpace(
        _ word: String, typed: String, preReplaceBefore: String, isTextReplacement: Bool
    ) {
        let proxy = textDocumentProxy
        let pronoun = isTextReplacement ? nil : capitalizePronoun(before: " ")
        if !isTextReplacement {
            learnFinishedWord()
        }
        proxy.insertText(" ")
        let insertedWord = pronoun?.replacement ?? word
        let expected = String(preReplaceBefore.dropLast(typed.count)) + insertedWord + " "
        noteAutomaticSpace(expectedBefore: expected)
    }

    func shouldAddTypedWord(_ word: String, typed: String) -> Bool {
        word == typed && learnsInThisField && typed.count >= 2 && !isForeign(typed)
            && !learnedWords.isSwipeable(typed, lexicon: lexicon)
            && !learnedWords.isSwipeable(typed.lowercased(), lexicon: lexicon)
            && !supplementaryLexicon.containsWord(typed)
            && !supplementaryLexicon.containsWord(typed.lowercased())
    }

    func finishTypedWordSelection(
        typed: String, word: String, isTextReplacement: Bool, appendsSpace: Bool, adds: Bool
    ) {
        typedWord = nil
        typedWordTail = 0
        typingSuggestions = []
        lastCorrection = isTextReplacement
            ? LastCorrection(original: typed, replacement: word, separator: appendsSpace ? " " : "", showsBar: false)
            : nil
        let showPredictionsAfterAdd = adds && appendsSpace && keyboardView.settings.predictionsEnabled
            && !hidesTypedText && decoderEngine?.contextModel != nil
        if showPredictionsAfterAdd {
            learnedWords.addDeliberately(typed)
            decoderEngine?.refreshLearnedWords()
        }
        updateAutoShift()
        updatePredictions()
        if adds, !showPredictionsAfterAdd {
            addWord(typed)
        }
        noteOwnEdit()
    }
}
