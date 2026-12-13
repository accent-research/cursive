import CursiveKeyboardKit
import UIKit

/// What the keys do: taps, swipes and their previews, cursor moves and word deletes.
extension KeyboardViewController: KeyboardViewDelegate {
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
        var (undid, newCorrection) = handleCorrection(for: action)
        guard !undid, !undoDoubleSpacePeriod(for: action) else { return }
        let afterAutomaticSpace = isAfterAutomaticSpace
        if !action.keepsTextUnchanged {
            automaticSpaceContext = nil
        }
        let typed = keyPressState(for: action, afterAutomaticSpace: afterAutomaticSpace,
                                  swipeBeingDeleted: swipeBeingDeleted, correction: &newCorrection)
        correctionBeingFinished = newCorrection
        finishWord(before: action)
        correctionBeingFinished = nil
        guard perform(action, in: view, typed, correction: &newCorrection) else { return }
        // The space that finished an automatic correction counts as the keyboard's own, like
        // one after a picked suggestion: "helo" + space + "." gives "hello. " (user, 2026-11-25).
        if case .space = action, newCorrection != nil, textDocumentProxy.documentContextBeforeInput?.last == " " {
            noteAutomaticSpace()
        }
        lastCorrection = newCorrection
        noteBlindFieldTyping(action, backspaceCount: typed.backspaceCount)
        updateAutoShift()
        // After a space this offers next words; after a letter it clears them.
        updatePredictions()
        noteOwnEdit()
    }

    private func keyPressState(
        for action: KeyAction,
        afterAutomaticSpace: Bool,
        swipeBeingDeleted: String?,
        correction: inout LastCorrection?
    ) -> KeyPress {
        // A backspace tap right after a swipe deletes the whole swiped word (before it's
        // learned, so a wrong swipe isn't learned either); a letter starts a new word.
        let followsSwipe = !isRecalled
            && suggestions?.isStillCurrent(textBeforeCursor: textDocumentProxy.documentContextBeforeInput ?? "") == true
        correction = correction ?? reviseSwipeForSentenceEnd(for: action, afterSwipe: followsSwipe)
        var backspaceCount = 1
        if case .backspace = action, followsSwipe, let swiped = suggestions?.current {
            backspaceCount = swiped.count
        }
        return KeyPress(
            followsSwipe: followsSwipe, afterAutomaticSpace: afterAutomaticSpace,
            backspaceCount: backspaceCount, swipeBeingDeleted: swipeBeingDeleted
        )
    }

    /// What a key press found before it acted.
    private struct KeyPress {
        var followsSwipe: Bool
        var afterAutomaticSpace: Bool
        var backspaceCount: Int
        var swipeBeingDeleted: String?
    }

    /// A key press ends pair revisions, selection suggestions, word deletes and the armed
    /// forget row.
    private func resetEditingState(for action: KeyAction) {
        if !action.keepsTextUnchanged {
            lastPairRevision = nil
        }
        selectionSuggestions = nil
        noteActionForSwipeCorrection(action)
        wordDeleteContext = nil
        isDeletingWords = false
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
            let spaced = insertTappedCharacter(
                char, in: view, followsSwipe: typed.followsSwipe, afterAutomaticSpace: typed.afterAutomaticSpace
            )
            if char.count == 1, let first = char.first, first.isLetter || first.isNumber, !spaced {
                checkFieldShows(inserted: char)
            }
            // A correction's separator includes that space, so a backspace still undoes it.
            if spaced {
                correction?.separator += " "
            }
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
            typeSpace(in: view, afterAutomaticSpace: typed.afterAutomaticSpace)
        case .returnKey:
            // A space the keyboard added by itself (after punctuation, or a picked suggestion)
            // doesn't stay at the end of the line (user, 2026-11-14): "word. " + return gives
            // "word.\n".
            if typed.afterAutomaticSpace, textDocumentProxy.documentContextBeforeInput?.hasSuffix(" ") == true {
                textDocumentProxy.deleteBackward()
            }
            textDocumentProxy.insertText("\n")
        case .tab:
            textDocumentProxy.insertText("\t")
        case let .switchLayer(layer):
            view.setLayer(layer)
            return false
        case .nextKeyboard:
            return false
        case .emoji:
            showEmojiPicker()
            return false
        }
        return true
    }

    private func deleteBackward(_ typed: KeyPress) {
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

    private func typeSpace(in view: KeyboardView, afterAutomaticSpace: Bool) {
        // Swallowed once: a second space goes in as usual.
        if !isSpaceAlreadyAdded(afterAutomaticSpace: afterAutomaticSpace) {
            insertSpace()
        }
        // 123 and #+= go back to letters after a space, like the system keyboard; the
        // math layer stays, so "α + β" can be typed without switching back each time.
        if view.currentLayer == .numbers || view.currentLayer == .symbols {
            view.setLayer(.letters)
        }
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
    private func insertSwipedWord(_ word: String) {
        let proxy = textDocumentProxy
        // Swiped words are separated automatically, like other swipe keyboards.
        // After a word, or punctuation that ends one ("word," or a closing quote), but not
        // after an opening quote or bracket.
        // A field that doesn't show its text: going by what the keyboard typed there, so
        // swiped words don't run together.
        let spaced = PunctuationSpacing.needsSpaceBeforeWord(after: textBeforeForSpacing)
        if spaced {
            // "i" then a swiped word: capitalise it as the space does.
            _ = capitalizePronoun(before: " ")
            learnFinishedWord()
            proxy.insertText(" ")
        }
        proxy.insertText(word)
        checkFieldShows(inserted: (spaced ? " " : "") + word)
    }

    /// How a swiped word is cased: by the shift key, or capitalised at a sentence start.
    func swipeCasing(_ view: KeyboardView) -> SwipeSuggestions.Casing {
        let casing: SwipeSuggestions.Casing = switch view.shiftState {
        case .off: .asIs
        case .once: .capitalized
        case .locked: .upper
        }
        if casing == .asIs, swipeStartsSentence(after: textDocumentProxy.documentContextBeforeInput ?? "") {
            return .capitalized
        }
        return casing
    }

    /// Live preview while swiping: the bar shows the words the swipe would give if released
    /// now, nothing tappable until it's finished. A cancelled swipe puts the bar back.
    func keyboardView(_ view: KeyboardView, previewSwipe candidates: [String]?) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        let changes = dictionaryChanges
        if let candidates = candidates.map({ changes.isEmpty ? $0 : $0.filter { !changes.isTurnedOff($0) } }),
           !candidates.isEmpty
        {
            if let preview = SwipeSuggestions(candidates: candidates, casing: swipeCasing(view)) {
                suggestionBar.showPreview(preview)
            }
        } else if let suggestions {
            suggestionBar.show(suggestions)
        } else {
            updatePredictions()
        }
    }

    func keyboardView(_ view: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
        isDeletingWords = false
        selectionSuggestions = nil
        guard !swipeIntoSearch(candidates) else { return }
        // Settings were checked just before the decode (`keyboardViewSwipeContext`): not again
        // here (0.9 ms a swipe on the phone, item 19, 2026-11-19).
        // The swipe before, if this one follows its word (pair decoding).
        let textBefore = textDocumentProxy.documentContextBeforeInput ?? ""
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
        guard let swiped = SwipeSuggestions(candidates: candidates, casing: swipeCasing(view)),
              !swiped.current.isEmpty
        else {
            clearSuggestions()
            return
        }
        var new = noteReswipe(swiped, textBefore: textBefore)
        new.swipeScores = decoderEngine?.lastSwipeScores ?? [:]
        let previousUncorrected = takeUncorrectedWord()
        revisePreviousSwipe(previousSwipe, new: &new, textBefore: textBefore)
        insertSwipedWord(new.current)
        noteSwipedWord(new)
        scheduleRetroactiveCorrection(of: previousUncorrected)
        showSuggestions(new)
        updatePredictions()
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

    func keyboardView(_: KeyboardView, moveCursorBy offset: Int) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        clearSuggestions()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    func keyboardViewDeleteWord(_: KeyboardView) {
        if isPanelSearching {
            panel.setSearchQuery("")
            return
        }
        if isEmojiSearching {
            emojiSearchView?.setQuery("")
            return
        }
        clearSuggestions()
        isDeletingWords = true
        showNothingInBar()
        let proxy = textDocumentProxy
        let reported = proxy.documentContextBeforeInput ?? ""
        // The proxy can lag behind our own deletes or briefly report nothing; see
        // `BackspaceRepeat.wordDeleteBase`.
        let before = BackspaceRepeat.wordDeleteBase(reported: reported, last: wordDeleteContext)
        let count = BackspaceRepeat.wordDeleteLength(before: before)
        if !spikeLabel.isHidden {
            spikeLabel.text = "word delete: \(count) chars · context \(before.count) (app reported \(reported.count))"
        }
        for _ in 0 ..< count {
            proxy.deleteBackward()
        }
        wordDeleteContext = .init(
            reported: reported, expected: String(before.dropLast(count)), deleted: String(before.suffix(count))
        )
        // The proxy can lag here (see above): use the text we expect.
        beginSwipeCorrectionAfterDeletion(textBefore: String(before.dropLast(count)))
        updateAutoShift()
        noteOwnEdit()
    }
}
