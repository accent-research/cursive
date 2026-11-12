@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Coming back to the same swiped word more than once, or right after finishing it (user,
/// 2026-11-12): each change takes back exactly what the word it replaces was given (its
/// counted use, and the double weight of a pick or correction), so changing your mind leaves
/// no promotion behind.
extension KeyboardBehaviorTests {
    @Test func pickingTwiceTakesBackTheFirstPick() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about", "abbot")
        keyboard.pick("about")
        keyboard.pick("abbot")
        #expect(keyboard.text == "abbot")
        #expect(keyboard.uses("about") == 0)
        #expect(keyboard.uses("abbot") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
        #expect(keyboard.isTurnedDown("about"))
    }

    @Test func pickingTheSwipedWordBackClearsItsTurnDown() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about")
        keyboard.pick("about")
        keyboard.pick("abbott")
        #expect(keyboard.text == "abbott")
        #expect(keyboard.uses("about") == 0)
        #expect(keyboard.uses("abbott") == 2)
        #expect(!keyboard.isTurnedDown("abbott"), "picking it back cancels its turn-down")
    }

    @Test func goingBackRightAfterFinishingTakesNothingFromEarlierUses() throws {
        let keyboard = try KeyboardHarness()
        keyboard.learned.record("abbott", weight: 3)
        keyboard.swipe("abbott", "about")
        keyboard.type(" ")
        try keyboard.moveCursor(after: "abbott")
        keyboard.pick("about")
        #expect(keyboard.text == "about ")
        #expect(keyboard.uses("abbott") == 3, "this swipe's use was never counted")
        #expect(keyboard.uses("about") == 2)
    }

    @Test func pickingAgainOnASecondVisit() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about", "abbot")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        try keyboard.moveCursor(after: "abbott")
        keyboard.pick("about")
        keyboard.moveCursorToEnd()
        keyboard.swipe("sat")
        try keyboard.moveCursor(after: "about")
        #expect(keyboard.bar.first == "about", "the alternatives come back")
        keyboard.pick("abbot")
        #expect(keyboard.text == "abbot the cat sat")
        #expect(keyboard.uses("abbott") == 0)
        #expect(keyboard.uses("about") == 0)
        #expect(keyboard.uses("abbot") == 2)
    }

    @Test func retypingAgainOnASecondVisit() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about", "above")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        try keyboard.moveCursor(after: "abbott")
        keyboard.backspace(6)
        keyboard.type("about")
        keyboard.moveCursorToEnd()
        #expect(keyboard.uses("about") == 2)
        try keyboard.moveCursor(after: "about")
        #expect(keyboard.bar.first == "about", "a retyped word can be revisited")
        keyboard.backspace(5)
        keyboard.type("above")
        keyboard.moveCursorToEnd()
        #expect(keyboard.text == "above the cat")
        #expect(keyboard.uses("about") == 0)
        #expect(keyboard.uses("above") == 2)
        #expect(keyboard.isTurnedDown("about"))
    }

    @Test func retypingThenPickingOnASecondVisit() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about", "abbot")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        try keyboard.moveCursor(after: "abbott")
        keyboard.backspace(6)
        keyboard.type("about")
        keyboard.moveCursorToEnd()
        try keyboard.moveCursor(after: "about")
        keyboard.pick("abbot")
        #expect(keyboard.text == "abbot the cat")
        #expect(keyboard.uses("about") == 0)
        #expect(keyboard.uses("abbot") == 2)
    }

    @Test func aRevisitedWordThatWasCountedSinceGivesBackThatUseToo() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about", "abbot")
        keyboard.pick("about")
        keyboard.swipe("the")
        keyboard.swipe("cat") // "about" is finished and counted: 2 + 1
        #expect(keyboard.uses("about") == 3)
        try keyboard.moveCursor(after: "about")
        keyboard.pick("abbot")
        #expect(keyboard.uses("about") == 0)
        #expect(keyboard.uses("abbot") == 2)
    }

    @Test func keptSwipesFollowTheLastChange() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("abbott", "about", "abbot")
        keyboard.pick("about")
        keyboard.pick("abbot")
        keyboard.swipe("the")
        keyboard.swipe("cat")
        keyboard.close()
        #expect(keyboard.keptSwipes.sorted() == ["abbot", "cat", "the"])
    }
}
