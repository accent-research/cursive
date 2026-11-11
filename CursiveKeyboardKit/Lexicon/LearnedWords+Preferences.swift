import Foundation

/// The personal dictionary (see `PersonalDictionary`), as learning sees it.
public nonisolated extension LearnedWords {
    /// In the main lexicon or the personal dictionary.
    internal func isKnownWord(_ word: String, lexicon: Lexicon?) -> Bool {
        personalWords.contains(word) || Self.isKnown(word, in: lexicon)
    }

    /// Words added with the bar's Add button that aren't in the personal dictionary yet
    /// (the keyboard can type them into the app, which can then keep them there).
    var addedNotInPersonalDictionary: [String] {
        added.subtracting(personalWords).sorted()
    }

    /// Suggests a word less (long-press → Suggest less). Saved at once.
    func demote(_ word: String) {
        guard LearnedWords.isLearnable(word), !demoted.contains(word) else { return }
        demoted.insert(word)
        markDirtyAndSave()
    }

    /// Suggests a word normally again.
    func restore(_ word: String) {
        guard demoted.remove(word) != nil else { return }
        markDirtyAndSave()
    }
}
