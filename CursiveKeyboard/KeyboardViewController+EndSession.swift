import CursiveKeyboardKit
import UIKit

/// What the keyboard does as it goes away (moved out of `KeyboardViewController.swift` for
/// SwiftLint's size limits, 2026-12-01).
extension KeyboardViewController {
    func endSession() {
        isOnScreen = false
        // Drop the bar's and retroactive correction's work still under way (see `isOnScreen`).
        barGeneration += 1
        _ = retroWork.take()
        endPanelSearch()
        hideEmojiPicker()
        finishSwipeCorrection()
        swipedWords = []
        lastPairRevision = nil
        keptPairOriginals = []
        typingBeforeNextWord = false
        uncorrectedWord = nil
        lastRetroactiveCorrection = nil
        deletedSwipe = nil
        automaticSpaceContext = nil
        doubleSpacePeriodContext = nil
        wordDeleteContext = nil
        isDeletingWords = false
        keyboardView.clearWordTaps()
        commitPendingWord(ifLastWordIn: textDocumentProxy.documentContextBeforeInput ?? "")
        pendingPrevious = nil
        learnedWords.save()
        learnedPhrases.save()
        clearSessionCache()
        recentSwipes = []
        keptOriginals = []
        keptLowercaseAt = nil
        lastCorrection = nil
        clearSuggestions()
        recordsSinceSave = 0
        forgetBlindField()
        stopPracticeWatch()
        decoderEngine?.contextModel?.clearCache()
        Self.sharedEmojiCatalog = nil
        Self.sharedOffensiveWords = nil
    }
}
