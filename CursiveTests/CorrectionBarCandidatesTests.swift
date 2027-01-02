@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Tests for runner-up candidates in the post-autocorrection bar, 1-step proxy-lag survival,
/// and preserving active `Undo “…”` revision pills alongside action chips.
@MainActor
@Suite(.serialized)
struct CorrectionBarCandidatesTests {
    private func realKeyboard(
        neuralWords: [String: Float] = ["the": -0.4, "a": -0.8, "our": -1.1]
    ) throws -> KeyboardHarness? {
        guard let ngram = ContextModelTests().ngram(),
              let lexicon = ngram.lexicon,
              let encoder = TestModels.encoder()
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(neuralWords, fallback: -12)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        return keyboard
    }

    @Test func correctionBarListsRunnerUpCandidatesAndPickingOneReplacesAndPredictsNext() throws {
        guard let keyboard = try realKeyboard() else { return }
        let candidates = ["foem", "fomr", "teh"]
        var chosenTyped: String?
        var top1 = ""
        for sample in candidates {
            let probe = try #require(try realKeyboard())
            probe.type("We \(sample) ")
            probe.controller.flushBarWork()
            if let correction = probe.controller.currentCorrection,
               probe.controller.suggestionBar.allTitles.compactMap(\.self).count >= 3
            {
                chosenTyped = sample
                top1 = correction.replacement
                break
            }
        }
        let typed = try #require(chosenTyped)
        keyboard.type("We \(typed) ")
        keyboard.controller.flushBarWork()
        let bar = keyboard.controller.suggestionBar
        #expect(bar.shownTitles[0] == typed)
        #expect(bar.shownTitles[1] == top1)
        let runnerUp = try #require(bar.shownTitles[2])
        #expect(bar.allTitles.compactMap(\.self).count >= 3)

        keyboard.pick(runnerUp)
        #expect(keyboard.text == "We \(runnerUp) ")
        #expect(keyboard.isTurnedDown(top1.lowercased()))
        #expect(keyboard.uses(runnerUp.lowercased()) >= 2)
        #expect(!keyboard.controller.predictions.isEmpty)

        // Punctuation right after picking a runner-up attaches directly without a stray space.
        let fresh = try #require(try realKeyboard())
        fresh.type("We \(typed) ")
        fresh.controller.flushBarWork()
        fresh.pick(runnerUp)
        fresh.tap(.character("."))
        #expect(fresh.text == "We \(runnerUp).")
    }

    @Test func correctionBarSurvivesOneStepProxyLagAndUndoPillSurvivesAddWordChip() throws {
        guard let keyboard = try realKeyboard() else { return }
        keyboard.type("teh")
        // Simulate XPC proxy lag where documentContextBeforeInput stays at the pre-space snapshot.
        keyboard.field.reportedBefore = "teh"
        keyboard.tap(.space)
        keyboard.controller.flushBarWork()
        #expect(keyboard.text == "the ")
        #expect(keyboard.controller.currentCorrection != nil)
        #expect(keyboard.controller.suggestionBar.shownTitles[0] == "teh")
        keyboard.tap(.backspace)
        #expect(keyboard.text == "teh")
        keyboard.field.reportedBefore = nil

        let undo = KeyboardViewController.RetroactiveCorrection(
            original: "sned", replacement: "send", tail: " me "
        )
        #expect(keyboard.controller.showRetroactiveUndoChip(undo))
        keyboard.controller.showAddWordBar("kaitlyn", predictions: ["is", "was"])
        #expect(keyboard.controller.suggestionBar.revisionPillTitle == "Undo “sned”")
        #expect(keyboard.controller.suggestionBar.shownTitles[1] == "Add “kaitlyn”")
    }

    @Test func suggestionBarScrollsUpToFifteenChoicesAcrossModes() throws {
        #expect(SuggestionBarView.maxSlots == 15)
        #expect(SwipeDecoderEngine.resultLimit == 15)
        guard let keyboard = try realKeyboard() else { return }
        let bar = keyboard.controller.suggestionBar
        let swipeWords = (0 ..< 16).map { "word\($0)" }
        keyboard.controller.keyboardView(
            keyboard.controller.keyboardView,
            didSwipe: SwipePath(points: [], width: 1, height: 1),
            candidates: swipeWords
        )
        keyboard.controller.textDidChange(nil)
        keyboard.controller.flushBarWork()
        let swipeTitles = bar.allTitles.compactMap(\.self)
        #expect(swipeTitles.count == 15)
        keyboard.pick(swipeTitles[14])
        #expect(keyboard.text == swipeTitles[14])

        keyboard.appSetsText("We ")
        #expect(keyboard.controller.predictions.count == 15)
        let predTitles = bar.allTitles.compactMap(\.self)
        #expect(predTitles.count == 15)
        keyboard.pick(predTitles[10])
        #expect(keyboard.text == "We \(predTitles[10]) ")

        keyboard.appSetsText("th")
        let typingTitles = bar.allTitles.compactMap(\.self)
        #expect(typingTitles.count == 15)
        let pickedTyping = typingTitles[10]
        keyboard.pick(pickedTyping)
        #expect(keyboard.text == "\(pickedTyping) ")

        let probe = try #require(try realKeyboard())
        for sample in ["foem", "fomr", "teh"] {
            probe.appSetsText("We \(sample)")
            probe.tap(.space)
            if probe.controller.currentCorrection != nil { break }
        }
        #expect(probe.controller.suggestionBar.allTitles.compactMap(\.self).count > 3)
    }
}
