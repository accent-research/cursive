@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Automatic correction through the real keyboard controller: a tapped typo is corrected when
/// it's finished by the space bar or by punctuation (user report 2026-11-13 that punctuation
/// didn't; the controller does, so this guards it).
@MainActor
struct AutocorrectBehaviorTests {
    private func harness() throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let harness = try KeyboardHarness(text: "We said ", settings: settings)
        let lexicon = try #require(harness.controller.lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test(arguments: [KeyAction.space, .character("."), .character(","), .character("?"), .character("!")])
    func correctsBeforeTheSeparator(_ separator: KeyAction) throws {
        let harness = try harness()
        harness.type("helo")
        harness.tap(separator)
        #expect(harness.text.hasPrefix("We said hello"), "got \\(harness.text)")
    }

    @Test func splitsALetterTappedForTheSpaceBar() throws {
        let harness = try harness()
        harness.type("hellonworld")
        harness.tap(.space)
        #expect(harness.text == "We said hello world ")
        harness.tap(.backspace) // a backspace right after puts the original back
        #expect(harness.text == "We said hellonworld")
    }

    // MARK: - A space after punctuation typed after a typed word (user, 2026-11-13)

    @Test func punctuationAfterATypedWordGetsASpace() throws {
        let harness = try harness()
        harness.type("hello")
        harness.tap(.character("."))
        #expect(harness.text == "We said hello.")
        harness.tap(.character("!")) // more punctuation attaches with deferred space still armed
        #expect(harness.text == "We said hello.!")
        harness.tap(.space) // explicit space materializes once
        #expect(harness.text == "We said hello.! ")
        harness.tap(.character("w"))
        #expect(harness.text == "We said hello.! w")
    }

    @Test func noSpaceAfterOneLetterAbbreviations() throws {
        let harness = try harness()
        harness.type("e")
        harness.tap(.character("."))
        harness.type("g")
        harness.tap(.character("."))
        #expect(harness.text == "We said e.g.")
    }

    @Test func aCorrectionBeforePunctuationIsStillUndoneByBackspace() throws {
        let harness = try harness()
        harness.type("helo")
        harness.tap(.character(","))
        #expect(harness.text == "We said hello,")
        harness.tap(.backspace)
        #expect(harness.text == "We said helo")
    }

    @Test func aLetterTappedForTheSpaceBarIsSplitWithTheContextModel() throws {
        let harness = try harness()
        harness.type("wenwere")
        harness.tap(.space)
        #expect(harness.text == "We said wenwere ", "harness dictionary has no 'were': nothing to split")
    }

    @Test func punctuationAfterASwipedWordGetsASpaceToo() throws {
        let harness = try harness()
        harness.swipe("hello")
        harness.tap(.character("."))
        harness.type("we")
        #expect(harness.text == "We said hello. We" || harness.text == "We said hello. we", "got \(harness.text)")
    }

    /// User report 2026-11-14: "spacebar" was in My added words, yet "spaxebar" wasn't
    /// corrected. A typo typed once before its word was added had been recorded as a use, and
    /// any recorded use protected a word from correction.
    @Test func aTypoTypedOnceBeforeItsWordWasAddedIsStillCorrected() throws {
        let harness = try harness()
        harness.learned.record("spaxebar") // typed and kept once, before the word was added
        harness.controller.decoderEngine?.setPersonalWords(["spacebar"])
        harness.type("spaxebar")
        harness.tap(.space)
        #expect(harness.text == "We said spacebar ")
    }

    @Test func aWordUsedEnoughToBeLearnedIsNotCorrected() throws {
        let harness = try harness()
        harness.learned.record("helo", weight: LearnedWords.newWordThreshold)
        harness.type("helo")
        harness.tap(.space)
        #expect(harness.text == "We said helo ")
    }
}

/// User report, 2026-11-22: "auto correction does not seem to apply after a period (manually
/// inserted or auto punctuation)".
extension AutocorrectBehaviorTests {
    @Test(arguments: ["helo.", "helo. ", "helo  "])
    func aTypoFinishedByAPeriodIsCorrected(_ typed: String) throws {
        let harness = try harness()
        harness.type(typed)
        #expect(harness.text.hasPrefix("We said hello."), "got \(harness.text)")
    }

    @Test(arguments: ["Fine. ", "Fine  ", "Fine."])
    func aTypoRightAfterAPeriodIsCorrected(_ sentence: String) throws {
        let harness = try harness()
        harness.type(sentence)
        harness.type("helo ")
        #expect(harness.text.lowercased().hasSuffix("hello "), "got \(harness.text)")
    }

    @Test func aTypoAfterAQuestionOrExclamationIsCorrected() throws {
        for end in ["? ", "! "] {
            let harness = try harness()
            harness.type("Fine" + end + "helo ")
            #expect(harness.text.lowercased().hasSuffix("hello "), "got \(harness.text)")
        }
    }
}

extension AutocorrectBehaviorTests {
    @Test(arguments: [". ", ".", "  "])
    func aTypoAfterASwipedSentenceIsCorrected(_ end: String) throws {
        let harness = try harness()
        harness.swipe("fine")
        harness.type(end)
        harness.type("helo ")
        #expect(harness.text.lowercased().hasSuffix("hello "), "got \(harness.text)")
    }

    @Test func aTypoAfterASwipedWordAndAPeriodIsCorrected() throws {
        let harness = try harness()
        harness.swipe("fine")
        harness.type(".")
        harness.swipe("this")
        harness.type(" helo ")
        #expect(harness.text.lowercased().hasSuffix("hello "), "got \(harness.text)")
    }
}

/// User report, 2026-11-25: "After an autocorrected word and a period is added the auto
/// injected space was not removed." The space that finished a correction now counts as the
/// keyboard's own, like one after a picked suggestion; after a word left as typed, the user's
/// space stays (the 2026-11-11 rule).
extension AutocorrectBehaviorTests {
    @Test(arguments: [KeyAction.character("."), .character(","), .character("?")])
    func punctuationAfterACorrectionTakesItsSpace(_ mark: KeyAction) throws {
        let harness = try harness()
        harness.type("helo ")
        harness.tap(mark)
        guard case let .character(char) = mark else { return }
        #expect(harness.text == "We said hello\(char)")
        harness.type("we")
        #expect(harness.text == "We said hello\(char) we")
    }

    @Test func aSecondSpaceAfterACorrectionStillMakesAPeriod() throws {
        let harness = try harness()
        harness.type("helo  ")
        #expect(harness.text == "We said hello.")
        harness.type("we")
        #expect(harness.text == "We said hello. we")
    }

    @Test func punctuationAfterAWordLeftAsTypedKeepsTheSpace() throws {
        let harness = try harness()
        harness.type("hello ")
        harness.tap(.character("."))
        #expect(harness.text == "We said hello .")
    }
}

/// User report, 2026-11-25: wrong corrections ("not mal") were learned as the user's words and
/// pairs, and then blocked the right correction. A word autocorrect put in isn't learned.
extension AutocorrectBehaviorTests {
    @Test func aWordAutocorrectPutInIsNotLearned() throws {
        let harness = try harness()
        harness.type("helo world ")
        harness.type("again ")
        #expect(harness.text == "We said hello world again ")
        #expect(harness.learned.count(of: "hello") == 0, "put in by autocorrect")
        #expect(harness.learned.count(of: "world") == 1, "typed by the user")
    }
}
