import CursiveKeyboardKit
import UIKit

/// Automatic spaces around tapped characters: a letter tapped right after a swiped word
/// starts a new word, and punctuation tapped right after a space the keyboard added itself
/// (picking a suggestion or prediction) goes before that space.
extension KeyboardViewController {
    /// Punctuation that attaches to the word before it.
    static let attachingPunctuation: Set<String> = [".", ",", "!", "?", ";", ":"]

    /// A space goes in by itself after this punctuation typed right after a typed word
    /// ("word" + "." → "word. "), as it does after a swiped word (user, 2026-11-13: a period
    /// held on z after a typed word got no space). Not after one letter ("e.g.", "U.S."), not
    /// before text that follows the cursor, not in sensitive fields (addresses, URLs).
    func addsSpaceAfter(_ char: String, before: String) -> Bool {
        guard Self.attachingPunctuation.contains(char), !isSensitiveField,
              before.reversed().prefix(while: \.isLetter).count >= 2 else { return false }
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        return after.first.map(\.isNewline) ?? true
    }

    /// Safari's address bar (web search), web-address and email fields: the keyboard adds no
    /// space there by itself, only the space bar types one (user, 2026-12-01: "Get rid of
    /// injected spaces in the address bar"). No space between swiped words or after a swiped
    /// word, and no double-space period.
    var isAddressField: Bool {
        switch textDocumentProxy.keyboardType ?? .default {
        case .webSearch, .URL, .emailAddress: true
        default: false
        }
    }

    /// Call right after inserting a trailing space automatically.
    func noteAutomaticSpace() {
        automaticSpaceContext = textDocumentProxy.documentContextBeforeInput
    }

    /// The text still ends with the space the keyboard added, untouched since.
    var isAfterAutomaticSpace: Bool {
        guard let context = automaticSpaceContext, context.hasSuffix(" ") else { return false }
        return textDocumentProxy.documentContextBeforeInput == context
    }

    /// A backspace tap right after a double-space period puts the two spaces back, like
    /// undoing a correction (user, 2026-11-17: two spaces are wanted at times, e.g. to make
    /// room for a word mid-sentence). Returns true if it did (the tap is used up). Any other
    /// key, or a moved cursor, ends the chance; shift and layer keys leave it be.
    func undoDoubleSpacePeriod(for action: KeyAction) -> Bool {
        switch action {
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard, .emoji:
            return false
        default:
            break
        }
        let context = doubleSpacePeriodContext
        doubleSpacePeriodContext = nil
        let proxy = textDocumentProxy
        guard case .backspace = action, let context, context.hasSuffix(". "),
              proxy.documentContextBeforeInput == context
        else { return false }
        proxy.deleteBackward()
        proxy.deleteBackward()
        proxy.insertText("  ")
        automaticSpaceContext = nil
        clearSuggestions()
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
        return true
    }

    /// The space key.
    func insertSpace() {
        let proxy = textDocumentProxy
        // Double-space inserts a period, like the system keyboard.
        if keyboardView.settings.doubleSpacePeriodEnabled, !isAddressField,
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
                doubleSpacePeriodContext = proxy.documentContextBeforeInput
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
        case .sentences: return PunctuationSpacing.capitalizesNextWord(after: text)
        default: return false
        }
    }

    /// Inserts a tapped character, with the automatic spacing above. Returns whether a space
    /// went in after it by itself.
    @discardableResult
    func insertTappedCharacter(
        _ char: String, in view: KeyboardView, followsSwipe: Bool, afterAutomaticSpace: Bool
    ) -> Bool {
        let proxy = textDocumentProxy
        let typed = char
        var char = char
        var before = proxy.documentContextBeforeInput ?? ""
        // A swiped abbreviation already has its period ("Mr.", "e.g."): a period typed out of
        // habit right after it isn't doubled (2026-11-12, when they joined the dictionary).
        if char == ".", followsSwipe, before.hasSuffix(".") {
            return false
        }
        // "word " + "." → "word. ", and a closing quote or bracket likewise: the space the
        // keyboard added goes after the punctuation. Taken out first, so smart punctuation
        // sees what's really before ("so.." + "." → "so…").
        let movesSpace = afterAutomaticSpace
            && (Self.attachingPunctuation.contains(char) || PunctuationSpacing.role(
                of: char,
                after: String(before.dropLast())
            ) == .closing)
        if movesSpace {
            proxy.deleteBackward()
            before = proxy.documentContextBeforeInput ?? ""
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
        if followsSwipe, startsWord || role == .opening, !isAddressField {
            learnFinishedWord()
            proxy.insertText(" ")
        }
        let spacesAfter = !movesSpace && addsSpaceAfter(char, before: before)
        let shifted = view.currentLayer == .letters && view.shiftState != .off
        proxy.insertText(shifted && char.count == 1 ? char.uppercased() : char)
        if movesSpace || spacesAfter {
            proxy.insertText(" ")
        }
        // Still the keyboard's own space: more punctuation ("?!", "...") goes before it too.
        if movesSpace || spacesAfter {
            noteAutomaticSpace()
        }
        if view.shiftState == .once {
            view.shiftState = .off
        }
        if view.currentLayer != .letters, typed == "'" {
            view.setLayer(.letters)
        }
        return spacesAfter
    }

    /// A space tapped right after the space that went in by itself after punctuation is
    /// already there: it isn't doubled ("word. " + space stays "word. ").
    func isSpaceAlreadyAdded(afterAutomaticSpace: Bool) -> Bool {
        guard afterAutomaticSpace, let before = textDocumentProxy.documentContextBeforeInput,
              before.hasSuffix(" "), let mark = before.dropLast().last
        else { return false }
        return Self.attachingPunctuation.contains(String(mark))
            || PunctuationSpacing.role(of: String(mark), after: String(before.dropLast(2))) == .closing
    }
}

extension KeyAction {
    /// Shift and layer keys: the next tapped key still counts as "right after" what came
    /// before (punctuation lives on the 123 layer).
    var keepsTextUnchanged: Bool {
        switch self {
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard, .emoji: true
        default: false
        }
    }
}
