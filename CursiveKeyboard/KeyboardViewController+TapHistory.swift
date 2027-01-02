import CursiveKeyboardKit
import UIKit

/// Recallable tapped-turn history (`TurnHistory`, `T1.5`): keeps the last 16 committed tapped
/// words in the current text field and their top spatial/edit alternatives strictly in memory
/// (cleared on field switch, Private Mode, sensitive/blind fields, and `endSession()`), giving
/// tapped words the same tap-back alternative recall and ledger rollback as swiped words.
extension KeyboardViewController {
    struct TappedWordRecord: Equatable, Sendable {
        var position: String
        var current: String
        var originalTyped: String?
        var alternatives: [String]
        var capitalizedByShift: Bool
        var usesBefore: Int
        var promoted: Bool = false
    }

    static let tappedWordLimit = 16
    static let tappedAlternativeLimit = SuggestionBarView.maxSlots - 1

    func recordTappedTurn( // swiftlint:disable:this function_parameter_count
        typed: String,
        committed: String,
        atSentenceStart: Bool,
        stem: String,
        spatialAlternatives: [String],
        lexicons: [Lexicon]
    ) {
        guard !hidesTypedText, !committed.isEmpty, !committed.contains(" "),
              committed.contains(where: FinishedWord.isWordCharacter)
        else { return }
        let alts = buildTappedAlternatives(
            typed: typed, committed: committed,
            spatialAlternatives: spatialAlternatives, lexicons: lexicons
        )
        let position = WordPosition.before(stem)
        tappedWords.removeAll { $0.position == position }
        tappedWords.append(TappedWordRecord(
            position: position, current: committed,
            originalTyped: typed != committed ? typed : nil,
            alternatives: alts, capitalizedByShift: atSentenceStart,
            usesBefore: learnedUses(of: committed)
        ))
        if tappedWords.count > Self.tappedWordLimit {
            tappedWords.removeFirst(tappedWords.count - Self.tappedWordLimit)
        }
    }

    private func buildTappedAlternatives(
        typed: String, committed: String, spatialAlternatives: [String], lexicons: [Lexicon]
    ) -> [String] {
        let changes = dictionaryChanges
        var result: [String] = []
        var seen: Set<String> = [committed]
        func append(_ word: String) {
            guard result.count < Self.tappedAlternativeLimit, !word.isEmpty, !word.contains(" "),
                  !changes.isTurnedOff(word), seen.insert(word).inserted
            else { return }
            result.append(word)
        }
        if typed != committed {
            append(typed)
        }
        for alt in spatialAlternatives {
            append(alt)
        }
        if result.count < Self.tappedAlternativeLimit, !lexicons.isEmpty {
            let extra = TypingSuggestions.suggestions(
                for: typed, lexicons: lexicons, limit: Self.tappedAlternativeLimit + 2, language: activeLanguage
            )
            for alt in extra {
                append(alt)
            }
        }
        if typed != committed, result.count < Self.tappedAlternativeLimit, !lexicons.isEmpty {
            let extra = TypingSuggestions.suggestions(
                for: committed, lexicons: lexicons, limit: Self.tappedAlternativeLimit + 2, language: activeLanguage
            )
            for alt in extra {
                append(alt)
            }
        }
        return result
    }

    func recordPlainTappedTurnIfNeeded() {
        guard !hidesTypedText, activeLanguage.usesWordSpaces, !activeLanguage.usesComposition,
              !wordContinuesPastCursor
        else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.last.map(FinishedWord.isWordCharacter) == true,
              let finished = FinishedWord(textBeforeCursor: before), before.hasSuffix(finished.word)
        else { return }
        let stem = String(before.dropLast(finished.word.count))
        let position = WordPosition.before(stem)
        guard !tappedWords.contains(where: { $0.position == position && $0.current == finished.word }) else { return }
        let lexicons = decoderEngine?.lexiconsForTyping ?? [lexicon].compactMap(\.self)
        guard !lexicons.isEmpty else { return }
        let spatial: [String]
        if let raw = keyboardView.takeWordTapContext(for: finished.word) {
            let calibrated = isTouchCalibrationActive ? touchCalibration.calibrated(raw) : raw
            spatial = Autocorrection.evaluateTapTurn(
                for: finished.word, lexicons: lexicons, strength: keyboardView.settings.correctionStrength,
                atSentenceStart: finished.atSentenceStart, tapContext: calibrated, language: activeLanguage
            ).alternatives
        } else {
            spatial = []
        }
        recordTappedTurn(
            typed: finished.word, committed: finished.word,
            atSentenceStart: finished.atSentenceStart, stem: stem,
            spatialAlternatives: spatial, lexicons: lexicons
        )
    }

    func noteRetroactiveTapRevision(_ found: RetroWork.Found, stem: String) {
        guard !hidesTypedText else { return }
        let targetOriginal = found.inDocOriginal ?? found.original
        let position = WordPosition.before(stem)
        guard !targetOriginal.contains(" "), !found.replacement.contains(" ") else {
            tappedWords.removeAll { $0.position == position }
            return
        }
        if let index = tappedWords.lastIndex(where: { $0.position == position && $0.current == targetOriginal }) {
            var updatedAlts: [String] = []
            var seen: Set<String> = [found.replacement]
            for alt in [found.original, targetOriginal] + tappedWords[index].alternatives {
                if !alt.isEmpty, !alt.contains(" "), seen.insert(alt).inserted {
                    updatedAlts.append(alt)
                }
            }
            tappedWords[index].current = found.replacement
            tappedWords[index].originalTyped = found.original
            tappedWords[index].alternatives = Array(updatedAlts.prefix(Self.tappedAlternativeLimit))
            tappedWords[index].usesBefore = learnedUses(of: found.replacement)
        }
        shiftFollowingTurnPositions(stem: stem, old: targetOriginal, new: found.replacement)
    }

    func recalledTappedRecord(for word: String, before: String, after: String, tail: Int) -> TappedWordRecord? {
        guard !hidesTypedText, !tappedWords.isEmpty, !word.isEmpty else { return nil }
        let fullBefore = before + String(after.prefix(tail))
        guard fullBefore.hasSuffix(word) else { return nil }
        let stem = String(fullBefore.dropLast(word.count))
        return tappedWords.last { $0.current == word && WordPosition.text(stem, endsAt: $0.position) }
    }

    func applyRecalledTapReplacement(
        old: String, new: String, preReplaceBefore: String, restAfterWord: Substring
    ) -> Bool {
        guard old != new, preReplaceBefore.hasSuffix(old) else { return false }
        let stem = String(preReplaceBefore.dropLast(old.count))
        guard let index = tappedWords.lastIndex(where: {
            $0.current == old && WordPosition.text(stem, endsAt: $0.position)
        }) else { return false }
        var record = tappedWords[index]
        rollbackAndPromoteTappedTurn(
            old: old, new: new, record: record, stem: stem, restAfterWord: restAfterWord
        )
        let updatedAlts = [old] + record.alternatives.filter { $0 != new && $0 != old }
        record.current = new
        record.alternatives = Array(updatedAlts.prefix(Self.tappedAlternativeLimit))
        record.usesBefore = learnedUses(of: new)
        record.promoted = true
        tappedWords[index] = record
        if !restAfterWord.isEmpty {
            shiftFollowingTurnPositions(stem: stem, old: old, new: new)
        }
        return true
    }

    private func rollbackAndPromoteTappedTurn(
        old: String, new: String, record: TappedWordRecord, stem: String, restAfterWord: Substring
    ) {
        guard learnsInThisField else { return }
        let oldSpelling = learnedWords.knows(old) ? old : old.lowercased()
        let counted = learnedWords.count(of: oldSpelling) > record.usesBefore
        let unlearnWeight = (counted ? 1 : 0) + (record.promoted ? 2 : 0)
        if unlearnWeight > 0 {
            learnedWords.unlearn(oldSpelling, weight: unlearnWeight)
            unrecordSessionWord(oldSpelling, weight: unlearnWeight)
        }
        var pendingPrevWord: String?
        var pendingFirstWord: String?
        if pendingWord?.word == old {
            pendingWord = nil
            if pendingPrevious?.word == old {
                pendingPrevWord = pendingPrevious?.previous
                pendingPrevious = nil
            }
            if pendingPrePrevious?.word == old {
                pendingFirstWord = pendingPrePrevious?.first
                pendingPrePrevious = nil
            }
        }
        if new == record.originalTyped {
            keptOriginals.insert(new.lowercased())
            rejectWord(dictionarySpelling(of: old))
        } else if record.promoted || record.alternatives.contains(where: { $0.lowercased() == new.lowercased() }) {
            rejectWord(dictionarySpelling(of: old))
        }
        let casing: SwipeSuggestions.Casing = record.capitalizedByShift ? .capitalized : .asIs
        learnPickedSuggestion(new, casing: casing)
        if let prev = pendingPrevWord, !counted, !record.promoted {
            let newSpelling = learnedWords.spellingToLearn(new, capitalizedByShift: casing != .asIs, lexicon: lexicon)
            recordSessionPair(newSpelling, after: prev)
            if let first = pendingFirstWord {
                recordSessionTriple(newSpelling, after: first, and: prev)
            }
            if isPhraseLearningActive {
                learnedPhrases.record(newSpelling, after: prev)
                updatePersonalization()
            }
        }
        movePairs(.init(
            old: old, new: new, casing: casing,
            textBefore: stem, textAfter: String(restAfterWord)
        ), oldCounted: counted || record.promoted)
        decoderEngine?.refreshLearnedCounts()
    }

    private func shiftFollowingTurnPositions(stem: String, old: String, new: String) {
        let oldNextPos = WordPosition.before(stem + old + " ")
        let newNextPos = WordPosition.before(stem + new + " ")
        for idx in tappedWords.indices where tappedWords[idx].position == oldNextPos {
            tappedWords[idx].position = newNextPos
        }
        for idx in swipedWords.indices where swipedWords[idx].position == oldNextPos {
            swipedWords[idx].position = newNextPos
        }
    }
}
