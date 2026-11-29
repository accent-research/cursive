@testable import CursiveKeyboardKit
import Foundation
import Testing

/// End-to-end personalization of next-word predictions and tap-typing completions, and its
/// suppression in Private Mode (`KeyboardBehaviorTests` is `@Suite(.serialized)`).
extension KeyboardBehaviorTests {
    @Test func learnedWordsAndPairsPersonalizeTheBarAndStopInPrivateMode() throws {
        guard let ngram = ContextModelTests().ngram(), let lexicon = ngram.lexicon,
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.learnPhrases = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["tomorrow": -0.3], fallback: -11)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        // Teach an out-of-dictionary name ("Lavorato") and a pair ("regards Lavorato" × 3).
        for _ in 0 ..< 3 {
            keyboard.type("best regards Lavorato. ")
        }
        keyboard.type("ok ")
        engine.flush()

        // Next-word bar after "best regards " surfaces the learned OOV pair.
        keyboard.type("best regards ")
        keyboard.controller.flushBarWork()
        #expect(keyboard.controller.predictions.first == "Lavorato")

        // Prefix completion on "Lav" offers "Lavorato", and "see you tom" offers "tomorrow" first.
        keyboard.type("Lav")
        keyboard.controller.flushBarWork()
        #expect(keyboard.controller.typingSuggestions.contains("Lavorato"))

        keyboard.type("orato. see you tom")
        keyboard.controller.flushBarWork()
        #expect(keyboard.controller.typingSuggestions.first == "tomorrow")

        // Turning on Private Mode hides learned words/pairs and clears typing suggestions immediately.
        keyboard.controller.setPrivateMode(true)
        engine.flush()
        #expect(engine.unigramTable.isEmpty)
        #expect(engine.phraseTable.isEmpty)
        #expect(keyboard.controller.predictions.isEmpty)
        #expect(keyboard.controller.typingSuggestions.isEmpty)
    }
}
