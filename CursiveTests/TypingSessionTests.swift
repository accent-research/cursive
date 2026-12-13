@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit tests for Roadmap §2.2 (`TypingSession`, `BarState`, `FieldSnapshot`, and
/// `SettingsStatThrottle`).
@MainActor
struct TypingSessionTests {
    @Test func barStateTransitionsKeepOverlaysMutuallyExclusive() throws {
        var bar = BarState()
        let swipe = try #require(SwipeSuggestions(candidates: ["hello", "help"], casing: .asIs))
        bar.setSwipe(swipe)
        bar.isRecalled = true
        bar.recalledAfterCount = 2
        #expect(bar.suggestions == swipe)
        #expect(bar.action(for: "help") == .swipe)

        // Switching to tap-typing clears activeSwipe and recall state.
        bar.showTyping(word: "hel", tail: 1, suggestions: ["hello", "help"])
        #expect(bar.suggestions == nil)
        #expect(!bar.isRecalled)
        #expect(bar.recalledAfterCount == 0)
        #expect(bar.typedWord == "hel")
        #expect(bar.typedWordTail == 1)
        #expect(bar.action(for: "hello") == .typing(typed: "hel"))

        // Showing predictions replaces typing state cleanly.
        bar.showPredictions(["world", "there"])
        #expect(bar.typedWord == nil)
        #expect(bar.typedWordTail == 0)
        #expect(bar.typingSuggestions.isEmpty)
        #expect(bar.predictions == ["world", "there"])
        #expect(bar.action(for: "world") == .prediction)

        // Selection suggestions take precedence in action dispatch, and resetAll clears everything.
        bar.selectionSuggestions = swipe
        #expect(bar.action(for: "world") == .selection)
        bar.resetAll()
        #expect(bar == BarState())
    }

    @Test func fieldSnapshotCachesContextAndInvalidatesOnEdits() throws {
        let keyboard = try KeyboardHarness(text: "Hello ")
        let controller = keyboard.controller
        #expect(controller.cachedTextBefore == "Hello ")
        // Mutating the underlying field without notifying keeps the cached snapshot until an edit or callback.
        keyboard.field.text = "Mutated "
        keyboard.field.cursor = keyboard.field.text.count
        #expect(controller.cachedTextBefore == "Hello ")

        // textDidChange invalidates and refreshes the snapshot.
        controller.textDidChange(nil)
        #expect(controller.cachedTextBefore == "Mutated ")

        // Typing through the controller invalidates on insert/delete.
        keyboard.type("world")
        #expect(controller.cachedTextBefore == "Mutated world")
        keyboard.backspace()
        #expect(controller.cachedTextBefore == "Mutated worl")
    }

    @Test func settingsStatThrottleEnforcesHalfSecondWindowAndForce() {
        var throttle = SettingsStatThrottle()
        let first = throttle.shouldCheck(now: 10.0)
        let second = throttle.shouldCheck(now: 10.1)
        let third = throttle.shouldCheck(now: 10.49)
        let fourth = throttle.shouldCheck(now: 10.5)
        let fifth = throttle.shouldCheck(now: 10.6)
        let forced = throttle.shouldCheck(now: 10.6, force: true)
        throttle.reset()
        let afterReset = throttle.shouldCheck(now: 10.65)
        #expect(first && !second && !third && fourth && !fifth && forced && afterReset)
    }

    @Test func endSessionClearsConsolidatedTypingSessionState() throws {
        let keyboard = try KeyboardHarness(text: "We ")
        let controller = keyboard.controller
        keyboard.swipe("hello", "help")
        controller.typingSession.bar.isConfirmingForget = true
        controller.typingSession.keptOriginals.insert("helo")
        controller.typingSession.keptPairOriginals.insert("we")
        controller.typingSession.typingBeforeNextWord = true
        controller.endSession()

        #expect(controller.typingSession.bar == BarState())
        #expect(controller.typingSession.recentSwipes.isEmpty)
        #expect(controller.typingSession.swipedWords.isEmpty)
        #expect(controller.typingSession.keptOriginals.isEmpty)
        #expect(controller.typingSession.keptPairOriginals.isEmpty)
        #expect(!controller.typingSession.typingBeforeNextWord)
        #expect(controller.typingSession.ownEditContext == nil)
    }
}
