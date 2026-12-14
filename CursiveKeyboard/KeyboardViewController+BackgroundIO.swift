import CursiveKeyboardKit
import UIKit

/// Shared learning stores, App Group dictionary stamps, and async loading state.
@MainActor
final class BackgroundIOState {
    var learnedWords: LearnedWords
    var learnedPhrases: LearnedPhrases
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
        dictionaryChangesURL: @escaping @Sendable () -> URL? = { DictionaryChanges.sharedFileURL() }
    ) {
        self.learnedWords = learnedWords
        self.learnedPhrases = learnedPhrases
        self.didLoadLearningStores = didLoadLearningStores
        self.personalDictionaryURL = personalDictionaryURL
        self.dictionaryChangesURL = dictionaryChangesURL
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

    /// Reads App Group personal-dictionary and built-in-dictionary-changes files off the main thread
    /// when their modification dates advance. Overlapping requests coalesce.
    func reloadAppGroupDictionariesAsync() {
        guard usesAsyncBackgroundIO else { return }
        let state = backgroundIO
        if state.isReloadingAppGroupDictionaries {
            state.needsAppGroupReload = true
            state.pendingAppGroupReloadTarget = self
            return
        }
        state.isReloadingAppGroupDictionaries = true
        state.needsAppGroupReload = false
        state.pendingAppGroupReloadTarget = nil
        let personalURL = state.personalDictionaryURL()
        let changesURL = state.dictionaryChangesURL()
        let currentPersonalStamp = state.personalDictionaryStamp
        let currentChangesStamp = state.dictionaryChangesStamp
        #if DEBUG
            let onBefore = state.onBeforeAppGroupReload
            let onAfter = state.onAfterAppGroupReload
        #endif
        Task.detached(priority: .utility) { [weak self] in
            #if DEBUG
                if let onBefore { await onBefore() }
            #endif
            let pStamp = PersonalDictionary.modificationDate(at: personalURL)
            let loadedWords: [String]? = currentPersonalStamp != .some(pStamp)
                ? PersonalDictionary.load(from: personalURL).words : nil
            let cStamp = DictionaryChanges.modificationDate(at: changesURL)
            let loadedChanges: DictionaryChanges? = currentChangesStamp != .some(cStamp)
                ? DictionaryChanges.load(from: changesURL) : nil
            #if DEBUG
                if let onAfter { await onAfter() }
            #endif
            await MainActor.run {
                let result = AppGroupReloadResult(
                    personalStamp: pStamp,
                    loadedWords: loadedWords,
                    changesStamp: cStamp,
                    loadedChanges: loadedChanges
                )
                Self.finishAppGroupReload(state: state, controller: self, result: result)
            }
        }
    }

    private struct AppGroupReloadResult: Sendable {
        var personalStamp: Date?
        var loadedWords: [String]?
        var changesStamp: Date?
        var loadedChanges: DictionaryChanges?
    }

    @MainActor
    private static func finishAppGroupReload(
        state: BackgroundIOState,
        controller: KeyboardViewController?,
        result: AppGroupReloadResult
    ) {
        var updated = false
        if let loadedWords = result.loadedWords {
            state.personalDictionaryStamp = .some(result.personalStamp)
            for word in state.applyPersonalWords(loadedWords) {
                controller?.forgetInSession(word)
            }
            if state === Self.sharedBackgroundIO {
                Self.sharedDecoder?.decoder.setPersonalWords(loadedWords)
                Self.sharedDecoder?.decoder.refreshLearnedWords()
            }
            controller?.decoderEngine?.setPersonalWords(loadedWords)
            controller?.decoderEngine?.refreshLearnedWords()
            updated = true
        }
        if let loadedChanges = result.loadedChanges {
            state.dictionaryChangesStamp = .some(result.changesStamp)
            state.dictionaryChanges = loadedChanges
            updated = true
        }
        if updated, let controller, controller.isOnScreen {
            controller.updatePersonalization()
        }
        state.isReloadingAppGroupDictionaries = false
        if state.needsAppGroupReload {
            state.needsAppGroupReload = false
            let nextTarget = state.pendingAppGroupReloadTarget ?? controller
            state.pendingAppGroupReloadTarget = nil
            nextTarget?.reloadAppGroupDictionariesAsync()
        }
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
