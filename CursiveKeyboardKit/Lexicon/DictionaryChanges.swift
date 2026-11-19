import Foundation

/// Built-in dictionary words the user ranked down or turned off in the app's Built-in
/// dictionary page (user, 2026-11-14). Stored in the App Group as a small text file, one
/// "less<TAB>word" or "off<TAB>word" per line; the app writes it, the keyboard only reads it
/// (re-reading when its date changes), like `PersonalDictionary`. See `docs/privacy.md`.
public nonisolated struct DictionaryChanges: Equatable, Sendable {
    public static let sharedFileName = "dictionary-changes.txt"

    public enum Change: String, Sendable, CaseIterable {
        /// Ranked below other words, like the keyboard's Suggest less: still swipeable.
        case less
        /// Never swiped, suggested, predicted or corrected to.
        case off
    }

    public private(set) var changes: [String: Change] = [:]

    public init() {}

    public subscript(word: String) -> Change? {
        changes[word]
    }

    /// Sets (or with nil, clears) the change for a word.
    public mutating func set(_ change: Change?, for word: String) {
        changes[word] = change
    }

    public var isEmpty: Bool {
        changes.isEmpty
    }

    public var suggestedLess: Set<String> {
        Set(changes.filter { $0.value == .less }.keys)
    }

    public var turnedOff: Set<String> {
        Set(changes.filter { $0.value == .off }.keys)
    }

    /// Whether a word as shown is turned off: its spelling, or its lowercase spelling (a
    /// capital from the start of a sentence).
    public func isTurnedOff(_ shown: String) -> Bool {
        changes[shown] == .off || changes[shown.lowercased()] == .off
    }

    // MARK: Text format

    public init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let change = Change(rawValue: String(parts[0])), !parts[1].isEmpty else { continue }
            changes[String(parts[1])] = change
        }
    }

    public var text: String {
        changes.sorted { $0.key < $1.key }.map { "\($0.value.rawValue)\t\($0.key)\n" }.joined()
    }

    // MARK: Shared file

    public static func sharedFileURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardSettings.appGroupID)?
            .appending(path: sharedFileName)
    }

    /// Reads the changes; none if there's no file yet.
    public static func load(from url: URL? = sharedFileURL()) -> DictionaryChanges {
        guard let url, let data = try? Data(contentsOf: url) else { return DictionaryChanges() }
        return DictionaryChanges(text: String(bytes: data, encoding: .utf8) ?? "")
    }

    /// Writes the file, or removes it when there's nothing in it.
    public func save(to url: URL? = sharedFileURL()) throws {
        guard let url else { return }
        if isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } else {
            try Data(text.utf8).write(to: url, options: .atomic)
        }
    }

    public static func modificationDate(at url: URL? = sharedFileURL()) -> Date? {
        guard let url else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
