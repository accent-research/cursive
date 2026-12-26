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
        var spaceTapPoint: TapPoint?
        var spaceKeyCentres: [TapPoint]?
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
        let kept = keptOriginals
        let nextWord = next.word
        let work = retroWork
        let generation = retroGeneration
        let boundaryOriginal = previous.word + " " + nextWord
        let boundary = Autocorrection.ElasticBoundaryContext(
            leftWord: previous.word, rightWord: nextWord,
            leftTapContext: previous.tapContext, rightTapContext: nextTapContext,
            spaceTapPoint: previous.spaceTapPoint,
            keyCentres: previous.spaceKeyCentres ?? previous.tapContext?.keyCentres ?? nextTapContext?.keyCentres
        )
        let input = RetroQueryInput(
            previous: previous, nextWord: nextWord, nextAtSentenceStart: nextAtSentenceStart,
            nextTapContext: nextTapContext, boundary: boundary, boundaryOriginal: boundaryOriginal,
            lexicons: lexicons, strength: strength, counts: counts, suggestedLess: suggestedLess,
            penalties: penalties, supplementary: supplementary, kept: kept, model: model
        )
        work.queue.async { [weak self] in
            guard let found = Self.evaluateRetroactive(input, generation: generation) else { return }
            work.store(found)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyRetroactiveCorrection() }
            }
        }
    }

    private struct RetroQueryInput {
        var previous: UncorrectedWord
        var nextWord: String
        var nextAtSentenceStart: Bool
        var nextTapContext: TapContext?
        var boundary: Autocorrection.ElasticBoundaryContext
        var boundaryOriginal: String
        var lexicons: [Lexicon]
        var strength: CorrectionStrength
        var counts: [String: Int]
        var suggestedLess: Set<String>
        var penalties: [String: Double]
        var supplementary: SupplementaryLexicon
        var kept: Set<String>
        var model: any ContextModel
    }

    private nonisolated static func evaluateRetroactive(_ input: RetroQueryInput, generation: Int) -> RetroWork.Found? {
        let isUser: (String) -> Bool = {
            (input.counts[$0] ?? 0) >= LearnedWords.newWordThreshold || input.supplementary.containsWord($0)
        }
        let isDemoted: (String) -> Bool = { input.suggestedLess.contains($0) }
        if !input.kept.contains(input.boundaryOriginal.lowercased()),
           let revision = Autocorrection.elasticBoundaryCorrection(
               for: input.boundary, lexicons: input.lexicons, strength: input.strength,
               isUserWord: isUser, isDemoted: isDemoted,
               atSentenceStart: input.previous.atSentenceStart, before: input.previous.context, model: input.model
           )
        {
            return .init(
                original: input.boundaryOriginal, replacement: revision.replacement, middle: "",
                atSentenceStart: input.previous.atSentenceStart, generation: generation
            )
        }
        guard let replacement = Autocorrection.retroactiveCorrection(
            for: input.previous.word, lexicons: input.lexicons, strength: input.strength,
            isUserWord: isUser, isDemoted: isDemoted,
            demotionPenalty: { Float(input.penalties[$0] ?? 0) },
            learnedUses: { input.counts[$0] ?? 0 },
            atSentenceStart: input.previous.atSentenceStart,
            before: input.previous.context, next: input.nextWord,
            nextAtSentenceStart: input.nextAtSentenceStart, nextTapContext: input.nextTapContext,
            model: input.model, tapContext: input.previous.tapContext
        ) else { return nil }
        return .init(
            original: input.previous.word, replacement: replacement,
            middle: " " + input.nextWord, atSentenceStart: input.previous.atSentenceStart, generation: generation
        )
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
        guard let tail = Self.retroactiveTail(in: text, for: found) else { return }
        let stem = String(text.dropLast(found.original.count + tail.count))
        guard stem.last.map({ !FinishedWord.isWordCharacter($0) }) ?? true else { return }
        for _ in 0 ..< tail.count + found.original.count {
            proxy.deleteBackward()
        }
        proxy.insertText(found.replacement + tail)
        unlearnRetroactiveOriginal(found, stem: stem, tail: tail)
        let correction = RetroactiveCorrection(
            original: found.original, replacement: found.replacement, tail: tail
        )
        lastRetroactiveCorrection = correction
        noteRecentCorrection(original: found.original, replacement: found.replacement)
        announceCorrection(from: found.original, to: found.replacement)
        if showRetroactiveUndoChip(correction) {
            retroactiveUndoBar = correction
        }
        noteOwnEdit()
    }

    private func unlearnRetroactiveOriginal(_ found: RetroWork.Found, stem: String, tail: String) {
        if found.original.contains(" ") {
            let parts = found.original.split(separator: " ").map(String.init)
            for part in parts {
                let oldSpelling = learnedWords.knows(part) ? part : part.lowercased()
                learnedWords.unlearn(oldSpelling)
                unrecordSessionWord(oldSpelling, weight: 1)
            }
            decoderEngine?.refreshLearnedCounts()
            if let pending = pendingPrevious,
               parts.contains(where: { $0.lowercased() == pending.previous.lowercased() })
            {
                let newPrevious = SwipeContext.words(before: found.replacement).last ?? found.replacement
                pendingPrevious = (pending.word, newPrevious)
            }
            if let pending = pendingWord,
               parts.contains(where: { $0.lowercased() == pending.word.lowercased() })
            {
                pendingWord = nil
            }
            return
        }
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
