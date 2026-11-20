import Foundation

extension LearnedWords {
    /// Whether `word` is a likely typo of a common word: the same letters with different
    /// punctuation ("dont" for "don't"); one letter added, missing, changed or swapped; or
    /// two letters each replaced by a neighbouring key ("spaxr" for "space").
    /// Only lowercase dictionary words count, so names don't make words look like typos.
    public static func isNearMiss(_ word: String, lexicon: Lexicon) -> Bool {
        guard let key = LexiconFormat.key(for: word) else { return false }
        func isCommon(_ candidate: [UInt8]) -> Bool {
            guard let node = lexicon.node(forKey: candidate),
                  lexicon.bestFrequency(below: node) >= commonFrequency
            else { return false }
            return lexicon.entries(of: node).contains {
                $0.frequency >= commonFrequency && $0.spelling == $0.spelling.lowercased() && $0.spelling != word
            }
        }
        return isCommon(key) || twoNeighbourSlips(of: key, reach: isCommon) || oneEdit(of: key, reaches: isCommon)
    }

    /// Two letters each replaced by a neighbouring key reach a word `reach` accepts.
    private static func twoNeighbourSlips(of key: [UInt8], reach isCommon: ([UInt8]) -> Bool) -> Bool {
        for first in key.indices {
            for firstLetter in neighbours[Int(key[first])] {
                var once = key
                once[first] = firstLetter
                for second in key.indices where second > first {
                    for secondLetter in Self.neighbours[Int(key[second])] {
                        var twice = once
                        twice[second] = secondLetter
                        if isCommon(twice) {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    /// One letter deleted, swapped with the next, changed or inserted reaches a word `reaches`
    /// accepts.
    private static func oneEdit(of key: [UInt8], reaches isCommon: ([UInt8]) -> Bool) -> Bool {
        for index in 0 ... key.count {
            if index < key.count {
                var deleted = key
                deleted.remove(at: index)
                if !deleted.isEmpty, isCommon(deleted) {
                    return true
                }
            }
            if index + 1 < key.count, key[index] != key[index + 1] {
                var swapped = key
                swapped.swapAt(index, index + 1)
                if isCommon(swapped) {
                    return true
                }
            }
            for letter in UInt8(0) ..< 26 {
                if index < key.count, letter != key[index] {
                    var changed = key
                    changed[index] = letter
                    if isCommon(changed) {
                        return true
                    }
                }
                var inserted = key
                inserted.insert(letter, at: index)
                if isCommon(inserted) {
                    return true
                }
            }
        }
        return false
    }

    /// Each letter's neighbouring keys on the layout in use (letters as 0–25; see
    /// `TypingLayout`).
    static var neighbours: [[UInt8]] {
        TypingLayout.neighbours
    }
}
