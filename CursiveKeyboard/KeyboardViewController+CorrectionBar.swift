import CursiveKeyboardKit
import UIKit

/// Post-correction suggestion bar: runner-up candidates, proxy-lag tolerance, and replacement/undo
/// handling (split from `KeyboardViewController+Autocorrect.swift` for SwiftLint's size limits).
extension KeyboardViewController {
    /// Captures the proxy context right after inserting a correction so `currentCorrection` can
    /// survive 1-step XPC proxy lag in SwiftUI, WebKit, and Messages fields.
    func stampCorrectionContext(_ correction: LastCorrection, preBefore: String) -> LastCorrection {
        var stamped = correction
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        stamped.reportedAtInsert = reported
        let suffix = correction.replacement + correction.separator
        if reported.hasSuffix(suffix) {
            stamped.expectedBefore = reported
        } else if preBefore.hasSuffix(correction.original) {
            stamped.expectedBefore = String(preBefore.dropLast(correction.original.count)) + suffix
        } else {
            stamped.expectedBefore = nil
        }
        return stamped
    }

    /// Document context before cursor, falling back to `expectedBefore` when the proxy lags by 1 step.
    func effectiveBefore(for correction: LastCorrection) -> String {
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        let suffix = correction.replacement + correction.separator
        if reported.hasSuffix(suffix) {
            return reported
        }
        if let expected = correction.expectedBefore,
           expected != correction.reportedAtInsert,
           expected.hasSuffix(suffix),
           reported == correction.reportedAtInsert
        {
            return expected
        }
        return reported
    }

    /// Up to `maxSlots - 2` runner-up candidates to display after `[original | replacement]` in the correction bar.
    func buildCorrectionBarAlternatives(
        typed: String,
        replacement: String,
        atSentenceStart: Bool,
        spatialAlternatives: [String],
        lexicons: [Lexicon]
    ) -> [String] {
        let maxRunnerUps = SuggestionBarView.maxSlots - 2
        let changes = dictionaryChanges
        let demoted = suggestedLessWords
        let isDemoted = { (word: String) in demoted.contains(word) || demoted.contains(word.lowercased()) }
        var pool: [String] = []
        var seen: Set<String> = [typed, replacement]
        let casedTyped = atSentenceStart && typed.first?.isUppercase == true
        func append(_ raw: String) {
            guard !raw.isEmpty, !raw.contains(" ") else { return }
            let word: String = if casedTyped, raw == raw.lowercased() {
                SwipeSuggestions.Casing.capitalized.apply(to: raw)
            } else {
                raw
            }
            guard !changes.isTurnedOff(word), !changes.isTurnedOff(raw), seen.insert(word).inserted else { return }
            pool.append(word)
        }
        for alt in spatialAlternatives {
            append(alt)
        }
        if pool.count < maxRunnerUps, !lexicons.isEmpty {
            for alt in TypingSuggestions.suggestions(
                for: typed, lexicons: lexicons, limit: maxRunnerUps + 4, language: activeLanguage
            ) {
                append(alt)
            }
        }
        let ordered = pool.filter { !isDemoted($0) } + pool.filter(isDemoted)
        return Array(
            SwipeSuggestions.withoutAbbreviationVariants(ordered, shown: [typed, replacement]).prefix(maxRunnerUps)
        )
    }

    /// Puts the original back. A backspace tap drops the separator too (the user is
    /// editing the word); picking the original in the bar keeps it. Either way the original
    /// isn't corrected again while the keyboard is open, and is learned as a word, not a typo.
    func undoCorrection(_ correction: LastCorrection, keepSeparator: Bool) {
        keyboardView.clearWordTaps()
        pendingTouchTurn = nil
        automaticSpace = nil
        pendingPunctuationSpace = nil
        let proxy = textDocumentProxy
        let before = effectiveBefore(for: correction)
        for _ in 0 ..< correction.replacement.count + correction.separator.count {
            proxy.deleteBackward()
        }
        proxy.insertText(correction.original + (keepSeparator ? correction.separator : ""))
        lastCorrection = nil
        let restored = String(before.dropLast(correction.replacement.count + correction.separator.count))
            + correction.original
        let isCasingKeep = correction.original.lowercased() == correction.replacement.lowercased()
        // A capital put back down ("I" → "i", "Monday" → "monday") is kept for this one word
        // only and isn't a turned-down word; once confirmed by the word after, keeping it
        // lowercase again and again makes it stick (`keepsOwnCasing`; user, 2026-11-14).
        if isCasingKeep {
            keptLowercaseAt = restored
        } else {
            keptOriginals.insert(correction.original.lowercased())
            rejectWord(dictionarySpelling(of: correction.replacement))
        }
        // Kept with its separator, the original is a finished word waiting to be learned.
        if keepSeparator, learnsInThisField, let finished = FinishedWord(textBeforeCursor: restored) {
            pendingWord = (finished.word, finished.atSentenceStart)
            pendingWordKeptCasing = isCasingKeep
        }
        // Picked in the bar, the space after it counts as the keyboard's own, like after any
        // picked word: punctuation goes before it ("teh" picked, then "." → "teh.").
        if keepSeparator, correction.separator == " " {
            noteAutomaticSpace(expectedBefore: restored + " ")
        } else if keepSeparator, !correction.separator.isEmpty,
                  addsSpaceAfter(correction.separator, before: restored)
        {
            notePendingPunctuationSpace(expectedBefore: restored + correction.separator)
        }
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    /// Bar after a correction: the original on the left, the correction in the middle, and runner-ups after.
    func showCorrectionBar(_ correction: LastCorrection) {
        predictions = []
        typingSuggestions = []
        typedWord = nil
        typedWordTail = 0
        suggestionBar.showTyping(
            correction.replacement,
            suggestions: [correction.original] + correction.alternatives
        )
    }

    /// A word tapped in the bar while it shows a correction. Returns false if it isn't one.
    func selectInCorrectionBar(_ word: String) -> Bool {
        guard let correction = currentCorrection else { return false }
        if word == correction.original {
            undoCorrection(correction, keepSeparator: true)
        } else if word == correction.replacement {
            lastCorrection = nil
            if correction.separator == " " {
                noteAutomaticSpace()
            } else if !correction.separator.isEmpty, isAfterPendingPunctuationSpace {
                // Keep deferred post-punctuation spacing armed when accepting the correction.
            }
            updatePredictions()
        } else if correction.alternatives.contains(word) {
            replaceCorrection(correction, with: word)
        } else {
            return false
        }
        return true
    }

    /// Replaces the top-1 autocorrection with a runner-up tapped in the correction bar.
    func replaceCorrection(_ correction: LastCorrection, with word: String) {
        keyboardView.clearWordTaps()
        pendingTouchTurn = nil
        automaticSpace = nil
        pendingPunctuationSpace = nil
        let proxy = textDocumentProxy
        let before = effectiveBefore(for: correction)
        let deleteCount = correction.replacement.count + correction.separator.count
        let stem = String(before.dropLast(deleteCount))
        let restored = stem + word
        for _ in 0 ..< deleteCount {
            proxy.deleteBackward()
        }
        proxy.insertText(word)
        if pendingWord?.word == correction.replacement {
            pendingWord = nil
            pendingWordIsCorrection = false
        }
        learnFinishedWord()
        if !correction.separator.isEmpty {
            proxy.insertText(correction.separator)
        }
        lastCorrection = nil
        if correction.replacement.lowercased() != word.lowercased() {
            rejectWord(dictionarySpelling(of: correction.replacement))
        }
        let casing: SwipeSuggestions.Casing = FinishedWord(textBeforeCursor: restored)?.atSentenceStart == true
            ? .capitalized : .asIs
        learnPickedSuggestion(word, casing: casing)
        noteRecentCorrection(original: correction.original, replacement: word)
        updateTappedRecord(for: correction, replacedWith: word, stem: stem)
        if correction.separator == " " {
            noteAutomaticSpace(expectedBefore: restored + " ")
        } else if !correction.separator.isEmpty, addsSpaceAfter(correction.separator, before: restored) {
            notePendingPunctuationSpace(expectedBefore: restored + correction.separator)
        }
        updateAutoShift()
        updatePredictions()
        noteOwnEdit()
    }

    private func updateTappedRecord(for correction: LastCorrection, replacedWith word: String, stem: String) {
        let position = WordPosition.before(stem)
        guard let index = tappedWords.lastIndex(where: {
            $0.position == position && $0.current == correction.replacement
        }) else { return }
        var updatedAlts: [String] = []
        var seen: Set<String> = [word]
        let sources = [correction.original, correction.replacement]
            + correction.alternatives + tappedWords[index].alternatives
        for alt in sources where !alt.isEmpty && !alt.contains(" ") && seen.insert(alt).inserted {
            updatedAlts.append(alt)
        }
        tappedWords[index].current = word
        tappedWords[index].alternatives = Array(updatedAlts.prefix(SuggestionBarView.maxSlots - 1))
        tappedWords[index].usesBefore = learnedUses(of: word)
        tappedWords[index].promoted = true
    }
}
