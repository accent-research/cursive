import CursiveKeyboardKit
import UIKit

/// A typed word autocorrect left alone is looked at again, off the main thread, once the next
/// word is finished (`Autocorrection.retroactiveCorrection`; user, 2026-11-25). If it's now
/// clearly a typo it's replaced where it is; a backspace right after puts it back (and keeps it).
extension KeyboardViewController {
    struct UncorrectedWord: Sendable {
        var word: String
        /// The text before it, as it was (only its end is compared later).
        var before: String
        var atSentenceStart: Bool
        var context: [String]
        var tapContext: TapContext?
        var spaceTapPoint: TapPoint?
        var spaceKeyCentres: [TapPoint]?
        var committedWord: String?
        var wasCorrected: Bool = false
        var firstPassLogOdds: Float = 0
        var channelPenalty: Float = 0
    }

    struct RetroactiveCorrection {
        var original: String
        var replacement: String
        /// What follows it, up to the cursor.
        var tail: String
        /// Characters currently in the field (differs from `original` when Turn `t-1` or `t` was first-pass corrected).
        var inDocOriginal: String?
        /// Original swipe record when this revision came from cross-modality `swipe → tap`.
        var swipeRecord: SwipedWord?
    }

    /// Hands the word left as typed (if any) over, clearing it.
    func takeUncorrectedWord() -> UncorrectedWord? {
        defer { uncorrectedWord = nil }
        return uncorrectedWord
    }

    /// Called as a separator finishes the word after `previous` (or a preceding swiped word).
    func scheduleRetroactiveCorrection(
        of previous: UncorrectedWord?,
        nextTapContext: TapContext? = nil,
        nextAtSentenceStart: Bool = false,
        nextTypedWord: String? = nil,
        nextChannelPenalty: Float = 0
    ) {
        guard isAutocorrectActive, let decoder = decoderEngine, let model = decoder.contextModel else { return }
        let text = textDocumentProxy.documentContextBeforeInput ?? ""
        guard let next = FinishedWord(textBeforeCursor: text), text.hasSuffix(next.word) else { return }
        let stem = text.dropLast(1 + next.word.count)
        let precedingSwipe = matchPrecedingSwipe(stem: stem)
        guard previous != nil || precedingSwipe != nil else { return }
        let prevInDoc = previous.map { $0.committedWord ?? $0.word } ?? precedingSwipe?.swipe.current ?? ""
        guard !prevInDoc.isEmpty, stem.hasSuffix(prevInDoc) else { return }
        let beforePrev = String(stem.dropLast(prevInDoc.count))
        if let previous, precedingSwipe == nil, !beforePrev.hasSuffix(previous.before.suffix(20)) { return }
        guard let effectivePrevious = previous ?? precedingSwipe.map({
            UncorrectedWord(
                word: $0.swipe.current, before: beforePrev,
                atSentenceStart: $0.swipe.casing == .capitalized,
                context: SwipeContext.words(before: beforePrev)
            )
        }) else { return }
        let boundary = Autocorrection.ElasticBoundaryContext(
            leftWord: prevInDoc, rightWord: next.word,
            leftTapContext: effectivePrevious.tapContext, rightTapContext: nextTapContext,
            spaceTapPoint: effectivePrevious.spaceTapPoint,
            keyCentres: effectivePrevious.spaceKeyCentres ?? effectivePrevious.tapContext?.keyCentres
                ?? nextTapContext?.keyCentres,
            typedLeftWord: effectivePrevious.word, typedRightWord: nextTypedWord,
            leftChannelPenalty: effectivePrevious.channelPenalty, rightChannelPenalty: nextChannelPenalty
        )
        let input = RetroQueryInput(
            previous: effectivePrevious, prevInDoc: prevInDoc, precedingSwipe: precedingSwipe,
            nextWord: next.word, nextAtSentenceStart: nextAtSentenceStart, nextTapContext: nextTapContext,
            boundary: boundary, boundaryOriginal: effectivePrevious.word + " " + (nextTypedWord ?? next.word),
            inDocBoundary: prevInDoc + " " + next.word,
            lexicons: decoder.lexiconsForTyping, strength: keyboardView.settings.correctionStrength,
            counts: isLearningActive ? learnedWords.counts : [:], suggestedLess: manualSuggestedLessWords,
            penalties: isLearningActive ? learnedWords.rejectionPenalties() : [:],
            supplementary: supplementaryLexicon, kept: keptOriginals, keptPair: keptPairOriginals,
            unigrams: decoder.unigramTable, phrases: decoder.phraseTable, session: decoder.sessionCache,
            isSensitive: isSensitiveField, model: model
        )
        let work = retroWork
        let generation = retroGeneration
        work.queue.async { [weak self] in
            guard let found = Self.evaluateRetroactive(input, generation: generation) else { return }
            work.store(found)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyRetroactiveCorrection() }
            }
        }
    }

    private func matchPrecedingSwipe(stem: Substring) -> SwipedWord? {
        guard !isSensitiveField, let record = swipedWords.last, !record.promoted,
              !record.swipe.swipeScores.isEmpty, let first = record.swipe.candidates.first,
              record.swipe.current == record.swipe.casing.apply(to: first),
              !keptPairOriginals.contains(first.lowercased()),
              !keptOriginals.contains(record.swipe.current.lowercased()),
              stem.hasSuffix(record.swipe.current),
              WordPosition.text(String(stem.dropLast(record.swipe.current.count)), endsAt: record.position)
        else { return nil }
        return record
    }

    /// Puts in a correction worked out by `scheduleRetroactiveCorrection`, if the text still
    /// ends with the word, the next word, an optional separator, and (if the user already started
    /// typing the word after) an in-progress prefix of that third word.
    private var canApplyRetroactiveCorrection: Bool {
        isOnScreen && isAutocorrectActive && !wordContinuesPastCursor
            && !isDeletingWords && !isHoldingBackspace && !isPanelSearching && !isEmojiSearching
            && !isComposingPreedit && selectionSuggestions == nil
            && (textDocumentProxy.selectedText ?? "").isEmpty
    }

    func applyRetroactiveCorrection() {
        guard let found = retroWork.take(), found.generation == retroGeneration, canApplyRetroactiveCorrection
        else { return }
        let proxy = textDocumentProxy
        let text = proxy.documentContextBeforeInput ?? ""
        let targetOriginal = found.inDocOriginal ?? found.original
        guard let tail = Self.retroactiveTail(in: text, target: targetOriginal, middle: found.middle) else { return }
        let stem = String(text.dropLast(targetOriginal.count + tail.count))
        guard stem.last.map({ !FinishedWord.isWordCharacter($0) }) ?? true else { return }
        for _ in 0 ..< tail.count + targetOriginal.count {
            proxy.deleteBackward()
        }
        proxy.insertText(found.replacement + tail)
        if found.middle.isEmpty { lastCorrection = nil }
        unlearnRetroactiveOriginal(found, stem: stem, tail: tail)
        noteRetroactiveTapRevision(found, stem: stem)
        let correction = RetroactiveCorrection(
            original: found.original, replacement: found.replacement, tail: tail,
            inDocOriginal: targetOriginal, swipeRecord: found.swipeRecord
        )
        lastRetroactiveCorrection = correction
        noteRecentCorrection(original: found.original, replacement: found.replacement)
        announceCorrection(from: found.original, to: found.replacement)
        if showRetroactiveUndoChip(correction) {
            retroactiveUndoBar = correction
        }
        if suggestions == nil {
            updatePredictions()
        }
        noteOwnEdit()
    }

    private func unlearnRetroactiveOriginal(_ found: RetroWork.Found, stem: String, tail: String) {
        let targetOriginal = found.inDocOriginal ?? found.original
        if let swipe = found.swipeRecord, let idx = swipedWords.lastIndex(where: { $0.position == swipe.position }) {
            var updated = swipe.swipe
            updated.didReplace(with: found.replacement)
            swipedWords[idx].swipe = updated
            rememberSwipe(updated)
        }
        if targetOriginal.contains(" ") || found.replacement.contains(" ") {
            let parts = targetOriginal.split(separator: " ").map(String.init)
            for part in parts {
                let oldSpelling = learnedWords.knows(part) ? part : part.lowercased()
                learnedWords.unlearn(oldSpelling)
                unrecordSessionWord(oldSpelling, weight: 1)
            }
            decoderEngine?.refreshLearnedCounts()
            let newLast = SwipeContext.words(before: found.replacement).last ?? found.replacement
            shiftPendingAfterMultiWordRetro(parts: parts, newLast: newLast)
            if let pending = pendingWord,
               parts.contains(where: { $0.lowercased() == pending.word.lowercased() })
            {
                pendingWord = nil
            }
            return
        }
        // It was learned as the next word went in: take that use back from persistent and session
        // stores, and move learned pairs / `pendingPrevious` to the corrected word.
        let oldSpelling = learnedWords.knows(targetOriginal) ? targetOriginal : targetOriginal.lowercased()
        learnedWords.unlearn(oldSpelling)
        unrecordSessionWord(oldSpelling, weight: 1)
        decoderEngine?.refreshLearnedCounts()
        movePairs(.init(
            old: targetOriginal, new: found.replacement,
            casing: found.atSentenceStart ? .capitalized : .asIs,
            textBefore: stem, textAfter: tail
        ), oldCounted: learnsInThisField)
        let newPrevious = SwipeContext.words(before: found.replacement).last ?? found.replacement
        shiftPendingAfterRetro(old: targetOriginal, new: newPrevious)
        if pendingWord?.word == targetOriginal {
            pendingWord = nil
        }
        let oldSwipePos = WordPosition.before(stem + targetOriginal + " ")
        if let index = swipedWords.lastIndex(where: { $0.position == oldSwipePos }) {
            swipedWords[index].position = WordPosition.before(stem + found.replacement + " ")
        }
    }

    private func shiftPendingAfterMultiWordRetro(parts: [String], newLast: String) {
        if let pending = pendingPrevious,
           parts.contains(where: { $0.lowercased() == pending.previous.lowercased() })
        {
            pendingPrevious = (pending.word, newLast)
        }
        if let pending3 = pendingPrePrevious,
           parts.contains(where: { $0.lowercased() == pending3.second.lowercased() })
        {
            pendingPrePrevious = PendingTriple(word: pending3.word, first: pending3.first, second: newLast)
        }
    }

    private func shiftPendingAfterRetro(old: String, new: String) {
        if let pending = pendingPrevious, pending.previous.lowercased() == old.lowercased() {
            pendingPrevious = (pending.word, new)
        }
        if let pending3 = pendingPrePrevious, pending3.second.lowercased() == old.lowercased() {
            pendingPrePrevious = PendingTriple(word: pending3.word, first: pending3.first, second: new)
        }
    }

    /// The text after `target` up to the cursor, if `text` still ends with
    /// `target + middle` plus an optional separator (≤ 3 chars) and optional
    /// in-progress prefix of the following word.
    private static func retroactiveTail(in text: String, target inDoc: String, middle: String) -> String? {
        let target = inDoc + middle
        let separator = String(text.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
        if separator.count <= 3, text.dropLast(separator.count).hasSuffix(target) {
            return middle + separator
        }
        let prefix = String(text.reversed().prefix(while: FinishedWord.isWordCharacter).reversed())
        guard !prefix.isEmpty else { return nil }
        let beforePrefix = text.dropLast(prefix.count)
        let sepBeforePrefix = String(beforePrefix.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
        guard !sepBeforePrefix.isEmpty, sepBeforePrefix.count <= 3,
              beforePrefix.dropLast(sepBeforePrefix.count).hasSuffix(target)
        else { return nil }
        return middle + sepBeforePrefix + prefix
    }

    /// A backspace right after a retroactive correction puts the word back as typed and keeps
    /// it for this session. Returns true if it did.
    func undoRetroactiveCorrection(for action: KeyAction) -> Bool {
        if action.keepsTextUnchanged { return false }
        defer { lastRetroactiveCorrection = nil }
        guard case .backspace = action, let correction = lastRetroactiveCorrection else { return false }
        retroactiveUndoBar = nil
        suggestionBar.showRevisionPill(nil)
        let proxy = textDocumentProxy
        let text = proxy.documentContextBeforeInput ?? ""
        guard text.hasSuffix(correction.replacement + correction.tail) else { return false }
        for _ in 0 ..< correction.replacement.count + correction.tail.count {
            proxy.deleteBackward()
        }
        proxy.insertText(correction.original + correction.tail)
        recordRetroactiveUndoKept(correction)
        let replacedPrev = SwipeContext.words(before: correction.replacement).last ?? correction.replacement
        if let pending = pendingPrevious, pending.previous.lowercased() == replacedPrev.lowercased() {
            pendingPrevious = (pending.word, correction.original)
        }
        if let pending3 = pendingPrePrevious, pending3.second.lowercased() == replacedPrev.lowercased() {
            pendingPrePrevious = PendingTriple(word: pending3.word, first: pending3.first, second: correction.original)
        }
        noteOwnEdit()
        return true
    }

    func recordRetroactiveUndoKept(_ correction: RetroactiveCorrection) {
        if let swipe = correction.swipeRecord {
            keptPairOriginals.insert(swipe.swipe.current.lowercased())
            if let idx = swipedWords.lastIndex(where: { $0.position == swipe.position }) {
                swipedWords[idx] = swipe
            }
            rememberSwipe(swipe.swipe)
        } else {
            keptOriginals.insert(correction.original.lowercased())
        }
    }
}

/// Retroactive corrections worked out off the main thread, and the latest one found.
final class RetroWork: @unchecked Sendable {
    struct Found: Sendable {
        var original: String
        var replacement: String
        var middle: String
        var atSentenceStart: Bool
        var generation: Int = 0
        var inDocOriginal: String?
        var swipeRecord: KeyboardViewController.SwipedWord?
    }

    let queue = DispatchQueue(label: "net.willis936.cursive.retroactive", qos: .userInitiated)
    private let lock = NSLock()
    private var latest: Found?

    func store(_ found: Found) {
        lock.withLock { latest = found }
    }

    func take() -> Found? {
        lock.withLock {
            defer { latest = nil }
            return latest
        }
    }
}
