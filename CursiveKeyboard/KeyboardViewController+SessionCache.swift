import CursiveKeyboardKit
import UIKit

/// Ephemeral, RAM-only session cache lifecycle (`SessionCache`; `docs/privacy.md`).
///
/// Tracks words (and, when **Learn word pairs** is on, word pairs) confirmed in the current text
/// field, and clears immediately when the field changes (`currentDocumentIdentifier`), the
/// keyboard closes, Private Mode or a sensitive/blind field is active, learning is turned off, or
/// learned data is wiped.
extension KeyboardViewController {
    var isTouchCalibrationActive: Bool {
        !isPrivateModeOn && !isFieldBlind && textDocumentProxy.autocorrectionType != .no
    }

    func resetTouchCalibration() { typingSession.resetTouchCalibration() }

    func confirmPendingTouchTurn(stemBeforeCurrentWord stem: String) {
        guard isTouchCalibrationActive, let pending = pendingTouchTurn else {
            pendingTouchTurn = nil
            return
        }
        if FinishedWord.lastWords(in: stem, count: 1) == [pending.word] {
            touchCalibration.recordConfirmedWord(
                pending.word, tapContext: pending.tapContext, script: keyboardView.letterLayout.script
            )
        }
        pendingTouchTurn = nil
    }

    func beginSessionTracking() {
        sessionDocument = currentDocumentIdentifier
        resetTouchCalibration()
        clearSessionCache()
    }

    func syncSessionDocument() {
        let now = currentDocumentIdentifier
        if now != sessionDocument {
            sessionDocument = now
            pendingWord = nil
            pendingPrevious = nil
            pendingPrePrevious = nil
            uncorrectedWord = nil
            tappedWords.removeAll()
            keyboardView.clearWordTaps()
            resetTouchCalibration()
            clearSessionCache()
        }
    }

    func clearSessionCache() {
        resetTouchCalibration()
        tappedWords.removeAll()
        guard !sessionCache.isEmpty || decoderEngine?.sessionCache.isEmpty == false else { return }
        sessionCache = .empty
        decoderEngine?.sessionCache = .empty
    }

    func applySessionPersonalization() {
        if isPrivateModeOn || isFieldBlind {
            uncorrectedWord = nil
            tappedWords.removeAll()
            keyboardView.clearWordTaps()
        }
        if !isLearningActive || isFieldBlind {
            sessionCache = .empty
        }
        if !isTouchCalibrationActive {
            resetTouchCalibration()
        }
        if let decoderEngine, decoderEngine.sessionCache != sessionCache {
            decoderEngine.sessionCache = sessionCache
        }
    }

    func recordSessionWord(_ spelling: String, weight: Int) {
        guard learnsInThisField else { return }
        sessionCache.recordWord(spelling, weight: weight)
        decoderEngine?.sessionCache = sessionCache
    }

    func unrecordSessionWord(_ spelling: String, weight: Int) {
        guard weight > 0, !sessionCache.isEmpty else { return }
        sessionCache.unrecordWord(spelling, weight: weight)
        decoderEngine?.sessionCache = sessionCache
    }

    func recordSessionPair(_ spelling: String, after previous: String) {
        guard learnsInThisField else { return }
        sessionCache.recordPair(spelling, after: previous)
        decoderEngine?.sessionCache = sessionCache
    }

    func recordSessionTriple(_ spelling: String, after first: String, and second: String) {
        guard learnsInThisField else { return }
        sessionCache.recordTriple(spelling, after: first, and: second)
        decoderEngine?.sessionCache = sessionCache
    }

    func moveSessionPairs(_ fix: WordFix, newSpelling: String, oldCounted: Bool) {
        guard learnsInThisField, !sessionCache.isEmpty else { return }
        let prior = SwipeContext.words(before: fix.textBefore)
        if let previous = prior.last, oldCounted {
            if sessionCache.unrecordPair(fix.old, after: previous) {
                sessionCache.recordPair(newSpelling, after: previous)
            }
            if prior.count >= 2 {
                let first = prior[prior.count - 2]
                if sessionCache.unrecordTriple(fix.old, after: first, and: previous) {
                    sessionCache.recordTriple(newSpelling, after: first, and: previous)
                }
            }
        }
        if let next = Self.nextWord(in: fix.textAfter) {
            if sessionCache.unrecordPair(next, after: fix.old) {
                sessionCache.recordPair(next, after: newSpelling)
            }
            if let previous = prior.last,
               sessionCache.unrecordTriple(next, after: previous, and: fix.old)
            {
                sessionCache.recordTriple(next, after: previous, and: newSpelling)
            }
        }
        decoderEngine?.sessionCache = sessionCache
    }

    func forgetInSession(_ word: String) {
        guard !sessionCache.isEmpty else { return }
        sessionCache.forget(word)
        decoderEngine?.sessionCache = sessionCache
    }
}
