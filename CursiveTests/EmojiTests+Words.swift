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

extension EmojiTests {
    /// User report 2026-11-20: the word row didn't scroll; it's the keyboard's own bar now,
    /// with every other reading or more completions to scroll to.
    @Test func theWordRowScrollsToMoreWords() throws {
        let view = try EmojiSearchView(
            theme: .light, catalog: Self.bundledCatalog(), history: EmojiHistory(directory: freshFolder())
        )
        view.showsWords = true
        view.swiped(["heart", "heat", "hear", "hurt", "hart"])
        #expect(view.words == ["heat", "hear", "hurt", "hart"])
        #expect(view.wordBar.allTitles.compactMap(\.self).count == 5, "the swiped word and four others")
        view.setQuery("s")
        #expect(view.words.count > 3)
        #expect(view.wordBar.allTitles.compactMap(\.self).count == view.words.count)
    }

    /// User report 2026-11-20: backspace after a swipe in emoji search took one letter off,
    /// not the swiped word as in the text.
    @Test func backspaceAfterASwipeDeletesTheSwipedWord() throws {
        let view = try EmojiSearchView(
            theme: .light, catalog: Self.bundledCatalog(), history: EmojiHistory(directory: freshFolder())
        )
        view.setQuery("red")
        view.swiped(["heart", "heat"])
        view.deleteBackward()
        #expect(view.query == "red")
        view.deleteBackward()
        #expect(view.query == "re", "then letter by letter")
        // In the keyboard too.
        let keyboard = try KeyboardHarness(text: "")
        keyboard.tap(.emoji)
        keyboard.controller.emojiPicker?.onSearch?()
        keyboard.swipe("heart", "heat")
        keyboard.tap(.backspace)
        #expect(keyboard.controller.emojiSearchView?.query == "")
    }
}
