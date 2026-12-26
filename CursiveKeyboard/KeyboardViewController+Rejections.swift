import CursiveKeyboardKit
import UIKit

/// Automatic demotion of words the user turns down (design notes, roadmap item 12; see
/// `LearnedWords+Rejections.swift`). Same rules as learning: nothing is recorded with
/// learning off, in private mode or in sensitive fields.
extension KeyboardViewController {
    struct OffensiveCacheKey: Equatable {
        var learningScope: String
        var learnedVersion: UInt64
        var offensiveSetting: OffensiveWordSetting
        var offensiveVersion: UInt64
    }

    struct SuggestedLessCache {
        var all: (key: SuggestedLessCacheKey, words: Set<String>)?
        var manual: (key: SuggestedLessCacheKey, words: Set<String>)?
        var offensive: (key: OffensiveCacheKey, words: Set<String>)?
    }

    struct SuggestedLessCacheKey: Equatable {
        var learningScope: String
        var includingAutomatic: Bool
        var learnedVersion: UInt64
        var offensiveSetting: OffensiveWordSetting
        var offensiveVersion: UInt64
        var dictionaryChangesVersion: UInt64
    }

    private func suggestedLessCacheKey(includingAutomatic: Bool) -> SuggestedLessCacheKey {
        SuggestedLessCacheKey(
            learningScope: activeLanguage.learningScopeID,
            includingAutomatic: includingAutomatic,
            learnedVersion: learnedWords.mutationVersion,
            offensiveSetting: keyboardView.settings.offensiveWords,
            offensiveVersion: Self.sharedOffensiveWordsVersion,
            dictionaryChangesVersion: dictionaryChangesVersion
        )
    }

    /// Manually demoted words, plus auto-demoted ones while learning is in use.
    /// Also the words ranked down or turned off in the app's Built-in dictionary page (turned-off
    /// ones are dropped entirely where the bar shows words; ranking them last is the fallback).
    /// And offensive words, with Learning → Offensive words set (2026-11-20).
    /// Cached across keystrokes until `learnedWords`, settings, offensive words, or dictionary changes mutate.
    var suggestedLessWords: Set<String> {
        let key = suggestedLessCacheKey(includingAutomatic: isLearningActive)
        if let cached = suggestedLessCache.all, cached.key == key {
            return cached.words
        }
        let changes = dictionaryChanges
        let own = learnedWords.suggestedLess(includingAutomatic: isLearningActive).union(offensiveWordsToSuggestLess)
        let result = changes.isEmpty ? own : own.union(changes.changes.keys)
        suggestedLessCache.all = (key, result)
        return result
    }

    /// Manually demoted words (excluding automatic rejection demotions), offensive words, and
    /// dictionary changes; cached across keystrokes for autocorrect.
    var manualSuggestedLessWords: Set<String> {
        let key = suggestedLessCacheKey(includingAutomatic: false)
        if let cached = suggestedLessCache.manual, cached.key == key {
            return cached.words
        }
        let changes = dictionaryChanges
        let own = learnedWords.suggestedLess(includingAutomatic: false).union(offensiveWordsToSuggestLess)
        let result = changes.isEmpty ? own : own.union(changes.changes.keys)
        suggestedLessCache.manual = (key, result)
        return result
    }

    /// Records that the user turned `word` down for another, and updates the decoder.
    func rejectWord(_ word: String, weight: Double = 1) {
        guard learnsInThisField else { return }
        learnedWords.reject(word, weight: weight)
        updatePersonalization()
    }

    /// The dictionary's spelling of a word as shown (a capital from the start of a sentence
    /// dropped when the dictionary has the word in lowercase).
    func dictionarySpelling(of shown: String) -> String {
        let lower = shown.lowercased()
        guard lower != shown, let lexicon else { return shown }
        func knows(_ spelling: String) -> Bool {
            lexicon.lookup(spelling).contains { $0.spelling == spelling }
                || learnedWords.count(of: spelling) > 0 || learnedWords.personalWords.contains(spelling)
        }
        return !knows(shown) && knows(lower) ? lower : shown
    }

    /// For a backspace tap that deletes a whole swiped word: that word's spelling.
    func deletedSwipeCandidate(for action: KeyAction) -> String? {
        guard case .backspace = action, !isRecalled, let suggestions,
              suggestions.isStillCurrent(textBeforeCursor: textDocumentProxy.documentContextBeforeInput ?? "")
        else { return nil }
        return suggestions.spelling(of: suggestions.current) ?? dictionarySpelling(of: suggestions.current)
    }

    /// A swipe right after a swiped word was deleted. If it's a different word starting with
    /// the same letter (the same word attempted again, not a change of mind), the deleted
    /// word was wrong for that shape. If it's the deleted word again, the user is retrying:
    /// that word is turned down and the runner-up goes in instead (user, 2026-11-11: "about"
    /// kept coming back as "Abbott"); the bar still offers the deleted word. Returns the
    /// suggestions to use.
    /// `textBefore`: the text before the cursor, already read for this swipe (reading it again
    /// is a round trip to the app; item 19, 2026-11-19).
    func noteReswipe(_ new: SwipeSuggestions, textBefore: String) -> SwipeSuggestions {
        defer { deletedSwipe = nil }
        guard let deleted = deletedSwipe, let word = new.candidates.first,
              textBefore == deleted.textBefore,
              word.lowercased().first == deleted.spelling.lowercased().first
        else { return new }
        guard word.lowercased() == deleted.spelling.lowercased() else {
            rejectWord(deleted.spelling)
            return new
        }
        guard let retried = new.passingOverFirst() else { return new }
        rejectWord(deleted.spelling)
        return retried
    }
}
