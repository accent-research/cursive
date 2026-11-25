@testable import CursiveKeyboardKit
import Foundation
import Testing

/// A typed word autocorrect left alone, corrected once the next word shows what it was
/// (user, 2026-11-25; `Autocorrection.retroactiveCorrection`, `KeyboardViewController+Retroactive`).
/// The real dictionary and n-gram table; skipped if they aren't fetched.
@MainActor
struct RetroactiveCorrectionTests {
    func keyboard(autocorrect: Bool = true) throws -> KeyboardHarness? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = autocorrect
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
}
