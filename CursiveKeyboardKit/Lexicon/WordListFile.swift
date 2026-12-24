import Foundation

/// Reads the word-list files people actually have (see `docs/dictionaries.md` for sources):
/// plain lists, word + number frequency lists, Android AOSP/HeliBoard `.combined` word
/// lists, Hunspell `.dic` files, Gboard personal-dictionary exports, and Wiktionary
/// extracts in JSON Lines (Kaikki). The format is detected from the content, not the name.
///
/// Pure parsing: nothing is decided about which words to keep (see `PersonalDictionary`).
public nonisolated struct WordListFile: Equatable, Sendable {
    public enum Format: String, Equatable, Sendable {
        case plainList = "Word list"
        case frequencyList = "Word list with frequencies"
        case aosp = "Android (AOSP / HeliBoard) word list"
        case hunspell = "Hunspell dictionary"
        case gboard = "Gboard dictionary export"
        case jsonLines = "Wiktionary extract (JSON Lines)"
        case textReplacements = "Text replacements (macOS)"
    }

    public struct Entry: Equatable, Sendable {
        public var word: String
        /// Larger is more frequent (counts, AOSP f=, per-million rates, Zipf values), or nil
        /// if the file has none. Ranks are turned into this: rank 1 gets the largest.
        public var weight: Double?
    }

    public var format: Format
    /// In file order, duplicates kept (callers merge them).
    public var entries: [Entry]
    /// Lines or entries that held no single word (phrases, blank names, AOSP shortcuts).
    public var skipped: Int

    public var hasWeights: Bool {
        entries.contains { $0.weight != nil }
    }

    // MARK: Decoding

    /// Text from file bytes: UTF-8 (byte-order mark dropped), UTF-16 with a byte-order mark,
    /// else Latin-1 (older Hunspell `.dic` files are ISO 8859-1).
    public static func text(from data: Data) -> String {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(bytes: data.dropFirst(3), encoding: .utf8) ?? ""
        }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16) ?? ""
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    public init(data: Data) {
        self.init(data: data, affixData: nil)
    }

    public init(data: Data, affixData: Data?) {
        self.init(text: Self.text(from: data), affixText: affixData.map(Self.text(from:)))
    }

    public init(text: String) {
        self.init(text: text, affixText: nil)
    }

    public init(text: String, affixText: String?) {
        if text.hasPrefix("<?xml"), text.contains("<plist") {
            format = .textReplacements
            (entries, skipped) = Self.parseTextReplacements(text)
            return
        }
        var lines = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        if let first = lines.first, first.hasPrefix("\u{FEFF}") {
            lines[0] = first.dropFirst()
        }
        let format = Self.detectFormat(lines)
        self.format = format
        let affix = (format == .hunspell) ? affixText.map(HunspellAffix.init(text:)) : nil
        (entries, skipped) = switch format {
        case .aosp: Self.parseAOSP(lines)
        case .hunspell: Self.parseHunspell(lines, affix: affix)
        case .gboard: Self.parseGboard(lines)
        case .jsonLines: Self.parseJSONLines(lines)
        case .textReplacements: ([], 0)
        case .frequencyList: Self.parseFrequencyList(lines)
        case .plainList: Self.parsePlainList(lines)
        }
    }

    // MARK: Detection

    static func detectFormat(_ lines: [Substring]) -> Format {
        let sample = lines.prefix(50).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = sample.first else { return .plainList }
        if first.hasPrefix("dictionary=") || sample.contains(where: { $0.hasPrefix("word=") }) {
            return .aosp
        }
        if first.lowercased().hasPrefix("# gboard dictionary") {
            return .gboard
        }
        if first.hasPrefix("{"), first.contains("\"word\"") {
            return .jsonLines
        }
        // Hunspell: a word count on the first line, then words (often with /FLAGS).
        if first.allSatisfy(\.isNumber), sample.count > 1,
           !sample.dropFirst().contains(where: { $0.allSatisfy(\.isNumber) })
        {
            return .hunspell
        }
        let data = sample.filter { !$0.hasPrefix("#") }.dropFirst() // the first may be a header
        let withNumber = data.filter { line in
            let tokens = tokens(line)
            return tokens.count >= 2 && tokens.contains(where: isNumber)
        }
        return !data.isEmpty && withNumber.count * 10 >= data.count * 8 ? .frequencyList : .plainList
    }

    static func tokens(_ line: some StringProtocol) -> [Substring] {
        Substring(line).split { $0 == "\t" || $0 == "," || $0 == " " || $0 == ";" }
    }

    static func isNumber(_ token: some StringProtocol) -> Bool {
        Double(token) != nil
    }

    // MARK: Formats

    /// Words one per line, or several separated by spaces, tabs or commas (pasted text).
    static func parsePlainList(_ lines: [Substring]) -> ([Entry], Int) {
        var entries: [Entry] = []
        var skipped = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            for token in tokens(trimmed) {
                if isNumber(token) {
                    skipped += 1
                } else {
                    entries.append(Entry(word: String(token), weight: nil))
                }
            }
        }
        return (entries, skipped)
    }

    /// "word<TAB>count", "word count", "word,count", or "rank<TAB>word<TAB>count" (Leipzig),
    /// with an optional header line. A number column that only counts up (1, 2, 3, …) is a
    /// rank; otherwise the last number is the weight.
    static func parseFrequencyList(_ lines: [Substring]) -> ([Entry], Int) {
        var rows: [(word: String?, numbers: [Double])] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let tokens = tokens(trimmed)
            let words = tokens.filter { !isNumber($0) }
            rows.append((words.count == 1 ? String(words[0]) : nil, tokens.compactMap { Double($0) }))
        }
        // A header ("word,count") has no number.
        if let first = rows.first, first.numbers.isEmpty {
            rows.removeFirst()
        }
        let wordRows = rows.filter { $0.word != nil }
        let columns = wordRows.map(\.numbers.count).max() ?? 0
        func isRank(_ column: Int) -> Bool {
            let values = wordRows.compactMap { $0.numbers.count > column ? $0.numbers[column] : nil }
            return values.count > 1 && values.first.map { $0 <= 1 } == true
                && zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
        }
        let weightColumn = (0 ..< columns).reversed().first { !isRank($0) }
        let rankColumn = weightColumn == nil ? (0 ..< columns).first(where: isRank) : nil
        var entries: [Entry] = []
        var skipped = 0
        for row in rows {
            guard let word = row.word else {
                skipped += 1
                continue
            }
            var weight: Double?
            if let weightColumn, row.numbers.count > weightColumn {
                weight = row.numbers[weightColumn]
            } else if let rankColumn, row.numbers.count > rankColumn {
                weight = 1 / max(row.numbers[rankColumn], 1)
            }
            entries.append(Entry(word: word, weight: weight))
        }
        return (entries, skipped)
    }

    /// AOSP / HeliBoard `.combined`:
    ///
    ///     dictionary=main:en_us,locale=en_US,description=English (US),date=1414726273,version=54
    ///      word=the,f=222,flags=,originalFreq=222
    ///       shortcut=thee,f=whitelist
    ///       bigram=same,f=110
    ///
    /// Shortcut and bigram lines are skipped, and so are entries flagged `not_a_word=true`
    /// (abbreviations and the like), flagged offensive, or holding a space. `f=` is 0–255
    /// (log scale); a few lists say `f=whitelist`, read as 255.
    static func parseAOSP(_ lines: [Substring]) -> ([Entry], Int) {
        var entries: [Entry] = []
        var skipped = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("word=") else {
                if trimmed.hasPrefix("shortcut=") {
                    skipped += 1
                }
                continue
            }
            var fields: [String: String] = [:]
            // The word comes first and may itself hold a comma, so take it up to ",f=".
            var rest = Substring(trimmed.dropFirst("word=".count))
            let word: Substring
            if let range = rest.range(of: ",f=") {
                word = rest[..<range.lowerBound]
                rest = rest[range.lowerBound...].dropFirst()
            } else {
                word = rest
                rest = ""
            }
            for field in rest.split(separator: ",") {
                let parts = field.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    fields[String(parts[0])] = String(parts[1])
                }
            }
            let offensive = fields["possibly_offensive"] == "true" || fields["flags"]?.contains("offensive") == true
            if word.isEmpty || word.contains(" ") || fields["not_a_word"] == "true" || offensive {
                skipped += 1
                continue
            }
            let weight = fields["f"] == "whitelist" ? 255 : fields["f"].flatMap(Double.init)
            entries.append(Entry(word: String(word), weight: weight))
        }
        return (entries, skipped)
    }

    /// Gboard's personal-dictionary export (`dictionary.txt` in the zip; unzip it first):
    ///
    ///     # Gboard Dictionary version:2
    ///     # Gboard Dictionary format:shortcut	word	language_tag	pos_tag
    ///     omw	on my way	en-US
    ///     	Cursive	en-US
    ///
    /// Columns are shortcut, word, language and (version 2) part of speech; the shortcut is
    /// often empty, so lines can start with a tab. Phrases are skipped.
    static func parseGboard(_ lines: [Substring]) -> ([Entry], Int) {
        var entries: [Entry] = []
        var skipped = 0
        for line in lines {
            guard !line.hasPrefix("#") else { continue }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            let word = (columns.count >= 2 ? columns[1] : columns[0]).trimmingCharacters(in: .whitespaces)
            if word.isEmpty || word.contains(" ") {
                skipped += 1
            } else {
                entries.append(Entry(word: word, weight: nil))
            }
        }
        return (entries, skipped)
    }

    /// One JSON object per line with a "word" field (Kaikki.org's Wiktionary extracts).
    /// Multi-word entries are skipped.
    static func parseJSONLines(_ lines: [Substring]) -> ([Entry], Int) {
        var entries: [Entry] = []
        var skipped = 0
        for line in lines {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let word = object["word"] as? String, !word.isEmpty, !word.contains(" ")
            else {
                skipped += 1
                continue
            }
            entries.append(Entry(word: word, weight: nil))
        }
        return (entries, skipped)
    }
}

nonisolated extension WordListFile {
    /// Hunspell `.dic`: a word count, then `word/FLAGS` or `word` per line, sometimes with
    /// tab-separated morphology (`word/FLAGS<TAB>po:noun`). When a companion `.aff` is provided,
    /// `PFX`/`SFX` rules are expanded up to `expansionBudget` entries.
    static func parseHunspell(_ lines: [Substring], affix: HunspellAffix? = nil) -> ([Entry], Int) {
        var entries: [Entry] = []
        var skipped = 0
        let expansionBudget = DictionaryPackStore.maxWords * 2
        for line in lines.dropFirst() {
            guard let first = line.first, !first.isWhitespace, first != "#" else { continue }
            let (word, flags) = splitHunspellLine(line.trimmingCharacters(in: .whitespaces))
            guard !word.isEmpty else {
                skipped += 1
                continue
            }
            if let affix {
                let remaining = expansionBudget - entries.count
                guard remaining > 0 else { break }
                for form in affix.expand(stem: word, rawFlags: flags, maxOut: remaining) {
                    entries.append(Entry(word: form, weight: nil))
                }
            } else {
                entries.append(Entry(word: word, weight: nil))
            }
        }
        return (entries, skipped)
    }

    private static func splitHunspellLine(_ trimmed: String) -> (word: String, flags: Substring?) {
        var word = ""
        var escaped = false
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let character = trimmed[index]
            if escaped {
                word.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "/" {
                let rest = trimmed[trimmed.index(after: index)...].prefix { !$0.isWhitespace }
                return (word, rest.isEmpty ? nil : rest)
            } else if character == "\t" || character == " " {
                break
            } else {
                word.append(character)
            }
            index = trimmed.index(after: index)
        }
        return (word, nil)
    }

    /// macOS text replacements dragged out of System Settings → Keyboard → Text Replacements
    /// (`Text Substitutions.plist`): an array of `phrase` / `shortcut` dictionaries. The
    /// phrases that are single words are read; shortcuts aren't words.
    nonisolated static func parseTextReplacements(_ text: String) -> ([Entry], Int) {
        guard let items = (try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil))
            as? [[String: Any]]
        else { return ([], 0) }
        var entries: [Entry] = []
        var skipped = 0
        for item in items {
            guard let phrase = (item["phrase"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !phrase.isEmpty, !phrase.contains(where: \.isWhitespace)
            else {
                skipped += 1
                continue
            }
            entries.append(Entry(word: phrase, weight: nil))
        }
        return (entries, skipped)
    }
}
