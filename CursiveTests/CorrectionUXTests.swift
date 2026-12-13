@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Targeted tests for 0.6.1 spacing, Return-trimming, smart-punctuation undo, and bar-undo UX fixes.
@MainActor
struct CorrectionUXTests {
    private func realKeyboard() throws -> KeyboardHarness? {
        let base = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "CursiveKeyboard/Lexicon")
        guard let lexicon = Lexicon(contentsOf: base.appending(path: "en-US.lexicon")),
              let ngram = NGramModel(contentsOf: base.appending(path: "en-US.ngram"), lexicon: lexicon),
              let encoder = TestModels.encoder()
        else { return nil }
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(settings: settings, lexicon: lexicon)
        keyboard.controller.decoderEngine = SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: ngram)
        return keyboard
    }

    @Test func doubleSpacePeriodReturnAndClosingBracket() throws {
        let onReturn = try KeyboardHarness()
        onReturn.type("hello  ")
        #expect(onReturn.text == "hello. ")
        onReturn.tap(.returnKey)
        #expect(onReturn.text == "hello.\n", "double-space period trailing space must trim before Return")

        let closed = try KeyboardHarness()
        closed.type("hello  )")
        #expect(closed.text == "hello.) ", "closing bracket should move before double-space period space")
    }

    @Test func returnTrimsAutoSpaceEvenWithProxyLag() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("hello")
        keyboard.field.lagSteps = 1
        keyboard.tap(.character("."))
        keyboard.tap(.returnKey)
        keyboard.field.lagSteps = 0
        #expect(keyboard.text == "hello.\n", "1-step proxy lag should not leak a trailing space before Return")
    }

    @Test func reflexiveSpaceAfterPunctuationStillTrimsBeforeReturn() throws {
        let onReturn = try KeyboardHarness()
        onReturn.type("hello. ")
        #expect(onReturn.text == "hello. ", "first reflexive space is swallowed")
        onReturn.tap(.returnKey)
        #expect(onReturn.text == "hello.\n", "swallowed space must not clear automaticSpace before Return")

        let twoSpaces = try KeyboardHarness()
        twoSpaces.type("hello.  ")
        #expect(twoSpaces.text == "hello.  ", "a second explicit space still inserts one")
    }

    @Test func swipedAbbreviationReflexivePeriodGetsSpaceAndTrimsOnReturn() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("Mr.", "Mr")
        keyboard.type(".")
        #expect(keyboard.text == "Mr. ")
        keyboard.tap(.returnKey)
        #expect(keyboard.text == "Mr.\n")
    }

    @Test func autoSpaceAfterClosingPunctuationAndNonDecimalDigits() throws {
        let quoted = try KeyboardHarness()
        quoted.type("(thanks).")
        #expect(quoted.text == "(thanks). ")

        let exclaimed = try KeyboardHarness()
        exclaimed.type("at 5!")
        #expect(exclaimed.text == "at 5! ")

        let decimal = try KeyboardHarness()
        decimal.type("3.14 and 1,000")
        #expect(decimal.text == "3.14 and 1,000", "decimal and thousands separators never get auto-space")
    }

    @Test func smartPunctuationRevertsToAsciiOnOneBackspace() throws {
        let dash = try KeyboardHarness()
        dash.type("wait--")
        #expect(dash.text == "wait—")
        dash.tap(.backspace)
        #expect(dash.text == "wait--")
        dash.tap(.backspace)
        #expect(dash.text == "wait-")

        let ellipsis = try KeyboardHarness()
        ellipsis.type("so...")
        #expect(ellipsis.text == "so… ")
        ellipsis.tap(.backspace)
        #expect(ellipsis.text == "so... ")
        ellipsis.tap(.returnKey)
        #expect(ellipsis.text == "so...\n", "restoring '... ' preserves automatic trailing space for Return")
    }

    @Test func retroactiveCorrectionUndoChipRestoresOriginalWhileTypingWordThree() throws {
        guard let keyboard = try realKeyboard() else { return }
        let controller = keyboard.controller
        keyboard.type("sned ")
        for action in [KeyAction.character("m"), .character("e"), .space, .character("t")] {
            controller.keyboardView(controller.keyboardView, didTrigger: action)
            controller.textDidChange(nil)
        }
        controller.flushBarWork()
        #expect(keyboard.text == "send me t")
        #expect(controller.suggestionBar.shownTitles[1] == "Undo “sned”")
        controller.keyboardView(controller.keyboardView, didTrigger: .character("h"))
        controller.textDidChange(nil)
        #expect(controller.suggestionBar.shownTitles[1] == "Undo “sned”")
        #expect(controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.text == "sned me th")
        #expect(controller.keptOriginals.contains("sned"))
    }

    @Test func recentAutocorrectionCanBeRecalledWhenMovingCursorBack() throws {
        guard let keyboard = try realKeyboard() else { return }
        keyboard.type("teh cat ")
        #expect(keyboard.text == "the cat ")
        try keyboard.moveCursor(after: "the")
        #expect(keyboard.controller.suggestionBar.shownTitles.contains("teh"))
        keyboard.pick("teh")
        #expect(keyboard.text == "teh cat ")
        #expect(keyboard.controller.keptOriginals.contains("teh"))
    }

    @Test func holdBackspaceWordDeleteUndoChipRestoresAndRespectsPrivateMode() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("alpha beta")
        let view = keyboard.controller.keyboardView
        keyboard.controller.keyboardViewDeleteWord(view)
        keyboard.controller.keyboardViewDeleteWord(view)
        keyboard.controller.keyboardViewDidEndDeletingWords(view)
        #expect(keyboard.text == "")
        #expect(keyboard.controller.suggestionBar.shownTitles[1] == "Undo “alpha beta”")
        #expect(keyboard.controller.suggestionBar.tapAction(at: 1))
        #expect(keyboard.text == "alpha beta")

        let dismissed = try KeyboardHarness()
        dismissed.type("alpha beta")
        let dView = dismissed.controller.keyboardView
        dismissed.controller.keyboardViewDeleteWord(dView)
        dismissed.controller.keyboardViewDidEndDeletingWords(dView)
        dismissed.type("x")
        #expect(!dismissed.controller.suggestionBar.tapAction(at: 1))

        let priv = try KeyboardHarness()
        priv.controller.setPrivateMode(true)
        priv.type("secret words")
        let pView = priv.controller.keyboardView
        priv.controller.keyboardViewDeleteWord(pView)
        priv.controller.keyboardViewDidEndDeletingWords(pView)
        #expect(priv.controller.suggestionBar.shownTitles.allSatisfy { $0 == nil })
    }

    @Test func wholeWordSwipeBackspaceStillClearsSuggestionsForFastReswipe() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("hello", "helo")
        #expect(keyboard.bar == ["hello", "helo"])
        keyboard.tap(.backspace)
        #expect(keyboard.text == "")
        #expect(keyboard.bar.isEmpty)
    }
}
