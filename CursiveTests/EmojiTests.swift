@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// The emoji picker (user, 2026-11-19): the list, search, recents and skin tones, and how
/// the keyboard shows it and types from it.
@MainActor
struct EmojiTests {
    /// The keyboard's bundled list (`scripts/fetch-emoji.sh`).
    static func bundledCatalog() throws -> EmojiCatalog {
        let url = try #require(
            Bundle(for: KeyboardViewController.self).url(forResource: "Emoji", withExtension: "tsv"),
            "run scripts/fetch-emoji.sh"
        )
        return try #require(EmojiCatalog(contentsOf: url))
    }

    // MARK: The list

    @Test func theListHasEveryCategoryInAppleOrderWithSkinTones() throws {
        let catalog = try Self.bundledCatalog()
        #expect(catalog.emoji.count > 1800)
        let order = catalog.emoji.map(\.category).reduce(into: [EmojiCatalog.Category]()) { seen, category in
            if seen.last != category {
                seen.append(category)
            }
        }
        #expect(order == Array(EmojiCatalog.Category.allCases.dropFirst()), "each category once, recents excluded")
        #expect(catalog.emoji.first?.character == "😀")
        let thumbs = try #require(catalog.emoji(for: "👍"))
        #expect(thumbs.tones == ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        #expect(catalog.emoji(for: "👍🏾")?.character == "👍", "a tone finds its emoji")
        let handshake = try #require(catalog.emoji(for: "🤝"))
        #expect(handshake.tones.count == 25)
        #expect(handshake.tones[0] == "🤝🏻", "same tone for both: the one-hand form")
        #expect(handshake.tones[1] == "🫱🏻\u{200D}🫲🏼", "row: first person, column: second")
        #expect(catalog.emoji(for: "💏")?.tones.count == 25)
        #expect(catalog.emoji(for: "🏻") == nil, "bare skin tones aren't emoji of their own")
        #expect(catalog.emoji(for: "👨‍🦰") != nil, "hair styles are")
        #expect(catalog.byCategory[.flags]?.contains { $0.character == "🇺🇸" } == true)
    }

    @Test func searchFindsByNameThenKeyword() throws {
        let catalog = try Self.bundledCatalog()
        #expect(catalog.search("thumbs up").first?.character == "👍")
        #expect(catalog.search("THU").first?.character == "👍", "prefix, any case")
        #expect(catalog.search("red heart").first?.character == "❤️")
        #expect(catalog.search("pizza").first?.character == "🍕")
        let happy = catalog.search("happy").map(\.character)
        #expect(happy.contains("😀"), "by keyword")
        #expect(catalog.search("coffee").contains { $0.character == "☕" })
        let hearts = catalog.search("heart").prefix(12).map(\.character)
        #expect(hearts.contains("❤️") && !hearts.contains("💘"), "hearts before things with hearts")
        #expect(catalog.search("zzqx").isEmpty)
        #expect(catalog.search("   ").isEmpty)
        #expect(catalog.search("face", limit: 5).count == 5)
    }

    // MARK: Recents and tones

    private func freshFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "EmojiTests-\(UUID().uuidString)")
    }

    @Test func recentsPutTheLastUsedFirstWithoutRepeatsAndStayCapped() {
        let folder = freshFolder()
        let history = EmojiHistory(directory: folder)
        history.record("😀", base: "😀")
        history.record("🍕", base: "🍕")
        history.record("😀", base: "😀")
        #expect(history.recents == ["😀", "🍕"])
        for index in 0 ..< 40 {
            history.record("x\(index)", base: nil)
        }
        #expect(history.recents.count == EmojiHistory.recentLimit)
        #expect(EmojiHistory(directory: folder).recents == history.recents, "kept for next time")
        history.clear()
        #expect(history.recents.isEmpty)
        #expect(EmojiHistory(directory: folder).recents.isEmpty)
    }

    /// Kept next to the learned words, so it's out of device backups unless the user opts in.
    @Test func recentsFollowTheLearnedDataBackupSwitch() throws {
        let folder = freshFolder()
        let history = EmojiHistory(directory: folder)
        history.record("😀", base: "😀")
        func excluded() throws -> Bool? {
            // A fresh URL each time: a URL caches the values it has read.
            let learning = folder.appending(path: "Learning")
            return try learning.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        #expect(try excluded() == true)
        history.includedInBackups = true
        #expect(try excluded() == false)
    }

    @Test func aPickedSkinToneBecomesThatEmojisDefault() {
        let history = EmojiHistory(directory: freshFolder())
        #expect(history.shown("👍") == "👍")
        history.record("👍🏽", base: "👍")
        #expect(history.shown("👍") == "👍🏽")
        #expect(history.recents == ["👍🏽"])
        history.record("👍", base: "👍")
        #expect(history.shown("👍") == "👍", "picking the plain one goes back to it")
    }

    // MARK: The picker

    private func picker(recents: [String] = []) throws -> (EmojiPickerView, [(String, String)]) {
        let history = EmojiHistory(directory: freshFolder())
        for emoji in recents.reversed() {
            history.record(emoji, base: emoji)
        }
        let view = try EmojiPickerView(theme: .light, catalog: Self.bundledCatalog(), history: history)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 270)
        view.layoutIfNeeded()
        return (view, [])
    }

    @Test func thePickerShowsRecentsFirstThenEveryCategory() throws {
        let (empty, _) = try picker()
        #expect(empty.sections.map(\.category) == Array(EmojiCatalog.Category.allCases.dropFirst()))
        #expect(empty.categoryButtons[.recents]?.isEnabled == false)
        #expect(empty.rowCount == 4, "four rows, larger (user, 2026-11-19)")
        let (view, _) = try picker(recents: ["🍕", "😀"])
        #expect(view.sections.first?.category == .recents)
        #expect(view.sections.first?.emoji == ["🍕", "😀"])
        #expect(view.currentCategory == .recents)
        view.show(.flags)
        #expect(view.currentCategory == .flags)
        #expect(view.titleLabel.text == "FLAGS")
        #expect(view.grid.contentOffset.x > 0)
    }

    @Test func tappingTypesAndHoldingOffersSkinTones() throws {
        let (view, _) = try picker()
        var typed: [(String, String)] = []
        view.onSelect = { typed.append(($0, $1)) }
        let people = try #require(view.sections.firstIndex { $0.category == .people })
        view.select(at: IndexPath(item: 0, section: people))
        #expect(typed.map(\.0) == ["😀"])
        #expect(view.showTones(at: IndexPath(item: 0, section: people)) == nil, "😀 has no tones")
        let thumbs = try #require(view.sections[people].emoji.firstIndex(of: "👍"))
        let popup = try #require(view.showTones(at: IndexPath(item: thumbs, section: people)))
        #expect(popup.variants == ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        #expect(popup.frame.minY >= 0 && popup.frame.maxX <= view.bounds.width)
        popup.onChoose?("👍🏾")
        #expect(typed.last?.0 == "👍🏾" && typed.last?.1 == "👍")
        #expect(view.tonePopup == nil, "closed after choosing")
        let handshake = try #require(view.sections[people].emoji.firstIndex(of: "🤝"))
        let grid = try #require(view.showTones(at: IndexPath(item: handshake, section: people)))
        #expect(grid.rows.map(\.count) == [1, 5, 5, 5, 5, 5])
        view.dismissTones()
    }

    @Test func searchShowsRecentsUntilSomethingIsTyped() throws {
        let history = EmojiHistory(directory: freshFolder())
        history.record("👍🏽", base: "👍")
        let view = try EmojiSearchView(theme: .light, catalog: Self.bundledCatalog(), history: history)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: EmojiSearchView.height)
        view.layoutIfNeeded()
        #expect(view.results == ["👍🏽"])
        view.setQuery("thumbs")
        #expect(view.results.first == "👍🏽", "with the tone last picked")
        view.setQuery("zzqx")
        #expect(view.results.isEmpty)
        #expect(!view.emptyLabel.isHidden)
    }

    /// User, 2026-11-19: with nothing typed, search starts with the recent emoji while learning
    /// is on, and with the start of the list otherwise (or before there are any).
    @Test func searchStartsWithRecentsOnlyWhileLearning() throws {
        let history = EmojiHistory(directory: freshFolder())
        let view = try EmojiSearchView(theme: .light, catalog: Self.bundledCatalog(), history: history)
        view.setQuery("")
        #expect(view.results.first == "😀" && view.results.count == EmojiSearchView.startCount, "no recents yet")
        history.record("👍🏽", base: "👍")
        view.setQuery("")
        #expect(view.results == ["👍🏽"])
        view.usesHistory = false
        view.setQuery("")
        #expect(view.results.first == "😀", "learning off: the list, not the recents")
        view.setQuery("thumbs")
        #expect(view.results.first == "👍", "nor the remembered tone")
    }

    @Test func thePickerShowsNoRecentsWithLearningOff() throws {
        var settings = KeyboardHarness.testSettings
        settings.learningEnabled = false
        let keyboard = try KeyboardHarness(text: "", settings: settings)
        keyboard.controller.emojiHistory.record("🍕", base: "🍕")
        keyboard.tap(.emoji)
        let picker = try #require(keyboard.controller.emojiPicker)
        #expect(picker.sections.first?.category == .people)
        picker.onSearch?()
        #expect(keyboard.controller.emojiSearchView?.results.first == "😀")
    }

    /// With the system background the keyboard paints nothing, so what the picker covers is
    /// hidden instead (user, 2026-11-19).
    @Test func thePickerHidesTheKeysItCovers() throws {
        let keyboard = try KeyboardHarness(text: "")
        let controller = keyboard.controller
        keyboard.tap(.emoji)
        #expect(controller.keyboardView.isHidden && controller.topBar.isHidden)
        controller.emojiPicker?.onSearch?()
        #expect(!controller.keyboardView.isHidden, "searching types on the keys")
        #expect(controller.topBar.isHidden, "the search takes the bar's row")
        controller.emojiSearchView?.onCancel?()
        #expect(controller.keyboardView.isHidden)
        controller.emojiPicker?.onLetters?()
        #expect(!controller.keyboardView.isHidden && !controller.topBar.isHidden)
    }

    /// User report, 2026-11-19: opening the keyboard's settings from emoji search and closing
    /// them again left things in a muddle. The search row has the settings button (in line
    /// with the emoji); opening the panel ends the search and the picker first.
    @Test func settingsFromEmojiSearchCloseTheSearchFirst() throws {
        let keyboard = try KeyboardHarness(text: "")
        let controller = keyboard.controller
        keyboard.tap(.emoji)
        controller.emojiPicker?.onSearch?()
        let search = try #require(controller.emojiSearchView)
        search.settingsButton.sendActions(for: .touchUpInside)
        #expect(!controller.panel.isHidden)
        #expect(!controller.isEmojiSearching && controller.emojiPicker == nil)
        controller.panel.onAction?(.close)
        #expect(controller.panel.isHidden)
        #expect(!controller.keyboardView.isHidden && !controller.topBar.isHidden)
        #expect(controller.keyboardView.currentLayer == .letters)
        keyboard.type("hi")
        #expect(keyboard.text == "hi", "typing goes to the app again")
    }

    /// User, 2026-11-19: the picker covers the bar, so it has the settings button too, at the
    /// end of the search row.
    @Test func thePickerHasTheSettingsButton() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.tap(.emoji)
        let picker = try #require(keyboard.controller.emojiPicker)
        picker.frame = CGRect(x: 0, y: 0, width: 430, height: 270)
        picker.layoutIfNeeded()
        #expect(picker.settingsButton.image(for: .normal) != nil)
        #expect(picker.settingsButton.frame.minY == picker.searchButton.frame.minY)
        #expect(picker.settingsButton.frame.minX >= picker.searchButton.frame.maxX)
        picker.settingsButton.sendActions(for: .touchUpInside)
        #expect(!keyboard.controller.panel.isHidden && keyboard.controller.emojiPicker == nil)
    }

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
