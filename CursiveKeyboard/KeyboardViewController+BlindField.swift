import CursiveKeyboardKit
import UIKit

/// Fields that don't show the keyboard their text (user report, 2026-11-16: Termius, editing
/// in nano). A terminal view takes what the keyboard types but reports none of it back
/// (`documentContextBeforeInput` stays empty, stale or unrelated), and the app's own toolbar
/// keys never reach the keyboard. Going by that report, swiped words ran together into one
/// long word, which the keyboard then offered to add to the dictionary.
///
/// After the keyboard types a letter or a swiped word, the field must report text ending with
/// it. If it doesn't, the field is *blind* until it reports something else (the app changed
/// it, or a new field), or the keyboard goes away. While blind: each swiped word is spaced
/// from what the keyboard itself typed there, nothing is learned, rejected or offered for
/// Add, and nothing that reads the field's text is used (autocorrect, predictions, tap-typing
/// suggestions, swipe context, recalled swipes). Ordinary fields never get here.
///
/// Also here: a word the app itself added to while it was being typed (the field reports
/// "hello" + text the keyboard never typed). That word isn't the user's: it isn't learned or
/// offered, and the words after it are learned as usual.
extension KeyboardViewController {
    /// What the keyboard knows about a field that doesn't show its text.
    struct BlindField {
        /// What the field reported when it was found blind (before and after the cursor).
        var reported: (before: String, after: String)
        /// What the keyboard typed since then, as far as it knows (for spacing only).
        var typed: String
    }

    /// How much of what was typed into a blind field is kept for spacing.
    static let blindTypedLimit = 64

    var isFieldBlind: Bool {
        blindField != nil
    }

    /// The text before the cursor to decide spacing by: the field's, or in a blind field what
    /// the keyboard typed there.
    var textBeforeForSpacing: String {
        blindField?.typed ?? textDocumentProxy.documentContextBeforeInput ?? ""
    }

    /// The keyboard just typed `inserted` (a letter, or a swiped word with its space): checks
    /// that the field shows it. Letters only are compared, ignoring case (an app may
    /// capitalise what it gets).
    func checkFieldShows(inserted: String) {
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        let word = inserted.trimmingCharacters(in: .whitespaces)
        if before.lowercased().hasSuffix(word.lowercased()) {
            if blindField != nil {
                forgetBlindField()
                updatePersonalization()
            }
            return
        }
        if var blind = blindField {
            blind.typed = String((blind.typed + inserted).suffix(Self.blindTypedLimit))
            blindField = blind
            return
        }
        blindField = BlindField(
            reported: (before, proxy.documentContextAfterInput ?? ""),
            typed: String(inserted.suffix(Self.blindTypedLimit))
        )
        // What the field reported isn't what was typed: nothing finished there is learned.
        pendingWord = nil
        pendingPrevious = nil
        pendingPrePrevious = nil
        lastCorrection = nil
        updatePersonalization()
        if !isTesting {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isOnScreen else { return }
                    self.refreshBlindFieldIfProxyUpdated()
                }
            }
        }
    }

    /// Clears `blindField` if the proxy has asynchronously caught up since `checkFieldShows`
    /// (UIKit does not invoke `textDidChange` for the keyboard's own `insertText`).
    func refreshBlindFieldIfProxyUpdated() {
        guard let blind = blindField else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        if blind.reported.before != before || blind.reported.after != after {
            forgetBlindField()
            updatePersonalization()
        }
    }

    /// Keeps track of what a key typed into a blind field (after the key's own edit).
    func noteBlindFieldTyping(_ action: KeyAction, backspaceCount: Int) {
        guard var blind = blindField else { return }
        switch action {
        case let .character(char):
            // Letters were noted as they were checked.
            let isWordStart = char.first.map { $0.isLetter || $0.isNumber } ?? false
            if !isWordStart {
                blind.typed += char
            }
        case .space:
            blind.typed += " "
        case .returnKey:
            blind.typed = ""
        case .tab:
            blind.typed += "\t"
        case .backspace:
            blind.typed = String(blind.typed.dropLast(backspaceCount))
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard, .emoji:
            return
        }
        blind.typed = String(blind.typed.suffix(Self.blindTypedLimit))
        blindField = blind
    }

    /// The field reported a change (`textDidChange`, `selectionDidChange`), before the record
    /// of the keyboard's own last edit is updated. A blind field that now reports something
    /// else is trusted again; text the app put onto the word at the cursor is noted.
    func noteFieldChange(before: String, after: String) {
        if let blind = blindField, blind.reported.before != before || blind.reported.after != after {
            forgetBlindField()
            updatePersonalization()
        }
        // The app changed the text itself (not a cursor move, not only a deletion), and the
        // word before the cursor is now one the keyboard didn't leave there.
        guard let own = ownEditContext, own.before + own.after != before + after, !own.before.hasPrefix(before)
        else { return }
        let word = Self.trailingWord(of: before)
        if !word.isEmpty, word != Self.trailingWord(of: own.before) {
            foreignWord = word
            pendingWord = nil
        }
    }

    /// `word` (just finished, or tapped in the bar) starts with text the app added by itself.
    func isForeign(_ word: String) -> Bool {
        guard let foreignWord else { return false }
        return word.hasPrefix(foreignWord)
    }

    func forgetBlindField() {
        blindField = nil
        foreignWord = nil
    }

    /// The word characters right before the end of `text` ("" after a space).
    static func trailingWord(of text: String) -> String {
        String(text.reversed().prefix(while: FinishedWord.isWordCharacter).reversed())
    }
}
