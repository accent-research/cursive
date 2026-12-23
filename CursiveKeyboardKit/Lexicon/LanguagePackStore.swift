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
        public var usesEnglishNeuralLM: Bool

        public init(
            language: KeyboardLanguage,
            lexiconURL: URL,
            ngramURL: URL?,
            usesEnglishNeuralLM: Bool
        ) {
            self.language = language
            self.lexiconURL = lexiconURL
            self.ngramURL = ngramURL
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
                return Resources(
                    language: language,
                    lexiconURL: lexURL,
                    ngramURL: ngramURL,
                    usesEnglishNeuralLM: language.isEnglish
                )
            }
        }
        if let lexURL = bundle.url(forResource: language.rawValue, withExtension: "lexicon") {
            let ngramURL = bundle.url(forResource: language.rawValue, withExtension: "ngram")
            return Resources(
                language: language,
                lexiconURL: lexURL,
                ngramURL: ngramURL,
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

    /// Enabled languages whose offline pack (or bundled fallback) is present.
    public static func availableLanguages(
        for settings: KeyboardSettings,
        bundle: Bundle = .main,
        container: URL? = defaultContainerURL()
    ) -> [KeyboardLanguage] {
        let normalized = KeyboardSettings.normalizedEnabledLanguages(
            settings.enabledLanguages,
            primary: settings.primaryLanguage
        )
        let installed = normalized.filter { isInstalled($0, bundle: bundle, container: container) }
        return installed.isEmpty ? [.enUS] : installed
    }
}
