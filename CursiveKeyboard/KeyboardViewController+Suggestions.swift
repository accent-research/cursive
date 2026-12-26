import CursiveKeyboardKit
import UIKit

/// The suggestions bar and the swipe decoder (split from `KeyboardViewController.swift`).
extension KeyboardViewController {
    /// The keyboard's own defaults: the suggestion bar's scroll hint has been shown.
    static let scrollHintShownKey = "suggestionScrollHintShown"

    // MARK: - Suggestions bar

    func setUpSuggestionBar() {
        suggestionBar.translatesAutoresizingMaskIntoConstraints = false
        suggestionBar.onSelect = { [weak self] word in
            guard let self else { return }
            // Act immediately on what the bar currently shows without blocking the main thread
            // on queued background work; bump the generation so stale results are dropped.
            discardPendingBarWork()
            if typingSession.bar.selectionSuggestions != nil {
                replaceSelection(with: word)
            } else if selectPinyinCandidate(word) || selectJapaneseCandidate(word) || selectHindiCandidate(word) {
                return
            } else if selectInCorrectionBar(word) {
                return
            } else {
                switch typingSession.bar.action(for: word) {
                case .selection:
                    replaceSelection(with: word)
                case .prediction:
                    insertPrediction(word)
                case let .typing(typed):
                    replaceTypedWord(typed, with: word)
                case .swipe:
                    replaceSwipedWord(with: word)
                case .none:
                    break
                }
            }
        }
        suggestionBar.onLongPress = { [weak self] word in self?.offerWordActions(word) }
        // The bar's nudge, once per install (user, 2026-11-19: not every time).
        let defaults = keyboardDefaults
        suggestionBar.wantsScrollHint = !defaults.bool(forKey: Self.scrollHintShownKey)
        suggestionBar.onScrollHintShown = { defaults.set(true, forKey: Self.scrollHintShownKey) }
        topBar.addSubview(suggestionBar)
        NSLayoutConstraint.activate([
            suggestionBar.topAnchor.constraint(equalTo: topBar.topAnchor),
            suggestionBar.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
        ])
    }

    func showSuggestions(_ new: SwipeSuggestions?) {
        if let old = suggestions, old.candidates != new?.candidates {
            rememberSwipe(old)
        }
        typingSession.bar.setSwipe(new)
        suggestionBar.show(new)
    }

    // MARK: - Recalling earlier swipes

    static let recentSwipeLimit = 30

    func rememberSwipe(_ swipe: SwipeSuggestions) {
        guard !hidesTypedText, !swipe.alternatives.isEmpty else { return }
        recentSwipes.removeAll { $0.current == swipe.current }
        recentSwipes.append(swipe)
        if recentSwipes.count > Self.recentSwipeLimit {
            recentSwipes.removeFirst(recentSwipes.count - Self.recentSwipeLimit)
        }
    }

    /// If the cursor is in or right after a recently swiped word, shows its alternatives again.
    func recallSwipe(before: String, after: String) {
        guard !hidesTypedText, !recentSwipes.isEmpty else { return }
        let head = String(before.reversed().prefix { FinishedWord.isWordCharacter($0) }.reversed())
        let tail = String(after.prefix { FinishedWord.isWordCharacter($0) })
        let word = head + tail
        guard !word.isEmpty, let index = recentSwipes.lastIndex(where: { $0.current == word }) else { return }
        let recalled = recentSwipes.remove(at: index)
        showSuggestions(recalled)
        isRecalled = true
        recalledAfterCount = tail.count
    }

    /// Records the text around the cursor after one of our own edits (see `ownEditContext`).
    func noteOwnEdit() {
        fieldSnapshot.invalidate()
        ownEditContext = (cachedTextBefore, cachedTextAfter)
        if let context = ownEditContext {
            refreshSwipeCorrection(before: context.before, after: context.after)
        }
    }

    // MARK: - Next-word predictions

    /// Shows the word being typed with the completions and corrections found for it.
    private func showTypingSuggestions(for word: String, tail: Int, found: [String]) {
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
        if tail == 0, let hit = supplementaryReplacement(for: cachedTextBefore),
           hit.shortcut.lowercased() == word.lowercased(), hit.replacement != word
        {
            ranked.removeAll { $0 == hit.replacement }
            ranked.insert(hit.replacement, at: 0)
        }
        let top = Array(SwipeSuggestions.withoutAbbreviationVariants(ranked, shown: [word]).prefix(2))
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

    /// Fills the bar with the context model's likeliest next words: after a finished word and
    /// a space, or right after a swipe the decoder had no alternatives for (nothing to swap,
    /// so the next word is more useful). Not in sensitive fields or private mode, and not at a sentence start
    /// (the model has no sentence-start predictions). Otherwise the word being typed and its
    /// suggestions. The lookups run on `barWork`'s queue; the bar changes when they're back.
    func updatePredictions() {
        guard !isConfirmingForget else { return }
        fieldSnapshot.invalidate()
        barGeneration += 1
        guard !hasActiveUndoChip, !isComposingPreedit else { return }
        guard !isDeletingWords else {
            showNothingInBar()
            return
        }
        let text = cachedTextBefore
        if suggestions == nil, let correction = currentCorrection {
            if text.last == " " || isAfterPendingPunctuationSpace {
                prepareNextWord(before: text)
            }
            showCorrectionBar(correction)
            return
        }
        let after = cachedTextAfter
        let engine = hidesTypedText ? nil : decoderEngine
        guard let bar = resolveBarInput(before: text, after: after, engine: engine) else { return }
        let predictsNext = bar.canPredict && keyboardView.settings.predictionsEnabled && engine?.contextModel != nil
        let demoted = predictsNext ? suggestedLessWords : []
        let typed = bar.typed
        let lexicons = typed == nil ? nil : engine?.lexiconsForTyping
        let context = bar.context
        let typedContext = bar.typedContext
        let generation = barGeneration
        // Read from the field now, while UIKit's proxy is sure to be valid, not when the work lands.
        let learnsHere = learnsInThisField
        let language = activeLanguage
        let urlBarChips = currentURLBarChips(before: text, after: after)
        let work = barWork
        work.queue.async { [weak self] in
            let slotLimit = SwipeSuggestions.slotCount
            let new = predictsNext
                ? (engine?.personalizedPredictions(after: context, demoted: demoted, limit: slotLimit) ?? [])
                : []
            let found = new.isEmpty ? Self.lookupTypingSuggestions(
                typed: typed, engine: engine, lexicons: lexicons, typedContext: typedContext, language: language
            ) : nil
            work.store(.init(
                generation: generation, text: text, after: after, predictions: new, typed: typed, found: found,
                learnsHere: learnsHere, urlBarChips: urlBarChips
            ))
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyBarWork() }
            }
        }
    }

    /// Pre-warms the next word's context scores in the background, and returns `(context, canPredict)`
    /// when the bar should be updated (nil when swipe alternatives stay on screen).
    func barContext(before text: String, after: String) -> (context: [String], canPredict: Bool)? {
        if let suggestions {
            guard suggestions.isStillCurrent(textBeforeCursor: text) else { return nil }
            prepareNextWord(before: text)
            guard suggestions.alternatives.isEmpty else { return nil }
            return (SwipeContext.words(before: text), true)
        }
        let canPredict = (text.last == " " || isAfterPendingPunctuationSpace) && !WordAtCursor.startsWord(after)
        if canPredict {
            prepareNextWord(before: text)
        }
        return (SwipeContext.words(before: text), canPredict)
    }

    private func prepareNextWord(before text: String) {
        guard !isFieldBlind else { return }
        decoderEngine?.prepareContext(SwipeContext.words(before: text))
    }

    /// Shows what `updatePredictions` worked out, unless a newer key press has made it stale.
    func applyBarWork() {
        guard let result = barWork.take(), isOnScreen, !hasActiveUndoChip, !isComposingPreedit,
              result.generation == barGeneration
        else { return }
        let new = result.predictions
        typingSession.bar.showPredictions(new)
        if suggestions == nil, let chips = result.urlBarChips,
           chips.contains(where: { $0?.undoOriginal != nil })
        {
            showURLBarChips(chips)
        } else if new.isEmpty, let suggestions {
            suggestionBar.show(suggestions)
        } else if new.isEmpty, suggestions == nil, let chips = result.urlBarChips {
            showURLBarChips(chips)
        } else if new.isEmpty, suggestions == nil, let typed = result.typed {
            showTypingSuggestions(for: typed.word, tail: typed.tail.count, found: result.found ?? [])
        } else if new.isEmpty, suggestions == nil, !WordAtCursor.startsWord(result.after),
                  let hit = supplementaryReplacement(for: result.text)
        {
            showTextReplacementChip(hit)
        } else if new.isEmpty, suggestions == nil, !WordAtCursor.startsWord(result.after),
                  let word = addableWord(before: result.text, learnsHere: result.learnsHere)
        {
            // Nothing to predict after a word the dictionary doesn't know: offer to add it.
            let addTitle = String(localized: "Add “\(word)”", bundle: KeyboardStrings.bundle)
            suggestionBar.showActions([nil, .init(title: addTitle) { [weak self] in self?.addWord(word) }, nil])
        } else {
            suggestionBar.showPredictions(new)
        }
    }

    /// Drops any unapplied background bar or retroactive lookup so stale results don't overwrite a user tap.
    func discardPendingBarWork() {
        barGeneration += 1
        retroGeneration += 1
        _ = barWork.take()
        _ = retroWork.take()
    }

    /// Waits for the bar's lookups and shows them (tests).
    func flushBarWork() {
        retroWork.queue.sync {}
        applyRetroactiveCorrection()
        barWork.queue.sync {}
        applyBarWork()
    }

    // MARK: - Tap typing

    /// The word the cursor is in or touching (being typed, or an earlier word tapped into),
    /// while tap-typing suggestions apply.
    func wordBeingTyped(before text: String, after: String) -> WordAtCursor? {
        guard keyboardView.settings.typingSuggestionsEnabled, !hidesTypedText else { return nil }
        return WordAtCursor(before: text, after: after)
    }

    /// Replaces the word at the cursor with the tapped suggestion (or keeps it, if the word
    /// itself was tapped). At the end of the text a space follows, like the system keyboard;
    /// inside the text the cursor ends up after the word.
    func replaceTypedWord(_ typed: String, with word: String) {
        isComposingHangul = false
        pendingPunctuationSpace = nil
        let proxy = textDocumentProxy
        let after = proxy.documentContextAfterInput ?? ""
        let tail = String(after.prefix(typedWordTail))
        let preReplaceBefore = (proxy.documentContextBeforeInput ?? "") + tail
        guard preReplaceBefore.hasSuffix(typed) else { return }
        let rest = after.dropFirst(tail.count)
        if !tail.isEmpty {
            proxy.adjustTextPosition(byCharacterOffset: tail.count)
        }
        // The word itself tapped while it's shown in quotes (not a known word): keep it as a
        // word, wherever it is (user report, 2026-11-14: tapping "USB-C" after going back to it
        // did nothing; only a word just finished got Add).
        let isTextReplacement = word != typed
            && supplementaryReplacement(for: preReplaceBefore)?.replacement == word
        let adds = word == typed && learnsInThisField && typed.count >= 2 && !isForeign(typed)
            && !learnedWords.isSwipeable(typed, lexicon: lexicon)
            && !learnedWords.isSwipeable(typed.lowercased(), lexicon: lexicon)
            && !supplementaryLexicon.containsWord(typed)
            && !supplementaryLexicon.containsWord(typed.lowercased())
        if word != typed {
            applyBarReplacement(
                word, for: typed, preReplaceBefore: preReplaceBefore, isTextReplacement: isTextReplacement
            )
        }
        // At the end of the text, or in front of the next word: a space follows (when the language uses spaces).
        let appendsSpace = activeLanguage.usesWordSpaces && (rest.isEmpty || typingBeforeNextWord)
        if appendsSpace {
            finishTypedBarReplacementSpace(
                word, typed: typed, preReplaceBefore: preReplaceBefore, isTextReplacement: isTextReplacement
            )
        }
        typedWord = nil
        typedWordTail = 0
        typingSuggestions = []
        lastCorrection = isTextReplacement
            ? LastCorrection(original: typed, replacement: word, separator: appendsSpace ? " " : "")
            : nil
        updateAutoShift()
        updatePredictions()
        if adds {
            addWord(typed)
        }
        noteOwnEdit()
    }

    /// Inserts a tapped prediction with a trailing space, ready for the next word.
    func insertPrediction(_ word: String) {
        // The best prediction passed over for another: a weak rejection.
        if predictions.count > 1, let best = predictions.first, word != best {
            rejectWord(best, weight: LearnedWords.weakRejection)
        }
        // The swiped word (if any) is finished: learn it like a typed space would.
        if let swiped = suggestions {
            learnFinishedWord()
            rememberSwipe(swiped)
        }
        suggestions = nil
        isRecalled = false
        isComposingHangul = false
        recalledAfterCount = 0
        pendingPunctuationSpace = nil
        automaticSpace = nil
        let proxy = textDocumentProxy
        let preBefore = proxy.documentContextBeforeInput ?? ""
        let spaced = activeLanguage.usesWordSpaces
        let needsLeadSpace = spaced && PunctuationSpacing.needsSpaceBeforeWord(after: preBefore)
        if needsLeadSpace { proxy.insertText(" ") }
        let inserted = spaced ? word + " " : word
        proxy.insertText(inserted)
        if spaced { noteAutomaticSpace(expectedBefore: preBefore + (needsLeadSpace ? " " : "") + inserted) }
        learnPickedSuggestion(word, casing: .asIs)
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    /// An empty bar (while a held backspace deletes words).
    func showNothingInBar() {
        typingSession.bar.clearOverlay()
        suggestionBar.show(nil)
    }

    func clearSuggestions() {
        guard suggestions != nil || !predictions.isEmpty else { return }
        showSuggestions(nil)
    }

    /// Swaps the swiped word for the tapped alternative.
    func replaceSwipedWord(with word: String) {
        isComposingHangul = false
        pendingPunctuationSpace = nil
        guard var current = suggestions else { return }
        let proxy = textDocumentProxy
        // A recalled word may continue after the cursor: measure it whole, then move to its end.
        let afterCursor = proxy.documentContextAfterInput ?? ""
        let wordAfterCursor = String(afterCursor.prefix(recalledAfterCount))
        let before = (proxy.documentContextBeforeInput ?? "") + wordAfterCursor
        guard let change = current.replacement(with: word, textBeforeCursor: before) else {
            if word != current.current {
                clearSuggestions()
            }
            return
        }
        if recalledAfterCount > 0 {
            proxy.adjustTextPosition(byCharacterOffset: recalledAfterCount)
            recalledAfterCount = 0
        }
        let position = WordPosition.before(String(before.dropLast(current.current.count)))
        // What the word being replaced got since it went in (a counted use, an earlier pick)
        // was a mistake.
        let counted = takeBackSwipedWord(current.current, at: position, assumeCounted: isRecalled)
        // The swiped word was turned down for an alternative.
        rejectWord(current.spelling(of: current.current) ?? dictionarySpelling(of: current.current))
        for _ in 0 ..< change.deleteCount {
            proxy.deleteBackward()
        }
        proxy.insertText(change.insert)
        learnPickedSuggestion(change.insert, casing: current.casing)
        movePairs(.init(
            old: current.current, new: change.insert, casing: current.casing,
            textBefore: String(before.dropLast(current.current.count)),
            textAfter: String(afterCursor.dropFirst(wordAfterCursor.count))
        ), oldCounted: counted)
        current.didReplace(with: change.insert)
        noteSwipedWordReplaced(current, at: position)
        let wasRecalled = isRecalled
        showSuggestions(current)
        isRecalled = wasRecalled
        if !wasRecalled {
            prepareNextWord(before: proxy.documentContextBeforeInput ?? "")
        }
        updateAutoShift()
        noteOwnEdit()
    }
}
