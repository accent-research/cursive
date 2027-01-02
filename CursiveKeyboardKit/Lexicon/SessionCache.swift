import Foundation

/// Ephemeral, RAM-only cache of words, word pairs, and three-word runs confirmed earlier in the
/// current text field (`docs/privacy.md`, `docs/decisions.md` 2026-11-29 / 2027-01-02).
///
/// Never written to disk, `UserDefaults`, or backups (`SessionCache` is intentionally not
/// `Codable`), and cleared immediately when switching text fields, closing the keyboard, entering
/// Private Mode or a sensitive/blind field, turning learning off, or deleting learned data.
/// Bridges the cold-start gap inside a multi-sentence message: a non-typo name, domain term, or
/// multi-word phrase confirmed in sentence 1 becomes swipeable, completable, predictable, and an
/// autocorrect target in sentence 2 without lowering persistent thresholds or storing sequences on disk.
public nonisolated struct SessionCache: Equatable, Sendable {
    public struct WordPair: Equatable, Sendable {
        public var previous: String
        public var word: String
    }

    public struct WordTriple: Equatable, Sendable {
        public var first: String
        public var second: String
        public var word: String
    }

    public struct BigramKey: Hashable, Sendable {
        public var first: String
        public var second: String

        public init(first: String, second: String) {
            self.first = first
            self.second = second
        }
    }

    public static let maxWords = 256
    public static let maxPairs = 256
    public static let maxTriples = 256
    static let unigramMaxWeight = 0.06
    static let unigramHalfWords = 10.0
    static let pairMaxWeight = 0.25
    static let pairHalfUses = 3.0
    static let tripleMaxWeight = 0.40
    static let tripleHalfUses = 2.0
    static let oovFloor = 1e-5

    private(set) var recentWords: [String] = []
    private(set) var recentPairs: [WordPair] = []
    private(set) var recentTriples: [WordTriple] = []
    private(set) var counts: [String: Int] = [:]
    private(set) var spellings: [String: String] = [:]
    private(set) var pairs: [String: [String: Int]] = [:]
    private(set) var pairTotals: [String: Int] = [:]
    private(set) var triples: [BigramKey: [String: Int]] = [:]
    private(set) var tripleTotals: [BigramKey: Int] = [:]

    public static let empty = SessionCache()

    public init() {}

    public var isEmpty: Bool {
        recentWords.isEmpty && recentPairs.isEmpty && recentTriples.isEmpty
    }

    public var totalWords: Int {
        recentWords.count
    }

    public var pairCount: Int {
        recentPairs.count
    }

    public var tripleCount: Int {
        recentTriples.count
    }

    public func contains(_ word: String) -> Bool {
        counts[UserUnigramTable.key(for: word)] != nil
    }

    public func count(of word: String) -> Int {
        counts[UserUnigramTable.key(for: word)] ?? 0
    }

    public mutating func recordWord(_ word: String, weight: Int = 1) {
        guard weight > 0, LearnedWords.isLearnable(word) else { return }
        for _ in 0 ..< min(weight, 2) {
            recentWords.append(word)
        }
        if recentWords.count > Self.maxWords {
            recentWords.removeFirst(recentWords.count - Self.maxWords)
        }
        rebuildIndices()
    }

    public mutating func unrecordWord(_ word: String, weight: Int = 1) {
        guard weight > 0 else { return }
        let key = UserUnigramTable.key(for: word)
        var remaining = weight
        for index in recentWords.indices.reversed() where remaining > 0 {
            if UserUnigramTable.key(for: recentWords[index]) == key {
                recentWords.remove(at: index)
                remaining -= 1
            }
        }
        rebuildIndices()
    }

    public mutating func recordPair(_ word: String, after previous: String) {
        guard LearnedWords.isLearnable(word), LearnedWords.isLearnable(previous) else { return }
        recentPairs.append(WordPair(previous: UserUnigramTable.key(for: previous), word: word))
        if recentPairs.count > Self.maxPairs {
            recentPairs.removeFirst(recentPairs.count - Self.maxPairs)
        }
        rebuildIndices()
    }

    @discardableResult
    public mutating func unrecordPair(_ word: String, after previous: String) -> Bool {
        let prevKey = UserUnigramTable.key(for: previous)
        let wordKey = UserUnigramTable.key(for: word)
        guard let index = recentPairs.lastIndex(where: {
            $0.previous == prevKey && UserUnigramTable.key(for: $0.word) == wordKey
        }) else { return false }
        recentPairs.remove(at: index)
        rebuildIndices()
        return true
    }

    public mutating func recordTriple(_ word: String, after first: String, and second: String) {
        guard LearnedWords.isLearnable(word),
              LearnedWords.isLearnable(first),
              LearnedWords.isLearnable(second)
        else { return }
        recentTriples.append(WordTriple(
            first: UserUnigramTable.key(for: first),
            second: UserUnigramTable.key(for: second),
            word: word
        ))
        if recentTriples.count > Self.maxTriples {
            recentTriples.removeFirst(recentTriples.count - Self.maxTriples)
        }
        rebuildIndices()
    }

    @discardableResult
    public mutating func unrecordTriple(_ word: String, after first: String, and second: String) -> Bool {
        let firstKey = UserUnigramTable.key(for: first)
        let secondKey = UserUnigramTable.key(for: second)
        let wordKey = UserUnigramTable.key(for: word)
        guard let index = recentTriples.lastIndex(where: {
            $0.first == firstKey && $0.second == secondKey && UserUnigramTable.key(for: $0.word) == wordKey
        }) else { return false }
        recentTriples.remove(at: index)
        rebuildIndices()
        return true
    }

    public mutating func forget(_ word: String) {
        let key = UserUnigramTable.key(for: word)
        recentWords.removeAll { UserUnigramTable.key(for: $0) == key }
        recentPairs.removeAll { $0.previous == key || UserUnigramTable.key(for: $0.word) == key }
        recentTriples.removeAll {
            $0.first == key || $0.second == key || UserUnigramTable.key(for: $0.word) == key
        }
        rebuildIndices()
    }

    public mutating func clearPairs() {
        guard !recentPairs.isEmpty || !recentTriples.isEmpty else { return }
        recentPairs.removeAll()
        recentTriples.removeAll()
        pairs = [:]
        pairTotals = [:]
        triples = [:]
        tripleTotals = [:]
    }

    /// Out-of-dictionary session words not already covered by `lexicon`, `personalWords`, or
    /// `alreadySwipeable` (`LearnedWords` with `count >= 2`), so `sessionLexicon` never duplicates
    /// entries in the other lexicons.
    public func newWords(
        notIn lexicon: Lexicon?, personalWords: Set<String>, alreadySwipeable: Set<String>
    ) -> [String] {
        guard !recentWords.isEmpty else { return [] }
        return spellings.values.filter { spelling in
            !personalWords.contains(spelling)
                && !alreadySwipeable.contains(spelling)
                && !alreadySwipeable.contains(spelling.lowercased())
                && !LearnedWords.isKnown(spelling, in: lexicon)
                && !LearnedWords.isKnown(spelling.lowercased(), in: lexicon)
        }.sorted()
    }

    /// Mixes session unigram, pair, and 3-gram counts into `logProbabilities`.
    public func blend(
        _ logProbabilities: [Float],
        of candidates: [String],
        after context: [String],
        unigramLogProbabilities: [Float?],
        knownInUnigrams: (String) -> Bool
    ) -> [Float] {
        guard !isEmpty, logProbabilities.count == candidates.count,
              unigramLogProbabilities.count == candidates.count
        else { return logProbabilities }
        var probs = candidates.indices.map { index -> Double in
            if unigramLogProbabilities[index] == nil, !knownInUnigrams(candidates[index]) {
                return contains(candidates[index]) ? Self.oovFloor : 0.0
            }
            return exp(min(Double(logProbabilities[index]), 0.0))
        }
        blendUnigrams(into: &probs, candidates: candidates, unigramLogProbabilities: unigramLogProbabilities)
        blendPairs(into: &probs, candidates: candidates, after: context)
        blendTriples(into: &probs, candidates: candidates, after: context)
        return zip(logProbabilities, candidates.indices).map { original, index in
            if unigramLogProbabilities[index] == nil, !knownInUnigrams(candidates[index]),
               !contains(candidates[index]), probs[index] == 0
            {
                return original
            }
            return Float(log(max(probs[index], 1e-12)))
        }
    }

    mutating func rebuildIndices() {
        var newCounts: [String: Int] = [:]
        var newSpellings: [String: String] = [:]
        for word in recentWords {
            let key = UserUnigramTable.key(for: word)
            newCounts[key, default: 0] += 1
            newSpellings[key] = word
        }
        var newPairs: [String: [String: Int]] = [:]
        var newPairTotals: [String: Int] = [:]
        for pair in recentPairs {
            newPairs[pair.previous, default: [:]][pair.word, default: 0] += 1
            newPairTotals[pair.previous, default: 0] += 1
        }
        var newTriples: [BigramKey: [String: Int]] = [:]
        var newTripleTotals: [BigramKey: Int] = [:]
        for triple in recentTriples {
            let key3 = BigramKey(first: triple.first, second: triple.second)
            newTriples[key3, default: [:]][triple.word, default: 0] += 1
            newTripleTotals[key3, default: 0] += 1
        }
        counts = newCounts
        spellings = newSpellings
        pairs = newPairs
        pairTotals = newPairTotals
        triples = newTriples
        tripleTotals = newTripleTotals
    }
}
