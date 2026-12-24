import CursiveKeyboardKit
import UIKit

/// Active language selection, per-language learning store switching, and offline pack decoder
/// swapping (`RequestsOpenAccess = NO`).
extension KeyboardViewController {
    static let activeLanguageKey = "activeLanguageOverride"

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

    var settingsLanguageBasis: String {
        let settings = keyboardView.settings
        let enabled = KeyboardSettings.normalizedEnabledLanguages(
            settings.enabledLanguages,
            primary: settings.primaryLanguage
        ).map(\.rawValue).joined(separator: ",")
        return "\(settings.primaryLanguage.rawValue):\(enabled)"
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
        if let stored = keyboardDefaults.dictionary(forKey: Self.activeLanguageKey),
           let raw = stored["language"] as? String,
           let lang = KeyboardLanguage(rawValue: raw),
           available.contains(lang)
        {
            let basis = stored["basis"] as? String
            let storedPrimary = basis?.split(separator: ":").first.map(String.init)
            if basis == settingsLanguageBasis || storedPrimary == keyboardView.settings.primaryLanguage.rawValue {
                return lang
            }
        }
        return available.contains(keyboardView.settings.primaryLanguage)
            ? keyboardView.settings.primaryLanguage
            : available[0]
    }

    func selectActiveLanguage(_ language: KeyboardLanguage) {
        guard availableLanguages.contains(language) else { return }
        keyboardDefaults.set(
            ["language": language.rawValue, "basis": settingsLanguageBasis],
            forKey: Self.activeLanguageKey
        )
        applyActiveLanguage(language)
        applyLetterLayout()
        updatePersonalization()
        updatePredictions()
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
            pendingWord = nil
            lastCorrection = nil
            isComposingHangul = false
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
        guard let existing = Self.sharedDecoder?.decoder ?? decoderEngine else { return }
        guard let resources = LanguagePackStore.resolveResources(
            for: language,
            bundle: resourceBundle,
            container: languagePacksContainerURL
        ),
            let lexicon = Lexicon(contentsOf: resources.lexiconURL)
        else { return }
        let ngram = resources.ngramURL.flatMap { NGramModel(contentsOf: $0, lexicon: lexicon) }
        let contextModel: (any ContextModel)? = if resources.usesEnglishNeuralLM,
            let ngram,
            let neural = Self.sharedEnglishNeuralModel
        {
            BlendedContextModel(ngram: ngram, neural: neural, weight: Self.neuralContextWeight)
        } else {
            ngram
        }
        let replacement = SwipeDecoderEngine(
            encoder: existing.encoder,
            lexicon: lexicon,
            contextModel: contextModel
        )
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
        decoderEngine = replacement
        decoderLanguage = language
        keyboardView.swipeDecoder = replacement
        if !isTesting {
            Self.sharedDecoder = SharedDecoder(decoder: replacement, readout: Self.loadReadout, language: language)
        }
        updatePersonalization()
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
                    for: typed.word, lexicons: $0, limit: 4, contextScores: scorer, language: language
                )
            } ?? []
        }
    }
}
