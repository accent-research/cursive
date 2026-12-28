import Foundation

/// Resolves offline language pack resources (lexicon and optional n-gram table) from either
/// the shared App Group (`LanguagePacks/<id>/`) or the app bundle (`en-US` and English variants).
/// Performs no networking (`RequestsOpenAccess = NO`).
public nonisolated enum LanguagePackStore {
    public static let directoryName = "LanguagePacks"

    public struct Resources: Sendable {
        public var language: KeyboardLanguage
        public var lexiconURL: URL
        public var ngramURL: URL?
        public var connectionURL: URL?
        public var transliteratorURL: URL?
        public var neuralModelURL: URL?
        public var neuralVocabURL: URL?
        public var usesEnglishNeuralLM: Bool

        public init(
            language: KeyboardLanguage,
            lexiconURL: URL,
            ngramURL: URL?,
            connectionURL: URL? = nil,
            transliteratorURL: URL? = nil,
            neuralModelURL: URL? = nil,
            neuralVocabURL: URL? = nil,
            usesEnglishNeuralLM: Bool
        ) {
            self.language = language
            self.lexiconURL = lexiconURL
            self.ngramURL = ngramURL
            self.connectionURL = connectionURL
            self.transliteratorURL = transliteratorURL
            self.neuralModelURL = neuralModelURL
            self.neuralVocabURL = neuralVocabURL
            self.usesEnglishNeuralLM = usesEnglishNeuralLM
        }
    }

    public static func defaultContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardSettings.appGroupID)
    }

    public static func packDirectory(
        for language: KeyboardLanguage,
        container: URL? = defaultContainerURL()
    ) -> URL? {
        container?.appending(path: directoryName).appending(path: language.rawValue)
    }

    /// Resolves offline lexicon & n-gram URLs for `language`:
    /// 1. App Group `LanguagePacks/<id>/<id>.lexicon` (and optional `<id>.ngram`)
    /// 2. Bundle `<id>.lexicon` (and optional `<id>.ngram`)
    /// 3. For English variants (`en-GB`, `en-CA`, `en-AU`), fall back to bundled `en-US`
    public static func resolveResources(
        for language: KeyboardLanguage,
        bundle: Bundle = .main,
        container: URL? = defaultContainerURL()
    ) -> Resources? {
        let manager = FileManager.default
        if let dir = packDirectory(for: language, container: container) {
            let lexURL = dir.appending(path: "\(language.rawValue).lexicon")
            if manager.fileExists(atPath: lexURL.path) {
                let ngramCandidate = dir.appending(path: "\(language.rawValue).ngram")
                let ngramURL = manager.fileExists(atPath: ngramCandidate.path) ? ngramCandidate : nil
                let connCandidate = dir.appending(path: "\(language.rawValue).conn")
                let connectionURL = manager.fileExists(atPath: connCandidate.path) ? connCandidate : nil
                let pairCandidate = dir.appending(path: "\(language.rawValue).pair")
                let transliteratorURL = manager.fileExists(atPath: pairCandidate.path) ? pairCandidate : nil
                let neuralPair = resolveNeuralPair(in: dir, language: language, manager: manager)
                return Resources(
                    language: language,
                    lexiconURL: lexURL,
                    ngramURL: ngramURL,
                    connectionURL: connectionURL,
                    transliteratorURL: transliteratorURL,
                    neuralModelURL: neuralPair.model,
                    neuralVocabURL: neuralPair.vocab,
                    usesEnglishNeuralLM: language.isEnglish && neuralPair.model == nil
                )
            }
        }
        return resolveBundledResources(for: language, bundle: bundle)
    }

    private static func resolveBundledResources(
        for language: KeyboardLanguage,
        bundle: Bundle
    ) -> Resources? {
        if let lexURL = bundle.url(forResource: language.rawValue, withExtension: "lexicon") {
            let ngramURL = bundle.url(forResource: language.rawValue, withExtension: "ngram")
            let connectionURL = bundle.url(forResource: language.rawValue, withExtension: "conn")
            let transliteratorURL = bundle.url(forResource: language.rawValue, withExtension: "pair")
            let modelURL = bundle.url(forResource: language.rawValue, withExtension: "mlmodelc")
            let vocabURL = bundle.url(forResource: language.rawValue, withExtension: "cvoc")
            let hasPair = modelURL != nil && vocabURL != nil
            return Resources(
                language: language,
                lexiconURL: lexURL,
                ngramURL: ngramURL,
                connectionURL: connectionURL,
                transliteratorURL: transliteratorURL,
                neuralModelURL: hasPair ? modelURL : nil,
                neuralVocabURL: hasPair ? vocabURL : nil,
                usesEnglishNeuralLM: language.isEnglish && !hasPair
            )
        }
        if language.isEnglish, let lexURL = bundle.url(forResource: "en-US", withExtension: "lexicon") {
            let ngramURL = bundle.url(forResource: "en-US", withExtension: "ngram")
            return Resources(
                language: language,
                lexiconURL: lexURL,
                ngramURL: ngramURL,
                usesEnglishNeuralLM: true
            )
        }
        return nil
    }

    public static func isInstalled(
        _ language: KeyboardLanguage,
        bundle: Bundle = .main,
        container: URL? = defaultContainerURL()
    ) -> Bool {
        resolveResources(for: language, bundle: bundle, container: container) != nil
    }

    public struct InstalledPackInfo: Equatable, Sendable {
        public var language: KeyboardLanguage
        public var lexiconBytes: Int64
        public var ngramBytes: Int64
        public var extraBytes: Int64
        public var version: Int?
        public var totalBytes: Int64 { lexiconBytes + ngramBytes + extraBytes }

        public init(
            language: KeyboardLanguage,
            lexiconBytes: Int64,
            ngramBytes: Int64,
            extraBytes: Int64 = 0,
            version: Int? = nil
        ) {
            self.language = language
            self.lexiconBytes = lexiconBytes
            self.ngramBytes = ngramBytes
            self.extraBytes = extraBytes
            self.version = version
        }
    }

    public enum InstallError: Error, Equatable, Sendable {
        case unavailableContainer
        case invalidLexicon
        case bundledLanguage
    }

    public static func hasDedicatedPack(
        _ language: KeyboardLanguage,
        container: URL? = defaultContainerURL()
    ) -> Bool {
        if language.isBundled { return true }
        guard let dir = packDirectory(for: language, container: container) else { return false }
        let lexURL = dir.appending(path: "\(language.rawValue).lexicon")
        return FileManager.default.fileExists(atPath: lexURL.path)
    }

    public static func installedPackInfo(
        for language: KeyboardLanguage,
        container: URL? = defaultContainerURL()
    ) -> InstalledPackInfo? {
        guard let dir = packDirectory(for: language, container: container) else { return nil }
        let manager = FileManager.default
        let lexURL = dir.appending(path: "\(language.rawValue).lexicon")
        guard manager.fileExists(atPath: lexURL.path),
              let lexAttrs = try? manager.attributesOfItem(atPath: lexURL.path),
              let lexSize = lexAttrs[.size] as? NSNumber
        else { return nil }
        let ngramURL = dir.appending(path: "\(language.rawValue).ngram")
        let extraSize = fileByteSize(dir.appending(path: "\(language.rawValue).conn"))
            + fileByteSize(dir.appending(path: "\(language.rawValue).pair"))
            + fileByteSize(dir.appending(path: "\(language.rawValue).cvoc"))
            + directoryByteSize(dir.appending(path: "\(language.rawValue).mlmodelc"))
        let versionURL = dir.appending(path: "version.txt")
        let version: Int? = (try? String(contentsOf: versionURL, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return InstalledPackInfo(
            language: language,
            lexiconBytes: lexSize.int64Value,
            ngramBytes: fileByteSize(ngramURL),
            extraBytes: extraSize,
            version: version
        )
    }

    private static func fileByteSize(_ url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber
        else { return 0 }
        return size.int64Value
    }

    private static func directoryByteSize(_ url: URL) -> Int64 {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path),
              let enumerator = manager.enumerator(
                  at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
              )
        else { return 0 }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            if let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize
            {
                total += Int64(size)
            }
        }
        return total
    }

    private static func resolveNeuralPair(
        in dir: URL, language: KeyboardLanguage, manager: FileManager
    ) -> (model: URL?, vocab: URL?) {
        let modelURL = dir.appending(path: "\(language.rawValue).mlmodelc")
        let vocabURL = dir.appending(path: "\(language.rawValue).cvoc")
        guard manager.fileExists(atPath: modelURL.path),
              manager.fileExists(atPath: vocabURL.path)
        else { return (nil, nil) }
        return (modelURL, vocabURL)
    }

    private static func writeOptionalFile(_ data: Data?, to url: URL) throws {
        if let data {
            try data.write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func writeOptionalModelArchive(_ archiveData: Data?, to url: URL) throws {
        if let archiveData {
            try CompiledModelArchive.unpack(archiveData, to: url)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

public extension LanguagePackStore {
    static func installPack(
        for language: KeyboardLanguage,
        lexiconData: Data,
        ngramData: Data?,
        connectionData: Data? = nil,
        transliteratorData: Data? = nil,
        neuralModelArchiveData: Data? = nil,
        neuralVocabData: Data? = nil,
        version: Int? = nil,
        container: URL? = defaultContainerURL()
    ) throws {
        guard !language.isBundled else { throw InstallError.bundledLanguage }
        guard let dir = packDirectory(for: language, container: container) else {
            throw InstallError.unavailableContainer
        }
        guard Lexicon(data: lexiconData) != nil else { throw InstallError.invalidLexicon }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try lexiconData.write(to: dir.appending(path: "\(language.rawValue).lexicon"), options: .atomic)
        try writeOptionalFile(ngramData, to: dir.appending(path: "\(language.rawValue).ngram"))
        try writeOptionalFile(connectionData, to: dir.appending(path: "\(language.rawValue).conn"))
        try writeOptionalFile(transliteratorData, to: dir.appending(path: "\(language.rawValue).pair"))
        try writeOptionalModelArchive(neuralModelArchiveData, to: dir.appending(path: "\(language.rawValue).mlmodelc"))
        try writeOptionalFile(neuralVocabData, to: dir.appending(path: "\(language.rawValue).cvoc"))
        try writeOptionalFile(version.map { Data("\($0)".utf8) }, to: dir.appending(path: "version.txt"))
        var excludedDir = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedDir.setResourceValues(values)
    }

    static func removePack(
        for language: KeyboardLanguage,
        container: URL? = defaultContainerURL()
    ) throws {
        guard !language.isBundled else { throw InstallError.bundledLanguage }
        guard let dir = packDirectory(for: language, container: container) else {
            throw InstallError.unavailableContainer
        }
        let manager = FileManager.default
        if manager.fileExists(atPath: dir.path) {
            try manager.removeItem(at: dir)
        }
    }

    /// All installed languages (always including bundled `en-US`), ordered with `primaryLanguage`
    /// first, then remaining `enabledLanguages`, then any other installed pack in declaration order.
    static func availableLanguages(
        for settings: KeyboardSettings,
        bundle: Bundle = .main,
        container: URL? = defaultContainerURL()
    ) -> [KeyboardLanguage] {
        var seen = Set<KeyboardLanguage>()
        var result: [KeyboardLanguage] = []
        let candidates = [settings.primaryLanguage] + settings.enabledLanguages + KeyboardLanguage.allCases
        for language in candidates where seen.insert(language).inserted {
            if hasDedicatedPack(language, container: container)
                || (language.isBundled && bundle.url(forResource: "en-US", withExtension: "lexicon") != nil)
            {
                result.append(language)
            }
        }
        return result.isEmpty ? [.enUS] : result
    }
}
