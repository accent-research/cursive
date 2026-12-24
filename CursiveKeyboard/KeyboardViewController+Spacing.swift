import CursiveKeyboardKit
import UIKit

/// Automatic spaces around tapped characters: a letter tapped right after a swiped word
/// starts a new word, and punctuation tapped right after a space the keyboard added itself
/// (picking a suggestion or prediction) goes before that space.
extension KeyboardViewController {
    /// Punctuation that attaches to the word before it.
    static let attachingPunctuation: Set<String> = [
        ".", ",", "!", "?", ";", ":", "،", "؛", "؟", "۔", "։", "՞", "՜", "՛", "·",
    ]

    /// A deferred space goes after this punctuation typed right after a typed word
    /// ("word" + "." → "word." + pending space), after a closing quote/bracket ("(thanks)."),
    /// or after a digit for non-numeric punctuation ("at 5!"). Not after one letter
    /// ("e.g.", "U.S."), not after digits before `.`, `,`, or `:` (`3.14`, `1,000`, `5:45`),
    /// not before text that follows the cursor, not in sensitive or blind fields.
    func addsSpaceAfter(_ char: String, before: String) -> Bool {
        guard activeLanguage.usesWordSpaces else { return false }
        guard Self.attachingPunctuation.contains(char), !isSensitiveField, !isFieldBlind else { return false }
        if char == ".", suppressesPeriodAutoSpace(before: before) { return false }
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        guard after.first.map(\.isNewline) ?? true else { return false }
        if before.reversed().prefix(while: \.isLetter).count >= 2 { return true }
        if before.last.map(PunctuationSpacing.closesWord) == true { return true }
        return before.last?.isNumber == true && char != "." && char != "," && char != ":"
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

    /// Call right after inserting punctuation whose trailing space is deferred until the next word.
    func notePendingPunctuationSpace(expectedBefore: String? = nil) {
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        let context = expectedBefore ?? reported
        guard !context.isEmpty, !context.hasSuffix(" ") else {
            pendingPunctuationSpace = nil
            return
        }
        pendingPunctuationSpace = PendingPunctuationSpace(context: context, reportedAtInsert: reported)
    }

    /// The text still ends right after punctuation whose trailing space is deferred, untouched since.
    var isAfterPendingPunctuationSpace: Bool {
        guard let pending = pendingPunctuationSpace, !pending.context.isEmpty else { return false }
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        if reported == pending.context { return true }
        return pending.isLaggedAtInsert && reported == pending.reportedAtInsert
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
        guard case .backspace = action, let context, context.hasSuffix("."),
              proxy.documentContextBeforeInput == context
        else { return false }
        proxy.deleteBackward()
        proxy.insertText("  ")
        automaticSpace = nil
        pendingPunctuationSpace = nil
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
        if undo.hadPendingPunctuationSpace {
            let restored = String(undo.expectedBefore.dropLast(undo.replacement.count)) + undo.original
            automaticSpace = nil
            notePendingPunctuationSpace(expectedBefore: restored)
        } else if undo.hadAutomaticSpace {
            let restored = String(undo.expectedBefore.dropLast(undo.replacement.count)) + undo.original
            pendingPunctuationSpace = nil
            noteAutomaticSpace(expectedBefore: restored)
        } else {
            automaticSpace = nil
            pendingPunctuationSpace = nil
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
        // Double-space inserts a period with a deferred trailing space, like the system keyboard
        // without leaving trailing whitespace at the end of a message.
        if keyboardView.settings.doubleSpacePeriodEnabled, !isFieldBlind,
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
                proxy.insertText(".")
                let expected = text + "."
                doubleSpacePeriodContext = expected
                notePendingPunctuationSpace(expectedBefore: expected)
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
            for: char, after: text, dashes: proxy.smartDashesType != .no, quotes: proxy.smartQuotesType != .no,
            language: activeLanguage
        )
    }

    /// A word swiped after `text` (where a space goes in first) starts a sentence there:
    /// "really?" + a swipe → "really? Then". Auto-shift only turns on once the space is typed.
    func swipeStartsSentence(after text: String) -> Bool {
        guard activeLanguage.script.hasCase, needsSpaceBeforeSwipedWord(after: text) else { return false }
        switch textDocumentProxy.autocapitalizationType ?? .sentences {
        case .words: return true
        case .sentences: return PunctuationSpacing.capitalizesNextWord(after: text)
        default: return false
        }
    }

    /// Handles a tap on the space key, materializing a deferred post-punctuation space once or
    /// swallowing a reflexive space after an existing automatic space.
    func typeSpace(in view: KeyboardView, space: KeySpaceState) {
        if space.afterPendingSpace {
            let preSpace = space.previousPendingSpace?.context ?? (textDocumentProxy.documentContextBeforeInput ?? "")
            textDocumentProxy.insertText(" ")
            noteAutomaticSpace(expectedBefore: preSpace + " ")
            automaticSpace?.swallowedSpace = true
        } else if isSpaceAlreadyAdded(afterAutomaticSpace: space.afterAutomaticSpace, previous: space.previousSpace) {
            if var preserved = space.previousSpace {
                preserved.swallowedSpace = true
                automaticSpace = preserved
            }
        } else {
            insertSpace()
        }
        // 123 and #+= go back to letters after a space, like the system keyboard; the
        // math layer stays, so "α + β" can be typed without switching back each time.
        if view.currentLayer == .numbers || view.currentLayer == .symbols {
            isOneShotNumbers = false
            view.setLayer(.letters)
        }
    }

    /// Snapshot of automatic and deferred post-punctuation space state captured before a key tap.
    struct KeySpaceState {
        var afterAutomaticSpace: Bool
        var previousSpace: AutomaticSpace?
        var afterPendingSpace: Bool
        var previousPendingSpace: PendingPunctuationSpace?
    }

    /// Inserts a tapped character, with deferred post-punctuation spacing. Returns whether a
    /// literal trailing space was inserted after it (now always false).
    @discardableResult
    func insertTappedCharacter(
        _ char: String, in view: KeyboardView, followsSwipe: Bool, space: KeySpaceState
    ) -> Bool {
        let proxy = textDocumentProxy
        let typed = char
        var char = char
        var before = space.afterAutomaticSpace
            ? (space.previousSpace?.context ?? proxy.documentContextBeforeInput ?? "")
            : space.afterPendingSpace
            ? (space.previousPendingSpace?.context ?? proxy.documentContextBeforeInput ?? "")
            : (proxy.documentContextBeforeInput ?? "")
        if let handled = handleDuplicateAbbreviationPeriod(char, followsSwipe: followsSwipe, before: before) {
            return handled
        }
        // "word " + "." → "word." (deferred space), and closing quotes/brackets likewise.
        let movesSpace = space.afterAutomaticSpace && movesAutomaticSpace(before: char, fullBefore: before)
        if movesSpace {
            proxy.deleteBackward()
            before = String(before.dropLast())
        }
        if space.afterPendingSpace && !movesSpace && materializesPendingSpace(before: char, after: before) {
            proxy.insertText(" ")
            before += " "
        }
        let smart = smartReplacement(for: char, after: before)
        let smartRawDeleted = applySmartReplacement(smart, to: &char, before: &before)
        if followsSwipe, activeLanguage.usesWordSpaces, !space.afterPendingSpace,
           PunctuationSpacing.startsNewToken(char, after: before)
        {
            learnFinishedWord()
            proxy.insertText(" ")
            before += " "
        }
        let beforeInserted = before
        let spacesAfter = !movesSpace && addsSpaceAfter(typed, before: before)
        let inserted = insertCasedOrHangul(char, before: &before, in: view)
        let defersSpace = (movesSpace || spacesAfter || shouldKeepPendingSpace(
            typed: typed, inserted: inserted, beforeInserted: beforeInserted, afterPending: space.afterPendingSpace
        )) && !(typed == "." && suppressesPeriodAutoSpace(before: beforeInserted))
        if defersSpace { notePendingPunctuationSpace(expectedBefore: before) }
        if let smart, smart.deleteCount > 0 {
            smartPunctuationUndo = SmartPunctuationUndo(
                expectedBefore: before, replacement: inserted,
                original: smartRawDeleted + typed, hadPendingPunctuationSpace: defersSpace
            )
        }
        if view.shiftState == .once { view.shiftState = .off }
        if view.currentLayer != .letters, typed == "'" { view.setLayer(.letters) }
        return false
    }

    private func insertCasedOrHangul(_ char: String, before: inout String, in view: KeyboardView) -> String {
        let inserted = casedInsertedCharacter(char, in: view)
        guard activeLanguage == .ko, view.currentLayer == .letters,
              inserted.count == 1, let jamo = inserted.first, HangulComposer.isJamo(jamo)
        else {
            isComposingHangul = false
            textDocumentProxy.insertText(inserted)
            before += inserted
            return inserted
        }
        let step = HangulComposer.compose(jamo: jamo, after: isComposingHangul ? before.last : nil)
        if step.deletePrevious {
            textDocumentProxy.deleteBackward()
            before = String(before.dropLast())
        }
        textDocumentProxy.insertText(step.insert)
        before += step.insert
        isComposingHangul = true
        return inserted
    }

    func handleHangulBackspaceIfComposing(backspaceCount: Int) -> Bool {
        guard activeLanguage == .ko, isComposingHangul, !isHoldingBackspace, backspaceCount == 1,
              let previous = textDocumentProxy.documentContextBeforeInput?.last
        else { return false }
        if let reduced = HangulComposer.decomposeOnBackspace(previous) {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(reduced)
            return true
        }
        isComposingHangul = false
        return false
    }

    private func casedInsertedCharacter(_ char: String, in view: KeyboardView) -> String {
        guard view.currentLayer == .letters, view.shiftState != .off, char.count == 1 else { return char }
        return activeLanguage.uppercasedCharacter(char)
    }

    private func shouldKeepPendingSpace(
        typed: String, inserted: String, beforeInserted: String, afterPending: Bool
    ) -> Bool {
        afterPending && keepsPendingSpace(after: typed, inserted: inserted, beforeInserted: beforeInserted)
    }

    private func movesAutomaticSpace(before char: String, fullBefore: String) -> Bool {
        Self.attachingPunctuation.contains(char)
            || PunctuationSpacing.role(of: char, after: String(fullBefore.dropLast())) == .closing
    }

    private func closesOpenSingleQuote(after before: String) -> Bool {
        let paragraph = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        let pair = activeLanguage.singleQuotes
        return paragraph.count { String($0) == pair.opening } > paragraph.count { String($0) == pair.closing }
    }

    private func materializesPendingSpace(before char: String, after before: String) -> Bool {
        if PunctuationSpacing.startsNewToken(char, after: before) { return true }
        return char == "'" && !closesOpenSingleQuote(after: before)
    }

    private func keepsPendingSpace(after rawTyped: String, inserted: String, beforeInserted: String) -> Bool {
        if Self.attachingPunctuation.contains(rawTyped) { return true }
        if PunctuationSpacing.role(of: rawTyped, after: beforeInserted) == .closing { return true }
        if PunctuationSpacing.role(of: inserted, after: beforeInserted) == .closing { return true }
        return inserted == "”" || inserted == activeLanguage.doubleQuotes.closing
            || (rawTyped == "'" && inserted == activeLanguage.singleQuotes.closing)
            || (rawTyped == "'" && inserted == "’")
    }

    private func handleDuplicateAbbreviationPeriod(
        _ char: String, followsSwipe: Bool, before: String
    ) -> Bool? {
        guard char == ".", followsSwipe, before.hasSuffix(".") else { return nil }
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        guard !isSensitiveField, !isFieldBlind, !suppressesPeriodAutoSpace(before: String(before.dropLast())),
              after.first.map(\.isNewline) ?? true
        else { return false }
        notePendingPunctuationSpace(expectedBefore: before)
        return false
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
