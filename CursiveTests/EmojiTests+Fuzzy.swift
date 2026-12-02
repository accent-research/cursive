@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Fuzzier emoji search (user, 2026-12-01: "Is there a world in which it's fuzzier (e.g. it
/// considers likely swipe or prediction candidates in the results)?"). A word one letter off
/// still finds its emoji, after the exact matches; and a swipe searches all of its readings,
/// not only the first.
extension EmojiTests {
    @Test func aWordOneLetterOffStillFindsItsEmoji() throws {
        let catalog = try Self.bundledCatalog()
        #expect(catalog.search("hart").prefix(10).allSatisfy { $0.name.contains("heart") }, "a letter missing")
        #expect(catalog.search("pizzs").first?.character == "🍕", "a letter wrong")
        #expect(catalog.search("cofee").contains { $0.character == "☕" }, "a letter short")
        #expect(catalog.search("red haert").first?.character == "❤️", "two letters swapped")
    }

    @Test func exactMatchesStillComeFirst() throws {
        let catalog = try Self.bundledCatalog()
        #expect(catalog.search("pizza").first?.character == "🍕")
        #expect(catalog.search("thumbs up").first?.character == "👍")
        #expect(catalog.search("cat").first?.character == "🐈")
        #expect(catalog.search("zzqx").isEmpty)
    }

    @Test func shortWordsAreNotGuessedAt() throws {
        // Three letters or fewer: too many words are one letter away to guess usefully.
        let catalog = try Self.bundledCatalog()
        #expect(!catalog.search("czt").contains { $0.character == "🐱" })
    }

    @Test func aSwipeSearchesAllItsReadings() throws {
        let catalog = try Self.bundledCatalog()
        let view = EmojiSearchView(theme: .light, catalog: catalog, history: EmojiHistory(directory: freshFolder()))
        view.swiped(["Hears", "heart", "heat"])
        #expect(view.query == "hears", "the first reading is still the search's word")
        #expect(view.results.prefix(12).contains("❤️"), "the second reading's emoji show too")
        view.pickWord("heart")
        #expect(view.results == Array(catalog.search("heart").map(\.character).prefix(view.results.count)),
                "a picked reading is searched alone")
    }

    @Test func readingsAreMergedExactMatchesFirst() throws {
        let catalog = try Self.bundledCatalog()
        let merged = catalog.search(anyOf: ["zzqx", "pizza"])
        #expect(merged.first?.character == "🍕")
        #expect(catalog.search(anyOf: []).isEmpty)
    }
}
