@testable import CursiveKeyboard
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Pass #4 (`docs/decisions.md` 2027-01-02): deterministic seeded fuzzing of the unified 15-slot
/// suggestion bar (`slots 0..<15`, emphasizing scrolled slots `3..<15`) under `0..2`-step
/// `FakeTextField` proxy lag and concurrent `barWork` / `retroWork` completions.
@MainActor
@Suite(.serialized)
struct FifteenSlotBarRaceFuzzTests {
    private static let words15 = (0 ..< 15).map { "cand\($0)" }

    private func makeKeyboard() throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.autocorrectEnabled = true
        settings.learningEnabled = true
        let entries = Self.words15.enumerated().map { idx, word in
            LexiconBuilder.Word(spelling: word, count: Double(1000 - idx * 10))
        } + [
            .init(spelling: "the", count: 9000),
            .init(spelling: "and", count: 8000),
            .init(spelling: "helo", count: 10),
            .init(spelling: "hello", count: 5000),
            .init(spelling: "world", count: 4000),
        ]
        let lex = try #require(Lexicon(data: try LexiconBuilder.build(entries)))
        let keyboard = try KeyboardHarness(text: "We ", settings: settings, lexicon: lex)
        if let encoder = TestModels.encoder() {
            let neural = ContextModelTests.StandIn(
                Dictionary(uniqueKeysWithValues: Self.words15.enumerated().map { ($1, -Float($0) * 0.2) }),
                fallback: -12
            )
            let contextModel: (any ContextModel)? = ContextModelTests().ngram().map {
                BlendedContextModel(ngram: $0, neural: neural, weight: 0.7)
            }
            keyboard.controller.decoderEngine = SwipeDecoderEngine(
                encoder: encoder, lexicon: lex, contextModel: contextModel
            )
        }
        return keyboard
    }

    private func assertInvariants(on keyboard: KeyboardHarness) {
        let controller = keyboard.controller
        let bar = controller.suggestionBar
        #expect(bar.slotsInUse <= SuggestionBarView.maxSlots)
        #expect(bar.buttons.dropFirst(bar.slotsInUse).allSatisfy { $0.isHidden })
        for idx in 0 ..< SuggestionBarView.maxSlots {
            let hasWord = bar.words[idx] != nil
            let hasAction = bar.actions[idx] != nil
            #expect(!(hasWord && hasAction), "slot \(idx) holds both word and action")
        }
        #expect(keyboard.field.cursor >= 0 && keyboard.field.cursor <= keyboard.text.count)
        for (_, count) in controller.learnedWords.counts {
            #expect(count >= 0)
        }
    }

    private func tapSlot(_ index: Int, on bar: SuggestionBarView) {
        guard index < bar.slotsInUse else { return }
        if !bar.tapAction(at: index), let word = bar.words[index] {
            bar.onSelect?(word)
        }
    }

    @Test func seededFifteenSlotBarFuzzMaintainsAllInvariants() throws {
        for seed: UInt64 in 1 ... 8 {
            var rng = SplitMix64(seed: seed + 900)
            let keyboard = try makeKeyboard()
            let controller = keyboard.controller
            for _ in 0 ..< 60 {
                step(&rng, on: keyboard)
                assertInvariants(on: keyboard)
            }
            keyboard.field.lagSteps = 0
            keyboard.field.reportedBefore = nil
            controller.flushBarWork()
            assertInvariants(on: keyboard)
            controller.setPrivateMode(true)
            #expect(controller.suggestionBar.revisionPillTitle == nil)
            #expect(controller.barWork.take() == nil)
            #expect(controller.retroWork.take() == nil)
            controller.viewWillDisappear(false)
            keyboard.field.isDetached = true
            controller.endSession()
            #expect(keyboard.field.traitReadsWhileDetached == 0)
        }
    }

    private func step(_ rng: inout SplitMix64, on keyboard: KeyboardHarness) {
        let controller = keyboard.controller
        let bar = controller.suggestionBar
        let scrolledIdx = 3 + rng.nextInt(upperBound: 12)
        let action = rng.nextInt(upperBound: 10)
        switch action {
        case 0:
            controller.showSuggestions(SwipeSuggestions(candidates: Self.words15, casing: .asIs))
            tapSlot(scrolledIdx, on: bar)
        case 1:
            controller.typingSession.bar.showPredictions(Self.words15)
            bar.showPredictions(Self.words15)
            tapSlot(scrolledIdx, on: bar)
        case 2:
            controller.typingSession.bar.showTyping(word: "ca", tail: 0, suggestions: Self.words15)
            bar.showTyping("ca", suggestions: Self.words15, isKnown: false)
            tapSlot(scrolledIdx, on: bar)
        case 3:
            let correction = KeyboardViewController.LastCorrection(
                original: "teh", replacement: "the", separator: " ",
                alternatives: Array(Self.words15.prefix(13)),
                expectedBefore: keyboard.text,
                reportedAtInsert: keyboard.field.documentContextBeforeInput ?? ""
            )
            controller.lastCorrection = correction
            controller.showCorrectionBar(correction)
            keyboard.field.lagSteps = rng.nextInt(upperBound: 2)
            tapSlot(scrolledIdx, on: bar)
        case 4:
            let undo = KeyboardViewController.RetroactiveCorrection(original: "helo", replacement: "hello", tail: " ")
            _ = controller.showRetroactiveUndoChip(undo)
            controller.showAddWordBar("zzyzxword", predictions: Self.words15)
            tapSlot(rng.nextInt(upperBound: 2) == 0 ? 1 : scrolledIdx, on: bar)
        default:
            stepAsyncAndInteraction(action, scrolledIdx: scrolledIdx, rng: &rng, on: keyboard)
        }
    }

    private func stepAsyncAndInteraction(
        _ action: Int, scrolledIdx: Int, rng: inout SplitMix64, on keyboard: KeyboardHarness
    ) {
        let controller = keyboard.controller
        let bar = controller.suggestionBar
        switch action {
        case 5:
            controller.barWork.store(.init(
                generation: controller.barGeneration, text: keyboard.text, after: "",
                predictions: Self.words15, typed: nil, found: nil, learnsHere: true
            ))
            controller.applyBarWork()
        case 6:
            controller.retroWork.store(.init(
                original: "helo", replacement: "hello", middle: " ",
                atSentenceStart: false, generation: controller.retroGeneration
            ))
            controller.applyRetroactiveCorrection()
        case 7:
            let targetSlot = min(scrolledIdx, max(0, bar.slotsInUse - 1))
            if let word = bar.words[targetSlot] { controller.offerWordActions(word) }
            bar.theme = bar.theme == .dark ? .light : .dark
        case 8:
            keyboard.field.lagSteps = rng.nextInt(upperBound: 3)
            keyboard.tap(rng.nextInt(upperBound: 2) == 0 ? .space : .backspace)
        default:
            controller.flushBarWork()
        }
    }
}
