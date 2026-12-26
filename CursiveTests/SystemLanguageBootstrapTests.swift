@testable import Cursive
@testable import CursiveKeyboardKit
import Foundation
import Testing

@MainActor
struct SystemLanguageBootstrapTests {
    private enum MockError: LocalizedError {
        case offline

        var errorDescription: String? { "Offline" }
    }

    private nonisolated final class StubClient: LanguageAssetPackClient, @unchecked Sendable {
        var result: Result<DownloadedLanguagePack, Error>
        var downloadedLanguages: [KeyboardLanguage] = []

        init(result: Result<DownloadedLanguagePack, Error>) {
            self.result = result
        }

        func downloadPack(
            for language: KeyboardLanguage,
            onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> DownloadedLanguagePack {
            downloadedLanguages.append(language)
            onProgress(1.0)
            return try result.get()
        }

        func availableUpdateVersion(for _: KeyboardLanguage, installedVersion _: Int?) async -> Int? { nil }
        func removeRemotePack(for _: KeyboardLanguage) async {}
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "boot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "net.willis936.Cursive.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    private func makeLexicon(_ words: [String]) throws -> Data {
        try LexiconBuilder.build(words.map { .init(spelling: $0, count: 200) })
    }

    @Test func bestMatchMapsRegionalScriptsAliasesAndFallbacks() {
        #expect(KeyboardLanguage.bestMatch(for: ["es-MX", "en-US"]) == .es)
        #expect(KeyboardLanguage.bestMatch(for: ["en-GB"]) == .enGB)
        #expect(KeyboardLanguage.bestMatch(for: ["en-CA"]) == .enCA)
        #expect(KeyboardLanguage.bestMatch(for: ["en-AU"]) == .enAU)
        #expect(KeyboardLanguage.bestMatch(for: ["en-NZ"]) == .enAU)
        #expect(KeyboardLanguage.bestMatch(for: ["fr-CA"]) == .frCA)
        #expect(KeyboardLanguage.bestMatch(for: ["fr-FR"]) == .frFR)
        #expect(KeyboardLanguage.bestMatch(for: ["zh-Hant-TW"]) == .zhHant)
        #expect(KeyboardLanguage.bestMatch(for: ["zh-HK"]) == .zhHant)
        #expect(KeyboardLanguage.bestMatch(for: ["zh-MO"]) == .zhHant)
        #expect(KeyboardLanguage.bestMatch(for: ["zh-Hans-CN"]) == .zhHans)
        #expect(KeyboardLanguage.bestMatch(for: ["zh-SG"]) == .zhHans)
        #expect(KeyboardLanguage.bestMatch(for: ["iw-IL"]) == .he)
        #expect(KeyboardLanguage.bestMatch(for: ["in-ID"]) == .id)
        #expect(KeyboardLanguage.bestMatch(for: ["nb-NO"]) == .no)
        #expect(KeyboardLanguage.bestMatch(for: ["nn-NO"]) == .no)
        #expect(KeyboardLanguage.bestMatch(for: ["tl-PH"]) == .fil)
        #expect(KeyboardLanguage.bestMatch(for: ["xx-ZZ", "ja-JP"]) == .ja)
        #expect(KeyboardLanguage.bestMatch(for: ["xx-ZZ"]) == .enUS)
        #expect(KeyboardLanguage.bestMatch(for: []) == .enUS)
    }

    @Test func bootstrapSkipsDownloadOnEnglishDeviceAndPersistsChoice() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = StubClient(result: .failure(MockError.offline))
        let manager = LanguagePackManager(client: client, containerURL: container)
        var settings = KeyboardSettings()
        let sharedFile = container.appending(path: "settings.plist")

        let didRun = await manager.bootstrapSystemLanguageIfNeeded(
            preferredLanguages: ["en-US"],
            defaults: defaults
        ) { lang in
            LanguagePackManager.activateBootstrappedLanguage(
                lang, in: &settings, defaults: defaults, sharedFileURL: sharedFile, updateActiveStrings: false
            )
        }
        #expect(didRun)
        #expect(client.downloadedLanguages.isEmpty)
        #expect(defaults.bool(forKey: LanguagePackManager.systemLanguageBootstrapKey))
        #expect(settings.primaryLanguage == .enUS)
        #expect(KeyboardSettings.hasStoredPrimaryLanguage(in: defaults))
    }

    @Test func bootstrapDownloadsAndActivatesSystemLanguageWithRegionalLayout() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let lexData = try makeLexicon(["bonjour", "merci"])
        let client = StubClient(result: .success(DownloadedLanguagePack(lexicon: lexData, ngram: nil, version: 1)))
        let manager = LanguagePackManager(client: client, containerURL: container)
        var settings = KeyboardSettings()
        let sharedFile = container.appending(path: "settings.plist")

        // Before bootstrap, effective UI language matches the system language immediately.
        #expect(
            KeyboardSettings.effectiveUILanguage(
                settings: settings, in: defaults, preferredLanguages: ["fr-FR"]
            ) == .frFR
        )

        let didRun = await manager.bootstrapSystemLanguageIfNeeded(
            preferredLanguages: ["fr-FR"],
            defaults: defaults
        ) { lang in
            LanguagePackManager.activateBootstrappedLanguage(
                lang, in: &settings, defaults: defaults, sharedFileURL: sharedFile, updateActiveStrings: false
            )
        }
        #expect(didRun)
        #expect(client.downloadedLanguages == [.frFR])
        #expect(manager.isInstalled(.frFR))
        #expect(settings.primaryLanguage == .frFR)
        #expect(settings.letterLayout == .azerty)
        #expect(settings.enabledLanguages.contains(.frFR))
        #expect(defaults.bool(forKey: LanguagePackManager.systemLanguageBootstrapKey))
        let shared = try #require(KeyboardSettings.sharedFileValues(at: sharedFile))
        #expect(KeyboardSettings.load(values: shared).primaryLanguage == .frFR)
        #expect(KeyboardSettings.load(values: shared).letterLayout == .azerty)
    }

    @Test func bootstrapRetriesAfterOfflineFailureAndNeverOverridesStoredChoice() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let client = StubClient(result: .failure(MockError.offline))
        let manager = LanguagePackManager(client: client, containerURL: container)
        var settings = KeyboardSettings()
        let sharedFile = container.appending(path: "settings.plist")

        let firstTry = await manager.bootstrapSystemLanguageIfNeeded(
            preferredLanguages: ["es-ES"],
            defaults: defaults
        ) { lang in
            LanguagePackManager.activateBootstrappedLanguage(
                lang, in: &settings, defaults: defaults, sharedFileURL: sharedFile, updateActiveStrings: false
            )
        }
        #expect(!firstTry)
        #expect(!defaults.bool(forKey: LanguagePackManager.systemLanguageBootstrapKey))
        #expect(settings.primaryLanguage == .enUS)

        // Retry once back online succeeds.
        let lexData = try makeLexicon(["hola", "gracias"])
        client.result = .success(DownloadedLanguagePack(lexicon: lexData, ngram: nil, version: 1))
        let secondTry = await manager.bootstrapSystemLanguageIfNeeded(
            preferredLanguages: ["es-ES"],
            defaults: defaults
        ) { lang in
            LanguagePackManager.activateBootstrappedLanguage(
                lang, in: &settings, defaults: defaults, sharedFileURL: sharedFile, updateActiveStrings: false
            )
        }
        #expect(secondTry)
        #expect(settings.primaryLanguage == .es)
        #expect(settings.letterLayout == .qwertySpanish)
    }

    @Test func bootstrapNeverOverridesStoredChoice() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }
        let (existingDefaults, existingSuite) = try makeDefaults()
        defer { existingDefaults.removePersistentDomain(forName: existingSuite) }
        existingDefaults.set(KeyboardLanguage.enUS.rawValue, forKey: KeyboardLanguage.primaryKey)

        let client = StubClient(result: .failure(MockError.offline))
        let manager = LanguagePackManager(client: client, containerURL: container)
        let sharedFile = container.appending(path: "settings.plist")
        var existingSettings = KeyboardSettings()
        existingSettings.primaryLanguage = .enUS

        let skipped = await manager.bootstrapSystemLanguageIfNeeded(
            preferredLanguages: ["de-DE"],
            defaults: existingDefaults
        ) { lang in
            LanguagePackManager.activateBootstrappedLanguage(
                lang, in: &existingSettings, defaults: existingDefaults, sharedFileURL: sharedFile,
                updateActiveStrings: false
            )
        }
        #expect(!skipped)
        #expect(client.downloadedLanguages.isEmpty)
        #expect(existingDefaults.bool(forKey: LanguagePackManager.systemLanguageBootstrapKey))
        #expect(existingSettings.primaryLanguage == .enUS)
    }
}
