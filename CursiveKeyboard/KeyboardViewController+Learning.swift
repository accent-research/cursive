import CursiveKeyboardKit
import UIKit

/// Learning and the keyboard's settings panel (split from `KeyboardViewController.swift`).
/// What's learned and where it's kept is described in `docs/privacy.md`.
extension KeyboardViewController {
    /// Private mode is on: switched on in the panel, or automatically in a sensitive field.
    /// Both behave the same (no learning, no learned words, no autocorrect, no swipe learning) and
    /// show the same way (crossed-out eye, switch on).
    var isPrivateModeOn: Bool {
        isPrivateMode || isSensitiveField
    }

    /// Learning and personalisation apply: on in the app and private mode off.
    var isLearningActive: Bool {
        keyboardView.settings.learningEnabled && !isPrivateModeOn
    }

    /// New words may be learned, rejected or offered here: learning is active and the field
    /// is one where what's typed is the user's words. Not in a field that doesn't show its
    /// text (a terminal), nor where the field turns autocorrection off (terminals, code,
    /// usernames), user report 2026-11-16. Learned words are still used there.
    var learnsInThisField: Bool {
        isLearningActive && !isFieldBlind && textDocumentProxy.autocorrectionType != .no
    }

    private static let handledWipeKey = "handledLearnedDataWipe"
    private static let recordsPerSave = 20

    /// Applies the app's learning settings: a pending wipe request, the backup opt-in, and
    /// whether the decoder may use what's been learned.
    func applyLearningSettings() {
        let settings = keyboardView.settings
        let handled = keyboardDefaults.double(forKey: Self.handledWipeKey)
        if !isTesting, let request = KeyboardSettings.sharedLearnedDataWipeRequest(),
           request.timeIntervalSince1970 > handled
        {
            wipeAllLearningStores()
            keyboardDefaults.set(request.timeIntervalSince1970, forKey: Self.handledWipeKey)
        }
        learnedWords.includedInBackups = settings.learnedDataInBackups
        learnedPhrases.includedInBackups = settings.learnedDataInBackups
        emojiHistoryLoaded?.includedInBackups = settings.learnedDataInBackups
        learnedWords.requiredTrialUses = Int(settings.typoUsesPerDay)
        updatePersonalization()
        if panelIfLoaded?.isHidden == false {
            refreshPanel()
        }
    }

    func wipeAllLearningStores() {
        let state = backgroundIO
        state.learningWipeGeneration &+= 1
        state.didLoadLearningStores = true
        state.pendingPersonalWordsForDiff = nil
        learnedWords.wipe()
        learnedPhrases.wipe()
        removeAllLanguageLearningDirectories()
        emojiHistory.clear()
        clearSessionCache()
        // The decoder's learned-word lexicon is built from the store: rebuild it too.
        decoderEngine?.refreshLearnedWords()
    }

    /// Re-reads the app's personal dictionary when the file has changed (or on first use).
    /// It's used even with learning off or in private mode: it's part of the dictionary,
    /// not learned.
    func reloadPersonalDictionaryIfChanged() {
        if usesAsyncBackgroundIO {
            reloadAppGroupDictionariesAsync()
            return
        }
        reloadAppGroupDictionariesForTests()
    }

    /// Re-reads the app's Built-in dictionary changes when the file has changed. Used even
    /// with learning off or in private mode: the user chose them.
    func reloadDictionaryChangesIfChanged() {
        reloadPersonalDictionaryIfChanged()
    }

    /// The decoder uses learned words only while learning is active.
    func updatePersonalization() {
        if !learnsInThisField {
            pendingWord = nil
        }
        let words = isLearningActive ? learnedWords : nil
        if decoderEngine?.learnedWords !== words {
            decoderEngine?.learnedWords = words
        } else {
            // Counts may have changed (a word taken back, forgotten): the decoder's copy follows.
            decoderEngine?.refreshLearnedCounts()
        }
        if let decoderEngine {
            var penalties = isLearningActive ? learnedWords.rejectionPenalties() : [:]
            for word in learnedWords.demoted.union(dictionaryChanges.suggestedLess).union(offensiveWordsToSuggestLess) {
                penalties[word] = SwipeDecoderEngine.demotedPenalty
            }
            if decoderEngine.demotionPenalties != penalties {
                decoderEngine.demotionPenalties = penalties
            }
            let phrases = isPhraseLearningActive ? learnedPhrases.table : .empty
            if decoderEngine.phraseTable != phrases {
                decoderEngine.phraseTable = phrases
            }
        }
        applySessionPersonalization()
        updateSettingsButton()
    }

    /// Called as the user finishes the word before the cursor. It waits as `pendingWord`; the
    /// previous pending word is learned now if it's still the word before this one, or
    /// dropped if the user edited it.
    func learnFinishedWord() {
        let finishingKept = keptLowercaseBeingFinished
        keptLowercaseBeingFinished = false
        let text = textDocumentProxy.documentContextBeforeInput ?? ""
        if let now = FinishedWord(textBeforeCursor: text), text.hasSuffix(now.word),
           pendingTouchTurn?.word != now.word {
            confirmPendingTouchTurn(stemBeforeCurrentWord: String(text.dropLast(now.word.count)))
        }
        // No word right before the cursor (e.g. a comma after a space): nothing new finished.
        guard learnsInThisField, let finished = FinishedWord(textBeforeCursor: text) else { return }
        if activeLanguage == .th {
            learnFinishedThaiWord(finished, text: text, keepingCasing: finishingKept)
            return
        }
        // A word the app added to by itself isn't the user's word (see `+BlindField.swift`).
        guard !isForeign(finished.word) else {
            pendingWord = nil
            return
        }
        foreignWord = nil
        if let pending = pendingWord, !pendingWordIsCorrection,
           FinishedWord.lastWords(in: text, count: 2) == [pending.word, finished.word] {
            confirmPending(pending, keptCasing: pendingWordKeptCasing)
        }
        pendingWord = (finished.word, finished.atSentenceStart)
        pendingWordKeptCasing = finishingKept
        if let correction = correctionBeingFinished,
           correction.replacement.lowercased().hasSuffix(finished.word.lowercased()) {
            pendingWordIsCorrection = true
        }
        // The word(s) before it in the same sentence, for session pairs/triples and Learn word pairs.
        let sentence = SwipeContext.words(before: text)
        pendingPrevious = sentence.last == finished.word && sentence.count >= 2
            ? (finished.word, sentence[sentence.count - 2]) : nil
        pendingPrePrevious = sentence.last == finished.word && sentence.count >= 3
            ? PendingTriple(
                word: finished.word, first: sentence[sentence.count - 3], second: sentence[sentence.count - 2]
            )
            : nil
    }

    private func confirmPending(_ pending: (word: String, capitalizedByShift: Bool), keptCasing: Bool) {
        if keptCasing { learnedWords.noteKeptCasing(pending.word) }
        learn(pending.word, capitalizedByShift: pending.capitalizedByShift, weight: 1)
        learnPair(endingWith: pending)
    }

    /// Learn word pairs: on in the app, with learning active (not in private mode or
    /// sensitive fields).
    var isPhraseLearningActive: Bool {
        learnsInThisField && keyboardView.settings.learnPhrases
    }

    /// Counts the pending word after the word(s) before it, once the word itself is learned.
    /// Session pairs and triples stay RAM-only whenever **Learn my words** is on; persistent
    /// `learnedPhrases` stays strictly gated on **Learn word pairs**.
    private func learnPair(endingWith pending: (word: String, capitalizedByShift: Bool)) {
        guard learnsInThisField else { return }
        let spelling = learnedWords.spellingToLearn(
            pending.word,
            capitalizedByShift: pending.capitalizedByShift,
            lexicon: lexicon
        )
        let isCounted = learnedWords.count(of: spelling) > 0
        if let pair = pendingPrevious, pair.word == pending.word {
            if isCounted {
                recordSessionPair(spelling, after: pair.previous)
            }
            if isPhraseLearningActive {
                let before = learnedPhrases.count(of: spelling, after: pair.previous)
                learnedPhrases.record(spelling, after: pair.previous)
                if before + 1 >= LearnedPhrases.minimumUses
                    || decoderEngine?.phraseTable.hasPairs(after: pair.previous) == true
                {
                    decoderEngine?.phraseTable = learnedPhrases.table
                }
            }
        }
        if isCounted, let triple = pendingPrePrevious, triple.word == pending.word {
            recordSessionTriple(spelling, after: triple.first, and: triple.second)
        }
    }

    /// Learns the pending word if it's still the last word in `text` (the keyboard is closing).
    func commitPendingWord(ifLastWordIn text: String) {
        if let pending = pendingWord, learnsInThisField, !pendingWordIsCorrection,
           FinishedWord.lastWords(in: text, count: 1) == [pending.word] {
            confirmPending(pending, keptCasing: pendingWordKeptCasing)
        }
        pendingWord = nil
    }

    /// The app changed the text. An emptied field usually means a message was sent: learn the
    /// pending word. Otherwise leave it to the next finished word to confirm.
    func noteTextChangedForLearning(before: String) {
        guard let pending = pendingWord, before.isEmpty, textDocumentProxy.documentContextAfterInput?.isEmpty != false
        else { return }
        if learnsInThisField, !pendingWordIsCorrection {
            confirmPending(pending, keptCasing: pendingWordKeptCasing)
        }
        pendingWord = nil
    }

    /// Picking a suggestion is a strong signal.
    func learnPickedSuggestion(_ word: String, casing: SwipeSuggestions.Casing) {
        guard learnsInThisField else { return }
        learn(word, capitalizedByShift: casing != .asIs, weight: 2)
    }

    private func learn(_ word: String, capitalizedByShift: Bool, weight: Int) {
        guard learnsInThisField else { return }
        let spelling = learnedWords.spellingToLearn(
            word, capitalizedByShift: capitalizedByShift, lexicon: lexicon
        )
        let before = learnedWords.count(of: spelling)
        // Each kept use takes back a rejection (two for a word picked in the bar); the
        // decoder's penalties follow at once.
        let wasRejected = learnedWords.rejections[spelling] != nil
        // A word whose correction the user undid is a word they meant: learned at once,
        // never put on trial as a typo.
        if keptOriginals.contains(spelling.lowercased()) {
            learnedWords.record(spelling, weight: max(weight, LearnedWords.newWordThreshold))
        } else {
            learnedWords.record(spelling, weight: weight, lexicon: lexicon)
        }
        let after = learnedWords.count(of: spelling)
        if after != before {
            decoderEngine?.updateLearnedCount(for: spelling, to: after)
        }
        if after > before {
            recordSessionWord(spelling, weight: weight)
        }
        // A new word just became swipeable.
        if before < LearnedWords.newWordThreshold, after >= LearnedWords.newWordThreshold {
            decoderEngine?.refreshLearnedWords()
        }
        if wasRejected {
            updatePersonalization()
        }
        recordsSinceSave += 1
        if recordsSinceSave >= Self.recordsPerSave {
            learnedWords.save(inBackground: true)
            recordsSinceSave = 0
        }
    }
}
