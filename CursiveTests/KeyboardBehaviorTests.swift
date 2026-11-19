@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// End-to-end rules for what the keyboard learns, turns down and keeps from swipes, driven
/// through the real controller (`KeyboardHarness`). Each test names one rule from
/// `docs/requirements.md` → Personal dictionary and learning, so a change that breaks one
/// fails here instead of silently.
///
/// Serialized: keyboard controllers share process-wide state (the learned-words store,
/// swipe-learning counters), which each harness resets.
@MainActor
@Suite(.serialized)
struct KeyboardBehaviorTests {
    // MARK: - Learning finished words

    @Test func aFinishedWordIsLearnedOnceTheNextWordIsFinished() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello ")
        #expect(keyboard.uses("hello") == 0, "waits until the next word")
        keyboard.type("world ")
        #expect(keyboard.uses("hello") == 1)
        #expect(keyboard.uses("world") == 0)
    }

    @Test func aWordFixedBeforeTheNextWordIsNotLearned() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("helo ")
        keyboard.backspace(2)
        keyboard.type("lo world ")
        #expect(keyboard.text == "hello world ")
        #expect(keyboard.uses("helo") == 0)
        keyboard.type("we ")
        #expect(keyboard.uses("hello") == 1)
    }

    @Test func closingTheKeyboardLearnsTheLastFinishedWord() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello world ")
        keyboard.close()
        #expect(keyboard.uses("world") == 1)
    }

    @Test func sendingAMessageLearnsTheLastFinishedWord() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello world ")
        keyboard.send()
        #expect(keyboard.uses("world") == 1)
    }

    @Test func nothingIsLearnedWithLearningOff() throws {
        var settings = KeyboardHarness.testSettings
        settings.learningEnabled = false
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.type("hello world we ")
        keyboard.swipe("abbott", "about")
        keyboard.pick("about")
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    @Test func nothingIsLearnedInPrivateMode() throws {
        let keyboard = try KeyboardHarness()
        keyboard.controller.isPrivateMode = true
        keyboard.controller.updatePersonalization()
        keyboard.type("hello world we ")
        keyboard.swipe("abbott", "about")
        keyboard.pick("about")
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    @Test func privateModeDoesntEchoTypedWords() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello wo")
        #expect(keyboard.typedWord == "wo")
        keyboard.controller.setPrivateMode(true)
        #expect(keyboard.typedWord == nil, "switching private mode on clears the word being typed")
        #expect(keyboard.controller.typingSuggestions.isEmpty)
        keyboard.type("rld secr")
        #expect(keyboard.typedWord == nil)
        #expect(keyboard.controller.typingSuggestions.isEmpty)
        keyboard.type("et ")
        #expect(keyboard.controller.predictions.isEmpty)
        keyboard.controller.setPrivateMode(false)
        keyboard.type("we")
        #expect(keyboard.typedWord == "we")
    }

    @Test func aSensitiveFieldDoesntEchoTypedWords() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.isSecureTextEntry = true
        keyboard.type("hunter")
        #expect(keyboard.typedWord == nil)
        #expect(keyboard.controller.typingSuggestions.isEmpty)
    }

    @Test func nothingIsLearnedInASensitiveField() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.keyboardType = .emailAddress
        keyboard.type("hello world we ")
        keyboard.swipe("abbott", "about")
        keyboard.pick("about")
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    // MARK: - Fields that don't show their text (user report, 2026-11-16: Termius)

    // A terminal view takes what the keyboard types but never reports the screen's text back
    // (`documentContextBeforeInput` stays empty or stale), and its own toolbar's control keys
    // never reach the keyboard. Swiped words ran together into one long word, which the
    // keyboard then offered to add. While a field is blind, each swipe is its own word and
    // nothing is learned or offered.

    @Test func swipesInAFieldThatShowsNothingStaySeparateWords() throws {
        let keyboard = try KeyboardHarness()
        keyboard.hideText()
        keyboard.swipe("hello")
        keyboard.swipe("world")
        keyboard.swipe("great")
        #expect(keyboard.text == "hello world great")
        keyboard.type("zqx")
        keyboard.swipe("cat")
        #expect(keyboard.text == "hello world greatzqx cat")
        keyboard.type(" ")
        #expect(!keyboard.offersAdd)
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
    }

    @Test func typingInAFieldThatShowsNothingLearnsAndOffersNothing() throws {
        let keyboard = try KeyboardHarness()
        keyboard.hideText()
        keyboard.type("hello world zqxw ")
        #expect(keyboard.text == "hello world zqxw ")
        #expect(!keyboard.offersAdd)
        keyboard.type("we said ")
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
    }

    @Test func aFieldWithAStaleReportLearnsAndOffersNothing() throws {
        let keyboard = try KeyboardHarness()
        // The field keeps reporting the same unrelated text, whatever is typed.
        keyboard.hideText(reporting: "zqxw ")
        keyboard.swipe("hello")
        keyboard.swipe("world")
        #expect(keyboard.text == "hello world")
        keyboard.type(" we ")
        #expect(!keyboard.offersAdd, "the stale text's word isn't offered")
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
    }

    @Test func aFieldThatShowsItsTextAgainIsTrustedAgain() throws {
        let keyboard = try KeyboardHarness()
        keyboard.hideText()
        keyboard.swipe("hello")
        // The field reports its text again (the app changed it).
        keyboard.field.reportedBefore = nil
        keyboard.field.reportedAfter = nil
        keyboard.appSetsText("hi ")
        keyboard.type("hello world we ")
        #expect(keyboard.uses("hello") == 1)
        #expect(keyboard.uses("world") == 1)
    }

    @Test func aNewFieldIsTrustedAgain() throws {
        let keyboard = try KeyboardHarness()
        keyboard.hideText()
        keyboard.swipe("hello")
        keyboard.close()
        keyboard.field.reportedBefore = nil
        keyboard.field.reportedAfter = nil
        keyboard.send()
        keyboard.controller.viewWillAppear(false)
        keyboard.type("hello world we ")
        #expect(keyboard.uses("world") == 1)
    }

    @Test func textTheAppAddsToAWordIsntLearnedOrOffered() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("hello")
        // The app echoes something onto the word by itself (a control key from its toolbar).
        keyboard.appSetsText("hellozqxw")
        keyboard.swipe("world")
        keyboard.swipe("great")
        keyboard.swipe("cat")
        #expect(keyboard.text == "hellozqxw world great cat")
        keyboard.close()
        #expect(keyboard.uses("hellozqxw") == 0)
        #expect(keyboard.uses("world") == 1, "words typed after it are learned as usual")
    }

    @Test func textTheAppAddsToATypedWordIsntOffered() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hel")
        keyboard.appSetsText("helzqxw")
        keyboard.type(" ")
        #expect(!keyboard.offersAdd)
        keyboard.type("world we ")
        keyboard.close()
        #expect(keyboard.uses("helzqxw") == 0)
    }

    // MARK: - Fields that turn autocorrection off (terminals, code)

    @Test func nothingIsLearnedOrOfferedWhereAutocorrectionIsOff() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocorrectionType = .no
        keyboard.type("hello world we ")
        keyboard.swipe("abbott", "about")
        #expect(keyboard.bar == ["abbott", "about"], "swiping still works")
        keyboard.pick("about")
        keyboard.type(" zqxw ")
        #expect(!keyboard.offersAdd)
        keyboard.close()
        #expect(keyboard.learned.counts.isEmpty)
        #expect(!keyboard.isTurnedDown("abbott"))
    }

    /// User, 2026-11-17: in Termius, Ctrl then "w" showed "w" in the bar. Like the system
    /// keyboard, the bar shows nothing from the text where autocorrection is off: no echo of
    /// the word being typed, no completions, no predictions. A swipe's alternatives stay.
    @Test func theBarShowsNothingTypedWhereAutocorrectionIsOff() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.autocorrectionType = .no
        keyboard.type("w")
        #expect(keyboard.typedWord == nil)
        #expect(keyboard.controller.typingSuggestions.isEmpty)
        keyboard.type("orld ")
        #expect(keyboard.controller.predictions.isEmpty)
        keyboard.swipe("abbott", "about")
        #expect(keyboard.bar == ["abbott", "about"], "a swipe's alternatives stay")
    }

    // MARK: - Swiped words

    @Test func aKeptSwipedWordIsLearnedLikeATypedOne() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("about", "abbott")
        keyboard.swipe("the")
        #expect(keyboard.text == "about the")
        keyboard.swipe("cat")
        #expect(keyboard.uses("about") == 1)
        #expect(!keyboard.isTurnedDown("abbott"), "an alternative not taken isn't turned down")
    }

    @Test func pickingAnAlternativeLearnsItDoubleAndTurnsDownTheSwipedWord() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.pick("about")
        #expect(keyboard.text == "about")
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
        #expect(keyboard.uses("abbott") == 0)
    }

    @Test func pickingAnAlternativeLaterTakesBackTheSwipedWordsUse() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        #expect(keyboard.uses("abbott") == 1)
        try keyboard.moveCursor(after: "abbott")
        #expect(keyboard.bar == ["abbott", "about"], "going back brings the alternatives back")
        keyboard.pick("about")
        #expect(keyboard.text == "about the cat")
        #expect(keyboard.uses("abbott") == 0)
        #expect(keyboard.isTurnedDown("abbott"))
        #expect(keyboard.uses("about") == 2)
    }

    /// User report, 2026-11-18: holding backspace into whole-word deletes left a part of the
    /// last word in the bar ("di" from "did"): the bar was rebuilt from the app's report of
    /// the text, which lags behind the deletes. While deleting words the bar shows nothing.
    @Test func holdingBackspaceIntoWordDeletesLeavesNothingInTheBar() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.type("We did")
        keyboard.backspace() // the held key's first, single-letter deletes
        #expect(keyboard.text == "We di")
        #expect(keyboard.typedWord == "di")
        // Word deletes: the app still reports the text from before them.
        keyboard.hideText(reporting: "We di")
        keyboard.controller.keyboardViewDeleteWord(keyboard.controller.keyboardView)
        keyboard.controller.textDidChange(nil)
        #expect(keyboard.text == "We ")
        #expect(keyboard.typedWord == nil)
        #expect(keyboard.controller.suggestionBar.shownTitles.allSatisfy { $0 == nil })
        keyboard.controller.keyboardViewDeleteWord(keyboard.controller.keyboardView)
        keyboard.controller.textDidChange(nil)
        #expect(keyboard.text == "")
        #expect(keyboard.controller.suggestionBar.shownTitles.allSatisfy { $0 == nil })
        // The next key brings the bar back.
        keyboard.field.reportedBefore = nil
        keyboard.field.reportedAfter = nil
        keyboard.type("I")
        #expect(keyboard.typedWord == "I")
    }

    @Test func backspaceRightAfterASwipeDeletesTheWholeWord() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("the")
        keyboard.swipe("abbott", "about")
        keyboard.backspace()
        #expect(keyboard.text == "the ")
    }

    @Test func swipingTheSameWordAgainTurnsItDownAndPutsInTheRunnerUp() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.backspace()
        keyboard.swipe("abbott", "about")
        #expect(keyboard.text == "about")
        #expect(keyboard.bar.contains("abbott"), "the deleted word is still on offer")
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func swipingADifferentWordOnTheSameKeyTurnsDownTheDeletedOne() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.backspace()
        keyboard.swipe("above", "about")
        #expect(keyboard.text == "above")
        #expect(keyboard.isTurnedDown("abbott"))
    }

    @Test func swipingAWordOnAnotherKeyIsAChangeOfMind() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.backspace()
        keyboard.swipe("cat")
        #expect(keyboard.text == "cat")
        #expect(!keyboard.isTurnedDown("abbott"))
    }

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
    private func swipedAbbottTheCat() throws -> KeyboardHarness {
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
}

/// Hyphenated words (2026-11-11).
extension KeyboardBehaviorTests {
    @Test func aHyphenatedWordIsLearnedWhole() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("band-aid on ")
        #expect(keyboard.uses("band-aid") == 1)
        #expect(keyboard.uses("band") == 0)
        #expect(keyboard.uses("aid") == 0)
    }
}

/// The keyboard's own controls (2026-11-12).
extension KeyboardBehaviorTests {
    @Test func longPressingTheReadoutBringsTheSuggestionsBack() throws {
        // User report: long-pressing the debug readout didn't bring the bar back.
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        let saved = UserDefaults.standard.object(forKey: KeyboardViewController.readoutKey)
        defer { UserDefaults.standard.set(saved, forKey: KeyboardViewController.readoutKey) }
        controller.setDecoderReadoutShown(true)
        #expect(!controller.spikeLabel.isHidden)
        #expect(controller.suggestionBar.isHidden)
        // Both the settings button and the readout itself answer a long press.
        for view in [controller.spikeLabel, controller.settingsButton] as [UIView] {
            #expect(view.gestureRecognizers?.contains { $0 is UILongPressGestureRecognizer } == true)
        }
        controller.setDecoderReadoutShown(false)
        #expect(controller.spikeLabel.isHidden)
        #expect(!controller.suggestionBar.isHidden)
    }

    @Test func theHideButtonInThePanelPutsTheKeyboardAway() throws {
        let keyboard = try KeyboardHarness()
        keyboard.controller.showPanel()
        #expect(!keyboard.controller.panel.isHidden)
        keyboard.controller.panel.onAction?(.hideKeyboard)
        #expect(keyboard.controller.panel.isHidden)
        #expect(keyboard.environment.keyboardHidden)
    }

    // MARK: - Spacing at the end of a line

    @Test func returnDropsTheSpaceAddedAfterPunctuation() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello.")
        #expect(keyboard.text == "hello. ", "a space goes in after the period")
        keyboard.tap(.returnKey)
        #expect(keyboard.text == "hello.\n")
    }

    @Test func returnKeepsASpaceTypedByHand() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello ")
        keyboard.tap(.returnKey)
        #expect(keyboard.text == "hello \n")
    }

    // MARK: - Live swipe preview

    @Test func aSwipePreviewChangesNoText() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello ")
        let view = keyboard.controller.keyboardView
        keyboard.controller.keyboardView(view, previewSwipe: ["world", "word"])
        #expect(keyboard.text == "hello ")
        keyboard.controller.keyboardView(view, previewSwipe: nil)
        #expect(keyboard.text == "hello ")
        keyboard.swipe("world", "word")
        #expect(keyboard.text == "hello world")
    }

    /// Like the system keyboard, 123 and #+= go back to letters after a space; math stays.
    @Test func aSpaceOnTheSymbolLayersGoesBackToLetters() throws {
        let keyboard = try KeyboardHarness(text: "")
        let view = keyboard.controller.keyboardView
        for layer in [KeyboardLayer.numbers, .symbols, .math] {
            keyboard.tap(.switchLayer(layer))
            keyboard.tap(.space)
            #expect(view.currentLayer == (layer == .math ? .math : .letters), "\(layer)")
        }
    }
}
