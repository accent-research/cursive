@testable import CursiveKeyboardKit
import Testing

struct SwipeSuggestionsTests {
    @Test func noCandidatesMeansNoSuggestions() {
        #expect(SwipeSuggestions(candidates: [], casing: .asIs) == nil)
    }

    @Test func slotsPutTheCurrentWordInTheMiddle() throws {
        let suggestions = try #require(SwipeSuggestions(candidates: ["to", "too", "top", "ti"], casing: .asIs))
        #expect(suggestions.current == "to")
        #expect(suggestions.slots == [
            .init(word: "too", isCurrent: false),
            .init(word: "to", isCurrent: true),
            .init(word: "top", isCurrent: false),
        ])
    }

    @Test func missingAlternativesLeaveSlotsEmpty() throws {
        let suggestions = try #require(SwipeSuggestions(candidates: ["hello"], casing: .asIs))
        #expect(suggestions.slots == [nil, .init(word: "hello", isCurrent: true), nil])
    }

    @Test func casingAppliesToEveryWordAndMergesDuplicates() throws {
        let capitalized = try #require(SwipeSuggestions(
            candidates: ["polish", "Polish", "plush"],
            casing: .capitalized
        ))
        #expect(capitalized.current == "Polish")
        #expect(capitalized.alternatives == ["Plush"])
        let upper = try #require(SwipeSuggestions(candidates: ["its", "it's"], casing: .upper))
        #expect(upper.current == "ITS")
        #expect(upper.alternatives == ["IT'S"])
        let asIs = try #require(SwipeSuggestions(candidates: ["john", "John"], casing: .asIs))
        #expect(asIs.alternatives == ["John"])
    }

    @Test func replacementDeletesTheCurrentWordOnly() throws {
        var suggestions = try #require(SwipeSuggestions(candidates: ["its", "it's"], casing: .asIs))
        let change = try #require(suggestions.replacement(with: "it's", textBeforeCursor: "I think its"))
        #expect(change.deleteCount == 3)
        #expect(change.insert == "it's")
        suggestions.didReplace(with: "it's")
        #expect(suggestions.slots[1] == .init(word: "it's", isCurrent: true))
        #expect(suggestions.slots[0] == .init(word: "its", isCurrent: false))
        #expect(suggestions.isStillCurrent(textBeforeCursor: "I think it's"))
    }

    @Test func noReplacementOnceTheTextMovedOn() throws {
        let suggestions = try #require(SwipeSuggestions(candidates: ["to", "too"], casing: .asIs))
        #expect(suggestions.replacement(with: "too", textBeforeCursor: "me to ") == nil)
        #expect(suggestions.replacement(with: "to", textBeforeCursor: "me to") == nil)
        #expect(!suggestions.isStillCurrent(textBeforeCursor: "me tom"))
    }

    @Test func replacementCountsCharactersNotBytes() throws {
        let suggestions = try #require(SwipeSuggestions(candidates: ["café", "cafe"], casing: .asIs))
        #expect(suggestions.replacement(with: "cafe", textBeforeCursor: "un café")?.deleteCount == 4)
    }
}
