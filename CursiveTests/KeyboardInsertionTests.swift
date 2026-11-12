import Foundation
import Testing

/// Typing new words in front of an existing one, with no space between (user, 2026-11-11):
/// only the text before the cursor is the word being typed.
extension KeyboardBehaviorTests {
    @Test func typingInFrontOfAWordReadsOnlyTheNewWord() throws {
        let keyboard = try KeyboardHarness(text: "the cat")
        keyboard.moveCursor(to: 4)
        keyboard.type("bi")
        #expect(keyboard.typedWord == "bi")
        keyboard.type("g ")
        #expect(keyboard.text == "the big cat")
        keyboard.type("fa")
        #expect(keyboard.typedWord == "fa")
    }

    @Test func wordsTypedInFrontOfAWordAreLearnedWithoutIt() throws {
        let keyboard = try KeyboardHarness(text: "the cat")
        keyboard.moveCursor(to: 4)
        keyboard.type("big fat ")
        keyboard.close()
        #expect(keyboard.text == "the big fat cat")
        #expect(keyboard.uses("big") == 1)
        #expect(keyboard.uses("bigcat") == 0)
        #expect(keyboard.uses("fatcat") == 0)
    }

    @Test func tappingTheTypedWordInFrontOfAWordAddsASpace() throws {
        let keyboard = try KeyboardHarness(text: "the cat")
        keyboard.moveCursor(to: 4)
        keyboard.type("big")
        keyboard.pick("big")
        #expect(keyboard.text == "the big cat")
        #expect(keyboard.uses("bigcat") == 0)
    }

    @Test func editingInsideAWordStillReadsTheWholeWord() throws {
        let keyboard = try KeyboardHarness(text: "the cat")
        try keyboard.moveCursor(after: "the c")
        keyboard.type("h")
        #expect(keyboard.typedWord == "chat")
    }

    @Test func movingTheCursorEndsTypingInFrontOfAWord() throws {
        let keyboard = try KeyboardHarness(text: "the cat")
        keyboard.moveCursor(to: 4)
        keyboard.type("b")
        #expect(keyboard.typedWord == "b")
        try keyboard.moveCursor(after: "the bc")
        keyboard.type("h")
        #expect(keyboard.typedWord == "bchat", "the cursor was put inside a word")
    }

    @Test func typingInFrontOfARecalledSwipedWordDoesntCorrectIt() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.swipe("the")
        keyboard.moveCursor(to: 0)
        keyboard.type("so ")
        keyboard.moveCursorToEnd()
        #expect(keyboard.text == "so abbott the")
        #expect(!keyboard.isTurnedDown("abbott"))
        #expect(keyboard.uses("soabbott") == 0)
    }
}
