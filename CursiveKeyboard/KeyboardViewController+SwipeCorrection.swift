import CursiveKeyboardKit
import UIKit

/// Fixing a swiped word by typing (user, 2026-11-11): when the swipe got a word wrong and the
/// user types the right one in its place, that word gets what picking an alternative would
/// have given it: it's learned as a picked word (weight 2), the swiped word's use is taken
/// back and it's turned down, and the kept swipe (with "Adapt to my swiping" on, while it's
/// still held) is relabelled with it.
///
/// Two ways in, handled the same:
/// - going back into a swiped word (its alternatives come back in the bar) and editing it;
/// - backspacing from later in the text into a swiped word, or right up to where it started,
///   and typing in its place.
///
/// The correction follows the word as it's edited and ends when the cursor leaves it (a space
/// or punctuation, a swipe, a tap elsewhere, or the keyboard closing).
extension KeyboardViewController {
    struct SwipeCorrection {
        /// The swipe being corrected.
        var swipe: SwipeSuggestions
        /// Where the word starts (`SwipeSample.position` of the text before it).
        var position: String
        /// The word as it stands now.
        var word: String
        /// The swiped word's learned uses before it was swiped, to tell whether it has been
        /// counted since (nil: unknown, assume it was).
        var usesBefore: Int?
        /// Started inside the text from a recalled word (later swipes stay as they are).
        var fromRecall: Bool
    }

    /// A word the keyboard swiped in, and where (see `swipedWords`).
    struct SwipedWord {
        var swipe: SwipeSuggestions
        var position: String
        var usesBefore: Int
    }

    static let swipedWordLimit = 12

    /// Records a word just swiped in (the cursor is right after it).
    func noteSwipedWord(_ swipe: SwipeSuggestions) {
        guard !isSensitiveField else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(swipe.current) else { return }
        let position = SwipeSample.position(before: String(before.dropLast(swipe.current.count)))
        swipedWords.removeAll { $0.position == position }
        swipedWords.append(SwipedWord(swipe: swipe, position: position, usesBefore: learnedUses(of: swipe.current)))
        if swipedWords.count > Self.swipedWordLimit {
            swipedWords.removeFirst(swipedWords.count - Self.swipedWordLimit)
        }
    }

    /// An alternative was picked for the swipe at `position`.
    func noteSwipedWordReplaced(_ swipe: SwipeSuggestions, at position: String) {
        guard let index = swipedWords.firstIndex(where: { $0.position == position }) else { return }
        swipedWords[index].swipe = swipe
        swipedWords[index].usesBefore = learnedUses(of: swipe.current)
    }

    private func learnedUses(of word: String) -> Int {
        learnedWords.count(of: learnedWords.knows(word) ? word : word.lowercased())
    }

    /// A key was tapped: starts a correction for an edit inside a recalled swiped word, and
    /// ends one for anything that finishes a word.
    func noteActionForSwipeCorrection(_ action: KeyAction) {
        switch action {
        case let .character(char):
            if let first = char.first, FinishedWord.isWordCharacter(first) {
                beginRecalledSwipeCorrection()
            } else {
                finishSwipeCorrection()
            }
        case .backspace:
            beginRecalledSwipeCorrection()
        case .space, .returnKey:
            finishSwipeCorrection()
        case .shift, .switchLayer, .nextKeyboard:
            break
        }
    }

    /// The cursor is in or right after a recalled swiped word (not at its start: typing
    /// there starts a new word in front of it).
    private func beginRecalledSwipeCorrection() {
        guard swipeCorrection == nil, isRecalled, let suggestions, !isSensitiveField else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let head = Self.wordEnd(of: before)
        guard !head.isEmpty else { return }
        let position = SwipeSample.position(before: String(before.dropLast(head.count)))
        let record = swipedWords.last { $0.position == position && $0.swipe.current == suggestions.current }
        swipeCorrection = SwipeCorrection(
            swipe: suggestions, position: position, word: suggestions.current, usesBefore: record?.usesBefore,
            fromRecall: true
        )
    }

    /// A backspace left `textBefore`: if that reaches into a swiped word (or right back to
    /// where one started), what's typed there is a correction of it.
    func beginSwipeCorrectionAfterDeletion(textBefore: String) {
        guard swipeCorrection?.fromRecall != true, !isSensitiveField else { return }
        let head = Self.wordEnd(of: textBefore)
        let start = String(textBefore.dropLast(head.count))
        guard let record = swipedWords.last(where: { record in
            SwipeSample.text(start, endsAt: record.position) && head.count < record.swipe.current.count
                && record.swipe.current.lowercased().hasPrefix(head.lowercased())
        }), swipeCorrection?.position != record.position else { return }
        finishSwipeCorrection()
        swipeCorrection = SwipeCorrection(
            swipe: record.swipe, position: record.position, word: head, usesBefore: record.usesBefore,
            fromRecall: false
        )
    }

    /// The text or cursor changed: follows the word while the cursor is in it, and finishes
    /// the correction once it's left.
    func refreshSwipeCorrection(before: String, after: String) {
        guard var correction = swipeCorrection else { return }
        let head = Self.wordEnd(of: before)
        guard SwipeSample.text(String(before.dropLast(head.count)), endsAt: correction.position) else {
            finishSwipeCorrection()
            return
        }
        // Typing in front of the next word: that word isn't part of this one.
        let tail = typingBeforeNextWord ? "" : String(after.prefix { FinishedWord.isWordCharacter($0) })
        correction.word = head + tail
        swipeCorrection = correction
    }

    /// Applies the correction, if the word was changed to another word.
    func finishSwipeCorrection() {
        guard let correction = swipeCorrection else { return }
        swipeCorrection = nil
        let old = correction.swipe.current
        let new = correction.word
        // Deleted, only partly deleted (the start of the old word is left), or only its
        // capitals changed: nothing to learn.
        guard !new.isEmpty, !old.lowercased().hasPrefix(new.lowercased()) else { return }
        swipedWords.removeAll { $0.position == correction.position }
        let offered = correction.swipe.candidates.first { $0.lowercased() == new.lowercased() }
        // Turned down only if the new word could be what the swipe meant: one the decoder
        // offered, or one starting on the same key (as `noteReswipe`); otherwise it's a rewrite.
        if offered != nil || new.first?.lowercased() == old.first?.lowercased() {
            rejectWord(correction.swipe.spelling(of: old) ?? dictionarySpelling(of: old))
        }
        // The swiped word was counted as a use since it went in: that was a mistake.
        let spelling = learnedWords.knows(old) ? old : old.lowercased()
        if isLearningActive, correction.usesBefore.map({ learnedWords.count(of: spelling) > $0 }) ?? true {
            learnedWords.unlearn(spelling)
        }
        learnPickedSuggestion(new, casing: correction.swipe.casing)
        // A word the decoder didn't offer can't label the swipe: it's dropped instead.
        relabelSwipeSample(from: old, to: new, spelling: offered, position: correction.position)
    }

    /// The word characters at the end of `text`.
    static func wordEnd(of text: String) -> String {
        String(text.reversed().prefix { FinishedWord.isWordCharacter($0) }.reversed())
    }
}
