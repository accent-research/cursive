@testable import CursiveKeyboardKit
import Foundation
import Testing

/// End-to-end behavior and privacy-clear lifecycle of `SessionCache` (`KeyboardBehaviorTests` is
/// `@Suite(.serialized)`).
extension KeyboardBehaviorTests {
    @Test func aNewNameTypedOnceHelpsCompletionPredictionAndTypoCorrectionInTheSameField() throws {
        guard let ngram = ContextModelTests().ngram(), let lexicon = ngram.lexicon,
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        settings.correctionStrength = .balanced
        settings.predictionsEnabled = true
        settings.typingSuggestionsEnabled = true
        settings.learningEnabled = true
        settings.learnPhrases = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let neural = ContextModelTests.StandIn(["we": -1.0], fallback: -12)
        let engine = SwipeDecoderEngine(
            encoder: encoder, lexicon: lexicon,
            contextModel: BlendedContextModel(ngram: ngram, neural: neural, weight: 0.7)
        )
        keyboard.controller.decoderEngine = engine

        // Sentence 1: introduce "Lavorato" once and "project Kershaw" once, plus a 1-off near-miss
        // typo "spaxr" (with autocorrect temporarily off so "spaxr" finishes raw).
        keyboard.controller.keyboardView.settings.autocorrectEnabled = false
        keyboard.type("spaxr project Kershaw met Lavorato. Next ")
        keyboard.controller.keyboardView.settings.autocorrectEnabled = true
        engine.flush()

        // Persistent store still has `count == 1` (below the 2-use permanent bar), and near-miss
        // "spaxr" was diverted to trials rather than entering `sessionCache`.
        #expect(keyboard.learned.count(of: "Lavorato") == 1)
        #expect(!keyboard.learned.isSwipeable("Lavorato", lexicon: lexicon))
        #expect(engine.sessionCache.contains("Lavorato"))
        #expect(!engine.sessionCache.contains("spaxr"))

        // Sentence 2a: prefix "Lav" already offers "Lavorato" on mention #2!
        keyboard.type("Lav")
        keyboard.controller.flushBarWork()
        #expect(keyboard.controller.typingSuggestions.contains("Lavorato"))

        // Sentence 2b: a 1-slip typo "Lavorsto " autocorrects to the sentence-1 name "Lavorato"!
        keyboard.backspace(3)
        keyboard.type("talk to Lavorsto ")
        #expect(keyboard.text.hasSuffix("talk to Lavorato "))

        // Sentence 2c: 1-use session pair "project Kershaw" surfaces "Kershaw" after "project ".
        keyboard.type("about project ")
        keyboard.controller.flushBarWork()
        #expect(keyboard.controller.predictions.contains("Kershaw"))
    }

    @Test func sessionCacheClearsOnFieldSwitchPrivateModePairToggleAndClose() throws {
        guard let ngram = ContextModelTests().ngram(), let lexicon = ngram.lexicon,
              let encoder = TestModels.encoder()
        else { return }
        var settings = KeyboardHarness.testSettings
        settings.learningEnabled = true
        settings.learnPhrases = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        let engine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        keyboard.controller.decoderEngine = engine

        keyboard.type("project Kershaw met Lavorato. Next ")
        engine.flush()
        #expect(engine.sessionCache.contains("Lavorato"))
        #expect(engine.sessionCache.pairCount > 0)

        // Turning off Learn word pairs keeps RAM-only session pairs and triples while Learn my words is on.
        let persistentPairsBefore = keyboard.controller.learnedPhrases.pairCount
        keyboard.environment.settings.learnPhrases = false
        keyboard.controller.reloadSettings()
        engine.flush()
        #expect(engine.sessionCache.contains("Lavorato"))
        #expect(engine.sessionCache.pairCount > 0)

        // Turning off Learn my words clears session words, pairs, and triples immediately.
        keyboard.environment.settings.learningEnabled = false
        keyboard.controller.reloadSettings()
        engine.flush()
        #expect(engine.sessionCache.isEmpty)
        keyboard.environment.settings.learningEnabled = true
        keyboard.controller.reloadSettings()
        engine.flush()

        // Re-populate with Learn word pairs still off, then confirm switching fields clears it.
        keyboard.type("project Kershaw met Lavorato. Next ")
        engine.flush()
        #expect(engine.sessionCache.contains("Lavorato"))
        #expect(engine.sessionCache.pairCount > 0)
        #expect(keyboard.controller.learnedPhrases.pairCount == persistentPairsBefore)

        // Switching to another text field (`documentIdentifier` changes) clears the session cache.
        keyboard.environment.field = FakeTextField(text: "")
        keyboard.controller.textDidChange(nil)
        engine.flush()
        #expect(engine.sessionCache.isEmpty)
        #expect(engine.sessionLexicon == nil)

        // Populate again in the new field, then verify Private Mode clears it immediately.
        keyboard.type("met Zzyzxcorp. Next ")
        engine.flush()
        #expect(engine.sessionCache.contains("Zzyzxcorp"))
        keyboard.controller.setPrivateMode(true)
        engine.flush()
        #expect(engine.sessionCache.isEmpty)

        // Turn Private Mode off, populate once more, and verify closing the keyboard clears it.
        keyboard.controller.setPrivateMode(false)
        keyboard.type("met Quokkacorp. Next ")
        engine.flush()
        #expect(engine.sessionCache.contains("Quokkacorp"))
        keyboard.close()
        engine.flush()
        #expect(engine.sessionCache.isEmpty)
    }
}
