import Foundation

/// A user-imported dictionary compiled in the container app into a memory-mapped `.lexicon`
/// trie inside the App Group (design-notes item 10), read-only in the keyboard with no
/// 10,000-word cap.
public nonisolated struct DictionaryPack: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var fileName: String
    public var wordCount: Int
    public var byteCount: Int
    public var hasWeights: Bool
    public var sourceFormat: String
    public var isEnabled: Bool
    public var addedAt: Date
    /// Optional language scope (`nil` applies to all languages, preserving legacy manifests).
    public var language: KeyboardLanguage?
}

/// Result of parsing a candidate dictionary file before compiling it into a `.lexicon` pack.
public nonisolated struct DictionaryPackPreview: Equatable, Sendable {
    public var name: String
    public var format: WordListFile.Format
    public var hasWeights: Bool
    public var wordCount: Int
    public var unusable: Int
    public var overCapacity: Int
    public var source: String?
    public var sampleWords: [String]
    var words: [LexiconBuilder.Word]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name
            && lhs.format == rhs.format
            && lhs.hasWeights == rhs.hasWeights
            && lhs.wordCount == rhs.wordCount
            && lhs.unusable == rhs.unusable
            && lhs.overCapacity == rhs.overCapacity
            && lhs.source == rhs.source
            && lhs.sampleWords == rhs.sampleWords
    }
}

/// Manages compiled App Group dictionary packs (`dictionary-packs.json` and `DictionaryPacks/`).
public nonisolated enum DictionaryPackStore {
    public static let manifestFileName = "dictionary-packs.json"
    public static let directoryName = "DictionaryPacks"
    public static let unweightedFrequency: UInt8 = 120
    public static let maxWords = 500_000

    public static func defaultContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardSettings.appGroupID)
    }

    public static func manifestURL(container: URL? = defaultContainerURL()) -> URL? {
        container?.appending(path: manifestFileName)
    }

    public static func directoryURL(container: URL? = defaultContainerURL()) -> URL? {
        container?.appending(path: directoryName)
    }

    /// Reads the manifest modification timestamp using `FileManager` attributes to avoid
    /// stale `URL` resource-value caches across threads.
    public static func modificationDate(at url: URL? = manifestURL()) -> Date? {
        guard let url else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    /// Parses and deduplicates a `WordListFile` without the 10,000-word personal cap, normalizing
    /// positive weights for `LexiconBuilder`.
    public static func preview(
        for file: WordListFile,
        name: String,
        source: String? = nil
    ) -> DictionaryPackPreview {
        let parsed = deduplicatedWords(for: file)
        var built = parsed.words
        let overCapacity = max(built.count - maxWords, 0)
        if overCapacity > 0 {
            built = Array(built.prefix(maxWords))
        }
        return DictionaryPackPreview(
            name: cleanedName(name), format: file.format, hasWeights: file.hasWeights,
            wordCount: built.count, unusable: parsed.unusable, overCapacity: overCapacity,
            source: source, sampleWords: built.prefix(8).map(\.spelling), words: built
        )
    }

    private static func deduplicatedWords(for file: WordListFile) -> (words: [LexiconBuilder.Word], unusable: Int) {
        var order: [String] = []
        var weights: [String: Double] = [:]
        var unusable = file.skipped
        var minPositive = Double.infinity

        for entry in file.entries {
            let word = PersonalDictionary.normalized(entry.word)
            guard PersonalDictionary.isWord(word), LexiconFormat.key(for: word) != nil else {
                unusable += 1
                continue
            }
            if let weight = entry.weight, weight > 0 {
                minPositive = min(minPositive, weight)
            }
            let existing = weights[word]
            if existing == nil {
                order.append(word)
            }
            weights[word] = max(existing ?? -.infinity, entry.weight ?? -.infinity)
        }

        let fallbackWeight = minPositive.isFinite ? max(minPositive, 1e-6) : 1.0
        var built = order.map { word -> LexiconBuilder.Word in
            let raw = weights[word] ?? -.infinity
            let count = file.hasWeights ? max(raw.isFinite ? raw : fallbackWeight, 1e-6) : 1.0
            return LexiconBuilder.Word(spelling: word, count: count)
        }
        if file.hasWeights {
            built.sort { $0.count != $1.count ? $0.count > $1.count : $0.spelling < $1.spelling }
        }
        return (built, unusable)
    }

    /// Compiles a parsed preview into `.lexicon` binary bytes.
    static func compile(_ preview: DictionaryPackPreview, language: KeyboardLanguage? = nil) throws -> Data {
        let fixed = preview.hasWeights ? nil : unweightedFrequency
        let script = language?.script
            ?? preview.words.lazy.compactMap { ScriptAlphabet.detect(for: $0.spelling) }.first
            ?? .latin
        return try LexiconBuilder.build(preview.words, fixedFrequency: fixed, script: script)
    }

    /// Compiles and writes a pack `.lexicon` into the App Group and updates the manifest.
    @discardableResult
    public static func install(
        preview: DictionaryPackPreview,
        name: String? = nil,
        language: KeyboardLanguage? = nil,
        container: URL? = defaultContainerURL()
    ) throws -> DictionaryPack {
        guard let manifestURL = manifestURL(container: container),
              let dirURL = directoryURL(container: container)
        else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let data = try compile(preview, language: language)
        let id = UUID()
        let fileName = "\(id.uuidString).lexicon"
        let packURL = dirURL.appending(path: fileName)
        try data.write(to: packURL, options: .atomic)
        let lexicon = Lexicon(data: data, isDictionaryPack: true)
        var packs = loadPacks(from: manifestURL)
        let pack = DictionaryPack(
            id: id,
            name: cleanedName(name ?? preview.name),
            fileName: fileName,
            wordCount: lexicon?.entryCount ?? preview.wordCount,
            byteCount: data.count,
            hasWeights: preview.hasWeights,
            sourceFormat: preview.format.rawValue,
            isEnabled: true,
            addedAt: Date(),
            language: language
        )
        packs.append(pack)
        try savePacks(packs, to: manifestURL)
        return pack
    }

    public static func loadPacks(from manifestURL: URL? = manifestURL()) -> [DictionaryPack] {
        guard let manifestURL, let data = try? Data(contentsOf: manifestURL) else { return [] }
        return (try? JSONDecoder().decode([DictionaryPack].self, from: data)) ?? []
    }

    public static func savePacks(_ packs: [DictionaryPack], to manifestURL: URL? = manifestURL()) throws {
        guard let manifestURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(packs)
        try data.write(to: manifestURL, options: .atomic)
    }

    @discardableResult
    public static func setEnabled(
        _ id: UUID,
        enabled: Bool,
        container: URL? = defaultContainerURL()
    ) throws -> [DictionaryPack] {
        var packs = loadPacks(from: manifestURL(container: container))
        if let index = packs.firstIndex(where: { $0.id == id }) {
            packs[index].isEnabled = enabled
            try savePacks(packs, to: manifestURL(container: container))
        }
        return packs
    }

    @discardableResult
    public static func rename(
        _ id: UUID,
        to name: String,
        container: URL? = defaultContainerURL()
    ) throws -> [DictionaryPack] {
        let trimmed = cleanedName(name)
        var packs = loadPacks(from: manifestURL(container: container))
        if let index = packs.firstIndex(where: { $0.id == id }), !trimmed.isEmpty {
            packs[index].name = trimmed
            try savePacks(packs, to: manifestURL(container: container))
        }
        return packs
    }

    @discardableResult
    public static func remove(
        _ id: UUID,
        container: URL? = defaultContainerURL()
    ) throws -> [DictionaryPack] {
        var packs = loadPacks(from: manifestURL(container: container))
        let removed = packs.filter { $0.id == id }
        packs.removeAll { $0.id == id }
        try savePacks(packs, to: manifestURL(container: container))
        if let dirURL = directoryURL(container: container) {
            for pack in removed {
                try? FileManager.default.removeItem(at: dirURL.appending(path: pack.fileName))
            }
        }
        return packs
    }

    /// Exports a compiled pack as plain-text word list (with 0–255 frequencies when weighted).
    public static func exportText(for pack: DictionaryPack, container: URL? = defaultContainerURL()) -> String? {
        guard let fileURL = directoryURL(container: container)?.appending(path: pack.fileName),
              let lexicon = Lexicon(contentsOf: fileURL, isDictionaryPack: true)
        else { return nil }
        let sorted = lexicon.allEntries().sorted { lhs, rhs in
            if pack.hasWeights, lhs.frequency != rhs.frequency {
                return lhs.frequency > rhs.frequency
            }
            return lhs.spelling < rhs.spelling
        }
        let lines = sorted.map { entry in
            pack.hasWeights ? "\(entry.spelling)\t\(entry.frequency)" : entry.spelling
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    /// Memory-maps all enabled pack `.lexicon` files for read-only use in the keyboard,
    /// optionally filtered to packs matching `language`'s learning scope (or unscoped packs).
    public static func loadEnabledLexicons(
        for language: KeyboardLanguage? = nil,
        manifestURL: URL? = manifestURL(),
        directoryURL: URL? = directoryURL()
    ) -> [Lexicon] {
        guard let directoryURL else { return [] }
        return loadPacks(from: manifestURL)
            .filter { pack in
                guard pack.isEnabled else { return false }
                guard let language, let packLanguage = pack.language else { return true }
                return packLanguage.learningScopeID == language.learningScopeID
            }
            .compactMap { Lexicon(contentsOf: directoryURL.appending(path: $0.fileName), isDictionaryPack: true) }
    }

    private static func cleanedName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Dictionary pack" : trimmed
    }
}
