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
        /// Started inside the text from a recalled word (later swipes stay as they are).
        var fromRecall: Bool
    }

    /// A word the keyboard swiped in, and where (see `swipedWords`); after a pick or a
    /// correction, the word that replaced it.
    struct SwipedWord {
        var swipe: SwipeSuggestions
        var position: String
        /// The current word's learned uses when it went in (after any promotion), to tell
        /// whether it has been counted since.
        var usesBefore: Int
        /// The current word was put there by a pick or a correction, which learned it with
        /// weight 2: replacing it again takes that back (user, 2026-11-12: changing your
        /// mind twice mustn't leave a promotion behind).
        var promoted: Bool = false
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

    /// The word at a swipe is being replaced (picked in the bar or typed over): takes back
    /// what it got since it went in, its counted use and any pick or correction that put it
    /// there. Without a record (shouldn't happen), a recalled word is assumed counted.
    func takeBackSwipedWord(_ old: String, at position: String, assumeCounted: Bool) {
        guard isLearningActive else { return }
        let spelling = learnedWords.knows(old) ? old : old.lowercased()
        guard let record = swipedWords.last(where: { $0.position == position && $0.swipe.current == old }) else {
            if assumeCounted {
                learnedWords.unlearn(spelling)
            }
            return
        }
        let weight = (learnedWords.count(of: spelling) > record.usesBefore ? 1 : 0) + (record.promoted ? 2 : 0)
        if weight > 0 {
            learnedWords.unlearn(spelling, weight: weight)
        }
    }

    /// A pick or correction put `swipe.current` at the swipe at `position` (and learned it
    /// with weight 2): remembered so it can be taken back, and so going back to the word
    /// brings its alternatives again.
    func noteSwipedWordReplaced(_ swipe: SwipeSuggestions, at position: String) {
        let record = SwipedWord(
            swipe: swipe, position: position, usesBefore: learnedUses(of: swipe.current), promoted: true
        )
        if let index = swipedWords.firstIndex(where: { $0.position == position }) {
            swipedWords[index] = record
        } else {
            swipedWords.append(record)
        }
        rememberSwipe(swipe)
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
        case .space, .returnKey, .tab:
            finishSwipeCorrection()
        case .shift, .capsLock, .dismissKeyboard, .switchLayer, .nextKeyboard:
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
        swipeCorrection = SwipeCorrection(
            swipe: suggestions, position: position, word: suggestions.current, fromRecall: true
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
            swipe: record.swipe, position: record.position, word: head, fromRecall: false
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
        let offered = correction.swipe.candidates.first { $0.lowercased() == new.lowercased() }
        // Turned down only if the new word could be what the swipe meant: one the decoder
        // offered, or one starting on the same key (as `noteReswipe`); otherwise it's a rewrite.
        if offered != nil || new.first?.lowercased() == old.first?.lowercased() {
            rejectWord(correction.swipe.spelling(of: old) ?? dictionarySpelling(of: old))
        }
        // What the old word got since it went in was a mistake.
        takeBackSwipedWord(old, at: correction.position, assumeCounted: true)
        learnPickedSuggestion(new, casing: correction.swipe.casing)
        // A word the decoder didn't offer can't label the swipe: it's dropped instead.
        relabelSwipeSample(from: old, to: new, spelling: offered, position: correction.position)
        var swipe = correction.swipe
        swipe.didReplace(with: new)
        noteSwipedWordReplaced(swipe, at: correction.position)
    }

    /// The word characters at the end of `text`.
    static func wordEnd(of text: String) -> String {
        String(text.reversed().prefix { FinishedWord.isWordCharacter($0) }.reversed())
    }
}
