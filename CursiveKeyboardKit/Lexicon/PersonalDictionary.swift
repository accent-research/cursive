import Foundation

/// Words the user added on purpose in the Cursive app, or imported from a file: always
/// swipeable, never on trial as typos, never pruned, and used even in private mode (they're
/// part of the dictionary, not learned from typing). See `docs/privacy.md`.
///
/// Stored as a plain word list (one word per line, UTF-8) in the App Group, the same format
/// the app exports and imports through Files. Data flows one way, like `KeyboardSettings`:
/// the app writes, the keyboard only reads (with Full Access off it can't write the App
/// Group), re-reading the file when its modification date changes.
public nonisolated struct PersonalDictionary: Equatable, Sendable {
    /// Most words kept; an import past this is cut short (the keyboard builds a small
    /// lexicon from the list, so it must stay small).
    public static let capacity = 10000
    public static let sharedFileName = "personal-dictionary.txt"

    /// Unique words, sorted case-insensitively.
    public private(set) var words: [String] = []

    public init(words: [String] = []) {
        add(words)
    }

    public var isEmpty: Bool {
        words.isEmpty
    }

    public func contains(_ word: String) -> Bool {
        words.contains(word)
    }

    /// What `add` did with each word offered.
    public struct AddResult: Equatable, Sendable {
        public var added: [String] = []
        /// Already in the dictionary.
        public var duplicates: [String] = []
        /// Not something a swipe can spell (digits, symbols, too long) or past `capacity`.
        public var rejected: [String] = []
    }

    /// Adds words, skipping duplicates and words a swipe can't spell.
    @discardableResult
    public mutating func add(_ newWords: [String]) -> AddResult {
        var result = AddResult()
        var present = Set(words)
        for raw in newWords {
            let word = Self.normalized(raw)
            guard !word.isEmpty else { continue }
            if present.contains(word) {
                result.duplicates.append(word)
            } else if !Self.isWord(word) || present.count >= Self.capacity {
                result.rejected.append(word)
            } else {
                present.insert(word)
                result.added.append(word)
            }
        }
        if !result.added.isEmpty {
            words = Self.sorted(Array(present))
        }
        return result
    }

    public mutating func remove(_ word: String) {
        words.removeAll { $0 == word }
    }

    /// Replaces `old` with `new`. False (and nothing changed) if `new` can't be swiped or is
    /// already there.
    @discardableResult
    public mutating func replace(_ old: String, with new: String) -> Bool {
        let word = Self.normalized(new)
        if word == old {
            return true
        }
        guard Self.isWord(word), !words.contains(word) else { return false }
        words = Self.sorted(words.filter { $0 != old } + [word])
        return true
    }

    /// Something a swipe can spell that starts with a letter: frequency lists split
    /// contractions, leaving tokens like "'s" and "-" that aren't words.
    static func isWord(_ word: String) -> Bool {
        word.first?.isLetter == true && LearnedWords.isLearnable(word)
    }

    /// Trims surrounding spaces and turns curly apostrophes into straight ones (the
    /// lexicon's spelling).
    static func normalized(_ word: String) -> String {
        word.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
    }

    static func sorted(_ words: [String]) -> [String] {
        words.sorted { lhs, rhs in
            let order = lhs.localizedCaseInsensitiveCompare(rhs)
            return order == .orderedSame ? lhs < rhs : order == .orderedAscending
        }
    }

    // MARK: Text format

    /// Reads a word list in any format `WordListFile` knows (the stored file is a plain
    /// list).
    public init(text: String) {
        self.init(words: WordListFile(text: text).entries.map(\.word))
    }

    /// What importing a file would do, for the app to show before it's confirmed.
    public struct ImportPlan: Equatable, Sendable {
        public var format: WordListFile.Format
        public var hasWeights: Bool
        /// Different swipeable words in the file.
        public var found: Int
        /// Words to add, most frequent first when the file has weights, else in file order.
        public var newWords: [String]
        public var alreadyThere: Int
        /// Entries a swipe can't spell (digits, other alphabets, phrases) or not a word.
        public var unusable: Int
        /// New words left out because the dictionary would pass `capacity` (the least
        /// frequent, or the last in the file).
        public var overCapacity: Int
        /// The file inside an archive the words came from, if any (set by the caller).
        public var source: String?
    }

    public func importPlan(for file: WordListFile) -> ImportPlan {
        var order: [String] = []
        var weights: [String: Double] = [:]
        var unusable = file.skipped
        for entry in file.entries {
            let word = Self.normalized(entry.word)
            guard Self.isWord(word) else {
                unusable += 1
                continue
            }
            if let previous = weights[word] {
                weights[word] = max(previous, entry.weight ?? -.infinity)
            } else {
                order.append(word)
                weights[word] = entry.weight ?? -.infinity
            }
        }
        let present = Set(words)
        var candidates = order.filter { !present.contains($0) }
        if file.hasWeights {
            // Stable: equal weights keep file order.
            candidates = candidates.enumerated().sorted { lhs, rhs in
                let left = weights[lhs.element] ?? -.infinity
                let right = weights[rhs.element] ?? -.infinity
                return left != right ? left > right : lhs.offset < rhs.offset
            }.map(\.element)
        }
        let room = max(Self.capacity - words.count, 0)
        return ImportPlan(
            format: file.format, hasWeights: file.hasWeights, found: order.count,
            newWords: Array(candidates.prefix(room)), alreadyThere: order.count - candidates.count,
            unusable: unusable, overCapacity: max(candidates.count - room, 0)
        )
    }

    /// One word per line, ending with a newline: the export format.
    public var text: String {
        words.isEmpty ? "" : words.joined(separator: "\n") + "\n"
    }

    // MARK: Shared file

    public static func sharedFileURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardSettings.appGroupID)?
            .appending(path: sharedFileName)
    }

    /// Reads the list; empty if there's no file yet.
    public static func load(from url: URL? = sharedFileURL()) -> PersonalDictionary {
        guard let url, let data = try? Data(contentsOf: url) else { return PersonalDictionary() }
        return PersonalDictionary(text: WordListFile.text(from: data))
    }

    /// Container app only. The keyboard can't write to the App Group without Full Access.
    public func save(to url: URL? = sharedFileURL()) throws {
        guard let url else { return }
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    /// When the app last wrote the file (cheap enough to check on every key press; uses
    /// `FileManager` attributes to avoid stale `URL` resource-value caches across threads).
    public static func modificationDate(at url: URL? = sharedFileURL()) -> Date? {
        guard let url else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }
}
