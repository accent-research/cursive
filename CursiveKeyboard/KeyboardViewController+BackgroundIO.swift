import CursiveKeyboardKit
import UIKit

/// Shared learning stores, App Group dictionary stamps, and async loading state.
@MainActor
final class BackgroundIOState {
    var learnedWords: LearnedWords
    var learnedPhrases: LearnedPhrases
    var learningScope = "en"
    var activeLanguage: KeyboardLanguage = .enUS
    var didLoadLearningStores: Bool
    var isLoadingLearningStores = false
    var learningWipeGeneration: UInt64 = 0
    var isReloadingAppGroupDictionaries = false
    var needsAppGroupReload = false
    weak var pendingAppGroupReloadTarget: KeyboardViewController?
    var pendingPersonalWordsForDiff: [String]?
    var personalDictionaryStamp: Date??
    var dictionaryChangesVersion: UInt64 = 0
    var dictionaryChanges = DictionaryChanges() {
        didSet { dictionaryChangesVersion &+= 1 }
    }
    var dictionaryChangesStamp: Date??
    var supplementaryLexicon = SupplementaryLexicon.empty
    var didLoadSupplementaryLexicon = false
    var isLoadingSupplementaryLexicon = false
    var personalDictionaryURL: @Sendable () -> URL?
    var dictionaryChangesURL: @Sendable () -> URL?
    var dictionaryPacksStamp: Date??
    var dictionaryPackLexicons: [Lexicon] = []
    var dictionaryPacksManifestURL: @Sendable () -> URL?
    var dictionaryPacksDirectoryURL: @Sendable () -> URL?
    #if DEBUG
        var onBeforeLearningLoad: (@Sendable () async -> Void)?
        var onAfterLearningLoad: (@Sendable () async -> Void)?
        var onBeforeAppGroupReload: (@Sendable () async -> Void)?
        var onAfterAppGroupReload: (@Sendable () async -> Void)?
        var supplementaryLexiconLoader: (@Sendable () async -> [SupplementaryLexicon.Entry])?
    #endif

    init(
        learnedWords: LearnedWords = LearnedWords(loadFromDisk: false),
        learnedPhrases: LearnedPhrases = LearnedPhrases(loadFromDisk: false),
        didLoadLearningStores: Bool = false,
        personalDictionaryURL: @escaping @Sendable () -> URL? = { PersonalDictionary.sharedFileURL() },
        dictionaryChangesURL: @escaping @Sendable () -> URL? = { DictionaryChanges.sharedFileURL() },
        dictionaryPacksManifestURL: @escaping @Sendable () -> URL? = { DictionaryPackStore.manifestURL() },
        dictionaryPacksDirectoryURL: @escaping @Sendable () -> URL? = { DictionaryPackStore.directoryURL() }
    ) {
        self.learnedWords = learnedWords
        self.learnedPhrases = learnedPhrases
        self.didLoadLearningStores = didLoadLearningStores
        self.personalDictionaryURL = personalDictionaryURL
        self.dictionaryChangesURL = dictionaryChangesURL
        self.dictionaryPacksManifestURL = dictionaryPacksManifestURL
        self.dictionaryPacksDirectoryURL = dictionaryPacksDirectoryURL
    }

    func applyPersonalWords(_ words: [String]) -> [String] {
        learnedWords.personalWords = Set(words)
        if learnedWords.hasLoadedFromDisk, learnedPhrases.hasLoadedFromDisk {
            pendingPersonalWordsForDiff = nil
            return applyPersonalWordsDiff(words)
        }
        pendingPersonalWordsForDiff = words
        return []
    }

    func applyPersonalWordsDiff(_ words: [String]) -> [String] {
        let removed = learnedWords.notePersonalWords(words, inBackground: true)
        for word in removed {
            learnedPhrases.forget(word)
        }
        learnedPhrases.save(inBackground: true)
        return removed
    }

    func switchLearningScope(to scope: String, directory: URL?, loadSynchronously: Bool) {
        if learnedWords.hasLoadedFromDisk {
            learnedWords.save(inBackground: true)
        }
        if learnedPhrases.hasLoadedFromDisk {
            learnedPhrases.save(inBackground: true)
        }
        learningScope = scope
        learningWipeGeneration &+= 1
        isLoadingLearningStores = false
        pendingPersonalWordsForDiff = nil
        learnedWords = LearnedWords(directory: directory, scope: scope, loadFromDisk: loadSynchronously)
        learnedPhrases = LearnedPhrases(directory: directory, scope: scope, loadFromDisk: loadSynchronously)
        didLoadLearningStores = loadSynchronously
        dictionaryPacksStamp = nil
    }
}

/// Defers cold-start learning-store decoding and App Group dictionary reloads off the main thread.
extension KeyboardViewController {
    var usesAsyncBackgroundIO: Bool {
        #if DEBUG
            testEnvironment == nil || testEnvironment?.backgroundIO != nil
        #else
            true
        #endif
    }

    /// Loads `words.json` and `phrases.json` once per process off the main thread, merging them
    /// underneath any words recorded before loading completes.
    func startLearningLoadIfNeeded() {
        guard usesAsyncBackgroundIO else { return }
        let state = backgroundIO
        guard !state.didLoadLearningStores, !state.isLoadingLearningStores else { return }
        state.isLoadingLearningStores = true
        let wipeGeneration = state.learningWipeGeneration
        let wordsURL = state.learnedWords.fileURL
        let phrasesURL = state.learnedPhrases.fileURL
        #if DEBUG
            let onBefore = state.onBeforeLearningLoad
            let onAfter = state.onAfterLearningLoad
        #endif
        Task.detached(priority: .userInitiated) { [weak self] in
            #if DEBUG
                if let onBefore { await onBefore() }
            #endif
            let wordsSnapshot = LearnedWords.loadSnapshot(from: wordsURL)
            let phraseCounts = LearnedPhrases.loadCounts(from: phrasesURL)
            #if DEBUG
                if let onAfter { await onAfter() }
            #endif
            await MainActor.run {
                Self.finishLearningLoad(
                    state: state,
                    controller: self,
                    wipeGeneration: wipeGeneration,
                    wordsSnapshot: wordsSnapshot,
                    phraseCounts: phraseCounts
                )
            }
        }
    }

    @MainActor
    private static func finishLearningLoad(
        state: BackgroundIOState,
        controller: KeyboardViewController?,
        wipeGeneration: UInt64,
        wordsSnapshot: LearnedWords.DiskSnapshot?,
        phraseCounts: [String: [String: Int]]?
    ) {
        state.isLoadingLearningStores = false
        guard state.learningWipeGeneration == wipeGeneration else { return }
        state.didLoadLearningStores = true
        state.learnedWords.finishLoadingSnapshot(wordsSnapshot)
        state.learnedPhrases.finishLoadingCounts(phraseCounts)
        if let pending = state.pendingPersonalWordsForDiff {
            state.pendingPersonalWordsForDiff = nil
            for word in state.applyPersonalWordsDiff(pending) {
                controller?.forgetInSession(word)
            }
        }
        if state === Self.sharedBackgroundIO {
            Self.sharedDecoder?.decoder.refreshLearnedWords()
        }
        guard let controller else { return }
        controller.decoderEngine?.refreshLearnedWords()
        if controller.isOnScreen {
            controller.updatePersonalization()
            controller.updatePredictions()
        }
    }

    /// Reads App Group personal-dictionary, built-in-dictionary-changes, and dictionary-pack
    /// manifests off the main thread when their modification dates advance. Overlapping requests
    /// coalesce.
    func reloadAppGroupDictionariesAsync() {
        guard usesAsyncBackgroundIO else { return }
        let state = backgroundIO
        if state.isReloadingAppGroupDictionaries {
            state.needsAppGroupReload = true
            state.pendingAppGroupReloadTarget = self
            return
        }
        Self.startAppGroupReload(state: state, controller: self)
    }

    @MainActor
    private static func startAppGroupReload(state: BackgroundIOState, controller: KeyboardViewController?) {
        state.isReloadingAppGroupDictionaries = true
        state.needsAppGroupReload = false
        state.pendingAppGroupReloadTarget = nil
        let targets = AppGroupReloadTargets(state: state)
        #if DEBUG
            let onBefore = state.onBeforeAppGroupReload
            let onAfter = state.onAfterAppGroupReload
        #else
            let onBefore: (@Sendable () async -> Void)? = nil
            let onAfter: (@Sendable () async -> Void)? = nil
        #endif
        Task.detached(priority: .utility) { [weak controller] in
            if let onBefore { await onBefore() }
            let result = Self.readAppGroupReload(targets)
            if let onAfter { await onAfter() }
            await MainActor.run {
                Self.finishAppGroupReload(state: state, controller: controller, result: result)
            }
        }
    }

    private struct AppGroupReloadTargets: Sendable {
        var personalURL: URL?
        var changesURL: URL?
        var packsManifestURL: URL?
        var packsDirectoryURL: URL?
        var activeLanguage: KeyboardLanguage
        var personalStamp: Date??
        var changesStamp: Date??
        var packsStamp: Date??

        @MainActor
        init(state: BackgroundIOState) {
            personalURL = state.personalDictionaryURL()
            changesURL = state.dictionaryChangesURL()
            packsManifestURL = state.dictionaryPacksManifestURL()
            packsDirectoryURL = state.dictionaryPacksDirectoryURL()
            activeLanguage = state.activeLanguage
            personalStamp = state.personalDictionaryStamp
            changesStamp = state.dictionaryChangesStamp
            packsStamp = state.dictionaryPacksStamp
        }
    }

    private nonisolated static func readAppGroupReload(_ targets: AppGroupReloadTargets) -> AppGroupReloadResult {
        let pStamp = PersonalDictionary.modificationDate(at: targets.personalURL)
        let loadedWords: [String]? = targets.personalStamp != .some(pStamp)
            ? PersonalDictionary.load(from: targets.personalURL).words : nil
        let cStamp = DictionaryChanges.modificationDate(at: targets.changesURL)
        let loadedChanges: DictionaryChanges? = targets.changesStamp != .some(cStamp)
            ? DictionaryChanges.load(from: targets.changesURL) : nil
        let kStamp = DictionaryPackStore.modificationDate(at: targets.packsManifestURL)
        let loadedPacks: [Lexicon]? = targets.packsStamp != .some(kStamp)
            ? DictionaryPackStore.loadEnabledLexicons(
                for: targets.activeLanguage,
                manifestURL: targets.packsManifestURL, directoryURL: targets.packsDirectoryURL
            )
            : nil
        return AppGroupReloadResult(
            personalStamp: pStamp, loadedWords: loadedWords,
            changesStamp: cStamp, loadedChanges: loadedChanges,
            packsStamp: kStamp, loadedPacks: loadedPacks
        )
    }

    private struct AppGroupReloadResult: Sendable {
        var personalStamp: Date?
        var loadedWords: [String]?
        var changesStamp: Date?
        var loadedChanges: DictionaryChanges?
        var packsStamp: Date?
        var loadedPacks: [Lexicon]?
    }

    @MainActor
    private static func finishAppGroupReload(
        state: BackgroundIOState,
        controller: KeyboardViewController?,
        result: AppGroupReloadResult
    ) {
        var updated = applyPersonalReload(
            result.loadedWords, stamp: result.personalStamp, state: state, controller: controller
        )
        if let loadedChanges = result.loadedChanges {
            state.dictionaryChangesStamp = .some(result.changesStamp)
            state.dictionaryChanges = loadedChanges
            updated = true
        }
        if let loadedPacks = result.loadedPacks {
            state.dictionaryPacksStamp = .some(result.packsStamp)
            state.dictionaryPackLexicons = loadedPacks
            if state === Self.sharedBackgroundIO {
                Self.sharedDecoder?.decoder.setDictionaryPackLexicons(loadedPacks)
            }
            controller?.decoderEngine?.setDictionaryPackLexicons(loadedPacks)
            updated = true
        }
        if updated, let controller, controller.isOnScreen {
            controller.updatePersonalization()
        }
        state.isReloadingAppGroupDictionaries = false
        if state.needsAppGroupReload {
            let nextTarget = state.pendingAppGroupReloadTarget ?? controller
            Self.startAppGroupReload(state: state, controller: nextTarget)
        }
    }

    @MainActor
    private static func applyPersonalReload(
        _ loadedWords: [String]?,
        stamp: Date?,
        state: BackgroundIOState,
        controller: KeyboardViewController?
    ) -> Bool {
        guard let loadedWords else { return false }
        state.personalDictionaryStamp = .some(stamp)
        for word in state.applyPersonalWords(loadedWords) {
            controller?.forgetInSession(word)
        }
        if state === Self.sharedBackgroundIO {
            Self.sharedDecoder?.decoder.setPersonalWords(loadedWords)
            Self.sharedDecoder?.decoder.refreshLearnedWords()
        }
        controller?.decoderEngine?.setPersonalWords(loadedWords)
        controller?.decoderEngine?.refreshLearnedWords()
        return true
    }

    func reloadAppGroupDictionariesForTests() {
        let state = backgroundIO
        let changesURL = state.dictionaryChangesURL()
        let cStamp = DictionaryChanges.modificationDate(at: changesURL)
        if state.dictionaryChangesStamp != .some(cStamp) {
            state.dictionaryChangesStamp = .some(cStamp)
            state.dictionaryChanges = DictionaryChanges.load(from: changesURL)
            updatePersonalization()
        }
        let packsURL = state.dictionaryPacksManifestURL()
        let kStamp = DictionaryPackStore.modificationDate(at: packsURL)
        if state.dictionaryPacksStamp != .some(kStamp) {
            state.dictionaryPacksStamp = .some(kStamp)
            let packs = DictionaryPackStore.loadEnabledLexicons(
                for: state.activeLanguage,
                manifestURL: packsURL, directoryURL: state.dictionaryPacksDirectoryURL()
            )
            state.dictionaryPackLexicons = packs
            decoderEngine?.setDictionaryPackLexicons(packs)
        }
        let personalURL = state.personalDictionaryURL()
        let stamp = PersonalDictionary.modificationDate(at: personalURL)
        guard personalDictionaryStamp != .some(stamp) else { return }
        personalDictionaryStamp = .some(stamp)
        let words = PersonalDictionary.load(from: personalURL).words
        learnedWords.personalWords = Set(words)
        for word in learnedWords.notePersonalWords(words) {
            learnedPhrases.forget(word)
            forgetInSession(word)
        }
        decoderEngine?.setPersonalWords(words)
        decoderEngine?.refreshLearnedWords()
    }
}

/// The bar's lookups off the main thread, and their latest result.
final class BarWork: @unchecked Sendable {
    struct Result: Sendable {
        var generation: Int
        var text: String
        var after: String
        var predictions: [String]
        var typed: WordAtCursor?
        var found: [String]?
        /// `learnsInThisField` when the work started.
        var learnsHere: Bool
        var urlBarChips: [KeyboardViewController.URLBarChip?]?
    }

    let queue = DispatchQueue(label: "net.willis936.cursive.bar", qos: .userInitiated)
    private let lock = NSLock()
    private var latest: Result?

    func store(_ result: Result) {
        lock.withLock { latest = result }
    }

    func take() -> Result? {
        lock.withLock {
            defer { latest = nil }
            return latest
        }
    }
}
