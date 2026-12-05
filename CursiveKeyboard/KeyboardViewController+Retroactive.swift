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
    func scheduleRetroactiveCorrection(of previous: UncorrectedWord?) {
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
        let nextWord = next.word.lowercased()
        let work = retroWork
        work.queue.async { [weak self] in
            let replacement = Autocorrection.retroactiveCorrection(
                for: previous.word, lexicons: lexicons, strength: strength,
                isUserWord: { (counts[$0] ?? 0) >= LearnedWords.newWordThreshold },
                isDemoted: { suggestedLess.contains($0) },
                demotionPenalty: { Float(penalties[$0] ?? 0) },
                learnedUses: { counts[$0] ?? 0 },
                atSentenceStart: previous.atSentenceStart,
                before: previous.context, next: nextWord, model: model,
                tapContext: previous.tapContext
            )
            guard let replacement else { return }
            work.store(.init(original: previous.word, replacement: replacement, middle: middle))
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyRetroactiveCorrection() }
            }
        }
    }

    /// Puts in a correction worked out by `scheduleRetroactiveCorrection`, if the text still
    /// ends with the word, the next word and at most the separator.
    func applyRetroactiveCorrection() {
        guard let found = retroWork.take(), isOnScreen, isAutocorrectActive else { return }
        let proxy = textDocumentProxy
        let text = proxy.documentContextBeforeInput ?? ""
        let separator = String(text.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
        guard separator.count <= 3, text.dropLast(separator.count).hasSuffix(found.original + found.middle)
        else { return }
        let tail = found.middle + separator
        for _ in 0 ..< tail.count + found.original.count {
            proxy.deleteBackward()
        }
        proxy.insertText(found.replacement + tail)
        // It was learned as the next word went in: that use is taken back.
        learnedWords.unlearn(found.original)
        lastRetroactiveCorrection = .init(original: found.original, replacement: found.replacement, tail: tail)
        noteOwnEdit()
    }

    /// A backspace right after a retroactive correction puts the word back as typed and keeps
    /// it for this session. Returns true if it did.
    func undoRetroactiveCorrection(for action: KeyAction) -> Bool {
        if action.keepsTextUnchanged { return false }
        defer { lastRetroactiveCorrection = nil }
        guard case .backspace = action, let correction = lastRetroactiveCorrection else { return false }
        let proxy = textDocumentProxy
        let text = proxy.documentContextBeforeInput ?? ""
        guard text.hasSuffix(correction.replacement + correction.tail) else { return false }
        for _ in 0 ..< correction.replacement.count + correction.tail.count {
            proxy.deleteBackward()
        }
        proxy.insertText(correction.original + correction.tail)
        keptOriginals.insert(correction.original.lowercased())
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
