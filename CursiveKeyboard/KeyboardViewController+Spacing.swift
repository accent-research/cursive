import CursiveKeyboardKit
import UIKit

/// Automatic spaces around tapped characters: a letter tapped right after a swiped word
/// starts a new word, and punctuation tapped right after a space the keyboard added itself
/// (picking a suggestion or prediction) goes before that space.
extension KeyboardViewController {
    /// Punctuation that attaches to the word before it.
    static let attachingPunctuation: Set<String> = [".", ",", "!", "?", ";", ":"]

    /// Call right after inserting a trailing space automatically.
    func noteAutomaticSpace() {
        automaticSpaceContext = textDocumentProxy.documentContextBeforeInput
    }

    /// The text still ends with the space the keyboard added, untouched since.
    var isAfterAutomaticSpace: Bool {
        guard let context = automaticSpaceContext, context.hasSuffix(" ") else { return false }
        return textDocumentProxy.documentContextBeforeInput == context
    }

    /// The space key.
    func insertSpace() {
        let proxy = textDocumentProxy
        // Double-space inserts a period, like the system keyboard.
        if keyboardView.settings.doubleSpacePeriodEnabled,
           let before = proxy.documentContextBeforeInput, before.hasSuffix(" "),
           before.count >= 2
        {
            let previous = before[before.index(before.endIndex, offsetBy: -2)]
            if previous.isLetter || previous.isNumber {
                proxy.deleteBackward()
                proxy.insertText(". ")
                return
            }
        }
        proxy.insertText(" ")
    }

    /// Inserts a tapped character, with the automatic spacing above.
    func insertTappedCharacter(
        _ char: String, in view: KeyboardView, followsSwipe: Bool, afterAutomaticSpace: Bool
    ) {
        let proxy = textDocumentProxy
        let startsWord = char.first.map { $0.isLetter || $0.isNumber } ?? false
        if followsSwipe, startsWord {
            learnFinishedWord()
            proxy.insertText(" ")
        }
        // "word " + "." → "word. "
        let movesSpace = afterAutomaticSpace && Self.attachingPunctuation.contains(char)
        if movesSpace {
            proxy.deleteBackward()
        }
        let shifted = view.currentLayer == .letters && view.shiftState != .off
        proxy.insertText(shifted ? char.uppercased() : char)
        if movesSpace {
            proxy.insertText(" ")
        }
        if view.shiftState == .once {
            view.shiftState = .off
        }
        if view.currentLayer != .letters, char == "'" {
            view.setLayer(.letters)
        }
    }
}

extension KeyAction {
    /// Shift and layer keys: the next tapped key still counts as "right after" what came
    /// before (punctuation lives on the 123 layer).
    var keepsTextUnchanged: Bool {
        switch self {
        case .shift, .switchLayer, .nextKeyboard: true
        default: false
        }
    }
}
