import Foundation

/// Ephemeral, RAM-only cache of words and (when **Learn word pairs** is on) word pairs confirmed
/// earlier in the current text field (`docs/privacy.md`, `docs/decisions.md` 2026-11-29).
///
/// Never written to disk, `UserDefaults`, or backups (`SessionCache` is intentionally not
/// `Codable`), and cleared immediately when switching text fields, closing the keyboard, entering
/// Private Mode or a sensitive/blind field, turning learning off, or deleting learned data.
/// Bridges the cold-start gap inside a multi-sentence message: a non-typo name or domain term
/// confirmed in sentence 1 (`count == 1`, before persistent `LearnedWords`'s two-use threshold)
/// becomes swipeable, completable, predictable, and an autocorrect target in sentence 2.
public nonisolated struct SessionCache: Equatable, Sendable {
    public struct WordPair: Equatable, Sendable {
        public var previous: String
        public var word: String
    }

    public static let maxWords = 256
    public static let maxPairs = 256
    static let unigramMaxWeight = 0.06
    static let unigramHalfWords = 10.0
    static let pairMaxWeight = 0.25
    static let pairHalfUses = 3.0
    static let oovFloor = 1e-5

    private(set) var recentWords: [String] = []
    private(set) var recentPairs: [WordPair] = []
    private(set) var counts: [String: Int] = [:]
    private(set) var spellings: [String: String] = [:]
    private(set) var pairs: [String: [String: Int]] = [:]
    private(set) var pairTotals: [String: Int] = [:]

    public static let empty = SessionCache()

    public init() {}

    public var isEmpty: Bool {
        recentWords.isEmpty && recentPairs.isEmpty
    }

    public var totalWords: Int {
        recentWords.count
    }

    public var pairCount: Int {
        recentPairs.count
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

    public mutating func unrecordPair(_ word: String, after previous: String) {
        let prevKey = UserUnigramTable.key(for: previous)
        let wordKey = UserUnigramTable.key(for: word)
        if let index = recentPairs.lastIndex(where: {
            $0.previous == prevKey && UserUnigramTable.key(for: $0.word) == wordKey
        }) {
            recentPairs.remove(at: index)
            rebuildIndices()
        }
    }

    public mutating func forget(_ word: String) {
        let key = UserUnigramTable.key(for: word)
        recentWords.removeAll { UserUnigramTable.key(for: $0) == key }
        recentPairs.removeAll { $0.previous == key || UserUnigramTable.key(for: $0.word) == key }
        rebuildIndices()
    }

    public mutating func clearPairs() {
        guard !recentPairs.isEmpty else { return }
        recentPairs.removeAll()
        pairs = [:]
        pairTotals = [:]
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

    /// Mixes session unigram and (when present) session pair counts into `logProbabilities`.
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
        if totalWords > 0 {
            let weight = Self.unigramMaxWeight * Double(totalWords) / (Double(totalWords) + Self.unigramHalfWords)
            let invTotal = 1.0 / Double(totalWords)
            for index in candidates.indices {
                let key = UserUnigramTable.key(for: candidates[index])
                let prior = unigramLogProbabilities[index]
                let eligible = prior == nil || (prior ?? 0) < UserUnigramTable.commonPriorLogCeiling
                let sessionShare = eligible ? Double(counts[key] ?? 0) * invTotal : 0.0
                probs[index] = (1.0 - weight) * probs[index] + weight * sessionShare
            }
        }
        if let prev = context.last.map(UserUnigramTable.key(for:)),
           let next = pairs[prev], let pairTotal = pairTotals[prev], pairTotal > 0
        {
            var byWord: [String: Int] = [:]
            for (word, uses) in next {
                byWord[UserUnigramTable.key(for: word), default: 0] += uses
            }
            let weight = Self.pairMaxWeight * Double(pairTotal) / (Double(pairTotal) + Self.pairHalfUses)
            let invPairTotal = 1.0 / Double(pairTotal)
            for index in candidates.indices {
                let key = UserUnigramTable.key(for: candidates[index])
                let pairShare = Double(byWord[key] ?? 0) * invPairTotal
                probs[index] = (1.0 - weight) * probs[index] + weight * pairShare
            }
        }
        return zip(logProbabilities, candidates.indices).map { original, index in
            if unigramLogProbabilities[index] == nil, !knownInUnigrams(candidates[index]),
               !contains(candidates[index]), probs[index] == 0
            {
                return original
            }
            return Float(log(max(probs[index], 1e-12)))
        }
    }

    /// Top session candidates (session pairs after `context.last` plus non-function session words).
    public func predictions(
        after context: [String],
        unigramLogProbabilities: ([String]) -> [Float?],
        limit: Int
    ) -> [String] {
        guard !isEmpty, limit > 0 else { return [] }
        var fromPairs: [String] = []
        if let prev = context.last.map(UserUnigramTable.key(for:)), let next = pairs[prev] {
            fromPairs = next.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(limit).map(\.key)
        }
        let rankedWords = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .compactMap { spellings[$0.key] }
        let priors = rankedWords.isEmpty ? [] : unigramLogProbabilities(rankedWords)
        var fromWords: [String] = []
        for (index, word) in rankedWords.enumerated() where priors.indices.contains(index) {
            if let prior = priors[index], prior >= UserUnigramTable.commonPriorLogCeiling {
                continue
            }
            fromWords.append(word)
            if fromWords.count == limit {
                break
            }
        }
        var seen = Set<String>()
        let combined = (fromPairs + fromWords).filter { seen.insert(UserUnigramTable.key(for: $0)).inserted }
        return Array(combined.prefix(limit))
    }

    private mutating func rebuildIndices() {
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
        counts = newCounts
        spellings = newSpellings
        pairs = newPairs
        pairTotals = newPairTotals
    }
}
