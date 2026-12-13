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
            learnedWords.wipe()
            learnedPhrases.wipe()
            emojiHistory.clear()
            clearSessionCache()
            // The decoder's learned-word lexicon is built from the store: rebuild it too.
            decoderEngine?.refreshLearnedWords()
            keyboardDefaults.set(request.timeIntervalSince1970, forKey: Self.handledWipeKey)
        }
        learnedWords.includedInBackups = settings.learnedDataInBackups
        learnedPhrases.includedInBackups = settings.learnedDataInBackups
        emojiHistoryLoaded?.includedInBackups = settings.learnedDataInBackups
        learnedWords.requiredTrialUses = Int(settings.typoUsesPerDay)
        updatePersonalization()
    }

    /// Re-reads the app's personal dictionary when the file has changed (or on first use).
    /// It's used even with learning off or in private mode: it's part of the dictionary,
    /// not learned.
    func reloadPersonalDictionaryIfChanged() {
        reloadDictionaryChangesIfChanged()
        let stamp = PersonalDictionary.modificationDate()
        guard personalDictionaryStamp != .some(stamp) else { return }
        personalDictionaryStamp = .some(stamp)
        let words = PersonalDictionary.load().words
        learnedWords.personalWords = Set(words)
        // Words deleted in the app are forgotten here too, with their pairs.
        for word in learnedWords.notePersonalWords(words) {
            learnedPhrases.forget(word)
            forgetInSession(word)
        }
        decoderEngine?.setPersonalWords(words)
        decoderEngine?.refreshLearnedWords()
    }

    /// Re-reads the app's Built-in dictionary changes when the file has changed. Used even
    /// with learning off or in private mode: the user chose them.
    func reloadDictionaryChangesIfChanged() {
        let stamp = DictionaryChanges.modificationDate()
        guard Self.sharedDictionaryChangesStamp != .some(stamp) else { return }
        Self.sharedDictionaryChangesStamp = .some(stamp)
        Self.sharedDictionaryChanges = DictionaryChanges.load()
        updatePersonalization()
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
        let text = textDocumentProxy.documentContextBeforeInput ?? ""
        if let now = FinishedWord(textBeforeCursor: text), text.hasSuffix(now.word),
           pendingTouchTurn?.word != now.word {
            confirmPendingTouchTurn(stemBeforeCurrentWord: String(text.dropLast(now.word.count)))
        }
        // No word right before the cursor (e.g. a comma after a space): nothing new finished.
        guard learnsInThisField, let finished = FinishedWord(textBeforeCursor: text) else { return }
        // A word the app added to by itself isn't the user's word (see `+BlindField.swift`).
        guard !isForeign(finished.word) else {
            pendingWord = nil
            return
        }
        foreignWord = nil
        if let pending = pendingWord, !pendingWordIsCorrection,
           FinishedWord.lastWords(in: text, count: 2) == [pending.word, finished.word] {
            learn(pending.word, capitalizedByShift: pending.capitalizedByShift, weight: 1)
            learnPair(endingWith: pending)
        }
        pendingWord = (finished.word, finished.atSentenceStart)
        if let correction = correctionBeingFinished,
           correction.replacement.lowercased().hasSuffix(finished.word.lowercased()) {
            pendingWordIsCorrection = true
        }
        // The word before it in the same sentence, for Learn word pairs.
        let sentence = SwipeContext.words(before: text)
        pendingPrevious = sentence.last == finished.word && sentence.count >= 2
            ? (finished.word, sentence[sentence.count - 2]) : nil
    }

    /// Learn word pairs: on in the app, with learning active (not in private mode or
    /// sensitive fields).
    var isPhraseLearningActive: Bool {
        learnsInThisField && keyboardView.settings.learnPhrases
    }

    /// Counts the pending word after the word before it, once the word itself is learned.
    private func learnPair(endingWith pending: (word: String, capitalizedByShift: Bool)) {
        guard isPhraseLearningActive, let pair = pendingPrevious, pair.word == pending.word else { return }
        let spelling = learnedWords.spellingToLearn(
            pending.word,
            capitalizedByShift: pending.capitalizedByShift,
            lexicon: lexicon
        )
        let before = learnedPhrases.count(of: spelling, after: pair.previous)
        learnedPhrases.record(spelling, after: pair.previous)
        if learnedWords.count(of: spelling) > 0 {
            recordSessionPair(spelling, after: pair.previous)
        }
        if before + 1 >= LearnedPhrases.minimumUses
            || decoderEngine?.phraseTable.hasPairs(after: pair.previous) == true
        {
            updatePersonalization()
        }
    }

    /// Learns the pending word if it's still the last word in `text` (the keyboard is closing).
    func commitPendingWord(ifLastWordIn text: String) {
        if let pending = pendingWord, learnsInThisField, !pendingWordIsCorrection,
           FinishedWord.lastWords(in: text, count: 1) == [pending.word] {
            learn(pending.word, capitalizedByShift: pending.capitalizedByShift, weight: 1)
            learnPair(endingWith: pending)
        }
        pendingWord = nil
    }

    /// The app changed the text. An emptied field usually means a message was sent: learn the
    /// pending word. Otherwise leave it to the next finished word to confirm.
    func noteTextChangedForLearning(before: String) {
        guard let pending = pendingWord, before.isEmpty, textDocumentProxy.documentContextAfterInput?.isEmpty != false
        else { return }
        if learnsInThisField, !pendingWordIsCorrection {
            learn(pending.word, capitalizedByShift: pending.capitalizedByShift, weight: 1)
            learnPair(endingWith: pending)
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

    // MARK: - Panel

    private func makePanelIfNeeded() -> KeyboardPanelView {
        if let panelIfLoaded { return panelIfLoaded }
        let made = KeyboardPanelView(theme: theme)
        made.isHidden = true
        made.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        made.onAction = { [weak self] action in self?.handlePanel(action) }
        made.onVisibilityChange = { [weak self] in self?.updateCoveredViews() }
        panelIfLoaded = made
        return made
    }

    /// The panel, made and wired on first access (cold start never touches it).
    var panel: KeyboardPanelView {
        let made = makePanelIfNeeded()
        if let inputView {
            setUpPanel(in: inputView)
        }
        return made
    }

    func setUpPanel(in container: UIView) {
        let panel = makePanelIfNeeded()
        guard panelBottomFull == nil else { return }
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.isHidden = true
        panel.theme = theme
        panel.overrideUserInterfaceStyle = theme.isDark ? .dark : .light
        // In the panel next to its hide button; tapping it closes the panel so the change shows.
        panel.oneHandedButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if isSplitSlot {
                toggleSplit()
            } else {
                setOneHanded(keyboardView.oneHandedSide == nil)
            }
            panel.isHidden = true
        }, for: .touchUpInside)
        panel.showsHideKeyboardButton = !(traitCollection.userInterfaceIdiom == .pad
            && traitCollection.horizontalSizeClass == .regular)
        panel.oneHandedButton.isHidden = !isSplitSlot
            && (traitCollection.verticalSizeClass == .compact || isWideLandscape)
        panel.isMirrored = keyboardView.settings.hand == .left
        container.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: container.topAnchor),
            panel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        let full = panel.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        panelBottomFull = full
        panelBottomSearch = panel.bottomAnchor.constraint(equalTo: topBar.bottomAnchor)
        full.isActive = true
    }

    /// The panel's sort choice, kept in the keyboard's own defaults.
    static let sortByUseKey = "panelSortsByUse"

    func showPanel() {
        // The panel has its own search and covers the keys: close the emoji picker and its
        // search first, back to the letters (user report, 2026-11-19: opening and closing
        // the panel from emoji search left things in a muddle).
        hideEmojiPicker()
        if let inputView {
            setUpPanel(in: inputView)
        }
        panel.sortsByUse = keyboardDefaults.bool(forKey: Self.sortByUseKey)
        clearSuggestions()
        panel.showMainPage()
        refreshPanel()
        panel.isHidden = false
        updateOneHandedButton()
    }

    private func refreshPanel() {
        let words = learnedWords.wordsByStatus(lexicon: lexicon)
        let state = KeyboardPanelView.State(
            privateMode: isPrivateModeOn,
            privateModeIsAutomatic: isSensitiveField,
            learningEnabled: keyboardView.settings.learningEnabled,
            learnedWords: words.learned.map {
                KeyboardPanelView.LearnedWord(
                    word: $0.word,
                    count: $0.count,
                    added: learnedWords.added.contains($0.word)
                )
            },
            notYetSwipeable: words.notYetSwipeable
                .map { KeyboardPanelView.LearnedWord(word: $0.word, count: $0.count) },
            addedNotInPersonalDictionary: isSensitiveField ? [] : learnedWords.addedNotInPersonalDictionary,
            demotedWords: learnedWords.rankedLower().sorted()
        )
        var shown = state
        shown.hasEmojiHistory = !emojiHistory.recents.isEmpty || !emojiHistory.tones.isEmpty
        panel.show(shown)
    }

    /// Private mode from the panel. Turning it on also clears what the bar shows about a word
    /// being typed (see `hidesTypedText`); a swiped word's alternatives stay.
    func setPrivateMode(_ isOn: Bool) {
        isPrivateMode = isOn
        updatePersonalization()
        if suggestions == nil {
            updatePredictions()
            flushBarWork() // private mode hides the typed word at once
        }
    }

    private func handlePanel(_ action: KeyboardPanelView.Action) {
        switch action {
        case .close:
            endPanelSearch()
            panel.isHidden = true
            return
        case let .setSortByUse(byUse):
            keyboardDefaults.set(byUse, forKey: Self.sortByUseKey)
            return
        case .beginSearch:
            beginPanelSearch()
            return
        case .endSearch:
            endPanelSearch()
            return
        case .hideKeyboard:
            endPanelSearch()
            hideKeyboard()
            return
        case let .setPrivateMode(isOn):
            setPrivateMode(isOn)
        case let .forget(word):
            learnedWords.forget(word)
            learnedPhrases.forget(word)
            forgetInSession(word)
            updatePersonalization()
            decoderEngine?.refreshLearnedWords()
        case .deleteAllLearned:
            pendingWord = nil
            learnedWords.wipe()
            learnedPhrases.wipe()
            emojiHistory.clear()
            clearSessionCache()
            updatePersonalization()
            decoderEngine?.refreshLearnedWords()
        case let .restore(word):
            learnedWords.restore(word)
            updatePersonalization()
        case let .addNow(word):
            learnedWords.addDeliberately(word)
            decoderEngine?.refreshLearnedWords()
        case let .typeAddedWords(words):
            // Into the field, for the app's personal dictionary to pick up (the keyboard
            // can't write the App Group). Never into a sensitive field.
            guard !isSensitiveField else { return }
            panel.isHidden = true
            textDocumentProxy.insertText(words.joined(separator: "\n"))
            noteOwnEdit()
            return
        }
        refreshPanel()
    }
}
