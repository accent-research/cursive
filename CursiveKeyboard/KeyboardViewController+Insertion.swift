import CursiveKeyboardKit
import UIKit

/// Typing new words in front of an existing one, with no space between (user, 2026-11-11):
/// the cursor was put at the start of a word, or right after a space before one. The word
/// being typed is only what's before the cursor; the word after it isn't part of it. Without
/// this the bar offered "bigcat" for "big" typed before "cat", and tapping it learned that.
///
/// Set when a word is started there, cleared when the user moves the cursor. Editing inside
/// an existing word (the cursor after a letter) still treats the whole word as the word.
extension KeyboardViewController {
    /// A word character is about to be typed: starting a word right in front of another?
    func noteTypingPosition(for action: KeyAction) {
        guard case let .character(char) = action, let first = char.first, FinishedWord.isWordCharacter(first)
        else { return }
        let proxy = textDocumentProxy
        // Carrying on with a word: it stays as it was.
        guard Self.wordEnd(of: proxy.documentContextBeforeInput ?? "").isEmpty else { return }
        typingBeforeNextWord = WordAtCursor.startsWord(proxy.documentContextAfterInput ?? "")
    }

    /// The keyboard's single mutating edit wrapper (roadmap §2.2): every change to the text
    /// field goes through here, so the cached `FieldSnapshot` never goes stale after an edit.
    func editField(_ edit: (UITextDocumentProxy) -> Void) {
        edit(textDocumentProxy)
        fieldSnapshot.invalidate()
    }

    /// The text after the cursor that counts as part of the word at the cursor.
    var textAfterCursorForWord: String {
        typingBeforeNextWord ? "" : textDocumentProxy.documentContextAfterInput ?? ""
    }

    /// The word at the cursor goes on after it (the cursor is inside a word).
    var wordContinuesPastCursor: Bool {
        WordAtCursor.startsWord(textAfterCursorForWord)
    }
}
