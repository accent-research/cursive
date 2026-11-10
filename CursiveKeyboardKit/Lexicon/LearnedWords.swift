import Foundation

/// What the keyboard has learned from the user's typing: words and how often they were
/// used, nothing else (no phrases, no order, no dates). See `docs/privacy.md`.
///
/// Lives only in the keyboard's own container (Application Support/Learning), which the
/// container app can't read, and is excluded from iOS backups unless the user opts in.
/// Callers must not record anything in sensitive fields, in private mode, or with learning
/// off.
public final nonisolated class LearnedWords: @unchecked Sendable {
    /// Words kept; the least used go first when it's full. Pruning waits until the store is
    /// 10% over, then cuts back to this, so a full store doesn't sort on every word.
    public static let capacity = 5000
    static let pruneThreshold = capacity + capacity / 10
    /// Uses before a word the dictionary doesn't know becomes a swipe candidate (so a
    /// one-off typo isn't learned).
    public static let newWordThreshold = 2
    static let maxWordLength = 40

    private struct Snapshot: Codable {
        var version = 1
        var counts: [String: Int]
    }

    public let fileURL: URL
    public private(set) var counts: [String: Int] = [:]
    private var isDirty = false

    /// Whether iOS backups may include the learned data (the user's opt-in; off by default).
    /// Applied to the folder now and whenever it's recreated.
    public var includedInBackups = false {
        didSet { applyBackupSetting() }
    }

    /// `directory` is for tests; the keyboard uses its own Application Support folder.
    public init(directory: URL? = nil) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = base.appending(path: "Learning/words.json")
        if let data = try? Data(contentsOf: fileURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        {
            counts = snapshot.counts.filter { Self.isLearnable($0.key) && $0.value > 0 }
        }
    }

    /// Words that can be learned: something a swipe can spell (letters, plus apostrophes,
    /// hyphens, periods and accents), at most 40 characters.
    public static func isLearnable(_ word: String) -> Bool {
        word.count <= maxWordLength && LexiconFormat.key(for: word) != nil
    }

    public func count(of word: String) -> Int {
        counts[word] ?? 0
    }

    /// Words used most, then alphabetically.
    public var wordsByUse: [(word: String, count: Int)] {
        counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { (word: $0.key, count: $0.value) }
    }

    /// Learned words that aren't in `lexicon` and have been used often enough to suggest.
    public func newWords(notIn lexicon: Lexicon?) -> [String] {
        counts.filter { word, count in
            count >= Self.newWordThreshold && (lexicon?.lookup(word).contains { $0.spelling == word } != true)
        }.keys.sorted()
    }

    public func record(_ word: String, weight: Int = 1) {
        guard weight > 0, Self.isLearnable(word) else { return }
        counts[word, default: 0] += weight
        if counts.count > Self.pruneThreshold {
            // Drop the least used (ties: alphabetical), keeping the word just recorded.
            let excess = counts.count - Self.capacity
            let victims = counts.filter { $0.key != word }
                .sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
                .prefix(excess)
            for victim in victims {
                counts[victim.key] = nil
            }
        }
        isDirty = true
    }

    public func forget(_ word: String) {
        guard counts.removeValue(forKey: word) != nil else { return }
        isDirty = true
        save()
    }

    /// Deletes everything learned, in memory and on disk.
    public func wipe() {
        counts = [:]
        isDirty = false
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    /// Writes changes, if any. Errors are swallowed: learning must never get in the way of
    /// typing.
    public func save() {
        guard isDirty else { return }
        let folder = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            applyBackupSetting()
            let data = try JSONEncoder().encode(Snapshot(counts: counts))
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

    /// Whether the folder is currently excluded from backups (tests, diagnostics).
    var isExcludedFromBackup: Bool? {
        let folder = fileURL.deletingLastPathComponent()
        return (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup
    }

    /// The spelling to learn for a finished word. A capital that only comes from shift at a
    /// sentence start ("The") is dropped when the word is known in lowercase, so it's
    /// learned as "the"; names and mid-sentence capitals are kept as typed.
    public func spellingToLearn(_ word: String, capitalizedByShift: Bool, lexicon: Lexicon?) -> String {
        guard capitalizedByShift, let first = word.first, first.isUppercase,
              word.dropFirst() == word.dropFirst().lowercased()
        else { return word }
        let lower = word.lowercased()
        let knowsLower = lexicon?.lookup(lower).contains { $0.spelling == lower } == true || counts[lower] != nil
        let knowsAsTyped = lexicon?.lookup(word).contains { $0.spelling == word } == true || counts[word] != nil
        return knowsLower || !knowsAsTyped ? lower : word
    }
}
