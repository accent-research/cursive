@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// The word row under emoji search, in portrait (user, 2026-11-20): a swipe's other readings,
/// or words from the emoji names and keywords that finish the one being typed.
extension EmojiTests {
    @Test func completionsComeFromTheEmojiNamesMostUsedFirst() throws {
        let catalog = try Self.bundledCatalog()
        let words = catalog.completions(of: "hea")
        #expect(words.first == "heart")
        #expect(!words.contains("hea"))
        #expect(words.count <= 3)
        #expect(catalog.completions(of: "zzqx").isEmpty)
        // With earlier words, only words that still find emoji.
        for word in catalog.completions(of: "fa", after: ["red"]) {
            #expect(!catalog.search("red \(word)").isEmpty)
        }
    }

    @Test func typedLettersOfferCompletionsThatFinishTheWord() throws {
        let view = try EmojiSearchView(
            theme: .light, catalog: Self.bundledCatalog(), history: EmojiHistory(directory: freshFolder())
        )
        view.setQuery("red hea")
        #expect(view.words.first == "heart")
        view.pickWord("heart")
        #expect(view.query == "red heart ")
        #expect(view.words.isEmpty, "nothing being typed")
        view.setQuery("")
        #expect(view.words.isEmpty)
    }

    @Test func aSwipesOtherReadingsCanReplaceIt() throws {
        let view = try EmojiSearchView(
            theme: .light, catalog: Self.bundledCatalog(), history: EmojiHistory(directory: freshFolder())
        )
        view.setQuery("red")
        view.swiped(["Heart", "heat", "hear", "hurt"])
        #expect(view.query == "red heart")
        #expect(view.words == ["heat", "hear", "hurt"])
        view.pickWord("hear")
        #expect(view.query == "red hear")
        #expect(view.words == ["heart", "heat", "hurt"], "the first reading stays on offer")
    }

    @Test func theWordRowShowsInPortraitOnly() throws {
        let keyboard = try KeyboardHarness(text: "")
        let controller = keyboard.controller
        keyboard.tap(.emoji)
        controller.emojiPicker?.onSearch?()
        let search = try #require(controller.emojiSearchView)
        #expect(KeyboardViewController.showsEmojiSearchWords(isLandscape: false))
        #expect(!KeyboardViewController.showsEmojiSearchWords(isLandscape: true))
        search.showsWords = true
        #expect(search.preferredHeight == EmojiSearchView.height + KeyboardView.topBarHeight)
        search.showsWords = false
        #expect(search.preferredHeight == EmojiSearchView.height)
        // A swipe while searching offers its other readings; nothing reaches the app.
        keyboard.swipe("heart", "heat")
        #expect(search.query == "heart")
        #expect(search.words == ["heat"])
        search.pickWord("heat")
        #expect(search.query == "heat")
        #expect(keyboard.text.isEmpty)
    }
}
