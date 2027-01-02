import CursiveKeyboardKit
import UIKit

/// Decoding swipes in pairs (design-notes item 23; user, 2026-11-18): a swipe right after a
/// swiped word may change that word when the two read better together ("in sorry" → "I'm
/// sorry"). Only between two swiped words, only the word just before, never a word the user
/// picked or typed over, and only while "Correct typos automatically" is on (its Strength sets
/// the margin). Undone like a correction: a backspace tap right after puts both words back,
/// and that first word isn't changed again until the keyboard closes.
extension KeyboardViewController {
    /// A pair revision just made, for the backspace that undoes it.
    struct PairRevisionRecord {
        var firstOriginal: SwipeSuggestions
        var firstRevised: SwipeSuggestions
        var secondOriginal: SwipeSuggestions
        var secondRevised: SwipeSuggestions
    }

    /// Called as a swipe's word is about to go in, with the cursor right after `previous`'s
    /// word: may change that word, and `new` to the pair's second word.
    func revisePreviousSwipe(_ previous: SwipeSuggestions?, new: inout SwipeSuggestions, textBefore: String) {
        lastPairRevision = nil
        guard let previous, let engine = decoderEngine, isAutocorrectActive, !isSensitiveField,
              !previous.swipeScores.isEmpty, !new.swipeScores.isEmpty,
              let first = previous.candidates.first, previous.current == previous.casing.apply(to: first),
              let second = new.candidates.first, new.current == new.casing.apply(to: second),
              !keptPairOriginals.contains(first.lowercased()), textBefore.hasSuffix(previous.current)
        else { return }
        let start = String(textBefore.dropLast(previous.current.count))
        guard let revision = engine.revisePair(
            first: previous.swipeScores, firstWord: first, second: new.swipeScores,
            before: SwipeContext.words(before: start),
            margin: SwipeDecoderEngine.pairMargin(for: keyboardView.settings.correctionStrength)
        ) else { return }
        var firstRevised = previous
        firstRevised.didReplace(with: previous.casing.apply(to: revision.first))
        guard var secondRevised = SwipeSuggestions(
            candidates: [revision.second] + new.candidates.filter { $0 != revision.second },
            casing: new.casing,
            includeUncasedCurrent: new.includeUncasedCurrent
        ) else { return }
        secondRevised.swipeScores = new.swipeScores
        let proxy = textDocumentProxy
        for _ in 0 ..< previous.current.count {
            proxy.deleteBackward()
        }
        proxy.insertText(firstRevised.current)
        replaceSwipeRecord(at: WordPosition.before(start), with: firstRevised)
        // The bar's state moves to the revised word, so going back into it offers the original.
        suggestions = firstRevised
        lastPairRevision = PairRevisionRecord(
            firstOriginal: previous, firstRevised: firstRevised, secondOriginal: new, secondRevised: secondRevised
        )
        announceCorrection(from: previous.current, to: firstRevised.current)
        new = secondRevised
    }

    /// A backspace tap right after a pair revision: both words go back to how they were read
    /// on their own. Returns whether it did (the tap is used up).
    func undoPairRevision() -> Bool {
        guard let record = lastPairRevision else { return false }
        lastPairRevision = nil
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        let revised = record.firstRevised.current + " " + record.secondRevised.current
        guard !isRecalled, suggestions?.current == record.secondRevised.current, before.hasSuffix(revised)
        else { return false }
        for _ in 0 ..< revised.count {
            proxy.deleteBackward()
        }
        let start = String(before.dropLast(revised.count))
        proxy.insertText(record.firstOriginal.current + " ")
        replaceSwipeRecord(at: WordPosition.before(start), with: record.firstOriginal)
        let secondStart = start + record.firstOriginal.current + " "
        proxy.insertText(record.secondOriginal.current)
        replaceSwipeRecord(at: WordPosition.before(secondStart), with: record.secondOriginal)
        keptPairOriginals.insert(record.firstOriginal.current.lowercased())
        // The word the user kept is the one to learn when the next word is finished.
        if pendingWord?.word == record.firstRevised.current {
            pendingWord?.word = record.firstOriginal.current
        }
        if pendingPrevious?.word == record.firstRevised.current {
            pendingPrevious?.word = record.firstOriginal.current
        }
        if pendingPrePrevious?.word == record.firstRevised.current {
            pendingPrePrevious?.word = record.firstOriginal.current
        }
        suggestions = record.firstOriginal
        showSuggestions(record.secondOriginal)
        suggestionBar.showRevisionPill(nil)
        updatePredictions()
        return true
    }

    /// Called as `punctuation` (`.`, `!`, `?`) is about to be typed after a swiped word: rescores
    /// the swipe with `P(end | context, word)` when the context model supports it.
    func reviseSwipeForSentenceEnd(for action: KeyAction, afterSwipe: Bool) -> LastCorrection? {
        guard afterSwipe, case let .character(punctuation) = action,
              punctuation == "." || punctuation == "!" || punctuation == "?",
              isAutocorrectActive, !isSensitiveField, !isRecalled,
              let current = suggestions, let engine = decoderEngine,
              !current.swipeScores.isEmpty,
              let first = current.candidates.first,
              current.current == current.casing.apply(to: first),
              !keptPairOriginals.contains(first.lowercased())
        else { return nil }
        let proxy = textDocumentProxy
        let textBefore = proxy.documentContextBeforeInput ?? ""
        guard current.isStillCurrent(textBeforeCursor: textBefore),
              PunctuationSpacing.endsSentence(textBefore + punctuation)
        else { return nil }
        let start = String(textBefore.dropLast(current.current.count))
        guard let revision = engine.reviseForSentenceEnd(
            candidates: current.swipeScores,
            currentWord: first,
            before: SwipeContext.words(before: start),
            margin: SwipeDecoderEngine.pairMargin(for: keyboardView.settings.correctionStrength)
        ) else { return nil }
        let revisedText = current.casing.apply(to: revision.word)
        var updated = current
        updated.didReplace(with: revisedText)
        for _ in 0 ..< current.current.count {
            proxy.deleteBackward()
        }
        proxy.insertText(revisedText)
        replaceSwipeRecord(at: WordPosition.before(start), with: updated)
        suggestions = updated
        let alts = Array(
            current.alternatives.filter { $0 != revisedText && $0 != current.current }
                .prefix(SuggestionBarView.maxSlots - 2)
        )
        return LastCorrection(
            original: current.current, replacement: revisedText, separator: punctuation, alternatives: alts
        )
    }

    /// The swipe record for the word at `position`, now `swipe`.
    private func replaceSwipeRecord(at position: String, with swipe: SwipeSuggestions) {
        guard let index = swipedWords.lastIndex(where: { $0.position == position }) else { return }
        swipedWords[index].swipe = swipe
        swipedWords[index].usesBefore = learnedUses(of: swipe.current)
        swipedWords[index].promoted = false
    }
}
