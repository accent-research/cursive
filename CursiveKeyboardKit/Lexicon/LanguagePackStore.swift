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
        public var usesEnglishNeuralLM: Bool

        public init(
            language: KeyboardLanguage,
            lexiconURL: URL,
            ngramURL: URL?,
            connectionURL: URL? = nil,
            usesEnglishNeuralLM: Bool
        ) {
            self.language = language
            self.lexiconURL = lexiconURL
            self.ngramURL = ngramURL
            self.connectionURL = connectionURL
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
                return Resources(
                    language: language,
                    lexiconURL: lexURL,
                    ngramURL: ngramURL,
                    connectionURL: connectionURL,
                    usesEnglishNeuralLM: language.isEnglish
                )
            }
        }
        if let lexURL = bundle.url(forResource: language.rawValue, withExtension: "lexicon") {
            let ngramURL = bundle.url(forResource: language.rawValue, withExtension: "ngram")
            let connectionURL = bundle.url(forResource: language.rawValue, withExtension: "conn")
            return Resources(
                language: language,
                lexiconURL: lexURL,
                ngramURL: ngramURL,
                connectionURL: connectionURL,
                usesEnglishNeuralLM: language.isEnglish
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
        let ngramSize: Int64 = if manager.fileExists(atPath: ngramURL.path),
            let attrs = try? manager.attributesOfItem(atPath: ngramURL.path),
            let size = attrs[.size] as? NSNumber
        {
            size.int64Value
        } else {
            0
        }
        let connURL = dir.appending(path: "\(language.rawValue).conn")
        let extraSize: Int64 = if manager.fileExists(atPath: connURL.path),
            let attrs = try? manager.attributesOfItem(atPath: connURL.path),
            let size = attrs[.size] as? NSNumber
        {
            size.int64Value
        } else {
            0
        }
        let versionURL = dir.appending(path: "version.txt")
        let version: Int? = (try? String(contentsOf: versionURL, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return InstalledPackInfo(
            language: language,
            lexiconBytes: lexSize.int64Value,
            ngramBytes: ngramSize,
            extraBytes: extraSize,
            version: version
        )
    }

    public static func installPack(
        for language: KeyboardLanguage,
        lexiconData: Data,
        ngramData: Data?,
        connectionData: Data? = nil,
        version: Int? = nil,
        container: URL? = defaultContainerURL()
    ) throws {
        guard !language.isBundled else { throw InstallError.bundledLanguage }
        guard let dir = packDirectory(for: language, container: container) else {
            throw InstallError.unavailableContainer
        }
        guard Lexicon(data: lexiconData) != nil else { throw InstallError.invalidLexicon }
        let manager = FileManager.default
        try manager.createDirectory(at: dir, withIntermediateDirectories: true)
        let lexURL = dir.appending(path: "\(language.rawValue).lexicon")
        try lexiconData.write(to: lexURL, options: .atomic)
        let ngramURL = dir.appending(path: "\(language.rawValue).ngram")
        if let ngramData {
            try ngramData.write(to: ngramURL, options: .atomic)
        } else if manager.fileExists(atPath: ngramURL.path) {
            try? manager.removeItem(at: ngramURL)
        }
        let connURL = dir.appending(path: "\(language.rawValue).conn")
        if let connectionData {
            try connectionData.write(to: connURL, options: .atomic)
        } else if manager.fileExists(atPath: connURL.path) {
            try? manager.removeItem(at: connURL)
        }
        let versionURL = dir.appending(path: "version.txt")
        if let version {
            try Data("\(version)".utf8).write(to: versionURL, options: .atomic)
        } else if manager.fileExists(atPath: versionURL.path) {
            try? manager.removeItem(at: versionURL)
        }
        var excludedDir = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedDir.setResourceValues(values)
    }

    public static func removePack(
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
    public static func availableLanguages(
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
