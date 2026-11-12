@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Retrying a swipe after deleting it, and the "Suggested less" list (user, 2026-11-11).
struct RetriedSwipeTests {
    @Test func aRetriedSwipePutsTheRunnerUpFirstAndKeepsTheOldWordOnOffer() throws {
        let swiped = try #require(SwipeSuggestions(candidates: ["Abbott", "about", "abbot"], casing: .capitalized))
        let retried = try #require(swiped.passingOverFirst())
        #expect(retried.current == "About")
        #expect(retried.alternatives == ["Abbott", "Abbot"])
    }

    @Test func noRunnerUpMeansNoChange() throws {
        let swiped = try #require(SwipeSuggestions(candidates: ["about", "About"], casing: .asIs))
        #expect(swiped.passingOverFirst() == nil)
    }

    @Test func everyPenalisedWordIsListed() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("learned-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LearnedWords(directory: directory)
        store.reject("letter", weight: LearnedWords.weakRejection)
        store.reject("Abbott")
        store.demote("fizz")
        #expect(store.rankedLower() == ["letter", "Abbott", "fizz"])
        #expect(store.suggestedLess(includingAutomatic: true) == ["fizz"])
    }
}
