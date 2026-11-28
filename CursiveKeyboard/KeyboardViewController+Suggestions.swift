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
            // What the bar shows is what's acted on, not an update still on its way.
            flushBarWork()
            if selectionSuggestions != nil {
                replaceSelection(with: word)
            } else if selectInCorrectionBar(word) {
                return
            } else if predictions.contains(word) {
                insertPrediction(word)
            } else if let typed = typedWord, suggestions == nil, typingSuggestions.contains(word) || word == typed {
                replaceTypedWord(typed, with: word)
            } else if suggestions != nil {
                replaceSwipedWord(with: word)
            }
        }
        suggestionBar.onLongPress = { [weak self] word in self?.offerWordActions(word) }
        // The bar's nudge, once per install (user, 2026-11-19: not every time).
        suggestionBar.wantsScrollHint = !UserDefaults.standard.bool(forKey: Self.scrollHintShownKey)
        suggestionBar.onScrollHintShown = { UserDefaults.standard.set(true, forKey: Self.scrollHintShownKey) }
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
        if new?.candidates != suggestions?.candidates {
            isRecalled = false
            recalledAfterCount = 0
        }
        suggestions = new
        predictions = []
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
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
        ownEditContext = (
            textDocumentProxy.documentContextBeforeInput ?? "",
            textDocumentProxy.documentContextAfterInput ?? ""
        )
        if let context = ownEditContext {
            refreshSwipeCorrection(before: context.before, after: context.after)
        }
    }

    // MARK: - Next-word predictions

    /// The likeliest next words after `text`: the user's own pairs first (Learn word pairs),
    /// then the context model's, without words asked to see less of.
    /// The next words after `context`: the user's own pairs first, then the context model's.
    nonisolated private static func nextWords(
        context: [String], own: [String], model: any ContextModel, demoted: Set<String>
    ) -> [String] {
        var seen = Set<String>()
        return Array((own + model.predictions(after: context, limit: SwipeSuggestions.slotCount + demoted.count))
            .filter { !demoted.contains($0) && seen.insert($0.lowercased()).inserted }
            .prefix(SwipeSuggestions.slotCount))
    }

    /// Shows the word being typed with the completions and corrections found for it.
    private func showTypingSuggestions(for word: String, tail: Int, found: [String]) {
        typedWord = word
        typedWordTail = tail
        // Words the user asked to see less of go last.
        let demoted = suggestedLessWords
        let isDemoted = { (word: String) in demoted.contains(word) || demoted.contains(word.lowercased()) }
        let changes = dictionaryChanges
        let shown = found.filter { !changes.isTurnedOff($0) }
        let ranked = shown.filter { !isDemoted($0) } + shown.filter(isDemoted)
        typingSuggestions = Array(SwipeSuggestions.withoutAbbreviationVariants(ranked, shown: [word]).prefix(2))
        let isKnown = decoderEngine.map { engine in
            // "Hello" at a sentence start is the word "hello".
            let spellings = Set([word, word.lowercased()])
            return engine.lexiconsForTyping.contains { lexicon in
                spellings.contains { LearnedWords.isKnown($0, in: lexicon) }
            }
        } ?? true
        suggestionBar.showTyping(word, suggestions: typingSuggestions, isKnown: isKnown)
    }

    /// Fills the bar with the context model's likeliest next words: after a finished word and
    /// a space, or right after a swipe the decoder had no alternatives for (nothing to swap,
    /// so the next word is more useful). Not in sensitive fields or private mode, and not at a sentence start
    /// (the model has no sentence-start predictions). Otherwise the word being typed and its
    /// suggestions. The lookups run on `barWork`'s queue; the bar changes when they're back.
    func updatePredictions() {
        guard !isConfirmingForget else { return }
        barGeneration += 1
        guard !isDeletingWords else {
            showNothingInBar()
            return
        }
        if suggestions == nil, let correction = currentCorrection {
            showCorrectionBar(correction)
            return
        }
        let text = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        let canPredict: Bool
        if let suggestions {
            guard suggestions.alternatives.isEmpty, suggestions.isStillCurrent(textBeforeCursor: text) else {
                return
            }
            canPredict = true
        } else {
            // Not with a word right after the cursor (it was put at the start of one).
            canPredict = text.last == " " && !WordAtCursor.startsWord(after)
        }
        let context = SwipeContext.words(before: text)
        // The next word's context scores, worked out now in the background (2026-11-25).
        if canPredict {
            decoderEngine?.prepareContext(context)
        }
        let model = canPredict && keyboardView.settings.predictionsEnabled && !hidesTypedText
            ? decoderEngine?.contextModel : nil
        let own = model == nil ? []
            : decoderEngine?.phraseTable.predictions(after: context, limit: SwipeSuggestions.slotCount) ?? []
        let demoted = model == nil ? [] : suggestedLessWords
        let typed = suggestions == nil ? wordBeingTyped(before: text, after: textAfterCursorForWord) : nil
        let lexicons = typed == nil ? nil : decoderEngine?.lexiconsForTyping
        let generation = barGeneration
        let work = barWork
        work.queue.async { [weak self] in
            let new = model.map { Self.nextWords(context: context, own: own, model: $0, demoted: demoted) } ?? []
            let found = new.isEmpty ? typed.map { typed in
                lexicons.map { TypingSuggestions.suggestions(for: typed.word, lexicons: $0, limit: 4) } ?? []
            } : nil
            work.store(.init(
                generation: generation, text: text, after: after, predictions: new, typed: typed, found: found
            ))
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyBarWork() }
            }
        }
    }

    /// Shows what `updatePredictions` worked out, unless a newer key press has made it stale.
    func applyBarWork() {
        guard let result = barWork.take(), result.generation == barGeneration else { return }
        let new = result.predictions
        predictions = new
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
        if new.isEmpty, let suggestions {
            suggestionBar.show(suggestions)
        } else if new.isEmpty, suggestions == nil, let typed = result.typed {
            showTypingSuggestions(for: typed.word, tail: typed.tail.count, found: result.found ?? [])
        } else if new.isEmpty, suggestions == nil, !WordAtCursor.startsWord(result.after),
                  let word = addableWord(before: result.text)
        {
            // Nothing to predict after a word the dictionary doesn't know: offer to add it.
            suggestionBar.showActions([nil, .init(title: "Add “\(word)”") { [weak self] in self?.addWord(word) }, nil])
        } else {
            suggestionBar.showPredictions(new)
        }
    }

    /// Waits for the bar's lookups and shows them (tests; a tap on the bar).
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
        let proxy = textDocumentProxy
        let after = proxy.documentContextAfterInput ?? ""
        let tail = String(after.prefix(typedWordTail))
        guard ((proxy.documentContextBeforeInput ?? "") + tail).hasSuffix(typed) else { return }
        let rest = after.dropFirst(tail.count)
        if !tail.isEmpty {
            proxy.adjustTextPosition(byCharacterOffset: tail.count)
        }
        // The word itself tapped while it's shown in quotes (not a known word): keep it as a
        // word, wherever it is (user report, 2026-11-14: tapping "USB-C" after going back to it
        // did nothing; only a word just finished got Add).
        let adds = word == typed && learnsInThisField && typed.count >= 2 && !isForeign(typed)
            && !learnedWords.isSwipeable(typed, lexicon: lexicon)
            && !learnedWords.isSwipeable(typed.lowercased(), lexicon: lexicon)
        if word != typed {
            // Passing over the best suggestion for the other is a weak rejection.
            if typingSuggestions.count > 1, let best = typingSuggestions.first, word != best,
               typingSuggestions.contains(word)
            {
                rejectWord(dictionarySpelling(of: best), weight: LearnedWords.weakRejection)
            }
            for _ in 0 ..< typed.count {
                proxy.deleteBackward()
            }
            proxy.insertText(word)
            learnPickedSuggestion(word, casing: .asIs)
        }
        // At the end of the text, or in front of the next word: a space follows.
        if rest.isEmpty || typingBeforeNextWord {
            // "i" tapped in the bar: capitalise it as the space does.
            _ = capitalizePronoun(before: " ")
            learnFinishedWord()
            proxy.insertText(" ")
            noteAutomaticSpace()
        }
        typedWord = nil
        typedWordTail = 0
        typingSuggestions = []
        updateAutoShift()
        updatePredictions()
        if adds {
            addWord(typed)
        }
        noteOwnEdit()
    }

    // MARK: - Adding and forgetting words

    /// The word just finished (only spaces or punctuation after it), if it can't be swiped
    /// yet and learning is on. A capital from the start of a sentence is dropped, as in
    /// learning.
    func addableWord(before text: String) -> String? {
        guard learnsInThisField, let last = text.last, !(last.isLetter || last.isNumber) else { return nil }
        let trimmed = String(text.reversed().drop { !($0.isLetter || $0.isNumber) }.reversed())
        guard let finished = FinishedWord(textBeforeCursor: trimmed), finished.word.count >= 2,
              !isForeign(finished.word)
        else { return nil }
        let word = learnedWords.spellingToLearn(
            finished.word, capitalizedByShift: finished.atSentenceStart, lexicon: lexicon
        )
        guard !learnedWords.isSwipeable(word, lexicon: lexicon),
              !learnedWords.isSwipeable(finished.word, lexicon: lexicon)
        else { return nil }
        return word
    }

    func addWord(_ word: String) {
        guard learnsInThisField else { return }
        learnedWords.addDeliberately(word)
        decoderEngine?.refreshLearnedWords()
        suggestionBar.showActions([nil, .init(title: "Added “\(word)”", style: .done) {}, nil])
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
            actions.append(.init(title: "Forget “\(learned)”", style: .destructive) { [weak self] in
                guard let self else { return }
                learnedWords.forget(learned)
                learnedPhrases.forget(learned)
                updatePersonalization()
                decoderEngine?.refreshLearnedWords()
                restoreBar()
            })
        }
        if let demoted {
            actions.append(.init(title: "Suggest normally") { [weak self] in
                self?.learnedWords.restore(demoted)
                self?.updatePersonalization()
                self?.restoreBar()
            })
        } else if let inDictionary {
            actions.append(.init(title: "Suggest “\(inDictionary)” less") { [weak self] in
                self?.learnedWords.demote(inDictionary)
                self?.updatePersonalization()
                self?.restoreBar()
            })
        }
        guard !actions.isEmpty else { return }
        isConfirmingForget = true
        let cancel = SuggestionBarView.Action(title: "Cancel") { [weak self] in self?.restoreBar() }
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
        recalledAfterCount = 0
        let proxy = textDocumentProxy
        if let previous = proxy.documentContextBeforeInput?.last, previous.isLetter || previous.isNumber {
            proxy.insertText(" ")
        }
        proxy.insertText(word + " ")
        noteAutomaticSpace()
        learnPickedSuggestion(word, casing: .asIs)
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    /// An empty bar (while a held backspace deletes words).
    func showNothingInBar() {
        predictions = []
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
        suggestionBar.show(nil)
    }

    func clearSuggestions() {
        guard suggestions != nil || !predictions.isEmpty else { return }
        showSuggestions(nil)
        isRecalled = false
        recalledAfterCount = 0
    }

    /// Swaps the swiped word for the tapped alternative.
    func replaceSwipedWord(with word: String) {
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
        updateAutoShift()
        noteOwnEdit()
    }
}

/// The bar's lookups off the main thread, and their latest result.
final class BarWork: @unchecked Sendable {
    struct Result: Sendable {
        var generation: Int
        var text: String
        var after: String
        var predictions: [String]
        var typed: WordAtCursor?
        var found: [String]?
    }

    let queue = DispatchQueue(label: "net.willis936.cursive.bar", qos: .userInitiated)
    private let lock = NSLock()
    private var latest: Result?

    func store(_ result: Result) {
        lock.withLock { latest = result }
    }

    func take() -> Result? {
        lock.withLock {
            defer { latest = nil }
            return latest
        }
    }
}
