import CursiveKeyboardKit
import UIKit

/// Leading-space insertion and Backspace-over-space suppression for swiped words and
/// chained single-letter swipe-up capitals.
extension KeyboardViewController {
    func noteDeletedSpace(before: String, hasSelection: Bool, count: Int) {
        if !hasSelection, count == 1, before.hasSuffix(" ") {
            suppressSpaceBeforeSwipeAt = String(before.dropLast())
        }
    }

    struct SwipeSpacingState {
        var suppressedAt: String?
        var chainedCapAt: String?
    }

    func insertSwipedToken( // swiftlint:disable:this function_parameter_count
        path: SwipePath, word: String, candidates: [String],
        restoredBefore: String?, spacing: SwipeSpacingState, in view: KeyboardView
    ) {
        let isSingleLetterSwipeUp = path.capitalizesFirstLetter && candidates.count == 1 && word.count == 1
        let spacingBefore = restoredBefore ?? textBeforeForSpacing
        let suppressSpace = shouldSuppressSwipeSpace(
            isSingleLetterSwipeUp: isSingleLetterSwipeUp,
            before: spacingBefore,
            suppressedAt: spacing.suppressedAt,
            chainedCapAt: spacing.chainedCapAt,
            in: view
        )
        let spaced = insertSwipedWord(word, after: restoredBefore, suppressLeadingSpace: suppressSpace)
        if isSingleLetterSwipeUp {
            lastSingleLetterSwipeUpBefore = spacingBefore + (spaced ? " " : "") + word
        }
    }

    func shouldSuppressSwipeSpace(
        isSingleLetterSwipeUp: Bool,
        before: String,
        suppressedAt: String?,
        chainedCapAt: String?,
        in view: KeyboardView
    ) -> Bool {
        guard isSingleLetterSwipeUp else { return false }
        if suppressedAt == before {
            return true
        }
        return view.shiftState != .locked && chainedCapAt == before
    }

    /// Puts a swiped word in, with a space before it where one belongs. Returns whether a leading
    /// space was inserted.
    @discardableResult
    func insertSwipedWord(
        _ word: String, after knownBefore: String? = nil, suppressLeadingSpace: Bool = false
    ) -> Bool {
        let proxy = textDocumentProxy
        let spaced = !suppressLeadingSpace && needsSpaceBeforeSwipedWord(after: knownBefore ?? textBeforeForSpacing)
        if spaced {
            // "i" then a swiped word: capitalise it as the space does.
            _ = capitalizePronoun(before: " ")
            recordPlainTappedTurnIfNeeded()
            learnFinishedWord()
            proxy.insertText(" ")
        }
        proxy.insertText(word)
        checkFieldShows(inserted: (spaced ? " " : "") + word)
        return spaced
    }
}
