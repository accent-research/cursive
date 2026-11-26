import Foundation

/// The practice game's current word, passed from the app to the keyboard so it can tint the
/// word's keys on the real layout (user, 2026-11-25: "have the actual keys being typed on be
/// highlighted instead of a display above"). Data flows one way, like the settings: the app writes
/// a small file in the App Group, the keyboard only reads it. It holds a practice word's letters
/// and nothing typed; the app deletes it when a round ends, practice is left or the app goes to
/// the background, and the keyboard ignores one older than `lifetime` (`docs/privacy.md`).
public nonisolated struct PracticeHint: Codable, Equatable, Sendable {
    /// The letters to tint.
    public var keys: String
    /// The key the word starts on, shown solid (Easy only).
    public var start: String?
    public var written: Date

    public static let fileName = "practice-hint.json"
    /// The app rewrites the hint every 30 s while a word is up, so a hint from an app closed for
    /// good mid-round goes stale soon.
    public static let lifetime: TimeInterval = 120
    /// Where it's kept (tests point it elsewhere).
    nonisolated(unsafe) public static var url: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: KeyboardSettings.appGroupID)?
        .appending(path: fileName)

    public init(keys: String, start: String?, written: Date = Date()) {
        self.keys = keys
        self.start = start
        self.written = written
    }

    /// App: the current word's hint, or nil to remove it.
    public static func write(_ hint: PracticeHint?) {
        guard let url else { return }
        guard let hint, let data = try? JSONEncoder().encode(hint) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    /// When the file last changed, nil if there's none (a cheap check before reading it).
    public static func modified() -> Date? {
        guard let url else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Keyboard: the current hint, if there is one and it isn't stale.
    public static func read(now: Date = Date()) -> PracticeHint? {
        guard let url, let data = try? Data(contentsOf: url),
              let hint = try? JSONDecoder().decode(PracticeHint.self, from: data),
              now.timeIntervalSince(hint.written) < lifetime
        else { return nil }
        return hint
    }
}
