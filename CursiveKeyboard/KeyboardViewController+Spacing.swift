import CursiveKeyboardKit
import UIKit

/// Automatic spaces around tapped characters: a letter tapped right after a swiped word
/// starts a new word, and punctuation tapped right after a space the keyboard added itself
/// (picking a suggestion or prediction) goes before that space.
extension KeyboardViewController {
    /// Punctuation that attaches to the word before it.
    static let attachingPunctuation: Set<String> = [".", ",", "!", "?", ";", ":"]

    /// A space goes in by itself after this punctuation typed right after a typed word
    /// ("word" + "." → "word. "), after a closing quote/bracket ("(thanks)." → "(thanks). "),
    /// or after a digit for non-decimal punctuation ("at 5!" → "at 5! "). Not after one letter
    /// ("e.g.", "U.S."), not before text that follows the cursor, not in sensitive fields.
    func addsSpaceAfter(_ char: String, before: String) -> Bool {
        guard Self.attachingPunctuation.contains(char), !isSensitiveField else { return false }
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        guard after.first.map(\.isNewline) ?? true else { return false }
        if before.reversed().prefix(while: \.isLetter).count >= 2 { return true }
        if before.last.map(PunctuationSpacing.closesWord) == true { return true }
        return before.last?.isNumber == true && char != "." && char != ","
    }

    /// Call right after inserting a trailing space automatically. Passing `expectedBefore` keeps
    /// the recorded context exact when the host `textDocumentProxy` lags by one edit.
    func noteAutomaticSpace(expectedBefore: String? = nil) {
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        let context = expectedBefore ?? reported
        guard context.hasSuffix(" ") else {
            automaticSpace = nil
            return
        }
        automaticSpace = AutomaticSpace(context: context, reportedAtInsert: reported)
    }

    /// The text still ends with the space the keyboard added, untouched since.
    var isAfterAutomaticSpace: Bool {
        guard let space = automaticSpace, space.context.hasSuffix(" ") else { return false }
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        if reported == space.context { return true }
        return space.isLaggedAtInsert && reported == space.reportedAtInsert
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
        automaticSpace = nil
        clearSuggestions()
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
        return true
    }

    /// A backspace tap right after `--` → `—` or `...` → `…` restores the raw ASCII characters.
    func undoSmartPunctuation(for action: KeyAction) -> Bool {
        if action.keepsTextUnchanged { return false }
        let undo = smartPunctuationUndo
        smartPunctuationUndo = nil
        let proxy = textDocumentProxy
        guard case .backspace = action, let undo,
              proxy.documentContextBeforeInput == undo.expectedBefore
        else { return false }
        for _ in 0 ..< undo.replacement.count {
            proxy.deleteBackward()
        }
        proxy.insertText(undo.original)
        if undo.hadAutomaticSpace {
            let restored = String(undo.expectedBefore.dropLast(undo.replacement.count)) + undo.original
            noteAutomaticSpace(expectedBefore: restored)
        } else {
            automaticSpace = nil
        }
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
                let expected = text + ". "
                doubleSpacePeriodContext = expected
                noteAutomaticSpace(expectedBefore: expected)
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
        var before = afterAutomaticSpace
            ? (automaticSpace?.context ?? proxy.documentContextBeforeInput ?? "")
            : (proxy.documentContextBeforeInput ?? "")
        if let handled = handleDuplicateAbbreviationPeriod(char, followsSwipe: followsSwipe, before: before) {
            return handled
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
            before = String(before.dropLast())
        }
        let smart = smartReplacement(for: char, after: before)
        let smartRawDeleted = applySmartReplacement(smart, to: &char, before: &before)
        let role = PunctuationSpacing.role(of: char, after: before)
        let startsWord = char.first.map { $0.isLetter || $0.isNumber } ?? false
        if followsSwipe, startsWord || role == .opening {
            learnFinishedWord()
            proxy.insertText(" ")
            before += " "
        }
        let spacesAfter = !movesSpace && addsSpaceAfter(char, before: before)
        let inserted = view.currentLayer == .letters && view.shiftState != .off && char.count == 1
            ? char.uppercased() : char
        proxy.insertText(inserted)
        before += inserted
        let hasTrailingSpace = movesSpace || spacesAfter
        if hasTrailingSpace {
            proxy.insertText(" ")
            before += " "
            noteAutomaticSpace(expectedBefore: before)
        }
        if let smart, smart.deleteCount > 0 {
            let trailing = hasTrailingSpace ? " " : ""
            smartPunctuationUndo = SmartPunctuationUndo(
                expectedBefore: before, replacement: inserted + trailing,
                original: smartRawDeleted + typed + trailing, hadAutomaticSpace: hasTrailingSpace
            )
        }
        if view.shiftState == .once { view.shiftState = .off }
        if view.currentLayer != .letters, typed == "'" { view.setLayer(.letters) }
        return spacesAfter
    }

    private func handleDuplicateAbbreviationPeriod(
        _ char: String, followsSwipe: Bool, before: String
    ) -> Bool? {
        guard char == ".", followsSwipe, before.hasSuffix(".") else { return nil }
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        guard !isSensitiveField, after.first.map(\.isNewline) ?? true else { return false }
        textDocumentProxy.insertText(" ")
        noteAutomaticSpace(expectedBefore: before + " ")
        return true
    }

    private func applySmartReplacement(
        _ smart: (deleteCount: Int, insert: String)?, to char: inout String, before: inout String
    ) -> String {
        guard let smart else { return "" }
        let rawDeleted = String(before.suffix(smart.deleteCount))
        for _ in 0 ..< smart.deleteCount {
            textDocumentProxy.deleteBackward()
        }
        before = String(before.dropLast(smart.deleteCount))
        char = smart.insert
        return rawDeleted
    }

    /// A space tapped right after the space that went in by itself after punctuation is
    /// already there: it isn't doubled ("word. " + space stays "word. "), at most once.
    func isSpaceAlreadyAdded(afterAutomaticSpace: Bool, previous: AutomaticSpace?) -> Bool {
        guard afterAutomaticSpace, previous?.swallowedSpace != true,
              let before = previous?.context ?? textDocumentProxy.documentContextBeforeInput,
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
