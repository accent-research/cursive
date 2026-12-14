import CursiveKeyboardKit
import UIKit

/// Defers cold-start learning-store decoding and App Group dictionary reloads off the main thread.
extension KeyboardViewController {
    /// Loads `words.json` and `phrases.json` once per process off the main thread, merging them
    /// underneath any words recorded before loading completes.
    func startLearningLoadIfNeeded() {
        #if DEBUG
            if testEnvironment != nil { return }
        #endif
        guard !Self.didLoadLearningStores, !Self.isLoadingLearningStores else { return }
        Self.isLoadingLearningStores = true
        let wipeGeneration = Self.learningWipeGeneration
        let wordsURL = Self.sharedLearnedWords.fileURL
        let phrasesURL = Self.sharedLearnedPhrases.fileURL
        Task.detached(priority: .userInitiated) { [weak self] in
            let wordsSnapshot = LearnedWords.loadSnapshot(from: wordsURL)
            let phraseCounts = LearnedPhrases.loadCounts(from: phrasesURL)
            await MainActor.run {
                Self.isLoadingLearningStores = false
                guard Self.learningWipeGeneration == wipeGeneration else { return }
                Self.didLoadLearningStores = true
                if let wordsSnapshot {
                    Self.sharedLearnedWords.mergeLoadedSnapshot(wordsSnapshot)
                }
                if let phraseCounts {
                    Self.sharedLearnedPhrases.mergeLoadedCounts(phraseCounts)
                }
                Self.sharedDecoder?.decoder.refreshLearnedWords()
                guard let self else { return }
                self.decoderEngine?.refreshLearnedWords()
                if self.isOnScreen {
                    self.updatePersonalization()
                    self.updatePredictions()
                }
            }
        }
    }

    /// Reads App Group personal-dictionary and built-in-dictionary-changes files off the main thread
    /// when their modification dates advance. Overlapping requests coalesce.
    func reloadAppGroupDictionariesAsync() {
        #if DEBUG
            if testEnvironment != nil { return }
        #endif
        if Self.isReloadingAppGroupDictionaries {
            Self.needsAppGroupReload = true
            return
        }
        Self.isReloadingAppGroupDictionaries = true
        Self.needsAppGroupReload = false
        let currentPersonalStamp = personalDictionaryStamp
        let currentChangesStamp = Self.sharedDictionaryChangesStamp
        Task.detached(priority: .utility) { [weak self] in
            let pStamp = PersonalDictionary.modificationDate()
            let loadedWords: [String]? = currentPersonalStamp != .some(pStamp)
                ? PersonalDictionary.load().words : nil
            let cStamp = DictionaryChanges.modificationDate()
            let loadedChanges: DictionaryChanges? = currentChangesStamp != .some(cStamp)
                ? DictionaryChanges.load() : nil
            await MainActor.run {
                var updated = false
                if let loadedWords {
                    Self.sharedPersonalDictionaryStamp = .some(pStamp)
                    Self.applySharedPersonalWords(loadedWords)
                    Self.sharedDecoder?.decoder.setPersonalWords(loadedWords)
                    Self.sharedDecoder?.decoder.refreshLearnedWords()
                    self?.decoderEngine?.setPersonalWords(loadedWords)
                    self?.decoderEngine?.refreshLearnedWords()
                    updated = true
                }
                if let loadedChanges {
                    Self.sharedDictionaryChangesStamp = .some(cStamp)
                    Self.sharedDictionaryChanges = loadedChanges
                    updated = true
                }
                if updated, let self, self.isOnScreen {
                    self.updatePersonalization()
                }
                Self.isReloadingAppGroupDictionaries = false
                if Self.needsAppGroupReload {
                    self?.reloadAppGroupDictionariesAsync()
                }
            }
        }
    }

    private static func applySharedPersonalWords(_ words: [String]) {
        sharedLearnedWords.personalWords = Set(words)
        for word in sharedLearnedWords.notePersonalWords(words, inBackground: true) {
            sharedLearnedPhrases.forget(word)
        }
        sharedLearnedPhrases.save(inBackground: true)
    }

    func reloadAppGroupDictionariesForTests() {
        let cStamp = DictionaryChanges.modificationDate()
        if Self.sharedDictionaryChangesStamp != .some(cStamp) {
            Self.sharedDictionaryChangesStamp = .some(cStamp)
            Self.sharedDictionaryChanges = DictionaryChanges.load()
            updatePersonalization()
        }
        let stamp = PersonalDictionary.modificationDate()
        guard personalDictionaryStamp != .some(stamp) else { return }
        personalDictionaryStamp = .some(stamp)
        let words = PersonalDictionary.load().words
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
