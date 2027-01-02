import CursiveKeyboardKit
import UIKit

/// A selected word (user report, 2026-11-19: with a whole word selected, the bar showed
/// next-word predictions). iOS reports the text before and after a selection without it, so
/// the keyboard took the cursor for one after a finished word. With one word selected, the
/// bar shows replacements for it instead: a recently swiped word's alternatives, otherwise
/// spelling suggestions; tapping one replaces the selection.
extension KeyboardViewController {
    /// The selection, if it's one word.
    var selectedWord: String? {
        guard !hidesTypedText, let text = textDocumentProxy.selectedText, !text.isEmpty, text.count <= 48,
              text.allSatisfy(FinishedWord.isWordCharacter)
        else { return nil }
        return text
    }

    /// Shows replacements for the selected `word`; false if there are none.
    func showSelectionSuggestions(for word: String) -> Bool {
        if let swiped = recentSwipes.last(where: { $0.current == word }) {
            guard !swiped.alternatives.isEmpty else { return false }
            discardPendingBarWork()
            selectionSuggestions = swiped
            suggestionBar.show(swiped)
            return true
        }
        var list = spellingSuggestions(for: word)
        if let tapped = tappedWords.last(where: { $0.current == word }), !tapped.alternatives.isEmpty {
            let changes = dictionaryChanges
            let recalled = tapped.alternatives.filter { !changes.isTurnedOff($0) && $0 != word }
            list = recalled + list.filter { !recalled.contains($0) }
        }
        if let recalled = recentCorrection(for: word), recalled.original != word {
            list.removeAll { $0 == recalled.original }
            list.insert(recalled.original, at: 0)
        }
        return showSelectionList([word] + list)
    }

    private func showSelectionList(_ candidates: [String]) -> Bool {
        guard let shown = SwipeSuggestions(candidates: candidates, casing: .asIs),
              !shown.alternatives.isEmpty
        else { return false }
        discardPendingBarWork()
        selectionSuggestions = shown
        suggestionBar.show(shown)
        return true
    }

    /// Words like `word`, as typing suggestions finds them: none the user turned off, and
    /// ones they asked to see less of last.
    func spellingSuggestions(for word: String) -> [String] {
        let lexicons = decoderEngine?.lexiconsForTyping ?? [lexicon].compactMap(\.self)
        let changes = dictionaryChanges
        let demoted = suggestedLessWords
        let found = TypingSuggestions.suggestions(for: word, lexicons: lexicons, limit: SuggestionBarView.maxSlots + 3)
            .filter { !changes.isTurnedOff($0) && $0 != word }
        return found.filter { !demoted.contains($0) } + found.filter { demoted.contains($0) }
    }

    /// A word tapped in the bar while a word is selected: it replaces the selection.
    func replaceSelection(with word: String) {
        if let current = selectionSuggestions?.current {
            restoreRecentCorrectionIfNeeded(replaced: current, with: word)
        }
        selectionSuggestions = nil
        textDocumentProxy.insertText(word)
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }
}
