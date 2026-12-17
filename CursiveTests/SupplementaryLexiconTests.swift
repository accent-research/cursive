@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct SupplementaryLexiconTests {
    @Test func parsesContactNamesAndTextReplacementsCleanly() {
        let parsed = SupplementaryLexicon(entries: [
            .init(userInput: "Srinivasan", documentText: "Srinivasan"),
            .init(userInput: "Alice-Bob   van  Der", documentText: "Alice-Bob   van  Der"),
            .init(userInput: "Srinivasan", documentText: "Srinivasan"),
            .init(userInput: "123", documentText: "123"),
            .init(userInput: "omw", documentText: "On my way!"),
            .init(userInput: "@@", documentText: "user@example.com"),
            .init(userInput: "", documentText: "ignored"),
        ])

        #expect(parsed.words == ["Srinivasan", "Alice-Bob", "van", "Der"])
        #expect(parsed.containsWord("Srinivasan"))
        #expect(parsed.containsWord("srinivasan"))
        #expect(parsed.replacement(forTextBeforeCursor: "hi omw")?.replacement == "On my way!")
        #expect(parsed.replacement(forTextBeforeCursor: "hi Omw")?.shortcut == "Omw")
        #expect(parsed.replacement(forTextBeforeCursor: "(omw")?.shortcut == "omw")
        #expect(parsed.replacement(forTextBeforeCursor: "@@")?.replacement == "user@example.com")
        #expect(parsed.replacement(forTextBeforeCursor: "fromw") == nil)
        #expect(parsed.replacement(forTextBeforeCursor: "foo@@") == nil)
    }

    @Test func textReplacementExpandsAndUndoesWithOneBackspace() throws {
        var settings = KeyboardSettings.defaults
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.environment.supplementaryLexicon = SupplementaryLexicon(entries: [
            .init(userInput: "omw", documentText: "On my way!"),
            .init(userInput: "brb", documentText: "be right back"),
        ])

        keyboard.type("omw ")
        #expect(keyboard.text == "On my way! ")

        keyboard.tap(.backspace)
        #expect(keyboard.text == "omw")
        #expect(keyboard.controller.keptOriginals.contains("omw"))

        keyboard.tap(.space)
        #expect(keyboard.text == "omw ")

        keyboard.type("brb.")
        #expect(keyboard.text == "omw be right back. ")

        keyboard.type("brb")
        keyboard.tap(.returnKey)
        #expect(keyboard.text == "omw be right back. be right back\n")
    }

    @Test func textReplacementRespectsSensitiveFieldsButAllowsEmailFields() throws {
        var settings = KeyboardSettings.defaults
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.environment.supplementaryLexicon = SupplementaryLexicon(entries: [
            .init(userInput: "omw", documentText: "On my way!"),
            .init(userInput: "@@", documentText: "user@example.com"),
        ])

        keyboard.field.textContentType = .password
        keyboard.type("omw ")
        #expect(keyboard.text == "omw ")

        keyboard.field.text = ""
        keyboard.field.cursor = 0
        keyboard.field.textContentType = .emailAddress
        keyboard.field.keyboardType = .emailAddress
        keyboard.type("@@ ")
        #expect(keyboard.text == "user@example.com ")
    }

    @Test func textReplacementSurfacesInBarForLetterAndSymbolShortcuts() throws {
        let keyboard = try KeyboardHarness()
        keyboard.environment.supplementaryLexicon = SupplementaryLexicon(entries: [
            .init(userInput: "omw", documentText: "On my way!"),
            .init(userInput: "@@", documentText: "user@example.com"),
        ])

        keyboard.type("omw")
        #expect(keyboard.controller.suggestionBar.shownTitles.first == "On my way!")
        keyboard.pick("On my way!")
        #expect(keyboard.text == "On my way! ")
        keyboard.tap(.backspace)
        #expect(keyboard.text == "omw")

        keyboard.field.text = ""
        keyboard.field.cursor = 0
        keyboard.controller.keptOriginals.removeAll()
        keyboard.type("@@")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("user@example.com"))
        #expect(keyboard.controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.text == "user@example.com ")
    }

    @Test func contactNamesRecognizedProtectedAndNeverPersisted() throws {
        let lexicon = try #require(Lexicon(data: LexiconBuilder.build([
            .init(spelling: "the", count: 1000),
            .init(spelling: "will", count: 1000),
            .init(spelling: "cat", count: 1000),
        ])))
        let keyboard = try KeyboardHarness(lexicon: lexicon)
        let supplementary = SupplementaryLexicon(entries: [
            .init(userInput: "Srinivasan", documentText: "Srinivasan"),
            .init(userInput: "will", documentText: "will"),
        ])
        keyboard.environment.supplementaryLexicon = supplementary
        if let engine = TestModels.engine(lexicon: lexicon) {
            engine.setSupplementaryWords(supplementary.words)
            engine.flush()
            keyboard.controller.decoderEngine = engine
            #expect(engine.supplementaryLexicon != nil)
            #expect(!LearnedWords.isKnown("will", in: engine.supplementaryLexicon))
            #expect(LearnedWords.isKnown("Srinivasan", in: engine.supplementaryLexicon))
        }

        keyboard.type("Srinivasan")
        if keyboard.controller.decoderEngine != nil {
            #expect(keyboard.controller.suggestionBar.shownTitles.contains("Srinivasan"))
            #expect(!keyboard.controller.suggestionBar.shownTitles.contains("“Srinivasan”"))
        }
        keyboard.tap(.space)
        #expect(!keyboard.controller.suggestionBar.shownTitles.contains("Add “Srinivasan”"))
        #expect(keyboard.text == "Srinivasan ")

        keyboard.learned.save(inBackground: false)
        let storeRoot = keyboard.learned.fileURL.deletingLastPathComponent().deletingLastPathComponent()
        let onDisk = LearnedWords(directory: storeRoot)
        #expect(onDisk.count(of: "Srinivasan") == 0)
    }

    @Test func asyncSupplementaryLexiconLoadPopulatesStateOffMainThread() async throws {
        let fixture = AsyncIOFixture(loadFromDisk: true)
        let gate = AsyncGate()
        fixture.state.supplementaryLexiconLoader = {
            await gate.enterAndWait()
            return [
                .init(userInput: "Zuckerberg", documentText: "Zuckerberg"),
                .init(userInput: "omw", documentText: "On my way!"),
            ]
        }
        let controller = fixture.makeController()
        controller.startSupplementaryLexiconLoadIfNeeded()
        await gate.waitUntilEntered()
        #expect(fixture.state.isLoadingSupplementaryLexicon)
        await gate.open()
        try await waitUntil {
            fixture.state.didLoadSupplementaryLexicon && !fixture.state.isLoadingSupplementaryLexicon
        }
        #expect(controller.supplementaryLexicon.containsWord("Zuckerberg"))
        #expect(controller.supplementaryLexicon.replacement(forTextBeforeCursor: "omw")?.replacement == "On my way!")
    }

    @Test func contactNameIsProtectedFromRetroactiveCorrection() throws {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        keyboard.environment.supplementaryLexicon = SupplementaryLexicon(entries: [
            .init(userInput: "Sned", documentText: "Sned"),
        ])

        keyboard.type("sned me ")
        #expect(keyboard.text == "sned me ")
    }
}
