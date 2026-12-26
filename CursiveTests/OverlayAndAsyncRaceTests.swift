@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Regression tests for §6.5 suggestion-bar overlay precedence and async `barWork`/`retroWork` races.
@MainActor
struct OverlayAndAsyncRaceTests {
    private static let https = "https" + "://"

    private func makeHindiHarness() throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .hi
        settings.enabledLanguages = [.hi]
        settings.letterLayout = .qwerty
        settings.setLayout(.qwerty, for: .hi)
        let data = try LexiconBuilder.build([
            .init(spelling: "नमस्ते", count: 800_000, explicitKey: "namaste"),
        ])
        let lexicon = try #require(Lexicon(data: data))
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.activeLanguage = .hi
        harness.controller.keyboardView.language = .hi
        harness.controller.keyboardView.letterLayout = .qwerty
        harness.controller.keyboardView.shiftState = .off
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    private func storeStalePredictions(_ predictions: [String], on controller: KeyboardViewController) {
        controller.barWork.store(.init(
            generation: controller.barGeneration, text: "hello ", after: "",
            predictions: predictions, typed: nil, found: nil, learnsHere: false
        ))
    }

    private func storeRetroFound(on controller: KeyboardViewController) {
        controller.retroWork.store(.init(
            original: "helo", replacement: "hello", middle: " world",
            atSentenceStart: false, generation: controller.retroGeneration
        ))
    }

    @Test func staleBarWorkCannotOverwriteForgetConfirmationOrSelectionSuggestions() throws {
        let harness = try KeyboardHarness(text: "hello ")
        let controller = harness.controller
        controller.learnedWords.addDeliberately("hello")

        controller.offerWordActions("hello")
        #expect(controller.isConfirmingForget)
        let forgetTitles = controller.suggestionBar.shownTitles
        #expect(forgetTitles.contains("Cancel"))
        storeStalePredictions(["there", "world"], on: controller)
        controller.applyBarWork()
        #expect(controller.isConfirmingForget)
        #expect(controller.suggestionBar.shownTitles == forgetTitles)

        controller.isConfirmingForget = false
        let selHarness = try KeyboardHarness(text: "about ")
        let selController = selHarness.controller
        let swiped = try #require(SwipeSuggestions(candidates: ["about", "above"], casing: .asIs))
        selController.recentSwipes = [swiped]
        try selHarness.select("about")
        let selectionTitles = selController.suggestionBar.shownTitles
        #expect(selController.selectionSuggestions != nil)
        storeStalePredictions(["there", "world"], on: selController)
        selController.applyBarWork()
        #expect(selController.selectionSuggestions != nil)
        #expect(selController.suggestionBar.shownTitles == selectionTitles)
    }

    @Test func retroactiveWorkSkipsWhenDeletingSearchingComposingOrSelected() throws {
        let checks: [(KeyboardViewController) -> Void] = [
            { $0.isDeletingWords = true },
            { $0.isHoldingBackspace = true },
            { $0.isPanelSearching = true },
            { $0.isEmojiSearching = true },
        ]
        for configure in checks {
            let harness = try KeyboardHarness(text: "helo world ")
            configure(harness.controller)
            storeRetroFound(on: harness.controller)
            harness.controller.applyRetroactiveCorrection()
            #expect(harness.text == "helo world ")
        }

        let selected = try KeyboardHarness(text: "helo world ")
        selected.field.cursor = 0
        selected.field.selectionLength = 3
        storeRetroFound(on: selected.controller)
        selected.controller.applyRetroactiveCorrection()
        #expect(selected.text == "helo world ")

        let hindi = try makeHindiHarness()
        hindi.type("namaste")
        #expect(hindi.controller.isComposingHindi)
        storeRetroFound(on: hindi.controller)
        hindi.controller.applyRetroactiveCorrection()
        #expect(hindi.text == "namaste")
    }

    @Test func retroactiveChipSkipsWithoutStickingUndoStateWhenBlockedByOverlay() throws {
        let forgetHarness = try KeyboardHarness(text: "helo world ")
        forgetHarness.controller.isConfirmingForget = true
        storeRetroFound(on: forgetHarness.controller)
        forgetHarness.controller.applyRetroactiveCorrection()
        #expect(forgetHarness.text == "hello world ")
        #expect(forgetHarness.controller.lastRetroactiveCorrection != nil)
        #expect(forgetHarness.controller.retroactiveUndoBar == nil)

        let deleteHarness = try KeyboardHarness(text: "helo world ")
        deleteHarness.controller.pendingWordDeleteUndo = "old"
        storeRetroFound(on: deleteHarness.controller)
        deleteHarness.controller.applyRetroactiveCorrection()
        #expect(deleteHarness.text == "hello world ")
        #expect(deleteHarness.controller.lastRetroactiveCorrection != nil)
        #expect(deleteHarness.controller.retroactiveUndoBar == nil)
    }

    @Test func cleanLinkChipClearsOverlayAndStaleUndoState() throws {
        let dirty = Self.https + "example.com/item?id=1&utm_source=test"
        let clean = Self.https + "example.com/item?id=1"
        let harness = try KeyboardHarness(text: dirty)
        let controller = harness.controller
        controller.typingSession.bar.showPredictions(["next", "word"])
        controller.retroactiveUndoBar = .init(original: "a", replacement: "b", tail: " ")
        controller.lastRetroactiveCorrection = controller.retroactiveUndoBar
        controller.lastCorrection = .init(original: "x", replacement: "y", separator: " ")
        controller.pendingWordDeleteUndo = "gone"
        let chips = try #require(controller.currentURLBarChips(before: dirty, after: ""))
        controller.showURLBarChips(chips)
        #expect(controller.predictions.isEmpty)
        #expect(controller.suggestionBar.shownTitles == [nil, "Clean link", nil])

        #expect(controller.suggestionBar.tapAction(at: 1))
        controller.flushBarWork()
        #expect(harness.text == clean)
        #expect(controller.retroactiveUndoBar == nil)
        #expect(controller.lastRetroactiveCorrection == nil)
        #expect(controller.lastCorrection == nil)
        #expect(controller.pendingWordDeleteUndo == nil)
        harness.tap(.backspace)
        #expect(harness.text == dirty)
    }

    @Test func privateModeWipesVisiblePairRevisionUndoChipAndCancelsPendingWork() throws {
        let harness = try KeyboardHarness(text: "I'm sorry")
        let controller = harness.controller
        let firstOrig = try #require(SwipeSuggestions(candidates: ["in"], casing: .asIs))
        let firstRev = try #require(SwipeSuggestions(candidates: ["I'm"], casing: .asIs))
        let second = try #require(SwipeSuggestions(candidates: ["sorry"], casing: .asIs))
        controller.suggestions = second
        controller.lastPairRevision = .init(
            firstOriginal: firstOrig, firstRevised: firstRev,
            secondOriginal: second, secondRevised: second
        )
        controller.showPairRevisionUndoChip(originalFirst: "in")
        #expect(controller.hasActiveUndoChip)
        #expect(controller.suggestionBar.shownTitles.contains("Undo “in”"))

        storeStalePredictions(["please"], on: controller)
        storeRetroFound(on: controller)
        controller.setPrivateMode(true)
        #expect(controller.lastPairRevision == nil)
        #expect(!controller.hasActiveUndoChip)
        #expect(!controller.suggestionBar.shownTitles.contains("Undo “in”"))
        #expect(controller.barWork.take() == nil)
        #expect(controller.retroWork.take() == nil)
    }

    @Test func holdBackspaceUndoAndAddWordDiscardPendingBarWork() throws {
        let harness = try KeyboardHarness(text: "hello world")
        let controller = harness.controller
        let first = try #require(SwipeSuggestions(candidates: ["in"], casing: .asIs))
        controller.retroactiveUndoBar = .init(original: "helo", replacement: "hello", tail: " ")
        controller.lastPairRevision = .init(
            firstOriginal: first, firstRevised: first, secondOriginal: first, secondRevised: first
        )
        controller.keyboardViewWillBeginBackspaceHold(controller.keyboardView)
        controller.recordCharacterBackspaceDeletion(count: 5)
        storeStalePredictions(["stale"], on: controller)
        controller.keyboardViewDidEndBackspaceHold(controller.keyboardView, showUndo: true)
        #expect(controller.retroactiveUndoBar == nil)
        #expect(controller.lastPairRevision == nil)
        #expect(controller.pendingWordDeleteUndo == "world")
        #expect(controller.suggestionBar.shownTitles.contains("Undo “world”"))
        #expect(controller.barWork.take() == nil)

        let addHarness = try KeyboardHarness(text: "quxfoo ")
        let addController = addHarness.controller
        storeStalePredictions(["stale"], on: addController)
        addController.addWord("quxfoo")
        #expect(addController.suggestionBar.shownTitles.contains("Added “quxfoo”"))
        #expect(addController.barWork.take() == nil)
        addController.applyBarWork()
        #expect(addController.suggestionBar.shownTitles.contains("Added “quxfoo”"))
    }
}
