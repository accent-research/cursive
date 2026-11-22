import Foundation

/// Word pairs the user types ("see you", "on my way"): with **Learn word pairs** on, each
/// finished word is counted after the word before it in the same sentence (user, 2026-11-14:
/// predictions should learn from typing). Pairs only, not longer runs: personal text is small,
/// so triples rarely repeat, and pairs keep far less of a sentence. A pair counts once it's been
/// used `minimumUses` times; then it lifts predictions, swipe ranking and corrections after
/// that word. Stored next to the learned words, inside the keyboard, under the same rules
/// (`docs/privacy.md`).
public final class LearnedPhrases {
    /// Most pairs kept; past it, the least used are dropped.
    public static let capacity = 5000
    /// Uses before a pair has any effect.
    public static let minimumUses = 3
    /// At most this share of the next-word probability after a word comes from the user's
    /// pairs (the rest from the built-in model).
    static let maximumWeight = 0.5
    /// Confirmed uses after a word at which its pairs get half of `maximumWeight`.
    static let halfWeightUses = 5.0

    /// Previous word (lowercased) → next word (as learned) → uses.
    public private(set) var counts: [String: [String: Int]] = [:]
    private let fileURL: URL
    private var isDirty = false

    public var includedInBackups = false {
        didSet { applyBackupSetting() }
    }

    /// `directory` is for tests; the keyboard uses its own Application Support folder.
    public init(directory: URL? = nil) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = base.appending(path: "Learning/phrases.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([String: [String: Int]].self, from: data)
        {
            counts = stored
        }
    }

    public var pairCount: Int {
        counts.values.reduce(0) { $0 + $1.count }
    }

    public func count(of word: String, after previous: String) -> Int {
        counts[previous.lowercased()]?[word] ?? 0
    }

    /// Counts a use of `word` right after `previous`.
    public func record(_ word: String, after previous: String) {
        let key = previous.lowercased()
        guard LearnedWords.isLearnable(word), LearnedWords.isLearnable(previous) else { return }
        counts[key, default: [:]][word, default: 0] += 1
        isDirty = true
        if pairCount > Self.capacity {
            prune()
        }
    }

    /// Takes back one use of `word` right after `previous` (a word fixed afterwards).
    public func unrecord(_ word: String, after previous: String) {
        let key = previous.lowercased()
        guard let count = counts[key]?[word] else { return }
        counts[key]?[word] = count > 1 ? count - 1 : nil
        if counts[key]?.isEmpty == true {
            counts[key] = nil
        }
        isDirty = true
    }

    /// Drops every pair with `word` (forgotten in the keyboard's settings).
    public func forget(_ word: String) {
        let lower = word.lowercased()
        let before = pairCount
        counts[lower] = nil
        for key in counts.keys {
            counts[key] = counts[key]?.filter { $0.key.lowercased() != lower }
            if counts[key]?.isEmpty == true {
                counts[key] = nil
            }
        }
        if pairCount != before {
            isDirty = true
        }
    }

    /// Keeps the most used pairs, down to 90 % of `capacity`.
    private func prune() {
        let pairs = counts.flatMap { previous, next in next.map { (previous, $0.key, $0.value) } }
            .sorted { $0.2 != $1.2 ? $0.2 > $1.2 : ($0.0, $0.1) < ($1.0, $1.1) }
        var kept: [String: [String: Int]] = [:]
        for (previous, word, uses) in pairs.prefix(Self.capacity * 9 / 10) {
            kept[previous, default: [:]][word] = uses
        }
        counts = kept
    }

    /// The pairs in use: those used at least `minimumUses` times.
    public var table: PhraseTable {
        PhraseTable(counts: counts.compactMapValues { next in
            let used = next.filter { $0.value >= Self.minimumUses }
            return used.isEmpty ? nil : used
        })
    }

    public func wipe() {
        counts = [:]
        isDirty = false
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Writes changes, if any. Errors are swallowed: learning must never get in the way.
    public func save() {
        guard isDirty else { return }
        let folder = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            applyBackupSetting()
            let data = try JSONEncoder().encode(counts)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            isDirty = false
        } catch {
            return
        }
    }

    private func applyBackupSetting() {
        var folder = fileURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = !includedInBackups
        try? folder.setResourceValues(values)
    }
}

/// The user's pairs in use (see `LearnedPhrases.table`): a value the decoder can hold while
/// the keyboard keeps learning.
public nonisolated struct PhraseTable: Equatable, Sendable {
    let counts: [String: [String: Int]]

    public static let empty = PhraseTable(counts: [:])

    public var isEmpty: Bool {
        counts.isEmpty
    }

    /// The share of the next-word probability given to the user's pairs after a word with
    /// `uses` confirmed uses: more data, more trust, never more than `maximumWeight`.
    static func weight(uses: Int) -> Double {
        LearnedPhrases.maximumWeight * Double(uses) / (Double(uses) + LearnedPhrases.halfWeightUses)
    }

    /// Mixes the user's pairs into the model's log probabilities of `candidates` after
    /// `context` (the sentence so far): P = (1 − w) · P_model + w · P_user, where P_user is
    /// each word's share of the pairs after the last word of the context.
    public func blend(_ logProbabilities: [Float], of candidates: [String], after context: [String]) -> [Float] {
        guard let previous = context.last?.lowercased(), let next = counts[previous],
              logProbabilities.count == candidates.count
        else { return logProbabilities }
        var byWord: [String: Int] = [:]
        for (word, uses) in next {
            byWord[word.lowercased(), default: 0] += uses
        }
        let total = byWord.values.reduce(0, +)
        let weight = Self.weight(uses: total)
        return zip(logProbabilities, candidates).map { logProbability, candidate in
            let user = Double(byWord[candidate.lowercased()] ?? 0) / Double(total)
            return Float(log((1 - weight) * exp(Double(logProbability)) + weight * user))
        }
    }

    /// The user's likeliest next words after the context, most used first.
    public func predictions(after context: [String], limit: Int) -> [String] {
        guard let previous = context.last?.lowercased(), let next = counts[previous] else { return [] }
        return next.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map(\.key)
    }
}
