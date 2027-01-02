import CursiveKeyboardKit
import UIKit

/// Low-friction undo chips and recent autocorrection recall in the suggestions bar.
extension KeyboardViewController {
    private static let recentCorrectionLimit = 20

    var hasActiveUndoChip: Bool {
        retroactiveUndoBar != nil
            || pendingWordDeleteUndo != nil
            || suggestionBar.revisionPillTitle != nil
    }

    var canApplyBarWork: Bool {
        isOnScreen && pendingWordDeleteUndo == nil && !isComposingPreedit && !isConfirmingForget
            && selectionSuggestions == nil && !isDeletingWords
    }

    // MARK: - Retroactive and pair-revision undo chips

    @discardableResult
    func showRetroactiveUndoChip(_ correction: RetroactiveCorrection) -> Bool {
        guard !isConfirmingForget, pendingWordDeleteUndo == nil, !hidesTypedText else { return false }
        let undoTitle = String(localized: "Undo “\(correction.original)”", bundle: KeyboardStrings.bundle)
        let action = SuggestionBarView.Action(title: undoTitle) { [weak self] in
            self?.revertRetroactiveFromBar()
        }
        suggestionBar.showRevisionPill(action)
        return true
    }

    func showPairRevisionUndoChip(originalFirst: String) {
        guard !isConfirmingForget, pendingWordDeleteUndo == nil, !hidesTypedText else { return }
        let undoTitle = String(localized: "Undo “\(originalFirst)”", bundle: KeyboardStrings.bundle)
        let action = SuggestionBarView.Action(title: undoTitle) { [weak self] in
            self?.revertPairFromBar()
        }
        suggestionBar.showRevisionPill(action)
    }

    func syncRevisionPillForAction(_ action: KeyAction) {
        guard !action.keepsTextUnchanged else { return }
        if retroactiveUndoBar == nil {
            suggestionBar.showRevisionPill(nil)
        }
    }

    private func revertPairFromBar() {
        guard undoPairRevision() else {
            lastPairRevision = nil
            updatePredictions()
            return
        }
        updateAutoShift()
        noteOwnEdit()
    }

    func revertRetroactiveFromBar() {
        discardPendingBarWork()
        guard let correction = retroactiveUndoBar ?? lastRetroactiveCorrection else { return }
        retroactiveUndoBar = nil
        lastRetroactiveCorrection = nil
        suggestionBar.showRevisionPill(nil)
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        let prefix = correction.replacement + correction.tail
        var extraSuffix = ""
        if !before.hasSuffix(prefix), let range = before.range(of: prefix, options: .backwards) {
            let suffix = String(before[range.upperBound...])
            if suffix.count <= 24, !suffix.contains(where: \.isWhitespace) {
                extraSuffix = suffix
            }
        }
        guard before.hasSuffix(prefix + extraSuffix) else {
            updatePredictions()
            return
        }
        let fullTail = correction.tail + extraSuffix
        for _ in 0 ..< correction.replacement.count + fullTail.count {
            proxy.deleteBackward()
        }
        proxy.insertText(correction.original + fullTail)
        recordRetroactiveUndoKept(correction)
        let replacedPrev = SwipeContext.words(before: correction.replacement).last ?? correction.replacement
        if let pending = pendingPrevious, pending.previous.lowercased() == replacedPrev.lowercased() {
            pendingPrevious = (pending.word, correction.original)
        }
        if let pending3 = pendingPrePrevious, pending3.second.lowercased() == replacedPrev.lowercased() {
            pendingPrePrevious = PendingTriple(word: pending3.word, first: pending3.first, second: correction.original)
        }
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    // MARK: - Hold-backspace word-delete undo chip

    func keyboardViewWillBeginBackspaceHold(_: KeyboardView) {
        isHoldingBackspace = true
        isDeletingWords = false
        wordDeleteContext = nil
        restoredBackspaceBefore = nil
        pendingBackspaceRestoreBase = nil
        deletedWordsBuffer = ""
        pendingWordDeleteUndo = nil
    }

    func keyboardViewDidBeginRepeatingBackspace(_: KeyboardView) {
        guard !isPanelSearching, !isEmojiSearching else { return }
        isDeletingWords = true
        clearSuggestions()
        showNothingInBar()
    }

    func recordCharacterBackspaceDeletion(count: Int) {
        guard isHoldingBackspace, !isPanelSearching, !isEmojiSearching, count > 0 else { return }
        let proxy = textDocumentProxy
        if count == 1, let selected = proxy.selectedText, !selected.isEmpty {
            appendDeletedWords(selected)
            wordDeleteContext = nil
            return
        }
        let reported = proxy.documentContextBeforeInput ?? ""
        let before = BackspaceRepeat.wordDeleteBase(reported: reported, last: wordDeleteContext)
        let deleteCount = min(count, before.count)
        guard deleteCount > 0 else { return }
        let deleted = String(before.suffix(deleteCount))
        appendDeletedWords(deleted)
        wordDeleteContext = .init(
            reported: reported, expected: String(before.dropLast(deleteCount)), deleted: deleted
        )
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
        let deleted = String(before.suffix(count))
        appendDeletedWords(deleted)
        wordDeleteContext = .init(
            reported: reported, expected: String(before.dropLast(count)), deleted: deleted
        )
        // The proxy can lag here (see above): use the text we expect.
        beginSwipeCorrectionAfterDeletion(textBefore: String(before.dropLast(count)))
        updateAutoShift()
        noteOwnEdit()
    }

    func appendDeletedWords(_ deleted: String) {
        guard !hidesTypedText, !deleted.isEmpty else { return }
        let combined = deleted + deletedWordsBuffer
        if combined.count > 120 {
            let trimmed = String(combined.suffix(120))
            if let space = trimmed.firstIndex(of: " ") {
                deletedWordsBuffer = String(trimmed[trimmed.index(after: space)...])
            } else {
                deletedWordsBuffer = trimmed
            }
        } else {
            deletedWordsBuffer = combined
        }
    }

    func keyboardViewDidEndDeletingWords(_ view: KeyboardView) {
        keyboardViewDidEndBackspaceHold(view, showUndo: true)
    }

    func keyboardViewDidEndBackspaceHold(_: KeyboardView, showUndo: Bool) {
        isHoldingBackspace = false
        isDeletingWords = false
        let buffer = deletedWordsBuffer
        let preDeleteBase = wordDeleteContext.map { $0.expected + buffer }
        deletedWordsBuffer = ""
        wordDeleteContext = nil
        restoredBackspaceBefore = nil
        pendingBackspaceRestoreBase = showUndo && !hidesTypedText && !buffer.isEmpty ? preDeleteBase : nil
        guard showUndo, !hidesTypedText, !buffer.isEmpty else {
            if showUndo {
                updatePredictions()
            }
            return
        }
        discardPendingBarWork()
        retroactiveUndoBar = nil
        lastPairRevision = nil
        suggestionBar.showRevisionPill(nil)
        pendingWordDeleteUndo = buffer
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if !trimmed.isEmpty, trimmed.count <= 18 {
            title = String(localized: "Undo “\(trimmed)”", bundle: KeyboardStrings.bundle)
        } else {
            let count = max(1, trimmed.split(whereSeparator: \.isWhitespace).count)
            title = count == 1
                ? String(localized: "Undo delete", bundle: KeyboardStrings.bundle)
                : String(localized: "Undo delete (\(count) words)", bundle: KeyboardStrings.bundle)
        }
        typingSession.bar.clearOverlay()
        let action = SuggestionBarView.Action(title: title) { [weak self] in
            self?.restoreDeletedWords()
        }
        suggestionBar.showActions([nil, action, nil])
    }

    func clearPendingBackspaceUndo(includeRestored: Bool = true) {
        pendingWordDeleteUndo = nil
        pendingBackspaceRestoreBase = nil
        if includeRestored {
            restoredBackspaceBefore = nil
        }
    }

    func clearUndoChipsForPrivateMode() {
        discardPendingBarWork()
        let hadVisibleChip = hasActiveUndoChip
        deletedWordsBuffer = ""
        clearPendingBackspaceUndo()
        retroactiveUndoBar = nil
        lastPairRevision = nil
        lastCorrection = nil
        tappedWords.removeAll()
        suggestionBar.showRevisionPill(nil)
        guard hadVisibleChip else { return }
        if let suggestions, !suggestions.alternatives.isEmpty {
            suggestionBar.show(suggestions)
        } else {
            showNothingInBar()
        }
    }

    func keyboardViewCanReinterpretBackspaceAsSwipe(_: KeyboardView) -> Bool {
        !hidesTypedText && !isPanelSearching && !isEmojiSearching
    }

    func keyboardViewRestoreAbortedBackspaceForSwipe(_: KeyboardView) {
        guard let deleted = pendingWordDeleteUndo else { return }
        let preDeleteBase = pendingBackspaceRestoreBase
        pendingWordDeleteUndo = nil
        pendingBackspaceRestoreBase = nil
        deletedSwipe = nil
        finishSwipeCorrection()
        let fallback = (textDocumentProxy.documentContextBeforeInput ?? "") + deleted
        typingSession.restoredBackspaceBefore = preDeleteBase ?? fallback
        textDocumentProxy.insertText(deleted)
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    func restoreDeletedWords() {
        discardPendingBarWork()
        guard let deleted = pendingWordDeleteUndo else { return }
        clearPendingBackspaceUndo()
        textDocumentProxy.insertText(deleted)
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    // MARK: - Recent autocorrection recall

    func noteRecentCorrection(original: String, replacement: String) {
        guard !hidesTypedText, original != replacement else { return }
        recentCorrections.removeAll { $0.replacement.lowercased() == replacement.lowercased() }
        recentCorrections.append(CorrectionRecord(original: original, replacement: replacement))
        if recentCorrections.count > Self.recentCorrectionLimit {
            recentCorrections.removeFirst(recentCorrections.count - Self.recentCorrectionLimit)
        }
    }

    func recentCorrection(for word: String) -> CorrectionRecord? {
        guard !hidesTypedText else { return nil }
        return recentCorrections.last {
            $0.replacement == word || $0.replacement.lowercased() == word.lowercased()
        }
    }

    func restoreRecentCorrectionIfNeeded(replaced: String, with original: String) {
        guard let record = recentCorrection(for: replaced), record.original == original else { return }
        keptOriginals.insert(original.lowercased())
        rejectWord(dictionarySpelling(of: replaced))
    }
}
