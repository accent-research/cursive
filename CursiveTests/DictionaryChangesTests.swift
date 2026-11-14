@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Words ranked down or turned off in the app's Built-in dictionary page (user, 2026-11-14).
@MainActor
struct DictionaryChangesTests {
    @Test func roundTripsThroughText() {
        var changes = DictionaryChanges()
        changes.set(.off, for: "aa")
        changes.set(.less, for: "AAA")
        changes.set(.less, for: "abbot")
        changes.set(nil, for: "abbot")
        let read = DictionaryChanges(text: changes.text)
        #expect(read == changes)
        #expect(read.turnedOff == ["aa"] && read.suggestedLess == ["AAA"])
        #expect(read.isTurnedOff("Aa") && !read.isTurnedOff("AAA"))
        #expect(DictionaryChanges(text: "junk\nmore\tword\nless\t\n").isEmpty)
    }

    @Test func savingNothingRemovesTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "changes-\(UUID().uuidString).txt")
        var changes = DictionaryChanges()
        changes.set(.off, for: "aa")
        try changes.save(to: url)
        #expect(DictionaryChanges.load(from: url) == changes)
        try DictionaryChanges().save(to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    private func keyboard(_ changes: [String: DictionaryChanges.Change]) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(text: "We ", settings: settings)
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        var stored = DictionaryChanges()
        for (word, change) in changes {
            stored.set(change, for: word)
        }
        KeyboardViewController.sharedDictionaryChanges = stored
        keyboard.controller.updatePersonalization()
        return keyboard
    }

    @Test func aTurnedOffWordIsNeverSwiped() throws {
        let keyboard = try keyboard(["abbott": .off])
        keyboard.swipe("abbott", "about", "abbot")
        #expect(keyboard.text == "We about")
        #expect(!keyboard.bar.contains("abbott") && !keyboard.bar.contains("Abbott"))
    }

    @Test func aTurnedOffWordIsNotOfferedOrCorrectedTo() throws {
        let keyboard = try keyboard(["hello": .off])
        keyboard.type("helo")
        #expect(!keyboard.controller.suggestionBar.shownTitles.contains("hello"))
        keyboard.tap(.space)
        #expect(keyboard.text == "We helo ")
    }

    @Test func aWordSuggestedLessIsNotCorrectedToButStillSwipeable() throws {
        let keyboard = try keyboard(["hello": .less])
        keyboard.type("helo ")
        #expect(keyboard.text == "We helo ")
        #expect(keyboard.controller.decoderEngine?.demotionPenalties["hello"] == SwipeDecoderEngine.demotedPenalty)
        keyboard.swipe("hello")
        #expect(keyboard.text == "We helo hello")
    }
}
