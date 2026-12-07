@testable import CursiveKeyboardKit
import Foundation
import Testing

/// A typed word autocorrect left alone, corrected once the next word shows what it was
/// (user, 2026-11-25; `Autocorrection.retroactiveCorrection`, `KeyboardViewController+Retroactive`).
/// The real dictionary and n-gram table; skipped if they aren't fetched.
@MainActor
struct RetroactiveCorrectionTests {
    func keyboard(autocorrect: Bool = true, learnPhrases: Bool = false) throws -> KeyboardHarness? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = autocorrect
        settings.learnPhrases = learnPhrases
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        return keyboard
    }

    @Test func theNextWordCorrectsAWordLeftAsTyped() throws {
        guard let keyboard = try keyboard() else { return }
        keyboard.type("sned ")
        #expect(keyboard.text == "sned ", "alone at a sentence start it's not clear enough")
        keyboard.type("me ")
        #expect(keyboard.text == "send me ")
    }

    @Test func backspaceRightAfterPutsTheWordBack() throws {
        guard let keyboard = try keyboard() else { return }
        keyboard.type("sned me ")
        keyboard.tap(.backspace)
        #expect(keyboard.text == "sned me ")
        keyboard.type("again sned ")
        #expect(keyboard.text.hasSuffix("again sned "), "kept for this session")
    }

    @Test func notWhenTheNextWordDoesntSettleIt() throws {
        guard let keyboard = try keyboard() else { return }
        keyboard.type("the cta sat ")
        #expect(keyboard.text == "the cta sat ")
    }

    @Test func notWithAutocorrectOff() throws {
        guard let keyboard = try keyboard(autocorrect: false) else { return }
        keyboard.type("sned me ")
        #expect(keyboard.text == "sned me ")
    }

    @Test func retroactiveCorrectionCleansUpSessionCachePhrasesAndPendingPrevious() throws {
        guard let keyboard = try keyboard(learnPhrases: true) else { return }
        let controller = keyboard.controller
        keyboard.type("hello sned ")
        #expect(keyboard.text == "hello sned ")
        // Type "me " without flushing retroWork yet so we can simulate W1 having been recorded
        // into sessionCache during finishWord before async applyRetroactiveCorrection lands.
        for action in [KeyAction.character("m"), .character("e"), .space] {
            controller.keyboardView(controller.keyboardView, didTrigger: action)
            controller.textDidChange(nil)
        }
        #expect(controller.learnedPhrases.count(of: "sned", after: "hello") == 1)
        controller.recordSessionWord("sned", weight: 1)
        #expect(controller.sessionCache.contains("sned"))
        controller.flushBarWork()
        #expect(keyboard.text == "hello send me ")
        #expect(!controller.sessionCache.contains("sned"), "W1 must be unrecorded from sessionCache")
        #expect(controller.learnedWords.count(of: "sned") == 0, "W1 must be unlearned")
        #expect(controller.learnedPhrases.count(of: "sned", after: "hello") == 0)
        #expect(controller.learnedPhrases.count(of: "send", after: "hello") == 1)
        #expect(controller.pendingPrevious?.word == "me")
        #expect(controller.pendingPrevious?.previous == "send")
    }

    @Test func retroactiveCorrectionAppliesWhileTypingThirdWordPrefix() throws {
        guard let keyboard = try keyboard() else { return }
        let controller = keyboard.controller
        keyboard.type("sned ")
        #expect(keyboard.text == "sned ")
        // Type "me " without flushing retroWork yet, then start typing W3 ("th") before it lands.
        for action in [KeyAction.character("m"), .character("e"), .space, .character("t"), .character("h")] {
            controller.keyboardView(controller.keyboardView, didTrigger: action)
            controller.textDidChange(nil)
        }
        controller.flushBarWork()
        #expect(keyboard.text == "send me th", "retroactive fix should step back across W3's in-progress prefix")
        keyboard.tap(.backspace)
        #expect(keyboard.text == "sned me th", "backspace right after puts W1 back while keeping W3's prefix")
    }

    @Test func retroactiveCorrectionRunsAcrossTapToSwipeBoundary() throws {
        guard let keyboard = try keyboard() else { return }
        keyboard.type("sned ")
        #expect(keyboard.text == "sned ")
        keyboard.swipe("me")
        #expect(keyboard.text == "send me", "a swiped word following an uncorrected tapped word triggers look-back")
        keyboard.tap(.backspace)
        #expect(keyboard.text == "sned me", "backspace right after puts the tapped word back")
    }
}
