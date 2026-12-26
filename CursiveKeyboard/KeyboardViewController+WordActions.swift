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
        discardPendingBarWork()
        let addedTitle = String(localized: "Added “\(word)”", bundle: KeyboardStrings.bundle)
        suggestionBar.showActions([nil, .init(title: addedTitle, style: .done) {}, nil])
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
}
