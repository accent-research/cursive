@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit and controller tests for `T1.5`: recallable tapped-turn history (`tappedWords`) with
/// ledger rollback and multi-visit idempotence, plus the non-modal `SuggestionBarView.revisionPill`.
@MainActor
struct TapTurnHistoryTests {
    private static func makeLexicon() throws -> Lexicon {
        let data = try LexiconBuilder.build([
            .init(spelling: "the", count: 1_000_000),
            .init(spelling: "cat", count: 500_000),
            .init(spelling: "form", count: 300_000),
            .init(spelling: "from", count: 400_000),
            .init(spelling: "firm", count: 200_000),
            .init(spelling: "send", count: 300_000),
            .init(spelling: "sned", count: 1),
            .init(spelling: "sorry", count: 350_000),
            .init(spelling: "sort", count: 200_000),
            .init(spelling: "sore", count: 120_000),
            .init(spelling: "in", count: 800_000),
            .init(spelling: "i'm", count: 700_000),
            .init(spelling: "me", count: 500_000),
        ])
        return try #require(Lexicon(data: data))
    }

    private static func realKeyboard(
        learnPhrases: Bool = false,
        typingSuggestions: Bool = true
    ) throws -> KeyboardHarness? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon)
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.learnPhrases = learnPhrases
        settings.typingSuggestionsEnabled = typingSuggestions
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon, contextModel: ngram)
        return harness
    }

    @Test func spatialTapTurnRecallsAlternativesAndWorksWithoutTypingSuggestions() throws {
        let lexicon = try Self.makeLexicon()
        let centres = LetterLayout.qwerty.keyCentres
        func pt(_ char: Character) -> TapPoint { centres[Int((char.asciiValue ?? 97) - 97)] }
        let blendOI = TapPoint(x: (pt("o").x + pt("i").x) * 0.5, y: pt("o").y)
        let eval = Autocorrection.evaluateTapTurn(
            for: "frim", lexicons: [lexicon], strength: .cautious, atSentenceStart: false,
            tapContext: TapContext(points: [pt("f"), pt("r"), blendOI, pt("m")], keyCentres: centres)
        )
        let ranked = [eval.outcome?.replacement].compactMap { $0 } + eval.alternatives
        #expect(ranked.contains("from") && ranked.contains("firm"))

        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.typingSuggestionsEnabled = false
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        harness.type("I form the cat ")
        #expect(harness.controller.tappedWords.contains { $0.current == "form" })
        try harness.moveCursor(after: "form")
        #expect(harness.controller.suggestionBar.shownTitles.contains { $0 == "from" || $0 == "firm" })

        try harness.select("form")
        #expect(harness.controller.selectionSuggestions != nil)
        #expect(harness.controller.suggestionBar.allTitles.contains { $0 == "from" || $0 == "firm" })
    }

    @Test func recalledTappedReplacementRollsBackLedgerMovesPairsAndIsIdempotent() throws {
        let lexicon = try Self.makeLexicon()
        var settings = KeyboardHarness.testSettings
        settings.learnPhrases = true
        let harness = try KeyboardHarness(settings: settings, lexicon: lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        harness.type("I form the cat ")
        harness.controller.flushBarWork()
        #expect(harness.uses("form") == 1)
        #expect(harness.controller.learnedPhrases.count(of: "form", after: "I") == 1)
        #expect(harness.controller.learnedPhrases.count(of: "the", after: "form") == 1)
        #expect(harness.controller.sessionCache.count(of: "form") == 1)

        try harness.moveCursor(after: "form")
        harness.pick("from")
        #expect(harness.text == "I from the cat ")
        #expect(harness.uses("form") == 0)
        #expect(harness.uses("from") == 2)
        #expect(harness.controller.learnedPhrases.count(of: "form", after: "I") == 0)
        #expect(harness.controller.learnedPhrases.count(of: "from", after: "I") == 1)
        #expect(harness.controller.learnedPhrases.count(of: "the", after: "form") == 0)
        #expect(harness.controller.learnedPhrases.count(of: "the", after: "from") == 1)
        #expect(harness.controller.sessionCache.count(of: "form") == 0)
        #expect(harness.controller.sessionCache.count(of: "from") == 2)

        // Second revisit on the same word must take back the first pick's double weight.
        try harness.moveCursor(after: "from")
        #expect(harness.controller.suggestionBar.allTitles.contains("form"))
        harness.pick("form")
        #expect(harness.text == "I form the cat ")
        #expect(harness.uses("from") == 0)
        #expect(harness.uses("form") == 2)
        #expect(harness.controller.learnedPhrases.count(of: "from", after: "I") == 0)
        #expect(harness.controller.learnedPhrases.count(of: "form", after: "I") == 1)
    }

    @Test func revisitingImmediatelyBeforeNextWordFinishesPreservesEarlierUses() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try KeyboardHarness(lexicon: lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        harness.learned.record("form", weight: 3)
        harness.type("form ")
        try harness.moveCursor(after: "form")
        harness.pick("from")
        #expect(harness.text == "from ")
        #expect(harness.uses("form") == 3)
        #expect(harness.uses("from") == 2)
    }

    @Test func revisionPillCoexistsWithSwipePairAlternativesAndRestoresBoth() throws {
        let harness = try KeyboardHarness(text: "in")
        let controller = harness.controller
        let firstOrig = try #require(SwipeSuggestions(candidates: ["in"], casing: .asIs))
        let firstRev = try #require(SwipeSuggestions(candidates: ["I'm"], casing: .asIs))
        let second = try #require(SwipeSuggestions(candidates: ["sorry", "sort", "sore"], casing: .asIs))
        harness.field.text = "I'm sorry"
        harness.field.cursor = 9
        controller.suggestions = second
        controller.suggestionBar.show(second)
        controller.lastPairRevision = .init(
            firstOriginal: firstOrig, firstRevised: firstRev,
            secondOriginal: second, secondRevised: second
        )
        controller.showPairRevisionUndoChip(originalFirst: "in")
        #expect(controller.suggestionBar.revisionPillTitle == "Undo “in”")
        #expect(controller.suggestionBar.shownTitles.contains("sorry"))
        #expect(controller.suggestionBar.shownTitles.contains("sort"))

        #expect(controller.suggestionBar.tapRevisionPill())
        #expect(harness.text == "in sorry")
        #expect(controller.keptPairOriginals.contains("in"))
        #expect(controller.suggestionBar.revisionPillTitle == nil)
    }

    @Test func revisionPillCoexistsWithTapAndSwipeRetroactiveRevisions() throws {
        guard let tapHarness = try Self.realKeyboard() else { return }
        tapHarness.type("sned me ")
        tapHarness.controller.flushBarWork()
        #expect(tapHarness.text == "send me ")
        #expect(tapHarness.controller.suggestionBar.revisionPillTitle == "Undo “sned”")
        #expect(tapHarness.controller.suggestionBar.shownTitles.contains { $0 != nil })
        // Moving cursor clears the pill.
        try tapHarness.moveCursor(after: "send")
        #expect(tapHarness.controller.suggestionBar.revisionPillTitle == nil)

        guard let swipeHarness = try Self.realKeyboard() else { return }
        swipeHarness.type("sned ")
        swipeHarness.swipe("me", "my", "men")
        swipeHarness.controller.flushBarWork()
        if swipeHarness.text == "send me" {
            #expect(swipeHarness.controller.suggestionBar.revisionPillTitle == "Undo “sned”")
            #expect(swipeHarness.controller.suggestionBar.shownTitles.contains("my"))
        }
    }

    @Test func tappedHistoryClearsOnDocumentSwitchPrivateModeAndEndSession() throws {
        let lexicon = try Self.makeLexicon()
        let harness = try KeyboardHarness(lexicon: lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        harness.type("form ")
        #expect(!harness.controller.tappedWords.isEmpty)

        harness.field.identifier = UUID()
        harness.controller.textDidChange(nil)
        #expect(harness.controller.tappedWords.isEmpty)

        harness.type("form ")
        #expect(!harness.controller.tappedWords.isEmpty)
        harness.controller.setPrivateMode(true)
        #expect(harness.controller.tappedWords.isEmpty)
        harness.controller.setPrivateMode(false)

        harness.type("form ")
        #expect(!harness.controller.tappedWords.isEmpty)
        harness.controller.endSession()
        #expect(harness.controller.tappedWords.isEmpty)
    }

    @Test func revisionPillLayoutAccessibilityAndRTLStayNonOverlapping() {
        let bar = SuggestionBarView(theme: .amber)
        bar.frame = CGRect(x: 0, y: 0, width: 280, height: 40)
        bar.showsButtonShapes = true
        bar.showTyping("th", suggestions: ["the", "that"])
        bar.showRevisionPill(.init(title: "Undo “sned”") {})
        bar.layoutIfNeeded()
        #expect(bar.revisionPill.layer.borderWidth > 1)
        #expect(bar.scroll.frame.width > 0)
        #expect(!bar.revisionPill.frame.intersects(bar.scroll.frame))

        bar.semanticContentAttribute = .forceRightToLeft
        bar.setNeedsLayout()
        bar.layoutIfNeeded()
        #expect(bar.revisionPill.frame.minX > bar.scroll.frame.minX)
        #expect(!bar.revisionPill.frame.intersects(bar.scroll.frame))
    }
}
