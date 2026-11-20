@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// The emoji picker inside the keyboard (split from `EmojiTests.swift`).
extension EmojiTests {
    // MARK: In the keyboard

    @Test func theEmojiKeyOpensThePickerAndEmojiGoIntoTheText() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.type("hi ")
        keyboard.tap(.emoji)
        let picker = try #require(keyboard.controller.emojiPicker)
        #expect(!picker.isHidden)
        picker.onSelect?("😀", "😀")
        picker.onSelect?("👍🏽", "👍")
        #expect(keyboard.text == "hi 😀👍🏽")
        #expect(keyboard.controller.emojiHistory.recents == ["👍🏽", "😀"])
        picker.backspaceButton.sendActions(for: .touchDown)
        picker.backspaceButton.sendActions(for: .touchUpInside)
        #expect(keyboard.text == "hi 😀", "backspace takes the whole emoji")
        picker.onLetters?()
        #expect(keyboard.controller.emojiPicker == nil, "let go, with its bitmaps")
        #expect(picker.superview == nil)
        #expect(keyboard.controller.keyboardView.currentLayer == .letters)
    }

    /// User report, 2026-11-19: holding the picker's backspace didn't follow the key-repeat
    /// settings. It's the keyboard's own backspace repeat: the first delete at once, then
    /// characters and words at the settings' delay and rates, stopping on release.
    @Test func holdingThePickersBackspaceFollowsTheRepeatSettings() throws {
        var settings = KeyboardHarness.testSettings
        settings.keyRepeatDelay = 0.6
        let keyboard = try KeyboardHarness(text: "hello there", settings: settings)
        keyboard.tap(.emoji)
        let picker = try #require(keyboard.controller.emojiPicker)
        let view = keyboard.controller.keyboardView
        picker.backspaceButton.sendActions(for: .touchDown)
        #expect(keyboard.text == "hello ther", "the first delete comes at once")
        let timer = try #require(view.repeatTimer, "the keyboard's repeat runs")
        let wait = timer.fireDate.timeIntervalSinceNow
        #expect(abs(wait - BackspaceRepeat(settings: view.settings).firstTick) < 0.05, "after the set delay")
        picker.backspaceButton.sendActions(for: .touchUpInside)
        #expect(view.repeatTimer == nil, "letting go stops it")
        picker.backspaceButton.sendActions(for: .touchDown)
        picker.onLetters?()
        #expect(view.repeatTimer == nil, "leaving the picker stops it")
    }

    /// An emoji after a word finishes the word like punctuation, and leaves it as typed.
    @Test func anEmojiAfterAWordLeavesTheWord() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.type("hello")
        keyboard.tap(.emoji)
        keyboard.controller.emojiPicker?.onSelect?("😀", "😀")
        #expect(keyboard.text == "hello😀")
        keyboard.controller.emojiPicker?.onLetters?()
        keyboard.swipe("world")
        #expect(keyboard.text.hasSuffix("world"))
    }

    /// No recents in private mode or with learning off, like learned words.
    @Test func privateModeKeepsNoRecents() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.controller.setPrivateMode(true)
        keyboard.tap(.emoji)
        keyboard.controller.emojiPicker?.onSelect?("😀", "😀")
        #expect(keyboard.text == "😀")
        #expect(keyboard.controller.emojiHistory.recents.isEmpty)
        var settings = KeyboardHarness.testSettings
        settings.learningEnabled = false
        let off = try KeyboardHarness(text: "", settings: settings)
        off.tap(.emoji)
        off.controller.emojiPicker?.onSelect?("😀", "😀")
        #expect(off.controller.emojiHistory.recents.isEmpty)
    }

    @Test func searchingTypesIntoTheSearchNotTheApp() throws {
        let keyboard = try KeyboardHarness(text: "")
        let controller = keyboard.controller
        keyboard.tap(.emoji)
        controller.emojiPicker?.onSearch?()
        #expect(controller.isEmojiSearching)
        let search = try #require(controller.emojiSearchView)
        #expect(controller.keyboardView.currentLayer == .letters)
        keyboard.type("pizz")
        keyboard.backspace()
        keyboard.type("za")
        #expect(search.query == "pizza")
        #expect(keyboard.text.isEmpty, "nothing reached the app")
        #expect(search.results.first == "🍕")
        search.onSelect?("🍕", "🍕")
        #expect(keyboard.text == "🍕")
        #expect(controller.isEmojiSearching, "still searching, like Apple's")
        keyboard.swipe("heart")
        #expect(search.query == "pizza heart")
        controller.keyboardViewDeleteWord(controller.keyboardView)
        #expect(search.query.isEmpty)
        keyboard.tap(.returnKey)
        #expect(!controller.isEmojiSearching)
        #expect(controller.emojiPicker?.isHidden == false, "back to the picker")
        #expect(keyboard.text == "🍕")
        #expect(controller.learnedWords.wordsByStatus(lexicon: controller.lexicon).learned.isEmpty, "nothing learned")
    }

    @Test func closingTheKeyboardPutsThePickerAway() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.tap(.emoji)
        keyboard.controller.emojiPicker?.onSearch?()
        keyboard.close()
        #expect(!keyboard.controller.isEmojiSearching)
        #expect(keyboard.controller.emojiPicker == nil && keyboard.controller.emojiSearchView == nil)
    }

    /// Deleting all learned data deletes the recents and tones too.
    @Test func deletingLearnedDataForgetsRecents() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.tap(.emoji)
        keyboard.controller.emojiPicker?.onSelect?("👍🏽", "👍")
        #expect(!keyboard.controller.emojiHistory.recents.isEmpty)
        keyboard.controller.panel.onAction?(.deleteAllLearned)
        #expect(keyboard.controller.emojiHistory.recents.isEmpty)
        #expect(keyboard.controller.emojiHistory.tones.isEmpty)
    }

    /// The picker is made only when opened (keyboard memory limit).
    @Test func thePickerLoadsOnFirstUse() throws {
        let keyboard = try KeyboardHarness(text: "")
        #expect(keyboard.controller.emojiPicker == nil)
        keyboard.tap(.emoji)
        #expect(keyboard.controller.emojiPicker != nil)
    }
}
