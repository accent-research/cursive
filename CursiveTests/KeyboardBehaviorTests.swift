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

    /// User, 2026-11-28: "private mode should stay on until a user turns it off" (it was off
    /// again in every new keyboard).
    @Test func privateModeStaysOnUntilTurnedOff() throws {
        let keyboard = try KeyboardHarness()
        keyboard.controller.setPrivateMode(true)
        keyboard.close()
        let next = keyboard.openAnotherKeyboard()
        #expect(next.isPrivateMode)
        #expect(next.isPrivateModeOn)
        next.setPrivateMode(false)
        next.viewWillDisappear(false)
        #expect(!keyboard.openAnotherKeyboard().isPrivateMode)
    }

    /// A sensitive field's automatic private mode isn't remembered: it ends with the field.
    @Test func automaticPrivateModeIsntRemembered() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.keyboardType = .emailAddress
        keyboard.controller.textDidChange(nil)
        #expect(keyboard.controller.isPrivateModeOn)
        keyboard.close()
        keyboard.field.keyboardType = .default
        #expect(!keyboard.openAnotherKeyboard().isPrivateModeOn)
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
        #expect(keyboard.text == "hello.", "post-punctuation space is deferred until the next word")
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

    // MARK: - A selected word (user report, 2026-11-19)

    /// User report, 2026-11-19: with a whole word selected, the bar showed next-word
    /// predictions. It shows that word's replacements: a swiped word's alternatives, and
    /// tapping one replaces the selection.
    @Test func aSelectedSwipedWordShowsItsAlternatives() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.swipe("good", "food", "wood")
        keyboard.type(" ")
        keyboard.swipe("dog")
        #expect(keyboard.text == "good dog")
        try keyboard.select("good")
        let bar = keyboard.controller.suggestionBar
        #expect(bar.shownTitles.contains("good"), "the selected word, not predictions")
        #expect(bar.allTitles.contains("food"))
        keyboard.pick("food")
        #expect(keyboard.text == "food dog")
    }

    /// A selected word that wasn't swiped gets spelling suggestions.
    @Test func aSelectedTypedWordShowsCorrections() throws {
        let keyboard = try KeyboardHarness(text: "teh cat sat")
        try keyboard.select("teh")
        let bar = keyboard.controller.suggestionBar
        #expect(bar.allTitles.contains("the"))
        keyboard.pick("the")
        #expect(keyboard.text == "the cat sat")
    }
}

extension KeyboardBehaviorTests {
    @Test func privateModeShowsTheEyeNextToTheSettingsIcon() throws {
        // User report 2026-11-20: the crossed-out eye replaced the settings icon, so the menu
        // looked gone. The eye now sits beside it, on the bar's side.
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        controller.setPrivateMode(false)
        let plain = try #require(controller.settingsButton.image(for: .normal))
        controller.setPrivateMode(true)
        let both = try #require(controller.settingsButton.image(for: .normal))
        #expect(both.size.width > plain.size.width * 1.8)
        #expect(controller.settingsButton.accessibilityValue == "Private mode on")
        controller.view.frame = CGRect(x: 0, y: 0, width: 430, height: 300)
        controller.view.layoutIfNeeded()
        #expect(controller.settingsButton.bounds.width >= both.size.width)
        #expect(controller.suggestionBar.frame.maxX <= controller.settingsButton.frame.minX)
        controller.setPrivateMode(false)
        #expect(controller.settingsButton.image(for: .normal)?.size.width == plain.size.width)
    }
}

extension KeyboardBehaviorTests {
    /// 2026-11-29 (start-up timing): a sensitive field's automatic private mode still shows the
    /// eye once the keyboard is up, now that the settings button isn't set before it appears.
    @Test func aSensitiveFieldShowsTheEyeOnceTheKeyboardIsUp() throws {
        let keyboard = try KeyboardHarness()
        keyboard.close()
        keyboard.field.keyboardType = .emailAddress
        let next = keyboard.openAnotherKeyboard()
        #expect(next.settingsButton.accessibilityValue == "Private mode on")
    }

    /// 2026-11-29 (start-up timing): built with the controller's globe setting, the keys are right
    /// from the start, without a rebuild at the first layout.
    @Test func theKeysAreBuiltWithTheGlobeSetting() {
        for showGlobe in [false, true] {
            let view = KeyboardView(theme: .amber, showGlobe: showGlobe)
            let hasGlobe = view.keyViews.joined().contains { $0.spec.action == .nextKeyboard }
            #expect(hasGlobe == showGlobe)
        }
    }
}
