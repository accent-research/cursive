import CursiveKeyboardKit
import UIKit

/// Single-word and multi-word proper-noun auto-capitalization for tap typing and swiping
/// (split from `KeyboardViewController+Autocorrect.swift`).
extension KeyboardViewController {
    /// With "Correct typos automatically" on and capitalization allowed: checks multi-word
    /// proper-noun phrases ("new hampshire" → "New Hampshire"), then double capitals
    /// ("THe" → "The"), then single-word proper nouns ("california" → "California",
    /// "monday" → "Monday", "iphone" → "iPhone").
    func fixProperNounCapitals(before separator: String, lexicons: [Lexicon]) -> LastCorrection? {
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput ?? ""
        guard !wordContinuesPastCursor else { return nil }
        if let phrase = fixProperNounPhrase(before: before, separator: separator) {
            return phrase
        }
        let typed = String(before.reversed().prefix(while: FinishedWord.isWordCharacter).reversed())
        guard !typed.isEmpty, !keptOriginals.contains(typed.lowercased()) else { return nil }
        let learned = learnedWords
        let isKnown = { (word: String) in
            lexicons.contains { LearnedWords.isKnown(word, in: $0) } || learned.count(of: word) > 0
        }
        let skipsSingle = keepsOwnCasing(typed) || learnedWords.added.contains(typed)
        guard let replacement = Autocorrection.fixedDoubleCapital(typed, isKnown: isKnown)
            ?? (skipsSingle ? nil : Autocorrection.capitalizedProperNoun(
                typed, in: lexicons, isEnglish: activeLanguage.isEnglish
            ))
        else { return nil }
        if keptLowercaseAt == before {
            keptLowercaseBeingFinished = true
            return nil
        }
        for _ in 0 ..< typed.count {
            proxy.deleteBackward()
        }
        proxy.insertText(replacement)
        return LastCorrection(original: typed, replacement: replacement, separator: separator)
    }

    private func fixProperNounPhrase(before: String, separator: String) -> LastCorrection? {
        guard activeLanguage.isEnglish,
              let match = Autocorrection.capitalizedProperNounPhrase(ending: before)
        else { return nil }
        let lowerPhrase = match.original.lowercased()
        let lastWord = lowerPhrase.split(separator: " ").last.map(String.init) ?? lowerPhrase
        guard !keptOriginals.contains(lowerPhrase),
              !keepsOwnCasing(lowerPhrase),
              !keepsOwnCasing(lastWord)
        else { return nil }
        if keptLowercaseAt == before {
            keptLowercaseBeingFinished = true
            return nil
        }
        let proxy = textDocumentProxy
        for _ in 0 ..< match.original.count {
            proxy.deleteBackward()
        }
        proxy.insertText(match.replacement)
        return LastCorrection(original: match.original, replacement: match.replacement, separator: separator)
    }

    /// After autocorrect replaces a word (e.g. "new hampshrie" → "new Hampshire"), checks if the
    /// preceding word(s) form a multi-word proper noun and promotes them ("New Hampshire").
    func capitalizePrecedingProperNounPhrase(
        stem: String, typed: String, replacement: String, separator: String
    ) -> LastCorrection {
        let base = LastCorrection(original: typed, replacement: replacement, separator: separator)
        guard activeLanguage.isEnglish, allowsPronounFix else { return base }
        let combined = stem + replacement
        guard let match = Autocorrection.capitalizedProperNounPhrase(ending: combined),
              let origSplit = match.original.lastIndex(of: " "),
              let newSplit = match.replacement.lastIndex(of: " ")
        else { return base }
        let origPrefix = String(match.original[..<origSplit])
        let origLast = String(match.original[match.original.index(after: origSplit)...])
        guard origLast == replacement, stem.hasSuffix(origPrefix + " ") else { return base }
        let lowerPhrase = match.original.lowercased()
        let lastWord = origLast.lowercased()
        guard !keptOriginals.contains(lowerPhrase),
              !keepsOwnCasing(lowerPhrase),
              !keepsOwnCasing(lastWord)
        else { return base }
        let newPrefix = String(match.replacement[..<newSplit])
        let proxy = textDocumentProxy
        for _ in 0 ..< match.original.count {
            proxy.deleteBackward()
        }
        proxy.insertText(match.replacement)
        let original = origPrefix + " " + typed
        guard newPrefix != origPrefix || match.replacement != original else { return base }
        return LastCorrection(original: original, replacement: match.replacement, separator: separator)
    }

    /// Capitalizes single-word unambiguous proper nouns and multi-word proper-noun phrases when
    /// swiping, keeping the uncased form available as a bar alternative.
    func applySwipeProperNounCasing(
        to swiped: inout SwipeSuggestions,
        textBefore: inout String,
        restoredBefore: inout String?,
        casing: SwipeSuggestions.Casing
    ) {
        guard isAutocorrectActive, allowsPronounFix, !isSensitiveField, !hidesTypedText,
              casing == .asIs, let lexicons = decoderEngine?.lexiconsForTyping
        else { return }
        if swiped.current == swiped.current.lowercased(),
           !keepsOwnCasing(swiped.current),
           !learnedWords.added.contains(swiped.current),
           !keptOriginals.contains(swiped.current),
           let cap = Autocorrection.capitalizedProperNoun(
               swiped.current, in: lexicons, isEnglish: activeLanguage.isEnglish
           ),
           cap != swiped.current
        {
            swiped = rebuildingSwipe(swiped, withCurrent: cap)
        }
        applySwipePhraseCasing(to: &swiped, textBefore: &textBefore, restoredBefore: &restoredBefore)
    }

    private func applySwipePhraseCasing(
        to swiped: inout SwipeSuggestions,
        textBefore: inout String,
        restoredBefore: inout String?
    ) {
        guard activeLanguage.isEnglish else { return }
        let hasTrailingSpace = textBefore.hasSuffix(" ")
        let trimmedBefore = hasTrailingSpace ? String(textBefore.dropLast()) : textBefore
        let combined = trimmedBefore + " " + swiped.current
        guard let match = Autocorrection.capitalizedProperNounPhrase(ending: combined),
              let origSplit = match.original.lastIndex(of: " "),
              let newSplit = match.replacement.lastIndex(of: " ")
        else { return }
        let lowerPhrase = match.original.lowercased()
        let origLast = String(match.original[match.original.index(after: origSplit)...])
        let origPrefix = String(match.original[..<origSplit])
        let newPrefix = String(match.replacement[..<newSplit])
        let newLast = String(match.replacement[match.replacement.index(after: newSplit)...])
        guard origLast == swiped.current,
              trimmedBefore.hasSuffix(origPrefix),
              !keptOriginals.contains(lowerPhrase),
              !keepsOwnCasing(lowerPhrase),
              !keepsOwnCasing(origLast.lowercased())
        else { return }
        if origPrefix != newPrefix {
            let suffixSpace = hasTrailingSpace ? " " : ""
            let proxy = textDocumentProxy
            for _ in 0 ..< origPrefix.count + suffixSpace.count {
                proxy.deleteBackward()
            }
            proxy.insertText(newPrefix + suffixSpace)
            textBefore = String(trimmedBefore.dropLast(origPrefix.count)) + newPrefix + suffixSpace
            if let restored = restoredBefore {
                let restoredHasSpace = restored.hasSuffix(" ")
                let restoredTrimmed = restoredHasSpace ? String(restored.dropLast()) : restored
                if restoredTrimmed.hasSuffix(origPrefix) {
                    let tailSpace = restoredHasSpace ? " " : ""
                    restoredBefore = String(restoredTrimmed.dropLast(origPrefix.count)) + newPrefix + tailSpace
                }
            }
        }
        if origLast != newLast {
            swiped = rebuildingSwipe(swiped, withCurrent: newLast)
        }
    }

    private func rebuildingSwipe(_ swiped: SwipeSuggestions, withCurrent current: String) -> SwipeSuggestions {
        let candidates = [current, swiped.current] + swiped.candidates.filter {
            $0 != current && $0 != swiped.current
        }
        guard var rebuilt = SwipeSuggestions(
            candidates: candidates, casing: .asIs, includeUncasedCurrent: false
        ) else { return swiped }
        rebuilt.swipeScores = swiped.swipeScores
        return rebuilt
    }
}
