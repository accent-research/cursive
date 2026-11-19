@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Learn word pairs (user, 2026-11-14).
@MainActor
struct LearnedPhrasesTests {
    private func store() -> LearnedPhrases {
        LearnedPhrases(directory: FileManager.default.temporaryDirectory
            .appending(path: "phrases-\(UUID().uuidString)"))
    }

    @Test func aPairCountsAfterThreeUsesAndIsSaved() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phrases-\(UUID().uuidString)")
        let phrases = LearnedPhrases(directory: directory)
        phrases.record("you", after: "See")
        phrases.record("you", after: "see")
        #expect(phrases.table.isEmpty)
        phrases.record("you", after: "see")
        #expect(phrases.table.predictions(after: ["we", "see"], limit: 3) == ["you"])
        phrases.save()
        #expect(LearnedPhrases(directory: directory).count(of: "you", after: "see") == 3)
        phrases.wipe()
        #expect(LearnedPhrases(directory: directory).pairCount == 0)
    }

    @Test func blendingLiftsTheUsersWordAndLeavesOtherContextsAlone() {
        let phrases = store()
        for _ in 0 ..< 10 {
            phrases.record("tomorrow", after: "see")
        }
        let table = phrases.table
        let model: [Float] = [-2, -6]
        let blended = table.blend(model, of: ["you", "tomorrow"], after: ["see"])
        #expect(blended[1] > blended[0], "the user's pair overtakes the model's favourite")
        #expect(blended[0] < model[0] && blended[0] > model[0] - 1, "the rest lose at most log 2")
        #expect(table.blend(model, of: ["you", "tomorrow"], after: ["meet"]) == model)
    }

    @Test func forgettingAWordDropsItsPairsAndTheCapHolds() {
        let phrases = store()
        phrases.record("you", after: "see")
        phrases.record("see", after: "to")
        phrases.forget("see")
        #expect(phrases.pairCount == 0)
        for index in 0 ... LearnedPhrases.capacity {
            let letters = String(index, radix: 26).map { Character(UnicodeScalar(($0.asciiValue ?? 97) % 26 + 97)) }
            phrases.record("word", after: "w" + String(letters))
        }
        #expect(phrases.pairCount <= LearnedPhrases.capacity)
    }

    private func keyboard(learnPhrases: Bool) throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.learnPhrases = learnPhrases
        let keyboard = try KeyboardHarness(settings: settings)
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return keyboard
    }

    @Test func typingLearnsPairsOnlyWithTheSettingOn() throws {
        for isOn in [true, false] {
            let keyboard = try keyboard(learnPhrases: isOn)
            keyboard.type("the cat sat. the cat sat. the cat sat. the dog ")
            keyboard.close()
            let phrases = KeyboardViewController.sharedLearnedPhrases
            #expect(phrases.count(of: "cat", after: "the") == (isOn ? 3 : 0))
            #expect(phrases.count(of: "the", after: "sat") == 0, "not across a sentence end")
            #expect((keyboard.controller.decoderEngine?.phraseTable.isEmpty ?? true) == !isOn)
        }
    }

    @Test func noPairsInPrivateMode() throws {
        let keyboard = try keyboard(learnPhrases: true)
        keyboard.controller.setPrivateMode(true)
        keyboard.type("the cat sat the cat sat the cat sat ")
        keyboard.close()
        #expect(KeyboardViewController.sharedLearnedPhrases.pairCount == 0)
    }
}
