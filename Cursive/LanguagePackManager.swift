import BackgroundAssets
import CursiveKeyboardKit
import Foundation
import Observation
import System

/// Downloaded binary payloads for a single language pack before installation into the App Group.
nonisolated struct DownloadedLanguagePack: Sendable {
    var lexicon: Data
    var ngram: Data?
}

/// Abstraction over Apple-hosted Managed Background Assets for unit testing.
nonisolated protocol LanguageAssetPackClient: Sendable {
    func downloadPack(
        for language: KeyboardLanguage,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedLanguagePack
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
            try await manager.ensureLocalAvailability(of: pack)
        }
        let lexicon = try readFile(
            named: "\(language.rawValue).lexicon",
            folder: language.rawValue,
            inPack: packID,
            from: manager
        )
        let ngram = try? readFile(
            named: "\(language.rawValue).ngram",
            folder: language.rawValue,
            inPack: packID,
            from: manager
        )
        return DownloadedLanguagePack(lexicon: lexicon, ngram: ngram)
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
    private let client: any LanguageAssetPackClient
    private let containerURL: URL?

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
                container: containerURL
            )
            states[language] = nil
            refresh()
            onInstalled(language)
        } catch {
            states[language] = .failed(error.localizedDescription)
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
        refresh()
        onRemoved(language)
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
