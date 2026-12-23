@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
@Suite(.serialized)
struct ProperNounCapitalizationTests {
    private func realKeyboard(autocorrect: Bool = true) throws -> KeyboardHarness? {
        guard let lexicon = TestModels.sharedLexicon,
              let encoder = TestModels.encoder()
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = autocorrect
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.keyboardView.padKeyWidth = nil
        keyboard.controller.decoderEngine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon, contextModel: TestModels.sharedNGram
        )
        return keyboard
    }

    @Test func singleWordProperNounRulesOnRealDictionary() throws {
        guard let lexicon = TestModels.sharedLexicon else { return }
        let user = try #require(Lexicon(data: LexiconBuilder.build(
            [.init(spelling: "Anika", count: 1)], fixedFrequency: 120
        )))
        let lexicons = [lexicon, user]
        let expected: [(String, String)] = [
            ("hampshire", "Hampshire"), ("california", "California"), ("london", "London"),
            ("paris", "Paris"), ("christmas", "Christmas"), ("monday", "Monday"),
            ("texas", "Texas"), ("virginia", "Virginia"), ("colorado", "Colorado"),
            ("english", "English"), ("german", "German"), ("boston", "Boston"),
            ("ios", "iOS"), ("iphone", "iPhone"), ("ipad", "iPad"),
            ("youtube", "YouTube"), ("github", "GitHub"), ("macos", "macOS"),
            ("anika", "Anika"),
        ]
        for (typed, want) in expected {
            #expect(Autocorrection.capitalizedProperNoun(typed, in: lexicons) == want, "\(typed)")
        }
        let excluded = [
            "may", "march", "august", "jersey", "turkey", "apple", "china", "bill", "mark", "will",
            "ok", "tv", "lol", "ni", "au", "cds", "pcs", "yolo", "teh", "rizz",
        ]
        for word in excluded {
            #expect(Autocorrection.capitalizedProperNoun(word, in: lexicons) == nil, "\(word)")
        }
    }

    @Test func multiWordProperNounPhraseMatching() {
        let cases: [(String, Autocorrection.ProperNounPhraseMatch)] = [
            ("in new hampshire", .init(original: "new hampshire", replacement: "New Hampshire")),
            ("visit new york", .init(original: "new york", replacement: "New York")),
            ("visit New York city", .init(original: "New York city", replacement: "New York City")),
            ("in rhode island", .init(original: "rhode island", replacement: "Rhode Island")),
            ("the united states", .init(original: "united states", replacement: "United States")),
            ("from north carolina", .init(original: "north carolina", replacement: "North Carolina")),
            ("in west virginia", .init(original: "west virginia", replacement: "West Virginia")),
            ("in new jersey", .init(original: "new jersey", replacement: "New Jersey")),
            ("in san francisco", .init(original: "san francisco", replacement: "San Francisco")),
            ("in st. louis", .init(original: "st. louis", replacement: "St. Louis")),
        ]
        for (input, expected) in cases {
            #expect(Autocorrection.capitalizedProperNounPhrase(ending: input) == expected, "\(input)")
        }
        let skipped = [
            "a new iphone", "a new car", "a white house", "in New Hampshire",
            "in NEW HAMPSHIRE", "renew hampshire", "single",
        ]
        for input in skipped {
            #expect(Autocorrection.capitalizedProperNounPhrase(ending: input) == nil, "\(input)")
        }
    }

    @Test func tapTypingCapitalizesProperNounsAndSupportsUndo() throws {
        guard let keyboard = try realKeyboard() else { return }
        defer { keyboard.close() }
        keyboard.type("i live in new hampshire ")
        #expect(keyboard.text == "I live in New Hampshire ")

        keyboard.tap(.backspace)
        #expect(keyboard.text == "I live in new hampshire")

        keyboard.type(" ")
        #expect(keyboard.text == "I live in new hampshire ")

        guard let pickBar = try realKeyboard() else { return }
        defer { pickBar.close() }
        pickBar.type("new hampshire ")
        #expect(pickBar.text == "New Hampshire ")
        pickBar.pick("new hampshire")
        #expect(pickBar.text == "new hampshire ")

        guard let brand = try realKeyboard() else { return }
        defer { brand.close() }
        brand.type("i got a new iphone ")
        #expect(brand.text == "I got a new iPhone ")

        guard let sentence = try realKeyboard() else { return }
        defer { sentence.close() }
        sentence.type("i live in california.")
        #expect(sentence.text == "I live in California.")

        guard let typo = try realKeyboard() else { return }
        defer { typo.close() }
        typo.type("new hampshrie ")
        #expect(typo.text == "New Hampshire ")

        guard let threeWord = try realKeyboard() else { return }
        defer { threeWord.close() }
        threeWord.type("new york city ")
        #expect(threeWord.text == "New York City ")
    }

    @Test func respectsRestrictedFieldsPrivateModeAndSetting() throws {
        guard let urlBox = try realKeyboard() else { return }
        defer { urlBox.close() }
        urlBox.field.keyboardType = .URL
        urlBox.type("new hampshire ")
        #expect(urlBox.text == "new hampshire ")

        guard let emailBox = try realKeyboard() else { return }
        defer { emailBox.close() }
        emailBox.field.keyboardType = .emailAddress
        emailBox.type("new hampshire ")
        #expect(emailBox.text == "new hampshire ")

        guard let priv = try realKeyboard() else { return }
        defer { priv.close() }
        priv.controller.setPrivateMode(true)
        priv.type("new hampshire ")
        #expect(priv.text == "new hampshire ")

        guard let off = try realKeyboard(autocorrect: false) else { return }
        defer { off.close() }
        off.type("new hampshire ")
        #expect(off.text == "new hampshire ")
    }

    @Test func swipingAndMixedModeCapitalizeProperNounPhrases() throws {
        guard let state = try realKeyboard() else { return }
        defer { state.close() }
        state.swipe("new")
        state.swipe("Hampshire")
        #expect(state.text == "New Hampshire")

        guard let rhode = try realKeyboard() else { return }
        defer { rhode.close() }
        rhode.swipe("Rhode")
        rhode.swipe("island")
        #expect(rhode.text == "Rhode Island")
        #expect(rhode.controller.suggestions?.alternatives.contains("island") == true)

        guard let usa = try realKeyboard() else { return }
        defer { usa.close() }
        usa.swipe("united")
        usa.swipe("states")
        #expect(usa.text == "United States")

        guard let tapThenSwipe = try realKeyboard() else { return }
        defer { tapThenSwipe.close() }
        tapThenSwipe.type("new ")
        tapThenSwipe.swipe("Hampshire")
        #expect(tapThenSwipe.text == "New Hampshire")

        guard let swipeThenTap = try realKeyboard() else { return }
        defer { swipeThenTap.close() }
        swipeThenTap.swipe("new")
        swipeThenTap.type(" hampshire ")
        #expect(swipeThenTap.text == "New Hampshire ")
    }

    @Test func keepingLowercaseTwiceStopsAutoCapitalizingProperNoun() throws {
        guard let keyboard = try realKeyboard() else { return }
        defer { keyboard.close() }
        keyboard.type("in hampshire ")
        #expect(keyboard.text == "in Hampshire ")
        keyboard.pick("hampshire")
        #expect(keyboard.text == "in hampshire ")
        keyboard.type("now ")
        #expect(keyboard.controller.learnedWords.keptCasings["hampshire"] == 1)

        keyboard.type("in hampshire ")
        #expect(keyboard.text == "in hampshire now in Hampshire ")
        keyboard.pick("hampshire")
        keyboard.type("again ")
        #expect(keyboard.controller.learnedWords.keptCasings["hampshire"] == 2)

        keyboard.type("in hampshire ")
        #expect(keyboard.text == "in hampshire now in hampshire again in hampshire ")
    }
}
