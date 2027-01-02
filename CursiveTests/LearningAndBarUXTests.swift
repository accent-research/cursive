@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// End-to-end verification of the four `1.3` learning and suggestion-bar UX updates (`docs/decisions.md`
/// 2027-01-02): `Add “word”` alongside predictions, protected-OOV `LearnedWords` eviction, RAM-only
/// `SessionCache` pairs/3-grams without `Learn word pairs`, and mid-message sentence-start predictions.
@MainActor
@Suite(.serialized)
struct LearningAndBarUXTests {
    private struct RealAssets {
        var lexicon: Lexicon
        var ngram: NGramModel
        var encoder: CoreMLSwipeEncoder
    }

    private func realAssets() -> RealAssets? {
        guard let ngram = ContextModelTests().ngram(),
              let lexicon = ngram.lexicon,
              let encoder = TestModels.encoder()
        else { return nil }
        return RealAssets(lexicon: lexicon, ngram: ngram, encoder: encoder)
    }

    private func makeWord(_ index: Int) -> String {
        var value = index
        var word = "q"
        repeat {
            word.append(Character(UnicodeScalar(UInt8(97 + value % 26))))
            value /= 26
        } while value > 0
        return word
    }

    // MARK: - #1 Add “word” alongside next-word predictions

    @Test func addWordChipIsNotShadowedByNextWordPredictions() throws {
        guard let assets = realAssets() else { return }
        let (lexicon, ngram, encoder) = (assets.lexicon, assets.ngram, assets.encoder)
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["is": -0.6, "was": -0.9, "and": -1.2], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        keyboard.type("Zzyzxcorp ")
        keyboard.controller.flushBarWork()

        let titles = keyboard.controller.suggestionBar.shownTitles
        #expect(titles[1] == "Add “zzyzxcorp”")
        #expect(titles[0] != nil, "leading next-word prediction should flank Add chip")
        #expect(titles[2] != nil, "second next-word prediction should flank Add chip")
        #expect(keyboard.controller.predictions.count >= 2)
        #expect(keyboard.controller.suggestionBar.allTitles.compactMap(\.self).count == 4)

        // Tapping Add chip adds the word immediately.
        #expect(keyboard.controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.learned.added.contains("zzyzxcorp"))
    }

    @Test func flankingPredictionBesideAddWordChipInsertsCleanly() throws {
        guard let assets = realAssets() else { return }
        let (lexicon, ngram, encoder) = (assets.lexicon, assets.ngram, assets.encoder)
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["is": -0.6, "was": -0.9, "and": -1.2], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        keyboard.type("Zzyzxcorp ")
        keyboard.controller.flushBarWork()
        let firstPred = try #require(keyboard.controller.suggestionBar.shownTitles[0])
        #expect(keyboard.controller.suggestionBar.tapAction(at: 0))
        #expect(keyboard.text == "Zzyzxcorp \(firstPred) ")
    }

    // MARK: - #2 Expanded capacity & protected-OOV eviction

    @Test func protectedOOVWordSurvivesDictionaryWordEvictionAndRecencyBreaksTies() throws {
        guard let assets = realAssets() else { return }
        let lexicon = assets.lexicon
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "learned-eviction-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LearnedWords(directory: directory)

        // One-use OOV word waiting for its second mention.
        let oovWord = "QuokkaName"
        store.record(oovWord, weight: 1, lexicon: lexicon)

        // Older vs. newer equal-count unprotected words (no lexicon classification).
        store.record("olderword", weight: 5)

        // Fill up to `pruneThreshold` with in-dictionary-classified keys at count = 5 (using a tiny
        // custom lexicon so all 22,000+ words classify cleanly as known without slowing tests down).
        let miniEntries = ["knowna", "knownb"].map { LexiconBuilder.Word(spelling: $0, count: 100) }
        let miniData = try LexiconBuilder.build(miniEntries, script: .latin)
        let miniLex = try #require(Lexicon(data: miniData))
        #expect(LearnedWords.isKnown("knowna", in: miniLex))

        store.knownInLexiconKeys.removeAll()
        for index in 0 ..< (LearnedWords.pruneThreshold - 3) {
            let word = makeWord(index)
            store.counts[word] = 5
            store.touchClock &+= 1
            store.lastTouchedSeq[word] = store.touchClock
            store.knownInLexiconKeys.insert(word)
        }
        store.record("newerword", weight: 5)
        // Trigger prune via an in-dictionary `record`.
        store.record("knowna", weight: 5, lexicon: miniLex)

        #expect(store.counts.count == LearnedWords.capacity)
        #expect(store.count(of: oovWord) == 1, "protected OOV word must not be evicted by dictionary words")
        #expect(store.count(of: "olderword") == 0, "older equal-count unprotected word evicts first")
        #expect(store.count(of: "newerword") == 5, "newer equal-count unprotected word survives tie")
        #expect(LearnedPhrases.capacity == 10_000)
    }

    // MARK: - #3 RAM-only SessionCache 3-grams without Learn word pairs

    @Test func sessionThreeGramsPredictWithoutPersistentPairLearning() throws {
        guard let assets = realAssets() else { return }
        let (lexicon, ngram, encoder) = (assets.lexicon, assets.ngram, assets.encoder)
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.learnPhrases = false
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["the": -1.5, "california": -2.0], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        // Introduce a 3-word proper-noun phrase inside sentence 1 with Learn word pairs OFF.
        keyboard.type("visited San Luis Obispo today. Later in San Luis ")
        engine.flush()
        keyboard.controller.flushBarWork()

        #expect(keyboard.controller.learnedPhrases.pairCount == 0, "persistent phrases must stay empty")
        #expect(engine.sessionCache.tripleCount > 0)
        #expect(keyboard.controller.predictions.first == "Obispo")

        // Switching fields wipes session words, pairs, and triples.
        keyboard.environment.field = FakeTextField(text: "")
        keyboard.controller.textDidChange(nil)
        engine.flush()
        #expect(engine.sessionCache.isEmpty)
        #expect(engine.sessionCache.tripleCount == 0)
    }

    // MARK: - #4 Mid-message sentence-start predictions

    @Test func sentenceStartPredictionsStayQuietInEmptyFieldAndShowAfterPeriod() throws {
        guard let assets = realAssets() else { return }
        let (lexicon, ngram, encoder) = (assets.lexicon, assets.ngram, assets.encoder)
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["the": -0.7, "we": -1.0, "i": -1.2], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        // Brand-new empty field stays quiet (default `autocapitalizationType == .none`).
        keyboard.controller.updatePredictions()
        keyboard.controller.flushBarWork()
        #expect(keyboard.controller.predictions.isEmpty)
        #expect(keyboard.controller.suggestionBar.shownTitles.allSatisfy { $0 == nil })

        // With `.none`, mid-message sentence breaks stay lowercase.
        keyboard.type("We met Lavorato. ")
        engine.flush()
        keyboard.controller.flushBarWork()
        let lowerPreds = keyboard.controller.predictions
        #expect(lowerPreds.count == SuggestionBarView.maxSlots)
        #expect(lowerPreds.contains("the") || lowerPreds.contains("we"))

        // With `.sentences`, mid-message sentence breaks offer capitalized sentence starters.
        keyboard.field.autocapitalizationType = .sentences
        keyboard.controller.updatePredictions()
        keyboard.controller.flushBarWork()

        let preds = keyboard.controller.predictions
        #expect(preds.count == SuggestionBarView.maxSlots)
        #expect(preds.contains("The") || preds.contains("We"))
        #expect(preds.allSatisfy { $0.first?.isUppercase == true })

        // Tapping a capitalized sentence starter records its lowercase spelling in LearnedWords.
        let starter = try #require(preds.first { $0 == "The" || $0 == "We" })
        keyboard.controller.insertPrediction(starter)
        keyboard.type("next ")
        #expect(keyboard.learned.count(of: starter.lowercased()) >= 1)
        #expect(keyboard.learned.count(of: starter) == 0)
    }

    // MARK: - Next-word predictions after any suggestion tap

    @Test func tappingSwipedTopOneSwitchesBarToNextWordPredictions() throws {
        guard let assets = realAssets() else { return }
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: assets.lexicon)
        let neural = ContextModelTests.StandIn(["world": -0.4, "there": -0.7, "everyone": -1.0], fallback: -12)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(
            encoder: assets.encoder, lexicon: assets.lexicon,
            contextModel: BlendedContextModel(ngram: assets.ngram, neural: neural, weight: 0.7)
        )

        keyboard.swipe("hello", "help", "hell")
        #expect(keyboard.text == "hello")
        #expect(keyboard.controller.suggestionBar.shownTitles == ["help", "hello", "hell"])

        keyboard.pick("hello")
        #expect(keyboard.text == "hello")
        #expect(!keyboard.controller.predictions.isEmpty)
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("world"))

        keyboard.pick("world")
        #expect(keyboard.text == "hello world ")
        #expect(keyboard.uses("hello") == 1)
    }

    @Test func tappingSwipedAlternateSwitchesToPredictionsAndSupportsPunctuationAndRecall() throws {
        guard let assets = realAssets() else { return }
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: assets.lexicon)
        let neural = ContextModelTests.StandIn(["the": -0.4, "a": -0.8, "this": -1.1], fallback: -12)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(
            encoder: assets.encoder, lexicon: assets.lexicon,
            contextModel: BlendedContextModel(ngram: assets.ngram, neural: neural, weight: 0.7)
        )

        keyboard.swipe("abbott", "about", "abbot")
        keyboard.pick("about")
        #expect(keyboard.text == "about")
        #expect(keyboard.uses("about") == 2)
        #expect(keyboard.isTurnedDown("abbott"))
        #expect(keyboard.controller.predictions.first == "the")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("the"))

        // Moving inside the confirmed word recalls its swipe alternatives.
        keyboard.moveCursor(to: 3)
        #expect(keyboard.controller.suggestionBar.allTitles.contains("abbott"))
        #expect(keyboard.controller.suggestionBar.allTitles.contains("abbot"))

        // Punctuation right after a picked swiped alternate attaches directly without a stray space.
        let fresh = try KeyboardHarness(settings: settings, lexicon: assets.lexicon)
        fresh.controller.decoderEngine = keyboard.controller.decoderEngine
        fresh.swipe("abbott", "about", "abbot")
        fresh.pick("about")
        fresh.tap(.character("."))
        #expect(fresh.text == "about.")
    }

    @Test func tappingTypedAlternatesQuotedWordsAndTextReplacementsSwitchesToPredictions() throws {
        guard let assets = realAssets() else { return }
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.autocorrectEnabled = false
        let keyboard = try KeyboardHarness(settings: settings, lexicon: assets.lexicon)
        keyboard.environment.supplementaryLexicon = SupplementaryLexicon(entries: [
            .init(userInput: "brb", documentText: "be right back"),
        ])
        let neural = ContextModelTests.StandIn(["soon": -0.4, "now": -0.7, "later": -1.0], fallback: -12)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(
            encoder: assets.encoder, lexicon: assets.lexicon,
            contextModel: BlendedContextModel(ngram: assets.ngram, neural: neural, weight: 0.7)
        )

        keyboard.type("hel")
        keyboard.pick("hello")
        #expect(keyboard.text == "hello ")
        #expect(!keyboard.controller.predictions.isEmpty)

        keyboard.type("Zzyzxq")
        keyboard.pick("Zzyzxq")
        #expect(keyboard.text == "hello Zzyzxq ")
        #expect(keyboard.learned.added.contains("Zzyzxq"))
        #expect(!keyboard.controller.predictions.isEmpty)

        keyboard.type("brb")
        keyboard.pick("be right back")
        #expect(keyboard.text == "hello Zzyzxq be right back ")
        #expect(!keyboard.controller.predictions.isEmpty)
        keyboard.tap(.backspace)
        #expect(keyboard.text == "hello Zzyzxq brb")
    }
}
