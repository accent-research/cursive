@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

extension KeyboardBehaviorTests {
    // MARK: - Fixing a swiped word by deleting back and retyping (user, 2026-11-11)

    @Test func deletingBackToASwipedWordAndRetypingPromotesIt() throws {
        let keyboard = try KeyboardHarness(settings: .defaults)
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.backspace() // the whole swiped "the"
        keyboard.backspace(7) // the space, then "abbott"
        keyboard.type("about ")
        #expect(keyboard.text == "about ")
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func deletingPartOfASwipedWordAndRetypingTheRestPromotesIt() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.backspace() // "the"
        keyboard.backspace(5) // the space and "bott"
        keyboard.type("out ")
        #expect(keyboard.text == "about ")
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func retypingRightAfterDeletingTheSwipePromotesIt() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("the")
        keyboard.swipe("abbott", "about")
        keyboard.backspace() // the whole swiped word
        keyboard.type("about ")
        #expect(keyboard.text == "the about ")
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func deletingPartOfASwipedWordAndMovingOnLearnsNothing() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.backspace()
        keyboard.backspace(4)
        keyboard.type(" ")
        #expect(keyboard.text == "abb ")
        #expect(keyboard.uses("abb") == 0)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    @Test func aSwipedWordIsOnlyTakenBackIfItWasCountedThisTime() throws {
        let keyboard = try KeyboardHarness()
        keyboard.learned.record("abbott", weight: 3)
        // Deleted before the next word: never counted, so its earlier uses stay.
        keyboard.swipe("abbott", "about")
        keyboard.backspace()
        keyboard.type("about ")
        #expect(keyboard.uses("abbott") == 3)
        // Counted once the next word was finished: that use is taken back.
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        #expect(keyboard.uses("abbott") == 4)
        try keyboard.moveCursor(after: "about abbott")
        keyboard.backspace(6)
        keyboard.type("about")
        keyboard.moveCursorToEnd()
        #expect(keyboard.uses("abbott") == 3)
    }

    // MARK: - Fixing a swiped word by typing (user, 2026-11-11)

    /// Swipes "abbott the cat" (the decoder also offered "about") and goes back into "abbott".
    func swipedAbbottTheCat() throws -> KeyboardHarness {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        try keyboard.moveCursor(after: "abbott")
        return keyboard
    }

    @Test func retypingASwipedWordLearnsTheNewWordDoubleAndTakesBackTheOld() throws {
        let keyboard = try swipedAbbottTheCat()
        keyboard.backspace(6)
        keyboard.type("about")
        keyboard.moveCursorToEnd()
        #expect(keyboard.text == "about the cat")
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.uses("abbott") == 0)
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func retypingCountsOnceTheCursorLeavesTheWord() throws {
        let keyboard = try swipedAbbottTheCat()
        keyboard.backspace(4)
        keyboard.type("out")
        #expect(keyboard.text == "about the cat")
        #expect(keyboard.uses("about") == 0, "still being edited")
        keyboard.moveCursorToEnd()
        #expect(keyboard.uses("about") == 2)
    }

    @Test func retypingCountsWhenTheKeyboardCloses() throws {
        let keyboard = try swipedAbbottTheCat()
        keyboard.backspace(4)
        keyboard.type("out")
        keyboard.close()
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func retypingWithAWordOnAnotherKeyIsARewriteNotATurnDown() throws {
        let keyboard = try swipedAbbottTheCat()
        keyboard.backspace(6)
        keyboard.type("great")
        keyboard.moveCursorToEnd()
        #expect(keyboard.text == "great the cat")
        #expect(keyboard.uses("great") == 2)
        #expect(keyboard.uses("abbott") == 0)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    @Test func onlyChangingCapitalsChangesNothing() throws {
        let keyboard = try swipedAbbottTheCat()
        keyboard.backspace(6)
        keyboard.type("Abbott")
        keyboard.moveCursorToEnd()
        #expect(keyboard.uses("abbott") == 1)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    @Test func deletingASwipedWordOutrightChangesNothing() throws {
        let keyboard = try swipedAbbottTheCat()
        keyboard.backspace(6)
        keyboard.moveCursorToEnd()
        #expect(keyboard.text == " the cat")
        #expect(keyboard.uses("abbott") == 1)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    /// A swipe with alternatives, picking an alternative in the bar, or an autocorrected word
    /// followed by a space still pre-warms `prepareContext` for the next word.
    @Test func swipingWithAlternativesAndAutocorrectPrepareNextWordContext() throws {
        guard let ngram = ContextModelTests().ngram(), let lexicon = ngram.lexicon,
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["the": -0.5], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        keyboard.swipe("we")
        keyboard.swipe("sat", "said")
        engine.flushPreparedContext()
        #expect(neural.contexts.contains(["we", "sat"]))

        neural.clearContexts()
        keyboard.pick("said")
        engine.flushPreparedContext()
        #expect(neural.contexts.contains(["we", "said"]))

        neural.clearContexts()
        keyboard.type(" teh ")
        engine.flushPreparedContext()
        #expect(keyboard.text == "we said the ")
        #expect(neural.contexts.contains(["we", "said", "the"]))
    }
}
