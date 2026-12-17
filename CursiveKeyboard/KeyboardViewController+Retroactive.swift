import CursiveKeyboardKit
import UIKit

/// A typed word autocorrect left alone is looked at again, off the main thread, once the next
/// word is finished (`Autocorrection.retroactiveCorrection`; user, 2026-11-25). If it's now
/// clearly a typo it's replaced where it is; a backspace right after puts it back (and keeps it).
extension KeyboardViewController {
    struct UncorrectedWord {
        var word: String
        /// The text before it, as it was (only its end is compared later).
        var before: String
        var atSentenceStart: Bool
        var context: [String]
        var tapContext: TapContext?
    }

    struct RetroactiveCorrection {
        var original: String
        var replacement: String
        /// What follows it, up to the cursor.
        var tail: String
    }

    /// Hands the word left as typed (if any) over, clearing it.
    func takeUncorrectedWord() -> UncorrectedWord? {
        defer { uncorrectedWord = nil }
        return uncorrectedWord
    }

    /// Called as a separator finishes the word after `previous` (after that word's own
    /// correction, before the separator goes in).
    func scheduleRetroactiveCorrection(
        of previous: UncorrectedWord?,
        nextTapContext: TapContext? = nil,
        nextAtSentenceStart: Bool = false
    ) {
        guard let previous, isAutocorrectActive, let decoder = decoderEngine, let model = decoder.contextModel
        else { return }
        let text = textDocumentProxy.documentContextBeforeInput ?? ""
        // Exactly the word, one space, and the next word.
        guard let next = FinishedWord(textBeforeCursor: text), text.hasSuffix(next.word) else { return }
        let middle = " " + next.word
        let stem = text.dropLast(middle.count)
        guard stem.hasSuffix(previous.word),
              stem.dropLast(previous.word.count).hasSuffix(previous.before.suffix(20))
        else { return }
        let lexicons = decoder.lexiconsForTyping
        let strength = keyboardView.settings.correctionStrength
        let counts = isLearningActive ? learnedWords.counts : [:]
        let suggestedLess = learnedWords.suggestedLess(includingAutomatic: false)
            .union(offensiveWordsToSuggestLess).union(dictionaryChanges.changes.keys)
        let penalties = isLearningActive ? learnedWords.rejectionPenalties() : [:]
        let supplementary = supplementaryLexicon
        let nextWord = next.word
        let work = retroWork
        let generation = retroGeneration
        work.queue.async { [weak self] in
            let replacement = Autocorrection.retroactiveCorrection(
                for: previous.word, lexicons: lexicons, strength: strength,
                isUserWord: { (counts[$0] ?? 0) >= LearnedWords.newWordThreshold || supplementary.containsWord($0) },
                isDemoted: { suggestedLess.contains($0) },
                demotionPenalty: { Float(penalties[$0] ?? 0) },
                learnedUses: { counts[$0] ?? 0 },
                atSentenceStart: previous.atSentenceStart,
                before: previous.context, next: nextWord,
                nextAtSentenceStart: nextAtSentenceStart, nextTapContext: nextTapContext,
                model: model, tapContext: previous.tapContext
            )
            guard let replacement else { return }
            work.store(.init(
                original: previous.word, replacement: replacement, middle: middle,
                atSentenceStart: previous.atSentenceStart, generation: generation
            ))
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyRetroactiveCorrection() }
            }
        }
    }

    /// Puts in a correction worked out by `scheduleRetroactiveCorrection`, if the text still
    /// ends with the word, the next word, an optional separator, and (if the user already started
    /// typing the word after) an in-progress prefix of that third word.
    func applyRetroactiveCorrection() {
        guard let found = retroWork.take(),
              found.generation == retroGeneration,
              isOnScreen,
              isAutocorrectActive,
              !wordContinuesPastCursor
        else { return }
        let proxy = textDocumentProxy
        let text = proxy.documentContextBeforeInput ?? ""
        guard let tail = Self.retroactiveTail(in: text, for: found) else { return }
        let stem = String(text.dropLast(found.original.count + tail.count))
        guard stem.last.map({ !FinishedWord.isWordCharacter($0) }) ?? true else { return }
        for _ in 0 ..< tail.count + found.original.count {
            proxy.deleteBackward()
        }
        proxy.insertText(found.replacement + tail)
        // It was learned as the next word went in: take that use back from persistent and session
        // stores, and move learned pairs / `pendingPrevious` to the corrected word.
        let oldSpelling = learnedWords.knows(found.original) ? found.original : found.original.lowercased()
        learnedWords.unlearn(oldSpelling)
        unrecordSessionWord(oldSpelling, weight: 1)
        decoderEngine?.refreshLearnedCounts()
        movePairs(.init(
            old: found.original, new: found.replacement,
            casing: found.atSentenceStart ? .capitalized : .asIs,
            textBefore: stem, textAfter: tail
        ), oldCounted: learnsInThisField)
        if let pending = pendingPrevious, pending.previous.lowercased() == found.original.lowercased() {
            let newPrevious = SwipeContext.words(before: found.replacement).last ?? found.replacement
            pendingPrevious = (pending.word, newPrevious)
        }
        if pendingWord?.word == found.original {
            pendingWord = nil
        }
        let oldSwipePos = WordPosition.before(stem + found.original + " ")
        if let index = swipedWords.lastIndex(where: { $0.position == oldSwipePos }) {
            swipedWords[index].position = WordPosition.before(stem + found.replacement + " ")
        }
        let correction = RetroactiveCorrection(
            original: found.original, replacement: found.replacement, tail: tail
        )
        lastRetroactiveCorrection = correction
        retroactiveUndoBar = correction
        noteRecentCorrection(original: found.original, replacement: found.replacement)
        announceCorrection(from: found.original, to: found.replacement)
        showRetroactiveUndoChip(correction)
        noteOwnEdit()
    }

    /// The text after `found.original` up to the cursor, if `text` still ends with
    /// `found.original + found.middle` plus an optional separator (≤ 3 chars) and optional
    /// in-progress prefix of the following word.
    private static func retroactiveTail(in text: String, for found: RetroWork.Found) -> String? {
        let target = found.original + found.middle
        let separator = String(text.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
        if separator.count <= 3, text.dropLast(separator.count).hasSuffix(target) {
            return found.middle + separator
        }
        let prefix = String(text.reversed().prefix(while: FinishedWord.isWordCharacter).reversed())
        guard !prefix.isEmpty else { return nil }
        let beforePrefix = text.dropLast(prefix.count)
        let sepBeforePrefix = String(beforePrefix.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
        guard !sepBeforePrefix.isEmpty, sepBeforePrefix.count <= 3,
              beforePrefix.dropLast(sepBeforePrefix.count).hasSuffix(target)
        else { return nil }
        return found.middle + sepBeforePrefix + prefix
    }

    /// A backspace right after a retroactive correction puts the word back as typed and keeps
    /// it for this session. Returns true if it did.
    func undoRetroactiveCorrection(for action: KeyAction) -> Bool {
        if action.keepsTextUnchanged { return false }
        defer { lastRetroactiveCorrection = nil }
        guard case .backspace = action, let correction = lastRetroactiveCorrection else { return false }
        retroactiveUndoBar = nil
        let proxy = textDocumentProxy
        let text = proxy.documentContextBeforeInput ?? ""
        guard text.hasSuffix(correction.replacement + correction.tail) else { return false }
        for _ in 0 ..< correction.replacement.count + correction.tail.count {
            proxy.deleteBackward()
        }
        proxy.insertText(correction.original + correction.tail)
        keptOriginals.insert(correction.original.lowercased())
        let replacedPrev = SwipeContext.words(before: correction.replacement).last ?? correction.replacement
        if let pending = pendingPrevious, pending.previous.lowercased() == replacedPrev.lowercased() {
            pendingPrevious = (pending.word, correction.original)
        }
        noteOwnEdit()
        return true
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
