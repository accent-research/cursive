import Foundation

/// What the learned words hold, read without changing them (split from `LearnedWords.swift`).
public extension LearnedWords {
    func count(of word: String) -> Int {
        counts[word] ?? 0
    }

    /// Whether anything is stored for the word (a count, a trial, an Add, or a kept casing).
    func knows(_ word: String) -> Bool {
        counts[word] != nil || trials[word] != nil || (keptCasings[word] ?? 0) > 0
    }

    /// Whether swiping can produce the word: it's in the dictionary, or learned enough.
    func isSwipeable(_ word: String, lexicon: Lexicon?) -> Bool {
        isKnownWord(word, lexicon: lexicon) || added.contains(word) || count(of: word) >= Self.newWordThreshold
    }

    /// Words used most, then alphabetically.
    var wordsByUse: [(word: String, count: Int)] {
        counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { (word: $0.key, count: $0.value) }
    }

    /// Learned words that aren't in `lexicon` and have been used often enough to suggest.
    func newWords(notIn lexicon: Lexicon?) -> [String] {
        counts.filter { word, count in
            count >= Self.newWordThreshold && !isKnownWord(word, lexicon: lexicon)
        }.keys.sorted()
    }

    /// Words split by whether they affect swiping yet: `learned` (known words, and new words
    /// used enough) and `notYetSwipeable` (new words seen once, typo-like words on trial).
    func wordsByStatus(lexicon: Lexicon?) -> (
        learned: [(word: String, count: Int)], notYetSwipeable: [(word: String, count: Int)]
    ) {
        let newWords = Set(newWords(notIn: lexicon))
        var learned: [(word: String, count: Int)] = []
        var waiting: [(word: String, count: Int)] = trials.map { (word: $0.key, count: $0.value.uses) }
        var listed = Set(trials.keys)
        for entry in wordsByUse {
            listed.insert(entry.word)
            if newWords.contains(entry.word) || isKnownWord(entry.word, lexicon: lexicon) {
                learned.append(entry)
            } else {
                waiting.append(entry)
            }
        }
        for (word, uses) in keptCasings where uses > 0 && !listed.contains(word) {
            if uses >= Self.newWordThreshold {
                learned.append((word: word, count: uses))
            } else {
                waiting.append((word: word, count: uses))
            }
        }
        learned.sort { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
        waiting.sort { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
        return (learned, waiting)
    }

    /// Whether the folder is currently excluded from backups (tests, diagnostics).
    var isExcludedFromBackup: Bool? {
        let folder = fileURL.deletingLastPathComponent()
        return (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup
    }

    /// The spelling to learn for a finished word. A capital that only comes from shift at a
    /// sentence start ("The") is dropped when the word is known in lowercase, so it's
    /// learned as "the"; names and mid-sentence capitals are kept as typed.
    func spellingToLearn(_ word: String, capitalizedByShift: Bool, lexicon: Lexicon?) -> String {
        guard capitalizedByShift, let first = word.first, first.isUppercase,
              word.dropFirst() == word.dropFirst().lowercased()
        else { return word }
        let lower = word.lowercased()
        let knowsLower = isKnownWord(lower, lexicon: lexicon) || counts[lower] != nil
        let knowsAsTyped = isKnownWord(word, lexicon: lexicon) || counts[word] != nil
        return knowsLower || !knowsAsTyped ? lower : word
    }
}
