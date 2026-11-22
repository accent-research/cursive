@testable import CursiveKeyboardKit
import Testing
import UIKit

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

    /// User, 2026-11-12: "am", "AM" and "A.M." all filled the bar.
    @Test func abbreviationSpellingsShowOnceWithTheirPeriodForm() throws {
        let amSwipe = try #require(SwipeSuggestions(candidates: ["am", "Am", "A.M.", "AM", "an"], casing: .asIs))
        #expect(amSwipe.alternatives == ["A.M.", "an"])
        let mrSwipe = try #require(SwipeSuggestions(candidates: ["Mr.", "Mr", "mr", "me"], casing: .asIs))
        #expect(mrSwipe.alternatives == ["me"])
        let usSwipe = try #require(SwipeSuggestions(candidates: ["us", "U.S.", "US", "is"], casing: .asIs))
        #expect(usSwipe.alternatives == ["U.S.", "is"])
        #expect(SwipeSuggestions.withoutAbbreviationVariants(["AM", "A.M.", "an"], shown: ["am"]) == ["A.M.", "an"])
        // Without a period form, capitalised variants stay (a name is still offered).
        let john = try #require(SwipeSuggestions(candidates: ["john", "John", "join"], casing: .asIs))
        #expect(john.alternatives == ["John", "join"])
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

    /// User, 2026-11-19: "pie" lost to "poor", "pour" and "pure" (the same shape along the
    /// top row) and three slots had no room for it. After a swipe the bar scrolls sideways to
    /// the rest of the alternatives.
    @Test @MainActor func theBarScrollsToMoreAlternativesAfterASwipe() throws {
        let swipe = try #require(SwipeSuggestions(
            candidates: ["poor", "pour", "pure", "pore", "pie", "pre", "port", "Poe"], casing: .asIs
        ))
        #expect(swipe.moreSlots.map(\.word) == ["pore", "pie", "pre", "port", "Poe"])
        let bar = SuggestionBarView(theme: .light)
        bar.frame = CGRect(x: 0, y: 0, width: 390, height: 40)
        bar.show(swipe)
        bar.layoutIfNeeded()
        #expect(bar.shownTitles == ["pour", "poor", "pure"], "at rest, as before")
        #expect(bar.allTitles.compactMap(\.self) == ["pour", "poor", "pure", "pore", "pie", "pre", "port", "Poe"])
        #expect(bar.slotWidth < 390 / 3, "the next word peeks in at the edge")
        #expect(abs(bar.scroll.contentSize.width - bar.slotWidth * 8) < 0.5)
        #expect(bar.hasMoreToTheRight && bar.layer.mask == nil, "no mask: no extra rendering pass")
        var picked: [String] = []
        bar.onSelect = { picked.append($0) }
        let pie = try #require(bar.scroll.subviews.compactMap { $0 as? UIButton }.first {
            $0.attributedTitle(for: .normal)?.string == "pie"
        })
        pie.sendActions(for: .touchUpInside)
        #expect(picked == ["pie"])
        bar.scroll.contentOffset.x = bar.scroll.contentSize.width - bar.scroll.bounds.width
        bar.layoutIfNeeded()
        #expect(!bar.hasMoreToTheRight)
        // Previews, predictions and actions keep three slots.
        bar.showPreview(swipe)
        #expect(bar.allTitles.count == 3)
        #expect(abs(bar.slotWidth - 390 / 3) < 0.5, "three slots exactly, without more")
        bar.showPredictions(["a", "b", "c", "d"])
        #expect(bar.allTitles.count == 3 && bar.scroll.contentOffset == .zero)
        bar.show(nil)
        #expect(bar.allTitles.allSatisfy { $0 == nil })
    }

    /// Picking a word scrolled to replaces the swiped word, like any other alternative.
    @Test @MainActor func aWordScrolledToReplacesTheSwipedWord() throws {
        let keyboard = try KeyboardHarness(text: "apple ")
        keyboard.swipe("poor", "pour", "pure", "pore", "pie")
        #expect(keyboard.text == "apple poor")
        #expect(keyboard.controller.suggestionBar.allTitles.contains("pie"))
        keyboard.pick("pie")
        #expect(keyboard.text == "apple pie")
    }

    /// User's screenshot, 2026-11-19: the scrolling bar's words came out frosted (iOS 26's
    /// scroll edge effects). The keyboard's scroll views have them off.
    @Test @MainActor func theKeyboardsScrollViewsHaveNoEdgeEffects() {
        guard #available(iOS 26.0, *) else { return } // iOS 18 has none
        let bar = SuggestionBarView(theme: .light)
        let picker = EmojiPickerView(theme: .light, catalog: EmojiCatalog(tsv: ""), history: EmojiHistory(
            directory: FileManager.default.temporaryDirectory.appending(path: "edge-\(UUID().uuidString)")
        ))
        for scroll in [bar.scroll, picker.grid] as [UIScrollView] {
            #expect(scroll.topEdgeEffect.isHidden && scroll.bottomEdgeEffect.isHidden)
            #expect(scroll.leftEdgeEffect.isHidden && scroll.rightEdgeEffect.isHidden)
        }
    }

    /// User report, 2026-11-19: the bar didn't scroll. Every slot is a button, which a scroll
    /// view won't take a touch from by default; a drag starting on one must scroll.
    @Test @MainActor func aDragOnASlotScrollsTheBar() {
        let bar = SuggestionBarView(theme: .light)
        #expect(bar.scroll.canCancelContentTouches && !bar.scroll.delaysContentTouches)
        #expect(bar.scroll.touchesShouldCancel(in: UIButton(type: .custom)))
    }

    /// User, 2026-11-19: the bar nudges left and back to show it scrolls, once per install,
    /// the first time a swipe has more words than slots.
    @Test @MainActor func theBarNudgesOnceToShowItScrolls() throws {
        let bar = SuggestionBarView(theme: .light)
        bar.frame = CGRect(x: 0, y: 0, width: 390, height: 40)
        var shown = 0
        bar.wantsScrollHint = true
        bar.onScrollHintShown = { shown += 1 }
        bar.show(SwipeSuggestions(candidates: ["hello", "help"], casing: .asIs))
        #expect(shown == 0, "not without more words")
        let more = try #require(SwipeSuggestions(candidates: ["poor", "pour", "pure", "pie"], casing: .asIs))
        bar.show(more)
        bar.show(more)
        #expect(shown == 1 && !bar.wantsScrollHint)
    }

    /// The keyboard remembers the hint was shown, in its own defaults.
    @Test @MainActor func theKeyboardShowsTheHintOnlyOnce() throws {
        UserDefaults.standard.removeObject(forKey: KeyboardViewController.scrollHintShownKey)
        defer { UserDefaults.standard.removeObject(forKey: KeyboardViewController.scrollHintShownKey) }
        let first = try KeyboardHarness(text: "")
        #expect(first.controller.suggestionBar.wantsScrollHint)
        first.swipe("poor", "pour", "pure", "pie")
        #expect(UserDefaults.standard.bool(forKey: KeyboardViewController.scrollHintShownKey))
        let later = try KeyboardHarness(text: "")
        #expect(!later.controller.suggestionBar.wantsScrollHint)
    }
}
