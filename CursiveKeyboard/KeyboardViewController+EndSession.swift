import CursiveKeyboardKit
import UIKit

/// What the keyboard does as it goes away (moved out of `KeyboardViewController.swift` for
/// SwiftLint's size limits, 2026-12-01; consolidated through `TypingSession`, roadmap §2.2).
extension KeyboardViewController {
    func endSession() {
        isOnScreen = false
        // Drop the bar's and retroactive correction's work still under way (see `isOnScreen`).
        barGeneration += 1
        _ = retroWork.take()
        endPanelSearch()
        hideEmojiPicker()
        finishSwipeCorrection()
        keyboardView.clearWordTaps()
        commitPendingWord(ifLastWordIn: cachedTextBefore)
        learnedWords.save()
        learnedPhrases.save()
        clearSessionCache()
        clearSuggestions()
        typingSession.clearTransientEditingState()
        recordsSinceSave = 0
        forgetBlindField()
        stopPracticeWatch()
        decoderEngine?.contextModel?.clearCache()
        Self.sharedEmojiCatalog = nil
        Self.sharedOffensiveWords = nil
    }
}
