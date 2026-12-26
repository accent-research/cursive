import Foundation

/// The emoji picker's list (user, 2026-11-19): every emoji Unicode recommends for keyboards
/// (Emoji 16.0), in its order, on Apple's category pages, with CLDR's English names and
/// keywords for search and the skin-tone variants of those that have them. Built by
/// `scripts/fetch-emoji.sh` into the keyboard's `Emoji.tsv`.
public struct EmojiCatalog: Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case recents, people, nature, food, activities, travel, objects, symbols, flags

        public var title: String {
            switch self {
            case .recents: String(localized: "Frequently Used", bundle: KeyboardKitStrings.bundle)
            case .people: String(localized: "Smileys & People", bundle: KeyboardKitStrings.bundle)
            case .nature: String(localized: "Animals & Nature", bundle: KeyboardKitStrings.bundle)
            case .food: String(localized: "Food & Drink", bundle: KeyboardKitStrings.bundle)
            case .activities: String(localized: "Activity", bundle: KeyboardKitStrings.bundle)
            case .travel: String(localized: "Travel & Places", bundle: KeyboardKitStrings.bundle)
            case .objects: String(localized: "Objects", bundle: KeyboardKitStrings.bundle)
            case .symbols: String(localized: "Symbols", bundle: KeyboardKitStrings.bundle)
            case .flags: String(localized: "Flags", bundle: KeyboardKitStrings.bundle)
            }
        }

        /// The category bar's SF Symbol.
        public var symbolName: String {
            switch self {
            case .recents: "clock"
            case .people: "face.smiling"
            case .nature: "pawprint"
            case .food: "fork.knife"
            case .activities: "soccerball"
            case .travel: "car"
            case .objects: "lightbulb"
            case .symbols: "music.note"
            case .flags: "flag"
            }
        }
    }

    public struct Emoji: Equatable, Sendable {
        public let character: String
        public let name: String
        public let keywords: [String]
        /// Empty; 5 variants (light to dark) for one person; or 25 for two, row by row (row:
        /// the first person's tone, column: the second's).
        public let tones: [String]
        public let category: Category

        public var hasTones: Bool {
            !tones.isEmpty
        }
    }

    public let emoji: [Emoji]
    /// Each category's emoji (no recents: those come from `EmojiHistory`).
    public let byCategory: [Category: [Emoji]]
    /// Any variant (or the emoji itself) → its emoji.
    private let base: [String: Int]
    /// Each emoji's name words and name-and-keyword words, folded for search once.
    private let searchWords: [(name: [String], all: [String])]
    /// Every name and keyword word, most emoji first (then shorter, then A–Z), for completions.
    private let completionWords: [String]
    /// How many emoji each name or keyword word belongs to: a word one letter off from what was
    /// typed is more likely meant the more emoji use it ("hart" is "heart", not "harp").
    private let wordCounts: [String: Int]

    public init(tsv: String) {
        var list: [Emoji] = []
        for line in tsv.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5, let category = Category(rawValue: fields[0]) else { continue }
            list.append(Emoji(
                character: fields[1], name: fields[2],
                keywords: fields[3].split(separator: "|").map(String.init),
                tones: fields[4].split(separator: " ").map(String.init), category: category
            ))
        }
        emoji = list
        byCategory = Dictionary(grouping: list, by: \.category)
        var base: [String: Int] = [:]
        for (index, item) in list.enumerated() {
            base[item.character] = index
            for tone in item.tones {
                base[tone] = index
            }
        }
        self.base = base
        searchWords = list.map { item in
            let name = Self.words(item.name)
            return (name, name + item.keywords.flatMap(Self.words))
        }
        var counts: [String: Int] = [:]
        for (_, all) in searchWords {
            for word in Set(all) {
                counts[word, default: 0] += 1
            }
        }
        wordCounts = counts
        completionWords = counts.sorted {
            ($1.value, $0.key.count, $0.key) < ($0.value, $1.key.count, $1.key)
        }.map(\.key)
    }

    /// The keyboard's bundled list, or nil if it's missing (run `scripts/fetch-emoji.sh`).
    public init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        self.init(tsv: text)
        if emoji.isEmpty {
            return nil
        }
    }

    /// The emoji `character` is, or is a skin-tone variant of.
    public func emoji(for character: String) -> Emoji? {
        base[character].map { emoji[$0] }
    }

    /// Emoji whose name or keywords start with every word of `query` (case and accents
    /// ignored), best first: the whole name, then names with every word whole, then names
    /// with every word started, then keywords, then (for words of four letters or more) words
    /// one letter off: missing, extra, wrong or two swapped (user, 2026-12-01). Within each:
    /// names ending in the last word first (English puts the thing last: "broken heart" is a
    /// heart, "heart hands" isn't), then fewer other words, then Unicode's order.
    public func search(_ query: String, limit: Int = 60) -> [Emoji] {
        search(anyOf: [query], limit: limit)
    }

    /// `search` for several readings of a query at once (a swipe's readings, best first):
    /// each emoji ranked by its best match, an exact match of any reading before a looser one,
    /// and the earlier reading first where the match is as good.
    public func search(anyOf queries: [String], limit: Int = 60) -> [Emoji] {
        var best: [Int: [Int]] = [:]
        for (reading, query) in queries.enumerated() {
            let words = Self.words(query)
            guard let last = words.last else { continue }
            for (index, (name, all)) in searchWords.enumerated() {
                guard let tier = Self.tier(of: words, name: name, all: all) else { continue }
                let loose = tier >= Self.looseTier
                let endsWithIt = name.last.map {
                    loose ? Self.startsLoosely($0, with: last) : $0.hasPrefix(last)
                } == true
                // Near misses: the likelier the words they stand for, the earlier.
                let likelihood = loose ? -looseLikelihood(of: words, in: all) : 0
                let key = [tier, reading, likelihood, endsWithIt ? 0 : 1, name.count - words.count]
                if best[index].map({ key.lexicographicallyPrecedes($0) }) ?? true {
                    best[index] = key
                }
            }
        }
        return best.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value.lexicographicallyPrecedes($1.value) }
            .prefix(limit).map { emoji[$0.key] }
    }

    static let looseTier = 4

    /// For a near miss: how many emoji use the least common of the words `words` stand for.
    private func looseLikelihood(of words: [String], in all: [String]) -> Int {
        words.map { word in
            all.filter { Self.startsLoosely($0, with: word) }.map { wordCounts[$0] ?? 0 }.max() ?? 0
        }.min() ?? 0
    }

    /// How well `words` match an emoji (lower is better), or nil if they don't.
    private static func tier(of words: [String], name: [String], all: [String]) -> Int? {
        if name == words {
            return 0
        } else if words.allSatisfy(name.contains) {
            return 1
        } else if words.allSatisfy({ word in name.contains { $0.hasPrefix(word) } }) {
            return 2
        } else if words.allSatisfy({ word in all.contains { $0.hasPrefix(word) } }) {
            return 3
        } else if words.allSatisfy({ word in name.contains { Self.startsLoosely($0, with: word) } }) {
            return looseTier
        } else if words.allSatisfy({ word in all.contains { Self.startsLoosely($0, with: word) } }) {
            return looseTier + 1
        }
        return nil
    }

    /// `word` starts with `typed`, or with something one letter off from it (missing, extra,
    /// wrong, or two neighbours swapped). Only for `typed` of four letters or more: shorter, too
    /// many words are one letter away to guess usefully.
    static func startsLoosely(_ word: String, with typed: String) -> Bool {
        if word.hasPrefix(typed) {
            return true
        }
        guard typed.count >= 4 else { return false }
        let typedLetters = Array(typed), wordLetters = Array(word)
        for length in max(1, typedLetters.count - 1) ... typedLetters.count + 1 where length <= wordLetters.count {
            if Self.isOneEditAway(typedLetters, Array(wordLetters.prefix(length))) {
                return true
            }
        }
        return false
    }

    /// At most one insertion, deletion, substitution or swap of neighbours apart.
    static func isOneEditAway(_ a: [Character], _ b: [Character]) -> Bool {
        if abs(a.count - b.count) > 1 {
            return false
        }
        var i = 0
        while i < min(a.count, b.count), a[i] == b[i] {
            i += 1
        }
        if i == a.count, i == b.count {
            return true
        }
        let (restA, restB) = (a.dropFirst(i), b.dropFirst(i))
        if a.count == b.count {
            // Substitution, or neighbours swapped.
            if restA.dropFirst() == restB.dropFirst() {
                return true
            }
            return restA.count >= 2 && restA.first == restB.dropFirst().first
                && restB.first == restA.dropFirst().first && restA.dropFirst(2) == restB.dropFirst(2)
        }
        // One letter more in the longer one.
        return a.count > b.count ? restA.dropFirst() == restB : restA == restB.dropFirst()
    }

    /// Words from the names and keywords that finish `prefix` (the word being typed), in the
    /// most emoji first; with `earlier` words in the search, only words that still find emoji.
    public func completions(of prefix: String, after earlier: [String] = [], limit: Int = 3) -> [String] {
        guard let typed = Self.words(prefix).last else { return [] }
        var found: [String] = []
        for word in completionWords where word.count > typed.count && word.hasPrefix(typed) {
            if earlier.isEmpty || !search((earlier + [word]).joined(separator: " "), limit: 1).isEmpty {
                found.append(word)
                if found.count == limit {
                    break
                }
            }
        }
        return found
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}

/// What the picker remembers, in the keyboard's own storage next to its learned words (never
/// the App Group, never off the phone): the emoji used most recently, and the skin tone last
/// picked for each emoji that has them (like Apple's keyboard). In device backups only with
/// **Include in device backups**, like learned words. Not recorded in private mode or
/// sensitive fields, or with learning off; deleted with the keyboard's other learned data.
public final class EmojiHistory {
    /// Apple's "Frequently Used" fills about four columns.
    public static let recentLimit = 30

    private struct Stored: Codable {
        var recents: [String]
        var tones: [String: String]
    }

    let fileURL: URL
    public private(set) var recents: [String] = []
    /// Emoji → the variant last picked for it.
    public private(set) var tones: [String: String] = [:]

    public var includedInBackups = false {
        didSet {
            guard includedInBackups != oldValue else { return }
            applyBackupSetting()
        }
    }

    /// `directory` is for tests; the keyboard uses its own Application Support folder.
    public init(directory: URL? = nil) {
        let base = directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        fileURL = base.appending(path: "Learning/emoji.json")
        if let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            recents = stored.recents
            tones = stored.tones
        }
    }

    /// `used` (as typed, with its tone) goes first; a tone variant also becomes `base`'s
    /// default, so the grid shows it with that tone from then on.
    public func record(_ used: String, base: String?) {
        recents.removeAll { $0 == used }
        recents.insert(used, at: 0)
        if recents.count > Self.recentLimit {
            recents.removeLast(recents.count - Self.recentLimit)
        }
        if let base {
            if used == base {
                tones.removeValue(forKey: base)
            } else {
                tones[base] = used
            }
        }
        save()
    }

    /// What the grid shows for `emoji`: the tone last picked for it, or the emoji itself.
    public func shown(_ emoji: String) -> String {
        tones[emoji] ?? emoji
    }

    public func clear() {
        recents = []
        tones = [:]
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Errors are swallowed: remembering must never get in the way of typing.
    private func save() {
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            applyBackupSetting()
            let data = try JSONEncoder().encode(Stored(recents: recents, tones: tones))
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
