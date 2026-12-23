@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct MultilanguageEngineTests {
    private func makeStore() throws -> UserDefaults {
        let name = "CursiveTests.ml.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        store.removePersistentDomain(forName: name)
        return store
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ml-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeLexicon(_ words: [LexiconBuilder.Word]) throws -> Lexicon {
        let data = try LexiconBuilder.build(words)
        return try #require(Lexicon(data: data))
    }

    private func writePack(
        language: KeyboardLanguage,
        words: [LexiconBuilder.Word],
        container: URL
    ) throws {
        let dir = try #require(LanguagePackStore.packDirectory(for: language, container: container))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try LexiconBuilder.build(words)
        try data.write(to: dir.appending(path: "\(language.rawValue).lexicon"), options: .atomic)
    }

    @Test func allowedLayoutsAreStrictlyFilteredPerLanguage() {
        for english in [KeyboardLanguage.enUS, .enGB, .enCA, .enAU] {
            #expect(english.allowedLayouts == [.qwerty, .dvorak, .colemak, .colemakDH, .workman, .kasroz, .clearflow])
            #expect(english.defaultLayout == .qwerty)
        }
        #expect(KeyboardLanguage.frFR.allowedLayouts == [.azerty, .bepo])
        #expect(!KeyboardLanguage.frFR.allowedLayouts.contains(.qwerty))
        #expect(!KeyboardLanguage.frFR.allowedLayouts.contains(.kasroz))
        #expect(KeyboardLanguage.de.allowedLayouts == [.qwertz, .qwertzUmlaut, .neo2, .dvorakGerman])
        #expect(!KeyboardLanguage.de.allowedLayouts.contains(.qwerty))
        #expect(KeyboardLanguage.es.allowedLayouts == [.qwertySpanish, .dvorakSpanish])
        #expect(KeyboardLanguage.frCA.allowedLayouts == [.qwerty, .azerty, .bepo])
        #expect(KeyboardLanguage.pt.allowedLayouts == [.qwerty, .nativo])
        #expect(KeyboardLanguage.it.allowedLayouts == [.qwerty, .dvorak])
        #expect(KeyboardLanguage.nl.allowedLayouts == [.qwerty, .azerty, .dvorak, .colemak])
    }

    @Test func settingsRoundTripLanguageAndPerLanguageLayouts() throws {
        var settings = KeyboardSettings()
        settings.primaryLanguage = .frFR
        settings.enabledLanguages = [.frFR, .de, .enUS, .frFR]
        settings.setLayout(.bepo, for: .frFR)
        settings.setLayout(.qwerty, for: .de) // disallowed for German → falls back to QWERTZ
        settings.setLayout(.dvorak, for: .enUS)
        #expect(settings.layout(for: .frFR) == .bepo)
        #expect(settings.layout(for: .de) == .qwertz)
        #expect(settings.layout(for: .enUS) == .dvorak)
        #expect(settings.letterLayout == .bepo)

        let store = try makeStore()
        settings.save(to: store)
        let loaded = KeyboardSettings.load(from: store)
        #expect(loaded.primaryLanguage == .frFR)
        #expect(loaded.enabledLanguages == [.frFR, .de, .enUS])
        #expect(loaded.layout(for: .frFR) == .bepo)
        #expect(loaded.layout(for: .de) == .qwertz)
        #expect(loaded.layout(for: .enUS) == .dvorak)
    }

    @Test func currencyAndPreferredAccentPopupsFollowLanguage() {
        #expect(KeyboardLayout.numbersMiddleRow(for: .enUS).contains("$"))
        #expect(KeyboardLayout.numbersMiddleRow(for: .frCA).contains("$"))
        #expect(KeyboardLayout.numbersMiddleRow(for: .enGB).contains("£"))
        for euro in [KeyboardLanguage.es, .frFR, .de, .pt, .it, .nl] {
            #expect(KeyboardLayout.numbersMiddleRow(for: euro).contains("€"))
        }
        let frE = KeyboardLayout.popupCharacters(for: "e", layer: .letters, language: .frFR)
        #expect(frE?.prefix(5) == ["3", "é", "è", "ê", "ë"])
        let enE = KeyboardLayout.popupCharacters(for: "e", layer: .letters, language: .enUS)
        #expect(enE?.prefix(2) == ["3", "è"])
        let esN = KeyboardLayout.popupCharacters(for: "n", layer: .letters, letters: .qwertySpanish, language: .es)
        #expect(esN?.first == "*")
        #expect(esN?.dropFirst().first == "ñ")
        let nTilde = KeyboardLayout.popupCharacters(for: "ñ", layer: .letters, letters: .qwertySpanish, language: .es)
        #expect(nTilde?.contains("n") == true)
    }

    @Test(.enabled(if: TestModels.encoderURL != nil))
    func accentedKeySwipeFoldingPrefersAccentedWords() throws {
        let esLexicon = try makeLexicon([
            .init(spelling: "manana", count: 100),
            .init(spelling: "mañana", count: 100),
            .init(spelling: "ano", count: 100),
            .init(spelling: "año", count: 100),
        ])
        let deLexicon = try makeLexicon([
            .init(spelling: "uber", count: 100),
            .init(spelling: "über", count: 100),
            .init(spelling: "fur", count: 100),
            .init(spelling: "für", count: 100),
        ])
        let esEngine = try #require(TestModels.engine(lexicon: esLexicon))
        let deEngine = try #require(TestModels.engine(lexicon: deLexicon))

        #expect(swipe(word: "mañana", layout: .qwertySpanish, engine: esEngine).first == "mañana")
        #expect(swipe(word: "año", layout: .qwertySpanish, engine: esEngine).first == "año")
        #expect(swipe(word: "über", layout: .qwertzUmlaut, engine: deEngine).first == "über")
        #expect(swipe(word: "für", layout: .qwertzUmlaut, engine: deEngine).first == "für")
    }

    private func swipe(word: String, layout: LetterLayout, engine: SwipeDecoderEngine) -> [String] {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.letterLayout = layout
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: layout) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let centres = word.compactMap { char in keys.first { $0.label == String(char) }?.center }
        var points: [SwipePoint] = []
        var time = 0.0
        for (a, b) in zip(centres, centres.dropFirst()) {
            for step in 0 ..< 8 {
                let tau = Double(step) / 8
                let t = tau * tau * tau * (10 - 15 * tau + 6 * tau * tau)
                points.append(SwipePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, time: time))
                time += 0.012
            }
        }
        if let last = centres.last {
            points.append(SwipePoint(x: last.x, y: last.y, time: time))
        }
        let path = SwipePath(points: points, width: Double(view.bounds.width), height: Double(view.bounds.height))
        return engine.decode(path, keys: keys, context: [])
    }

    @Test func panelLanguageDropdownShowsOnlyWithMultipleLanguages() throws {
        let panel = KeyboardPanelView(theme: .light)
        panel.frame = CGRect(x: 0, y: 0, width: 430, height: 400)
        let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)

        panel.show(.init(privateMode: false, learningEnabled: true, learnedWords: []))
        #expect(panel.numberOfSections(in: table) == 2)

        panel.show(.init(
            privateMode: false, learningEnabled: true, learnedWords: [],
            activeLanguage: .enUS, availableLanguages: [.enUS, .frFR, .de]
        ))
        #expect(panel.numberOfSections(in: table) == 3)
        let cell = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(cell.textLabel?.text == "Language")
        let button = try #require(cell.accessoryView as? UIButton)
        #expect(button.accessibilityIdentifier == "languageDropdown")
        #expect(button.menu?.children.count == 3)
        var picked: KeyboardLanguage?
        panel.onAction = {
            if case let .selectLanguage(lang) = $0 { picked = lang }
        }
        let frAction = try #require(button.menu?.children.compactMap { $0 as? UIAction }
            .first { $0.title == "French (France)" })
        frAction.performWithSender(nil, target: nil)
        #expect(picked == .frFR)
    }

    @Test func smartQuotesFollowLanguageAndEszettCapitalizes() {
        let frOpen = PunctuationSpacing.smartReplacement(
            for: "\"", after: "", dashes: true, quotes: true, language: .frFR
        )
        #expect(frOpen?.insert == "«")
        let frClose = PunctuationSpacing.smartReplacement(
            for: "\"", after: "«Bonjour", dashes: true, quotes: true, language: .frFR
        )
        #expect(frClose?.insert == "»")

        let deOpen = PunctuationSpacing.smartReplacement(
            for: "\"", after: "", dashes: true, quotes: true, language: .de
        )
        #expect(deOpen?.insert == "„")
        let deClose = PunctuationSpacing.smartReplacement(
            for: "\"", after: "„Hallo", dashes: true, quotes: true, language: .de
        )
        #expect(deClose?.insert == "“")
        #expect(PunctuationSpacing.role(of: "“", after: "„Hallo") == .closing)
        #expect(PunctuationSpacing.needsSpaceBeforeWord(after: "„Hallo“"))
        #expect(PunctuationSpacing.endsSentence("„Ende.“"))

        let harness = try? KeyboardHarness(text: "")
        harness?.controller.keyboardView.letterLayout = .neo2
        harness?.controller.keyboardView.shiftState = .once
        harness?.tap(.character("ß"))
        #expect(harness?.text == "ẞ")
    }

    @Test func nonEnglishDisablesEnglishPronounRuleAndSupportsElisions() throws {
        let frLexicon = try makeLexicon([
            .init(spelling: "arbre", count: 500),
            .init(spelling: "accord", count: 500),
            .init(spelling: "maison", count: 500),
        ])
        let deLexicon = try makeLexicon([
            .init(spelling: "Haus", count: 500),
        ])

        #expect(Autocorrection.capitalizedProperNoun("haus", in: [deLexicon], isEnglish: false) == "Haus")
        #expect(Autocorrection.capitalizedProperNoun("monday", in: [deLexicon], isEnglish: false) == nil)
        #expect(
            Autocorrection.correction(for: "l'arbre", lexicons: [frLexicon], atSentenceStart: false, language: .frFR)
                == nil
        )
        #expect(
            Autocorrection.correction(for: "l'arber", lexicons: [frLexicon], atSentenceStart: false, language: .frFR)
                == "l'arbre"
        )
        #expect(TypingSuggestions.suggestions(for: "l'arb", lexicons: [frLexicon], language: .frFR).contains("l'arbre"))
        #expect(!PunctuationSpacing.needsSpaceBeforeWord(after: "l'"))

        let itHarness = try KeyboardHarness(text: "")
        itHarness.controller.activeLanguage = .it
        itHarness.type("i libri ")
        #expect(itHarness.text == "i libri ")
    }

    @Test func controllerLanguageSwitchingScopesLayoutLearningAndWipe() throws {
        let packsDir = try makeTempDir()
        let learningDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: packsDir)
            try? FileManager.default.removeItem(at: learningDir)
        }
        try writePack(language: .enUS, words: [.init(spelling: "hello", count: 500)], container: packsDir)
        try writePack(language: .frFR, words: [.init(spelling: "bonjour", count: 500)], container: packsDir)

        var settings = KeyboardSettings()
        settings.primaryLanguage = .enUS
        settings.enabledLanguages = [.enUS, .frFR]
        let enLex = try makeLexicon([.init(spelling: "hello", count: 500)])
        let harness = try KeyboardHarness(text: "", settings: settings, lexicon: enLex)
        let env = try #require(harness.controller.testEnvironment)
        env.languagePacksContainerURL = packsDir
        env.learningDirectory = learningDir
        env.backgroundIO = BackgroundIOState(
            learnedWords: LearnedWords(directory: learningDir, scope: "en"),
            learnedPhrases: LearnedPhrases(directory: learningDir, scope: "en"),
            didLoadLearningStores: true
        )

        harness.controller.learnedWords.addDeliberately("enword")
        harness.controller.learnedWords.save()
        let enWordsURL = learningDir.appending(path: "Learning/words.json")
        #expect(FileManager.default.fileExists(atPath: enWordsURL.path))

        harness.controller.selectActiveLanguage(.frFR)
        #expect(harness.controller.activeLanguage == KeyboardLanguage.frFR)
        #expect(harness.controller.keyboardView.letterLayout == LetterLayout.azerty)
        #expect(harness.controller.learnedWords.scope == "fr")
        #expect(harness.controller.learnedWords.count(of: "enword") == 0)
        harness.controller.learnedWords.addDeliberately("frword")
        harness.controller.learnedWords.save()
        let frWordsURL = learningDir.appending(path: "Learning/fr/words.json")
        #expect(FileManager.default.fileExists(atPath: frWordsURL.path))

        harness.controller.wipeAllLearningStores()
        #expect(!FileManager.default.fileExists(atPath: enWordsURL.path))
        #expect(!FileManager.default.fileExists(atPath: frWordsURL.path))
    }

    @Test func infoPlistDeclaresMultilingualPrimaryLanguage() throws {
        let plugins = try #require(Bundle.main.builtInPlugInsURL)
        let appex = try #require(Bundle(url: plugins.appending(path: "CursiveKeyboard.appex")))
        let extensionDict = try #require(appex.infoDictionary?["NSExtension"] as? [String: Any])
        let attrs = try #require(extensionDict["NSExtensionAttributes"] as? [String: Any])
        #expect(attrs["PrimaryLanguage"] as? String == "mul")
        #expect(attrs["RequestsOpenAccess"] as? Bool == false)
    }
}

extension MultilanguageEngineTests {
    @Test func appleTemplatePunctuationTldsAndTurkishCasing() throws {
        let esNumbers = KeyboardLayout.rows(for: .numbers, showGlobe: false, language: .es)[2]
            .compactMap { if case let .character(char) = $0.action { char } else { nil } }.joined()
        #expect(esNumbers == ".,¿?¡!'")

        let caNumbers = KeyboardLayout.rows(for: .numbers, showGlobe: false, language: .ca)[2]
            .compactMap { if case let .character(char) = $0.action { char } else { nil } }.joined()
        #expect(caNumbers == ".,¿?¡!'")

        #expect(LetterLayout.azerty.rowStrings[2].contains("'"))
        #expect(KeyboardLayout.popupCharacters(for: ".com", layer: .letters, language: .es)?.first == ".es")
        #expect(KeyboardLayout.popupCharacters(for: ".com", layer: .letters, language: .tr)?.first == ".tr")

        #expect(KeyboardLanguage.tr.uppercasedCharacter("i") == "İ")
        #expect(KeyboardLanguage.tr.uppercasedCharacter("ı") == "I")
        #expect(KeyboardLanguage.de.uppercasedCharacter("ß") == "ẞ")
        #expect(LexiconFormat.key(for: "Türkiye") == LexiconFormat.key(for: "turkiye"))
        #expect(LexiconFormat.key(for: "İstanbul") == LexiconFormat.key(for: "istanbul"))
        #expect(LexiconFormat.key(for: "Iğdır") == LexiconFormat.key(for: "igdir"))
        #expect(LexiconFormat.key(for: "çalışmak") == LexiconFormat.key(for: "calismak"))
        #expect(LexiconFormat.key(for: "öğretmen") == LexiconFormat.key(for: "ogretmen"))
        #expect(LexiconFormat.key(for: "şeker") == LexiconFormat.key(for: "seker"))

        let trHarness = try KeyboardHarness(text: "")
        trHarness.controller.activeLanguage = .tr
        trHarness.controller.keyboardView.shiftState = .once
        trHarness.tap(.character("i"))
        #expect(trHarness.text == "İ")
    }

    @Test func installedPacksAppearInMenuWithoutSeparateToggle() throws {
        let packsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: packsDir) }
        try writePack(language: .tr, words: [.init(spelling: "merhaba", count: 500)], container: packsDir)

        var settings = KeyboardSettings()
        settings.primaryLanguage = .enUS
        settings.enabledLanguages = [.enUS]
        let available = LanguagePackStore.availableLanguages(for: settings, container: packsDir)
        #expect(available.contains(.tr))
        #expect(available.first == .enUS)
    }

    @Test func spanishAndCatalanOfferInvertedPunctuationOnLettersLayer() {
        #expect(
            KeyboardLayout.popupCharacters(for: "v", layer: .letters, letters: .qwertySpanish, language: .es)
                == ["?", "¿"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "b", layer: .letters, letters: .qwertySpanish, language: .es)
                == ["!", "¡"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "v", layer: .letters, letters: .dvorakSpanish, language: .es)
                == ["¿"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "x", layer: .letters, letters: .dvorakSpanish, language: .es)
                == ["?", "¿"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "b", layer: .letters, letters: .dvorakSpanish, language: .es)
                == ["!", "¡"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "v", layer: .letters, letters: .qwertySpanish, language: .ca)
                == ["?", "¿"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "v", layer: .letters, letters: .qwerty, language: .enUS)
                == ["?"]
        )
        #expect(
            KeyboardLayout.popupCharacters(for: "b", layer: .letters, letters: .qwerty, language: .enUS)
                == ["!"]
        )
    }
}
