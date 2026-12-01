@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

extension KeyboardBehaviorTests {
    // MARK: - Work that finishes after the keyboard has gone (nightly UI run, 2026-12-01)

    // The bar's lookups run off the main thread and land on it later. The keyboard crashed in
    // the iPhone Duo's nightly run when one landed and read the field's autocorrection setting
    // through UIKit's proxy, which had already let go of it (`_UITextDocumentInterface
    // _textInputTraits`, EXC_BAD_ACCESS). Work that lands after the keyboard goes away is
    // dropped, and the bar's result carries what it needs from the field.

    @Test func barWorkThatLandsAfterTheKeyboardClosesDoesNotReadTheField() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("zqxw")
        // The space starts the bar's lookup; the keyboard goes away before it lands.
        keyboard.controller.keyboardView(keyboard.controller.keyboardView, didTrigger: .space)
        keyboard.controller.textDidChange(nil)
        keyboard.close()
        keyboard.field.isDetached = true
        keyboard.controller.flushBarWork()
        #expect(keyboard.field.traitReadsWhileDetached == 0)
    }

    @Test func barWorkStillOffersToAddAWordWhileTheKeyboardIsUp() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("zqxw ")
        #expect(keyboard.offersAdd)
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

    // MARK: - No spaces added in address fields (user, 2026-12-01: "Get rid of injected spaces in
    // the address bar")

    // In Safari's address bar (web search), web-address and email fields the keyboard adds no
    // space by itself: not between swiped words, not after a swiped word when a letter follows,
    // and the double space doesn't become ". ". A space goes in only when the space bar is tapped.

    private func addressField(_ type: UIKeyboardType) throws -> KeyboardHarness {
        let keyboard = try KeyboardHarness()
        keyboard.field.keyboardType = type
        keyboard.controller.textDidChange(nil)
        return keyboard
    }

    @Test(arguments: [UIKeyboardType.webSearch, .URL, .emailAddress])
    func swipedWordsInAnAddressFieldGetNoSpaceBetweenThem(type: UIKeyboardType) throws {
        let keyboard = try addressField(type)
        keyboard.swipe("hello")
        keyboard.swipe("world")
        #expect(keyboard.text == "helloworld")
    }

    @Test(arguments: [UIKeyboardType.webSearch, .URL, .emailAddress])
    func aLetterAfterASwipeInAnAddressFieldGetsNoSpace(type: UIKeyboardType) throws {
        let keyboard = try addressField(type)
        keyboard.swipe("hello")
        keyboard.type("x")
        #expect(keyboard.text == "hellox")
    }

    @Test(arguments: [UIKeyboardType.webSearch, .URL, .emailAddress])
    func aDoubleSpaceInAnAddressFieldStaysTwoSpaces(type: UIKeyboardType) throws {
        let keyboard = try addressField(type)
        keyboard.type("hello  ")
        #expect(keyboard.text == "hello  ")
    }

    @Test func theSpaceBarStillTypesASpaceInAnAddressField() throws {
        let keyboard = try addressField(.webSearch)
        keyboard.swipe("hello")
        keyboard.type(" ")
        keyboard.swipe("world")
        #expect(keyboard.text == "hello world")
    }

    @Test func ordinaryFieldsKeepTheirAutomaticSpaces() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("hello")
        keyboard.swipe("world")
        #expect(keyboard.text == "hello world")
        keyboard.type("  ")
        #expect(keyboard.text == "hello world. ")
    }
}
