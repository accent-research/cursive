import Foundation

/// Words Learning → Offensive words suggests less (user, 2026-11-20), from the bundled
/// `OffensiveWords.tsv` (`scripts/fetch-offensive-words.sh`: LDNOOBW's list, CC BY 4.0, and our
/// slur hashes; only words the dictionary has). Nothing is removed: these words get the same
/// penalty as the ones the user asks to see less of, and a word the user has used (a learned
/// count) is suggested as usual again.
public nonisolated struct OffensiveWordList: Sendable {
    public enum Kind: String, Sendable {
        case slur
        case profanity
    }

    public let kinds: [String: Kind]

    public init(kinds: [String: Kind]) {
        self.kinds = kinds
    }

    /// Lines "word\tslur" or "word\tprofanity"; others are skipped.
    public init(tsv: String) {
        var kinds: [String: Kind] = [:]
        for line in tsv.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2, let kind = Kind(rawValue: String(fields[1])) else { continue }
            kinds[String(fields[0])] = kind
        }
        self.kinds = kinds
    }

    public init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        self.init(tsv: text)
    }

    /// The words to suggest less with this setting, but those the user has used.
    public func words(for setting: OffensiveWordSetting, usedByUser: (String) -> Bool) -> Set<String> {
        let kinds: Set<Kind> = switch setting {
        case .asUsual: []
        case .slurs: [.slur]
        case .slursAndProfanity: [.slur, .profanity]
        }
        guard !kinds.isEmpty else { return [] }
        return Set(self.kinds.compactMap { word, kind in
            kinds.contains(kind) && !usedByUser(word) && !usedByUser(word.lowercased()) ? word : nil
        })
    }
}
