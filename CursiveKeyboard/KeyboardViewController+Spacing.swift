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
            let text = String(before.dropLast())
            // After a word, or after a closing bracket or quote that doesn't already follow
            // the end of a sentence: "(see this)" and "“hi”" too (user report, 2026-11-12).
            let closes = PunctuationSpacing.closesWord(previous) && !PunctuationSpacing.endsSentence(text)
            if previous.isLetter || previous.isNumber || closes {
                proxy.deleteBackward()
                proxy.insertText(". ")
                return
            }
        }
        proxy.insertText(" ")
    }

    /// Smart punctuation for a tapped character, if it's on and the field allows it.
    private func smartReplacement(for char: String, after text: String) -> (deleteCount: Int, insert: String)? {
        let proxy = textDocumentProxy
        guard keyboardView.settings.smartPunctuationEnabled, !isSensitiveField else { return nil }
        // A field that turns smart punctuation off is respected, like the system keyboard does
        // (some apps and websites do; an override was tried and dropped, 2026-11-12).
        return PunctuationSpacing.smartReplacement(
            for: char, after: text, dashes: proxy.smartDashesType != .no, quotes: proxy.smartQuotesType != .no
        )
    }

    /// A word swiped after `text` (where a space goes in first) starts a sentence there:
    /// "really?" + a swipe → "really? Then". Auto-shift only turns on once the space is typed.
    func swipeStartsSentence(after text: String) -> Bool {
        guard PunctuationSpacing.needsSpaceBeforeWord(after: text) else { return false }
        switch textDocumentProxy.autocapitalizationType ?? .sentences {
        case .words: return true
        case .sentences: return PunctuationSpacing.endsSentence(text)
        default: return false
        }
    }

    /// Inserts a tapped character, with the automatic spacing above.
    func insertTappedCharacter(
        _ char: String, in view: KeyboardView, followsSwipe: Bool, afterAutomaticSpace: Bool
    ) {
        let proxy = textDocumentProxy
        let typed = char
        var char = char
        let before = proxy.documentContextBeforeInput ?? ""
        // A swiped abbreviation already has its period ("Mr.", "e.g."): a period typed out of
        // habit right after it isn't doubled (2026-11-12, when they joined the dictionary).
        if char == ".", followsSwipe, before.hasSuffix(".") {
            return
        }
        if let smart = smartReplacement(for: char, after: before) {
            for _ in 0 ..< smart.deleteCount {
                proxy.deleteBackward()
            }
            char = smart.insert
        }
        let role = PunctuationSpacing.role(of: char, after: before)
        let startsWord = char.first.map { $0.isLetter || $0.isNumber } ?? false
        // A letter, or an opening quote or bracket, right after a swiped word starts a new
        // word: 'name' + '"' → 'name "'.
        if followsSwipe, startsWord || role == .opening {
            learnFinishedWord()
            proxy.insertText(" ")
        }
        // "word " + "." → "word. ", and a closing quote or bracket likewise.
        let movesSpace = afterAutomaticSpace && (Self.attachingPunctuation.contains(char) || role == .closing)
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
        if view.currentLayer != .letters, typed == "'" {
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
