import CursiveKeyboardKit
import UIKit

/// Active language selection, per-language learning store switching, and offline pack decoder
/// swapping (`RequestsOpenAccess = NO`).
extension KeyboardViewController {
    var resourceBundle: Bundle {
        #if DEBUG
            if let testBundle = testEnvironment?.resourceBundle { return testBundle }
        #endif
        return Bundle(for: KeyboardViewController.self)
    }

    var languagePacksContainerURL: URL? {
        #if DEBUG
            if let container = testEnvironment?.languagePacksContainerURL { return container }
        #endif
        return LanguagePackStore.defaultContainerURL()
    }

    var learningBaseDirectory: URL? {
        #if DEBUG
            if let directory = testEnvironment?.learningDirectory { return directory }
        #endif
        return nil
    }

    var availableLanguages: [KeyboardLanguage] {
        LanguagePackStore.availableLanguages(
            for: keyboardView.settings,
            bundle: resourceBundle,
            container: languagePacksContainerURL
        )
    }

    func resolvedActiveLanguage() -> KeyboardLanguage {
        let available = availableLanguages
        return available.contains(keyboardView.settings.primaryLanguage)
            ? keyboardView.settings.primaryLanguage
            : available[0]
    }

    func applyActiveLanguage(_ language: KeyboardLanguage) {
        let languageChanged = activeLanguage != language
        #if DEBUG
            if testEnvironment == nil {
                KeyboardKitStrings.setActiveLanguage(language)
            }
        #else
            KeyboardKitStrings.setActiveLanguage(language)
        #endif
        if languageChanged {
            discardPendingBarWork()
            finishSwipeCorrection()
            keyboardView.clearWordTaps()
            typingSession.clearTransientEditingState()
            clearSuggestions()
            activeLanguage = language
        }
        keyboardView.language = activeLanguage
        if languageChanged {
            updateSettingsButton()
            if panelIfLoaded != nil {
                updateOneHandedButton()
            }
        }
        let state = backgroundIO
        state.activeLanguage = activeLanguage
        if state.learningScope != activeLanguage.learningScopeID {
            state.switchLearningScope(
                to: activeLanguage.learningScopeID,
                directory: learningBaseDirectory,
                loadSynchronously: !usesAsyncBackgroundIO
            )
            if usesAsyncBackgroundIO {
                startLearningLoadIfNeeded()
            }
            reloadPersonalDictionaryIfChanged()
        }
        swapDecoderIfNeeded(for: activeLanguage)
    }

    func swapDecoderIfNeeded(for language: KeyboardLanguage) {
        guard decoderLanguage != language else { return }
        let shared = isTesting ? nil : Self.sharedDecoder?.decoder
        guard let existing = shared ?? decoderEngine else { return }
        guard let resources = LanguagePackStore.resolveResources(
            for: language,
            bundle: resourceBundle,
            container: languagePacksContainerURL
        ),
            let lexicon = Lexicon(contentsOf: resources.lexiconURL)
        else { return }
        let ngram = resources.ngramURL.flatMap { NGramModel(contentsOf: $0, lexicon: lexicon) }
        // Evict prior language's neural model before loading the new one (single-resident invariant),
        // including when switching to a pack without an n-gram table.
        let contextModel: (any ContextModel)?
        if let ngram {
            if let neural = Self.resolveNeuralModel(for: resources, bundle: resourceBundle) {
                contextModel = BlendedContextModel(ngram: ngram, neural: neural, weight: Self.neuralContextWeight)
            } else {
                contextModel = ngram
            }
        } else {
            Self.sharedNeuralModelCache.evict()
            contextModel = nil
        }
        let replacement = SwipeDecoderEngine(
            encoder: existing.encoder,
            lexicon: lexicon,
            contextModel: contextModel,
            reranker: existing.reranker
        )
        configurePackAttachments(on: replacement, lexicon: lexicon, resources: resources, language: language)
        decoderEngine = replacement
        decoderLanguage = language
        keyboardView.swipeDecoder = replacement
        if !isTesting {
            Self.sharedDecoder = SharedDecoder(decoder: replacement, readout: Self.loadReadout, language: language)
        }
        updatePersonalization()
    }

    private func configurePackAttachments(
        on replacement: SwipeDecoderEngine,
        lexicon: Lexicon,
        resources: LanguagePackStore.Resources,
        language: KeyboardLanguage
    ) {
        if let connURL = resources.connectionURL {
            replacement.japaneseConnectionMatrix = JapaneseConnectionMatrix(
                contentsOf: connURL, expectedEntries: lexicon.entryCount
            )
        }
        if let pairURL = resources.transliteratorURL {
            replacement.devanagariTransliterator = DevanagariPairTransliterator(contentsOf: pairURL)
        }
        let personal = Array(backgroundIO.learnedWords.personalWords)
        if !personal.isEmpty {
            replacement.setPersonalWords(personal)
        }
        let packs = DictionaryPackStore.loadEnabledLexicons(
            for: language,
            manifestURL: backgroundIO.dictionaryPacksManifestURL(),
            directoryURL: backgroundIO.dictionaryPacksDirectoryURL()
        )
        backgroundIO.dictionaryPackLexicons = packs
        if !packs.isEmpty {
            replacement.setDictionaryPackLexicons(packs)
        }
        let supplementary = backgroundIO.supplementaryLexicon.words
        if !supplementary.isEmpty {
            replacement.setSupplementaryWords(supplementary)
        }
    }

    func removeAllLanguageLearningDirectories() {
        let base = learningBaseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let manager = FileManager.default
        for scope in KeyboardLanguage.allLearningScopes {
            let dir = scope == "en"
                ? base.appending(path: "Learning")
                : base.appending(path: "Learning/\(scope)")
            try? manager.removeItem(at: dir)
        }
    }

    nonisolated static func lookupTypingSuggestions(
        typed: WordAtCursor?, engine: SwipeDecoderEngine?, lexicons: [Lexicon]?, typedContext: [String]?,
        language: KeyboardLanguage
    ) -> [String]? {
        typed.map { typed in
            let scorer: (([String]) -> [Float]?)? = typedContext.map { ctx in
                { candidates in engine?.personalizedLogProbabilities(of: candidates, after: ctx) }
            }
            return lexicons.map {
                TypingSuggestions.suggestions(
                    for: typed.word, lexicons: $0, limit: SuggestionBarView.maxSlots + 3,
                    contextScores: scorer, language: language
                )
            } ?? []
        }
    }
}
