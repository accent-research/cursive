import CursiveKeyboardKit
import UIKit

/// What the keys do: taps, swipes and their previews, cursor moves and word deletes.
extension KeyboardViewController: KeyboardViewDelegate {
    func keyboardViewWillBeginInteraction(_: KeyboardView) {
        refreshSettingsIfChanged()
    }

    func keyboardView(_ view: KeyboardView, didTrigger action: KeyAction) {
        if isPanelSearching {
            typeIntoPanelSearch(action, in: view)
            return
        }
        if isEmojiSearching {
            typeIntoEmojiSearch(action, in: view)
            return
        }
        refreshSettingsIfChanged()
        noteTypingPosition(for: action)
        if case .backspace = action, undoPairRevision() {
            updateAutoShift()
            noteOwnEdit()
            return
        }
        resetEditingState(for: action)
        let swipeBeingDeleted = deletedSwipeCandidate(for: action)
        deletedSwipe = nil
        // A backspace tap right after a correction undoes it; a space or punctuation may
        // correct the tapped word before it.
        if undoRetroactiveCorrection(for: action) {
            updatePredictions()
            return
        }
        let preCorrectionBefore = textDocumentProxy.documentContextBeforeInput ?? ""
        var (undid, newCorrection) = handleCorrection(for: action)
        guard !undid, !undoDoubleSpacePeriod(for: action), !undoSmartPunctuation(for: action) else { return }
        let space = KeySpaceState(
            afterAutomaticSpace: isAfterAutomaticSpace,
            previousSpace: automaticSpace,
            afterPendingSpace: isAfterPendingPunctuationSpace,
            previousPendingSpace: pendingPunctuationSpace
        )
        if !action.keepsTextUnchanged {
            automaticSpace = nil
            pendingPunctuationSpace = nil
        }
        let typed = keyPressState(
            for: action, space: space,
            swipeBeingDeleted: swipeBeingDeleted, correction: &newCorrection
        )
        correctionBeingFinished = newCorrection
        finishWord(before: action)
        correctionBeingFinished = nil
        guard perform(action, in: view, typed, correction: &newCorrection) else { return }
        finishTriggeredAction(
            action, preBefore: preCorrectionBefore, backspaceCount: typed.backspaceCount,
            newCorrection: newCorrection
        )
    }

    private func finishTriggeredAction(
        _ action: KeyAction,
        preBefore: String,
        backspaceCount: Int,
        newCorrection: LastCorrection?
    ) {
        if case .space = action, let newCorrection {
            noteAutomaticSpace(expectedBefore: expectedSpaceBefore(after: newCorrection, preBefore: preBefore))
        }
        if let newCorrection {
            noteRecentCorrection(original: newCorrection.original, replacement: newCorrection.replacement)
            announceCorrection(from: newCorrection.original, to: newCorrection.replacement)
        }
        lastCorrection = newCorrection
        noteBlindFieldTyping(action, backspaceCount: backspaceCount)
        updateAutoShift()
        // After a space this offers next words; after a letter it clears them.
        updatePredictions()
        noteOwnEdit()
    }

    private func expectedSpaceBefore(after correction: LastCorrection, preBefore: String) -> String? {
        if let current = textDocumentProxy.documentContextBeforeInput, current.hasSuffix(" ") {
            return current
        }
        guard preBefore.hasSuffix(correction.original) else { return nil }
        return String(preBefore.dropLast(correction.original.count)) + correction.replacement + " "
    }

    private func keyPressState(
        for action: KeyAction, space: KeySpaceState, swipeBeingDeleted: String?, correction: inout LastCorrection?
    ) -> KeyPress {
        let followsSwipe = !isRecalled
            && suggestions?.isStillCurrent(textBeforeCursor: textDocumentProxy.documentContextBeforeInput ?? "") == true
        correction = correction ?? reviseSwipeForSentenceEnd(for: action, afterSwipe: followsSwipe)
        let backspaceCount: Int
        if case .backspace = action, followsSwipe, let swiped = suggestions?.current {
            backspaceCount = swiped.count
        } else {
            backspaceCount = 1
        }
        return KeyPress(
            followsSwipe: followsSwipe, space: space,
            backspaceCount: backspaceCount, swipeBeingDeleted: swipeBeingDeleted
        )
    }

    /// What a key press found before it acted.
    private struct KeyPress {
        var followsSwipe: Bool
        var space: KeySpaceState
        var backspaceCount: Int
        var swipeBeingDeleted: String?
    }

    /// A key press ends pair revisions, selection suggestions, word deletes and the armed
    /// forget row.
    private func resetEditingState(for action: KeyAction) {
        let keepingHold = action == .backspace && isHoldingBackspace
        if !action.keepsTextUnchanged {
            if !keepingHold {
                isHoldingBackspace = false
                deletedWordsBuffer = ""
            }
            lastPairRevision = nil
            pendingWordDeleteUndo = nil
            switch action {
            case let .character(char) where char.first.map(FinishedWord.isWordCharacter) == true:
                break
            case .backspace:
                if let barUndo = retroactiveUndoBar,
                   !(textDocumentProxy.documentContextBeforeInput ?? "").contains(barUndo.replacement + barUndo.tail)
                {
                    retroactiveUndoBar = nil
                }
            default:
                retroactiveUndoBar = nil
            }
        }
        selectionSuggestions = nil
        noteActionForSwipeCorrection(action)
        if !keepingHold {
            wordDeleteContext = nil
            restoredBackspaceBefore = nil
            isDeletingWords = false
        }
        isConfirmingForget = false
    }

    /// Learns the word a separator finishes, and clears the bar for text-changing keys.
    private func finishWord(before action: KeyAction) {
        switch action {
        case let .character(char):
            if !(char.first?.isLetter ?? false), !(char.first?.isNumber ?? false), char != "'", char != "’" {
                learnFinishedWord()
            }
            clearSuggestions()
        case .space, .returnKey, .tab:
            learnFinishedWord()
            clearSuggestions()
        case .backspace:
            clearSuggestions()
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard, .emoji:
            break
        }
    }

    /// The key's own work. Returns false for keys that change no text (the caller stops there).
    private func perform(
        _ action: KeyAction, in view: KeyboardView, _ typed: KeyPress, correction: inout LastCorrection?
    ) -> Bool {
        switch action {
        case let .character(char):
            performCharacter(char, in: view, typed, correction: &correction)
        case .shift:
            handleShiftTap()
            return false
        case .capsLock:
            keyboardView.shiftState = keyboardView.shiftState == .locked ? .off : .locked
            return false
        case .dismissKeyboard:
            dismissKeyboard()
            return false
        case .backspace:
            deleteBackward(typed)
        case .space:
            typeSpace(in: view, space: typed.space)
        case .returnKey:
            if typed.space.afterAutomaticSpace,
               textDocumentProxy.documentContextBeforeInput?.hasSuffix(" ") == true
               || typed.space.previousSpace?.isLaggedAtInsert == true
            {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText("\n")
        case .tab:
            textDocumentProxy.insertText("\t")
        case let .switchLayer(layer):
            switchKeyboardLayer(to: layer, in: view)
            return false
        case .nextKeyboard:
            return false
        case .emoji:
            showEmojiPicker()
            return false
        }
        return true
    }

    private func performCharacter(
        _ char: String, in view: KeyboardView, _ typed: KeyPress, correction: inout LastCorrection?
    ) {
        let spaced = insertTappedCharacter(
            char, in: view, followsSwipe: typed.followsSwipe, space: typed.space
        )
        if char.count == 1, let first = char.first, first.isLetter || first.isNumber, !spaced {
            checkFieldShows(inserted: char)
        }
        if spaced { correction?.separator += " " }
        consumeOneShotNumbersIfNeeded(in: view)
    }

    private func deleteBackward(_ typed: KeyPress) {
        recordCharacterBackspaceDeletion(count: typed.backspaceCount)
        let proxy = textDocumentProxy
        for _ in 0 ..< typed.backspaceCount {
            proxy.deleteBackward()
        }
        if let swipeBeingDeleted = typed.swipeBeingDeleted {
            deletedSwipe = (swipeBeingDeleted, proxy.documentContextBeforeInput ?? "")
        }
        // A swiped word reached: what's typed in its place corrects it.
        beginSwipeCorrectionAfterDeletion(textBefore: proxy.documentContextBeforeInput ?? "")
    }

    /// While searching the panel's list or the emoji, a swiped word is the search. Returns
    /// whether it went there.
    private func swipeIntoSearch(_ candidates: [String]) -> Bool {
        if isPanelSearching {
            if let word = candidates.first {
                panel.setSearchQuery(word)
            }
            return true
        }
        if isEmojiSearching {
            emojiSearchView?.swiped(candidates)
            return true
        }
        return false
    }

    /// Puts a swiped word in, with a space before it where one belongs.
    private func insertSwipedWord(_ word: String, after knownBefore: String? = nil) {
        let proxy = textDocumentProxy
        // Swiped words are separated automatically, like other swipe keyboards.
        // After a word, or punctuation that ends one ("word," or a closing quote), but not
        // after an opening quote or bracket.
        // A field that doesn't show its text: going by what the keyboard typed there, so
        // swiped words don't run together.
        let spaced = needsSpaceBeforeSwipedWord(after: knownBefore ?? textBeforeForSpacing)
        if spaced {
            // "i" then a swiped word: capitalise it as the space does.
            _ = capitalizePronoun(before: " ")
            learnFinishedWord()
            proxy.insertText(" ")
        }
        proxy.insertText(word)
        checkFieldShows(inserted: (spaced ? " " : "") + word)
    }

    /// How a swiped word is cased: by shift, swipe-up excursion, or sentence start.
    func swipeCasing(
        _ view: KeyboardView, gestureCapitalized: Bool = false
    ) -> (casing: SwipeSuggestions.Casing, includeUncased: Bool) {
        let base: SwipeSuggestions.Casing = switch view.shiftState {
        case .off: .asIs
        case .once: .capitalized
        case .locked: .upper
        }
        if gestureCapitalized {
            return view.shiftState == .locked ? (.upper, false) : (.capitalized, true)
        }
        if base == .asIs, swipeStartsSentence(after: textDocumentProxy.documentContextBeforeInput ?? "") {
            return (.capitalized, false)
        }
        return (base, false)
    }

    /// Live preview while swiping: the bar shows the words the swipe would give if released
    /// now, nothing tappable until it's finished. A cancelled swipe puts the bar back.
    func keyboardView(_ view: KeyboardView, previewSwipe candidates: [String]?) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        if candidates != nil && isReduceMotionEnabled {
            return
        }
        let changes = dictionaryChanges
        let casing = swipeCasing(view, gestureCapitalized: view.isCurrentSwipeCapitalized)
        if let candidates = candidates.map({ changes.isEmpty ? $0 : $0.filter { !changes.isTurnedOff($0) } }),
           !candidates.isEmpty
        {
            if let preview = SwipeSuggestions(
                candidates: candidates, casing: casing.casing, includeUncasedCurrent: casing.includeUncased
            ) {
                suggestionBar.showPreview(preview)
            }
        } else if let suggestions {
            suggestionBar.show(suggestions)
        } else {
            updatePredictions()
        }
    }

    private func clearStateForSwipe() {
        isHoldingBackspace = false
        isDeletingWords = false
        deletedWordsBuffer = ""
        pendingWordDeleteUndo = nil
        retroactiveUndoBar = nil
        selectionSuggestions = nil
        automaticSpace = nil
        pendingPunctuationSpace = nil
        doubleSpacePeriodContext = nil
        smartPunctuationUndo = nil
    }

    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
        clearStateForSwipe()
        guard !swipeIntoSearch(candidates) else { return }
        // Settings were checked just before the decode (`keyboardViewSwipeContext`): not again
        // here (0.9 ms a swipe on the phone, item 19, 2026-11-19).
        // The swipe before, if this one follows its word (pair decoding).
        var restoredBefore = restoredBackspaceBefore
        restoredBackspaceBefore = nil
        var textBefore = restoredBefore ?? textDocumentProxy.documentContextBeforeInput ?? ""
        let previousSwipe = isRecalled || suggestions?.isStillCurrent(textBeforeCursor: textBefore) != true
            ? nil : suggestions
        finishSwipeCorrection()
        wordDeleteContext = nil
        isConfirmingForget = false
        lastCorrection = nil
        updateSpikeLabel(word: candidates.first)
        // Words turned off in the app's Built-in dictionary page never come up.
        let changes = dictionaryChanges
        let candidates = changes.isEmpty ? candidates : candidates.filter { !changes.isTurnedOff($0) }
        let casing = swipeCasing(view, gestureCapitalized: path.capitalizesFirstLetter)
        guard let swiped = SwipeSuggestions(
            candidates: candidates, casing: casing.casing, includeUncasedCurrent: casing.includeUncased
        ), !swiped.current.isEmpty
        else {
            clearSuggestions()
            return
        }
        var new = noteReswipe(swiped, textBefore: textBefore)
        new.swipeScores = decoderEngine?.lastSwipeScores ?? [:]
        let previousUncorrected = takeUncorrectedWord()
        revisePreviousSwipe(previousSwipe, new: &new, textBefore: textBefore)
        applySwipeProperNounCasing(
            to: &new, textBefore: &textBefore, restoredBefore: &restoredBefore, casing: casing.casing
        )
        insertSwipedWord(new.current, after: restoredBefore)
        announceFinishedSwipe(new.current)
        noteSwipedWord(new)
        scheduleRetroactiveCorrection(of: previousUncorrected)
        showSuggestions(new)
        updatePredictions()
        if let pairRevision = lastPairRevision, new.alternatives.isEmpty {
            showPairRevisionUndoChip(originalFirst: pairRevision.firstOriginal.current)
        }
        if view.shiftState == .once {
            view.shiftState = .off
        }
        updateAutoShift()
        noteOwnEdit()
    }

    func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
        // Asked right before a swipe is decoded: pick up settings changed in the app first, so
        // the swipe uses them (checked only after decoding, a switch flipped in the app took
        // effect a swipe late, 2026-11-13).
        refreshSettingsIfChanged()
        // Not from a field whose report isn't what was typed into it.
        guard !isFieldBlind else { return [] }
        return SwipeContext.words(before: textDocumentProxy.documentContextBeforeInput ?? "")
    }

    func keyboardViewNextKeyboard(_: KeyboardView, from: UIView, with event: UIEvent) {
        handleInputModeList(from: from, with: event)
    }

    func keyboardViewAdvanceToNextInputMode(_: KeyboardView) {
        advanceToNextInputMode()
    }

    func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        clearSuggestions()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }
}
