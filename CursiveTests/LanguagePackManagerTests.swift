@testable import Cursive
@testable import CursiveKeyboardKit
import Foundation
import os
import Testing

@MainActor
struct LanguagePackManagerTests {
    private enum MockError: LocalizedError {
        case networkUnavailable

        var errorDescription: String? { "Download unavailable" }
    }

    private nonisolated final class MockAssetPackClient: LanguageAssetPackClient, @unchecked Sendable {
        var result: Result<DownloadedLanguagePack, Error>
        var perLanguageResults: [KeyboardLanguage: Result<DownloadedLanguagePack, Error>] = [:]
        var progressValues: [Double]
        var updateVersions: [KeyboardLanguage: Int] = [:]
        private let stateLock = OSAllocatedUnfairLock<(removed: [KeyboardLanguage], queried: [KeyboardLanguage])>(
            initialState: ([], [])
        )

        var removedLanguages: [KeyboardLanguage] {
            stateLock.withLock { $0.removed }
        }

        var queriedLanguages: [KeyboardLanguage] {
            stateLock.withLock { $0.queried }
        }

        init(
            result: Result<DownloadedLanguagePack, Error>,
            progressValues: [Double] = [0.25, 0.75, 1.0],
            updateVersions: [KeyboardLanguage: Int] = [:]
        ) {
            self.result = result
            self.progressValues = progressValues
            self.updateVersions = updateVersions
        }

        func downloadPack(
            for language: KeyboardLanguage,
            onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> DownloadedLanguagePack {
            for value in progressValues {
                onProgress(value)
            }
            return try (perLanguageResults[language] ?? result).get()
        }

        func availableUpdateVersion(for language: KeyboardLanguage, installedVersion: Int?) async -> Int? {
            stateLock.withLock { $0.queried.append(language) }
            guard let latest = updateVersions[language] else { return nil }
            if let installedVersion {
                return latest > installedVersion ? latest : nil
            }
            return latest
        }

        func removeRemotePack(for language: KeyboardLanguage) async {
            stateLock.withLock { $0.removed.append(language) }
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeLexiconData(_ words: [String]) throws -> Data {
        try LexiconBuilder.build(words.map { .init(spelling: $0, count: 200) })
    }

    @Test func assetPackIDsAreDeterministicAndNilForBundledEnglish() {
        #expect(KeyboardLanguage.enUS.assetPackID == nil)
        #expect(KeyboardLanguage.enGB.assetPackID == "lang-en-gb")
        #expect(KeyboardLanguage.frFR.assetPackID == "lang-fr-fr")
        #expect(KeyboardLanguage.de.assetPackID == "lang-de")
        #expect(KeyboardLanguage.es.assetPackID == "lang-es")
    }

    @Test func storeInstallsInspectsExcludesFromBackupAndRemovesPacks() throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try makeLexiconData(["bonjour", "merci"])
        let ngramData = Data([1, 2, 3, 4])

        #expect(LanguagePackStore.hasDedicatedPack(.enUS, container: container))
        #expect(!LanguagePackStore.hasDedicatedPack(.frFR, container: container))
        #expect(throws: LanguagePackStore.InstallError.bundledLanguage) {
            try LanguagePackStore.installPack(for: .enUS, lexiconData: lexData, ngramData: nil, container: container)
        }
        #expect(throws: LanguagePackStore.InstallError.invalidLexicon) {
            try LanguagePackStore.installPack(
                for: .frFR, lexiconData: Data([0xDE, 0xAD]), ngramData: nil, container: container
            )
        }

        try LanguagePackStore.installPack(
            for: .frFR, lexiconData: lexData, ngramData: ngramData, version: 3, container: container
        )
        #expect(LanguagePackStore.hasDedicatedPack(.frFR, container: container))
        let info = try #require(LanguagePackStore.installedPackInfo(for: .frFR, container: container))
        #expect(info.language == .frFR)
        #expect(info.lexiconBytes == Int64(lexData.count))
        #expect(info.ngramBytes == Int64(ngramData.count))
        #expect(info.totalBytes == Int64(lexData.count + ngramData.count))
        #expect(info.version == 3)

        // Reinstalling without a version clears version.txt.
        try LanguagePackStore.installPack(for: .frFR, lexiconData: lexData, ngramData: ngramData, container: container)
        #expect(LanguagePackStore.installedPackInfo(for: .frFR, container: container)?.version == nil)

        let dir = try #require(LanguagePackStore.packDirectory(for: .frFR, container: container))
        let resourceValues = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == true)

        try LanguagePackStore.removePack(for: .frFR, container: container)
        #expect(!LanguagePackStore.hasDedicatedPack(.frFR, container: container))
        #expect(LanguagePackStore.installedPackInfo(for: .frFR, container: container) == nil)
    }

    @Test func managerDownloadsInstallsAndRemovesWithPrimaryFallback() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }

        let lexData = try makeLexiconData(["bonjour", "salut"])
        let client = MockAssetPackClient(result: .success(DownloadedLanguagePack(lexicon: lexData, ngram: nil)))
        let manager = LanguagePackManager(client: client, containerURL: container)
        var settings = KeyboardSettings()
        settings.primaryLanguage = .enUS
        settings.enabledLanguages = [.enUS]

        #expect(manager.state(for: .enUS) == .bundled)
        #expect(manager.state(for: .frFR) == .available)

        await manager.download(.frFR) { installed in
            LanguagePackManager.applyInstalled(installed, to: &settings)
        }
        #expect(manager.isInstalled(.frFR))
        if case let .installed(bytes) = manager.state(for: .frFR) {
            #expect(bytes == Int64(lexData.count))
        } else {
            Issue.record("expected .installed state for fr-FR")
        }
        #expect(settings.enabledLanguages.contains(.frFR))

        // Switch primary to fr-FR with BÉPO, then remove fr-FR and verify fallback to en-US / QWERTY.
        settings.primaryLanguage = .frFR
        settings.setLayout(.bepo, for: .frFR)
        await manager.remove(.frFR) { removed in
            LanguagePackManager.applyRemoved(removed, to: &settings)
        }
        #expect(!manager.isInstalled(.frFR))
        #expect(manager.state(for: .frFR) == .available)
        #expect(client.removedLanguages == [.frFR])
        #expect(settings.primaryLanguage == .enUS)
        #expect(settings.letterLayout == .qwerty)
        #expect(settings.enabledLanguages == [.enUS])
    }

    @Test func managerDownloadFailurePreservesExistingStateAndSettings() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }

        let client = MockAssetPackClient(result: .failure(MockError.networkUnavailable))
        let manager = LanguagePackManager(client: client, containerURL: container)
        var settings = KeyboardSettings()

        await manager.download(.de) { installed in
            LanguagePackManager.applyInstalled(installed, to: &settings)
        }
        #expect(!manager.isInstalled(.de))
        #expect(!settings.enabledLanguages.contains(.de))
        #expect(!LanguagePackStore.hasDedicatedPack(.de, container: container))
        if case let .failed(message) = manager.state(for: .de) {
            #expect(message == "Download unavailable")
        } else {
            Issue.record("expected .failed state for de")
        }
    }

    @Test func checkForUpdatesAndInPlaceUpdateManageVersionsSafely() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }

        let v1Lex = try makeLexiconData(["bonjour"])
        let v2Lex = try makeLexiconData(["bonjour", "merci", "salut"])
        let client = MockAssetPackClient(
            result: .success(DownloadedLanguagePack(lexicon: v2Lex, ngram: nil, version: 2)),
            updateVersions: [.frFR: 2, .de: 1]
        )
        let manager = LanguagePackManager(client: client, containerURL: container)

        // Zero calls when only bundled en-US is installed.
        await manager.checkForUpdates()
        #expect(client.queriedLanguages.isEmpty)

        // Install fr-FR v1 and de v1 (de is already up to date).
        try LanguagePackStore.installPack(
            for: .frFR, lexiconData: v1Lex, ngramData: nil, version: 1, container: container
        )
        try LanguagePackStore.installPack(
            for: .de, lexiconData: v1Lex, ngramData: nil, version: 1, container: container
        )
        manager.refresh()

        await manager.checkForUpdates()
        #expect(Set(client.queriedLanguages) == [.frFR, .de])
        #expect(manager.hasUpdate(for: .frFR))
        #expect(!manager.hasUpdate(for: .de))

        // Failure preserves existing installed pack and keeps update available for retry.
        client.result = .failure(MockError.networkUnavailable)
        await manager.update(.frFR)
        #expect(manager.updateError(for: .frFR) == "Download unavailable")
        #expect(manager.hasUpdate(for: .frFR))
        #expect(LanguagePackStore.installedPackInfo(for: .frFR, container: container)?.version == 1)
        #expect(
            LanguagePackStore.installedPackInfo(for: .frFR, container: container)?.lexiconBytes == Int64(v1Lex.count)
        )

        // Retry succeeds, atomically overwriting files and clearing update indicator.
        client.result = .success(DownloadedLanguagePack(lexicon: v2Lex, ngram: nil, version: 2))
        await manager.update(.frFR)
        #expect(!manager.hasUpdate(for: .frFR))
        #expect(manager.updateError(for: .frFR) == nil)
        let updated = try #require(LanguagePackStore.installedPackInfo(for: .frFR, container: container))
        #expect(updated.version == 2)
        #expect(updated.lexiconBytes == Int64(v2Lex.count))
    }

    @Test func updateAllUpdatesEveryOutdatedPackAndIsolatesPartialFailures() async throws {
        let container = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: container) }

        let v1Lex = try makeLexiconData(["bonjour"])
        let v2FrLex = try makeLexiconData(["bonjour", "merci"])
        let v3EsLex = try makeLexiconData(["hola", "gracias", "adios"])
        let client = MockAssetPackClient(
            result: .success(DownloadedLanguagePack(lexicon: v2FrLex, ngram: nil, version: 2)),
            updateVersions: [.frFR: 2, .es: 3, .de: 1]
        )
        client.perLanguageResults = [
            .frFR: .success(DownloadedLanguagePack(lexicon: v2FrLex, ngram: nil, version: 2)),
            .es: .failure(MockError.networkUnavailable),
        ]
        let manager = LanguagePackManager(client: client, containerURL: container)

        for lang in [KeyboardLanguage.frFR, .es, .de] {
            try LanguagePackStore.installPack(
                for: lang, lexiconData: v1Lex, ngramData: nil, version: 1, container: container
            )
        }
        manager.refresh()

        let found = await manager.checkForUpdates()
        #expect(Set(found) == [.frFR, .es])
        #expect(manager.updatableLanguages.count == 2)

        await manager.updateAll()
        #expect(!manager.isUpdatingAll)
        #expect(LanguagePackStore.installedPackInfo(for: .frFR, container: container)?.version == 2)
        #expect(!manager.hasUpdate(for: .frFR))
        #expect(LanguagePackStore.installedPackInfo(for: .es, container: container)?.version == 1)
        #expect(manager.hasUpdate(for: .es))
        #expect(manager.updateError(for: .es) == "Download unavailable")
        #expect(manager.updatableLanguages == [.es])

        client.perLanguageResults[.es] = .success(
            DownloadedLanguagePack(lexicon: v3EsLex, ngram: nil, version: 3)
        )
        await manager.updateAll()
        #expect(!manager.isUpdatingAll)
        #expect(LanguagePackStore.installedPackInfo(for: .es, container: container)?.version == 3)
        #expect(manager.updateError(for: .es) == nil)
        #expect(manager.updatableLanguages.isEmpty)
    }

    @Test func appAndAssetDownloaderBundlesDeclareManagedBackgroundAssets() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["BAUsesAppleHosting"] as? Bool == true)
        #expect(info["BAHasManagedAssetPacks"] as? Bool == true)
        #expect(info["BAAppGroupID"] as? String == KeyboardSettings.appGroupID)

        let extURL = Bundle.main.bundleURL.appending(path: "Extensions/CursiveAssetDownloader.appex")
        let extBundle = try #require(Bundle(url: extURL))
        let extAttrs = try #require(extBundle.infoDictionary?["EXAppExtensionAttributes"] as? [String: Any])
        #expect(
            extAttrs["EXExtensionPointIdentifier"] as? String == "com.apple.background-asset-downloader-extension"
        )
    }
}
