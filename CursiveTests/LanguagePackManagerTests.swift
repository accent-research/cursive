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
        var progressValues: [Double]
        private let removedLock = OSAllocatedUnfairLock<[KeyboardLanguage]>(initialState: [])

        var removedLanguages: [KeyboardLanguage] {
            removedLock.withLock { $0 }
        }

        init(result: Result<DownloadedLanguagePack, Error>, progressValues: [Double] = [0.25, 0.75, 1.0]) {
            self.result = result
            self.progressValues = progressValues
        }

        func downloadPack(
            for _: KeyboardLanguage,
            onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> DownloadedLanguagePack {
            for value in progressValues {
                onProgress(value)
            }
            return try result.get()
        }

        func removeRemotePack(for language: KeyboardLanguage) async {
            removedLock.withLock { $0.append(language) }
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

        try LanguagePackStore.installPack(for: .frFR, lexiconData: lexData, ngramData: ngramData, container: container)
        #expect(LanguagePackStore.hasDedicatedPack(.frFR, container: container))
        let info = try #require(LanguagePackStore.installedPackInfo(for: .frFR, container: container))
        #expect(info.language == .frFR)
        #expect(info.lexiconBytes == Int64(lexData.count))
        #expect(info.ngramBytes == Int64(ngramData.count))
        #expect(info.totalBytes == Int64(lexData.count + ngramData.count))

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
