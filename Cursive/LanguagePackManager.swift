import BackgroundAssets
import CursiveKeyboardKit
import Foundation
import Observation
import System

/// Downloaded binary payloads for a single language pack before installation into the App Group.
nonisolated struct DownloadedLanguagePack: Sendable {
    var lexicon: Data
    var ngram: Data?
    var connection: Data?
    var transliterator: Data?
    var neuralModelArchive: Data?
    var neuralVocab: Data?
    var version: Int?
}

/// Abstraction over Apple-hosted Managed Background Assets for unit testing.
nonisolated protocol LanguageAssetPackClient: Sendable {
    func downloadPack(
        for language: KeyboardLanguage,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedLanguagePack
    func availableUpdateVersion(for language: KeyboardLanguage, installedVersion: Int?) async -> Int?
    func removeRemotePack(for language: KeyboardLanguage) async
}

/// Real `BackgroundAssets.AssetPackManager` client (container app only; never compiled into the keyboard).
nonisolated struct AppleAssetPackClient: LanguageAssetPackClient {
    func downloadPack(
        for language: KeyboardLanguage,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedLanguagePack {
        guard let packID = language.assetPackID else {
            throw LanguagePackStore.InstallError.bundledLanguage
        }
        let manager = AssetPackManager.shared
        let pack = try await fetchAssetPack(id: packID, from: manager)
        let progressTask = Task {
            for await update in manager.statusUpdates(forAssetPackWithID: packID) {
                if case let .downloading(_, progress) = update {
                    onProgress(progress.fractionCompleted)
                }
            }
        }
        defer { progressTask.cancel() }
        if #available(iOS 26.4, *) {
            try await manager.ensureLocalAvailability(of: pack, requireLatestVersion: true)
        } else {
            if let status = try? await manager.status(ofAssetPackWithID: packID),
               status.contains(.updateAvailable) || status.contains(.outOfDate)
            {
                try? await manager.remove(assetPackWithID: packID)
            }
            try await manager.ensureLocalAvailability(of: pack)
        }
        let lexicon = try readFile(
            named: "\(language.rawValue).lexicon",
            folder: language.rawValue,
            inPack: packID,
            from: manager
        )
        return readOptionalPackFiles(
            for: language, lexicon: lexicon, packID: packID, version: pack.version, from: manager
        )
    }

    private func readOptionalPackFiles(
        for language: KeyboardLanguage,
        lexicon: Data,
        packID: String,
        version: Int,
        from manager: AssetPackManager
    ) -> DownloadedLanguagePack {
        let name = language.rawValue
        let ngram = try? readFile(named: "\(name).ngram", folder: name, inPack: packID, from: manager)
        let connection = try? readFile(named: "\(name).conn", folder: name, inPack: packID, from: manager)
        let transliterator = try? readFile(named: "\(name).pair", folder: name, inPack: packID, from: manager)
        let neuralModel = try? readFile(named: "\(name).mlmodelc.pack", folder: name, inPack: packID, from: manager)
        let neuralVocab = try? readFile(named: "\(name).cvoc", folder: name, inPack: packID, from: manager)
        return DownloadedLanguagePack(
            lexicon: lexicon, ngram: ngram, connection: connection,
            transliterator: transliterator, neuralModelArchive: neuralModel,
            neuralVocab: neuralVocab, version: version
        )
    }

    func availableUpdateVersion(for language: KeyboardLanguage, installedVersion: Int?) async -> Int? {
        guard let packID = language.assetPackID else { return nil }
        let manager = AssetPackManager.shared
        guard let pack = try? await fetchAssetPack(id: packID, from: manager) else { return nil }
        if let installedVersion {
            return pack.version > installedVersion ? pack.version : nil
        }
        let status: AssetPack.Status? = if #available(iOS 26.4, *) {
            try? await manager.status(relativeTo: pack)
        } else {
            try? await manager.status(ofAssetPackWithID: packID)
        }
        if let status, status.contains(.updateAvailable) || status.contains(.outOfDate) {
            return pack.version
        }
        return nil
    }

    func removeRemotePack(for language: KeyboardLanguage) async {
        guard let packID = language.assetPackID else { return }
        try? await AssetPackManager.shared.remove(assetPackWithID: packID)
    }

    private func fetchAssetPack(id packID: String, from manager: AssetPackManager) async throws -> AssetPack {
        if #available(iOS 27, *) {
            guard let found = try await manager.manifest.assetPack(withID: packID) else {
                throw ManagedBackgroundAssetsError.assetPackNotFound(withID: packID)
            }
            return found
        } else {
            return try await manager.assetPack(withID: packID)
        }
    }

    private func readFile(
        named fileName: String,
        folder: String,
        inPack packID: String,
        from manager: AssetPackManager
    ) throws -> Data {
        let flatPath = FilePath(fileName)
        if let data = try? manager.contents(
            at: flatPath,
            searchingInAssetPackWithID: packID,
            options: .mappedIfSafe
        ) {
            return data
        }
        let nestedPath = FilePath("\(folder)/\(fileName)")
        return try manager.contents(
            at: nestedPath,
            searchingInAssetPackWithID: packID,
            options: .mappedIfSafe
        )
    }
}

/// Manages on-demand installation, progress, and removal of Apple-hosted language packs in the App Group.
@MainActor
@Observable
final class LanguagePackManager {
    enum PackState: Equatable {
        case bundled
        case installed(bytes: Int64)
        case downloading(progress: Double)
        case available
        case failed(String)
    }

    private(set) var states: [KeyboardLanguage: PackState] = [:]
    private(set) var availableUpdates: [KeyboardLanguage: Int] = [:]
    private(set) var updatingProgress: [KeyboardLanguage: Double] = [:]
    private(set) var updateErrors: [KeyboardLanguage: String] = [:]
    private(set) var isUpdatingAll = false
    private let client: any LanguageAssetPackClient
    private let containerURL: URL?

    var updatableLanguages: [KeyboardLanguage] {
        KeyboardLanguage.allCases
            .filter { availableUpdates[$0] != nil }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    init(
        client: any LanguageAssetPackClient = AppleAssetPackClient(),
        containerURL: URL? = LanguagePackStore.defaultContainerURL()
    ) {
        self.client = client
        self.containerURL = containerURL
        refresh()
    }

    func state(for language: KeyboardLanguage) -> PackState {
        states[language] ?? (language.isBundled ? .bundled : .available)
    }

    func hasUpdate(for language: KeyboardLanguage) -> Bool {
        availableUpdates[language] != nil
    }

    func updateProgress(for language: KeyboardLanguage) -> Double? {
        updatingProgress[language]
    }

    func updateError(for language: KeyboardLanguage) -> String? {
        updateErrors[language]
    }

    func isInstalled(_ language: KeyboardLanguage) -> Bool {
        switch state(for: language) {
        case .bundled, .installed: true
        default: false
        }
    }

    func refresh() {
        var next: [KeyboardLanguage: PackState] = [:]
        for language in KeyboardLanguage.allCases {
            if language.isBundled {
                next[language] = .bundled
            } else if case let .downloading(progress) = states[language] {
                next[language] = .downloading(progress: progress)
            } else if let info = LanguagePackStore.installedPackInfo(for: language, container: containerURL) {
                next[language] = .installed(bytes: info.totalBytes)
            } else {
                next[language] = .available
            }
        }
        states = next
    }

    func download(
        _ language: KeyboardLanguage,
        onInstalled: (KeyboardLanguage) -> Void
    ) async {
        guard !language.isBundled else { return }
        states[language] = .downloading(progress: 0)
        do {
            let pack = try await client.downloadPack(for: language) { [weak self] fraction in
                let clamped = min(max(fraction, 0), 1)
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = states[language] else { return }
                    states[language] = .downloading(progress: clamped)
                }
            }
            try LanguagePackStore.installPack(
                for: language,
                lexiconData: pack.lexicon,
                ngramData: pack.ngram,
                connectionData: pack.connection,
                transliteratorData: pack.transliterator,
                neuralModelArchiveData: pack.neuralModelArchive,
                neuralVocabData: pack.neuralVocab,
                version: pack.version,
                container: containerURL
            )
            states[language] = nil
            clearUpdateState(for: language)
            refresh()
            onInstalled(language)
        } catch {
            states[language] = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func checkForUpdates() async -> [KeyboardLanguage] {
        let installed = KeyboardLanguage.allCases.filter { !$0.isBundled && isInstalled($0) }
        guard !installed.isEmpty else {
            availableUpdates.removeAll()
            return []
        }
        let targets = installed.map { language in
            (
                language: language,
                installedVersion: LanguagePackStore.installedPackInfo(
                    for: language,
                    container: containerURL
                )?.version
            )
        }
        let client = self.client
        let nextUpdates = await withTaskGroup(
            of: (KeyboardLanguage, Int?).self,
            returning: [KeyboardLanguage: Int].self
        ) { group in
            for target in targets {
                group.addTask {
                    let latest = await client.availableUpdateVersion(
                        for: target.language,
                        installedVersion: target.installedVersion
                    )
                    return (target.language, latest)
                }
            }
            var updates: [KeyboardLanguage: Int] = [:]
            for await (language, latest) in group {
                if let latest {
                    updates[language] = latest
                }
            }
            return updates
        }
        availableUpdates = nextUpdates
        return updatableLanguages
    }

    func updateAll() async {
        let targets = updatableLanguages
        guard !targets.isEmpty, !isUpdatingAll else { return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        for language in targets {
            await update(language)
        }
    }

    func update(_ language: KeyboardLanguage) async {
        guard !language.isBundled, isInstalled(language) else { return }
        updatingProgress[language] = 0
        updateErrors[language] = nil
        do {
            let pack = try await client.downloadPack(for: language) { [weak self] fraction in
                let clamped = min(max(fraction, 0), 1)
                Task { @MainActor [weak self] in
                    guard let self, updatingProgress[language] != nil else { return }
                    updatingProgress[language] = clamped
                }
            }
            try LanguagePackStore.installPack(
                for: language,
                lexiconData: pack.lexicon,
                ngramData: pack.ngram,
                connectionData: pack.connection,
                transliteratorData: pack.transliterator,
                neuralModelArchiveData: pack.neuralModelArchive,
                neuralVocabData: pack.neuralVocab,
                version: pack.version,
                container: containerURL
            )
            clearUpdateState(for: language)
            refresh()
        } catch {
            updatingProgress[language] = nil
            updateErrors[language] = error.localizedDescription
        }
    }

    func remove(
        _ language: KeyboardLanguage,
        onRemoved: (KeyboardLanguage) -> Void
    ) async {
        guard !language.isBundled else { return }
        try? LanguagePackStore.removePack(for: language, container: containerURL)
        await client.removeRemotePack(for: language)
        states[language] = nil
        clearUpdateState(for: language)
        refresh()
        onRemoved(language)
    }

    private func clearUpdateState(for language: KeyboardLanguage) {
        availableUpdates[language] = nil
        updatingProgress[language] = nil
        updateErrors[language] = nil
    }

    /// Applies settings updates when a pack is installed.
    static func applyInstalled(_ language: KeyboardLanguage, to settings: inout KeyboardSettings) {
        if !settings.enabledLanguages.contains(language) {
            settings.enabledLanguages = KeyboardSettings.normalizedEnabledLanguages(
                settings.enabledLanguages + [language],
                primary: settings.primaryLanguage
            )
        }
    }

    /// Applies settings updates when a pack is removed, falling back cleanly if it was primary.
    static func applyRemoved(_ language: KeyboardLanguage, to settings: inout KeyboardSettings) {
        settings.enabledLanguages.removeAll { $0 == language }
        if settings.primaryLanguage == language {
            let fallback = settings.enabledLanguages.first ?? .enUS
            settings.primaryLanguage = fallback
            settings.letterLayout = settings.layout(for: fallback)
            KeyboardKitStrings.setActiveLanguage(fallback)
        }
        settings.enabledLanguages = KeyboardSettings.normalizedEnabledLanguages(
            settings.enabledLanguages,
            primary: settings.primaryLanguage
        )
    }
}
