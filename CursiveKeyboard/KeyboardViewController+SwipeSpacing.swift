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

    func shouldSuppressSwipeSpace( // swiftlint:disable:this function_parameter_count
        path: SwipePath, word: String, candidates: [String],
        before: String, suppressedAt: String?, in view: KeyboardView
    ) -> Bool {
        if suppressedAt == before {
            return true
        }
        let isSingleLetterSwipeUp = path.capitalizesFirstLetter && candidates.count == 1 && word.count == 1
        return isSingleLetterSwipeUp && view.shiftState != .locked
            && before.last.map { $0.isLetter && $0.isUppercase } == true
    }

    /// Puts a swiped word in, with a space before it where one belongs.
    func insertSwipedWord(
        _ word: String, after knownBefore: String? = nil, suppressLeadingSpace: Bool = false
    ) {
        let proxy = textDocumentProxy
        let spaced = !suppressLeadingSpace && needsSpaceBeforeSwipedWord(after: knownBefore ?? textBeforeForSpacing)
        if spaced {
            // "i" then a swiped word: capitalise it as the space does.
            _ = capitalizePronoun(before: " ")
            learnFinishedWord()
            proxy.insertText(" ")
        }
        proxy.insertText(word)
        checkFieldShows(inserted: (spaced ? " " : "") + word)
    }
}
