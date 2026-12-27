@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Targeted tests for 0.6.1 spacing, Return-trimming, smart-punctuation undo, and bar-undo UX fixes.
@MainActor
@Suite(.serialized)
struct CorrectionUXTests {
    private func realKeyboard() throws -> KeyboardHarness? {
        guard let lexicon = TestModels.sharedLexicon,
              let ngram = TestModels.sharedNGram,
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
        #expect(onReturn.text == "hello.")
        onReturn.tap(.returnKey)
        #expect(onReturn.text == "hello.\n", "double-space period leaves no trailing space before Return")

        let closed = try KeyboardHarness()
        closed.type("hello  )")
        #expect(closed.text == "hello.)", "closing bracket should attach before deferred space")
        closed.type("next")
        #expect(closed.text == "hello.) next", "deferred space materializes before the next word")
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
        #expect(onReturn.text == "hello. ", "first reflexive space materializes once")
        onReturn.tap(.returnKey)
        #expect(onReturn.text == "hello.\n", "materialized reflexive space still trims before Return")

        let twoSpaces = try KeyboardHarness()
        twoSpaces.type("hello.  ")
        #expect(twoSpaces.text == "hello.  ", "a second explicit space still inserts one")
    }

    @Test func swipedAbbreviationReflexivePeriodGetsSpaceAndTrimsOnReturn() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("Mr.", "Mr")
        keyboard.type(".")
        #expect(keyboard.text == "Mr.")
        keyboard.tap(.returnKey)
        #expect(keyboard.text == "Mr.\n")
    }

    @Test func autoSpaceAfterClosingPunctuationAndNonDecimalDigits() throws {
        let quoted = try KeyboardHarness()
        quoted.type("(thanks).")
        #expect(quoted.text == "(thanks).")
        quoted.type("ok")
        #expect(quoted.text == "(thanks). ok")

        let exclaimed = try KeyboardHarness()
        exclaimed.type("at 5!")
        #expect(exclaimed.text == "at 5!")
        exclaimed.type("2")
        #expect(exclaimed.text == "at 5! 2")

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
        #expect(ellipsis.text == "so…")
        ellipsis.tap(.backspace)
        #expect(ellipsis.text == "so...")
        ellipsis.tap(.returnKey)
        #expect(ellipsis.text == "so...\n", "restoring '...' preserves deferred spacing before Return")
        ellipsis.type("ok")
        #expect(ellipsis.text == "so...\nok")

        let ellipsisNext = try KeyboardHarness()
        ellipsisNext.type("so...")
        ellipsisNext.tap(.backspace)
        ellipsisNext.type("ok")
        #expect(ellipsisNext.text == "so... ok", "restoring '...' preserves deferred spacing before the next word")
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
        #expect(controller.suggestionBar.revisionPillTitle == "Undo “sned”")
        #expect(controller.typedWord == "t")
        #expect(controller.suggestionBar.shownTitles[1]?.contains("t") == true)
        controller.keyboardView(controller.keyboardView, didTrigger: .character("h"))
        controller.textDidChange(nil)
        controller.flushBarWork()
        #expect(controller.suggestionBar.revisionPillTitle == "Undo “sned”")
        #expect(controller.typedWord == "th")
        #expect(controller.suggestionBar.shownTitles[1]?.contains("th") == true)
        #expect(controller.suggestionBar.tapRevisionPill())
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

extension CorrectionUXTests {
    private func withHarness(_ body: (KeyboardHarness) throws -> Void) throws {
        let keyboard = try KeyboardHarness()
        defer { keyboard.close() }
        try body(keyboard)
    }

    @Test func postDigitColonAndUrlSchemeDoNotInsertSpaces() throws {
        for sample in ["5:45", "12:30:00", "16:9", ":8080"] {
            try withHarness { keyboard in
                keyboard.type(sample)
                #expect(keyboard.text == sample, "\(sample) must not insert or defer a space")
                #expect(keyboard.controller.pendingPunctuationSpace == nil)
            }
        }
        try withHarness { note in
            note.type("Note:5")
            #expect(note.text == "Note: 5")
        }
        try withHarness { step in
            step.type("Step 1:")
            step.swipe("good")
            #expect(step.text == "Step 1: good")
        }
        try withHarness { url in
            let schemePrefix = "https:" + "//"
            url.type(schemePrefix)
            #expect(url.text == schemePrefix)
        }
    }

    @Test func lazyPostPunctuationLeavesNoTrailingSpaceAndShiftsImmediately() throws {
        for sample in ["Sounds good.", "Really?", "Thanks!", "Sounds good  "] {
            let expected = sample.hasSuffix("  ") ? "Sounds good." : sample
            try withHarness { onSend in
                onSend.type(sample)
                #expect(onSend.text == expected, "\(sample) must leave zero trailing space before send")
                onSend.send()
                #expect(onSend.controller.pendingPunctuationSpace == nil, "\(sample) clears deferred space on send")
            }
            try withHarness { onClose in
                onClose.type(sample)
                onClose.close()
                #expect(onClose.text == expected, "\(sample) must leave zero trailing space on dismiss")
            }
            try withHarness { onReturn in
                onReturn.type(sample)
                onReturn.tap(.returnKey)
                #expect(onReturn.text == expected + "\n")
            }
        }
        for sample in ["Sounds good.", "Ask Dr.", "“Hi.”", "(See this.)"] {
            try withHarness { keyboard in
                keyboard.field.autocapitalizationType = .sentences
                keyboard.controller.textDidChange(nil)
                keyboard.type(sample)
                #expect(keyboard.controller.keyboardView.shiftState == .once, "\(sample) should auto-shift")
            }
        }
        try withHarness { lagged in
            lagged.field.autocapitalizationType = .sentences
            lagged.controller.textDidChange(nil)
            lagged.type("Sounds good")
            lagged.field.lagSteps = 1
            lagged.tap(.character("."))
            #expect(lagged.controller.keyboardView.shiftState == .once, "lagged proxy should still auto-shift")
            lagged.field.lagSteps = 0
        }
        for sample in ["Wait,", "fruit, e.g.", "5:"] {
            try withHarness { keyboard in
                keyboard.field.autocapitalizationType = .sentences
                keyboard.controller.textDidChange(nil)
                keyboard.type(sample)
                #expect(keyboard.controller.keyboardView.shiftState == .off, "\(sample) must not auto-shift")
            }
        }
    }

    @Test func lazyPostPunctuationMaterializesSpaceOnDemand() throws {
        try withHarness { tapped in
            tapped.field.autocapitalizationType = .sentences
            tapped.controller.textDidChange(nil)
            tapped.type("Sounds good.yes")
            #expect(tapped.text == "Sounds good. Yes")
        }
        try withHarness { swiped in
            swiped.field.autocapitalizationType = .sentences
            swiped.controller.textDidChange(nil)
            swiped.type("Sounds good.")
            swiped.swipe("great")
            #expect(swiped.text == "Sounds good. Great")
        }
        try withHarness { doubleQuote in
            doubleQuote.type("She said,\"hi\"")
            #expect(doubleQuote.text == "She said, “hi”")
        }
        try withHarness { singleQuote in
            singleQuote.type("She said,'hi'")
            #expect(singleQuote.text == "She said, ‘hi’")
        }
        try withHarness { bracket in
            bracket.type("Done.(ok)")
            #expect(bracket.text == "Done. (ok)")
        }
        try withHarness { currency in
            currency.type("Total:$5")
            #expect(currency.text == "Total: $5")
        }
        try withHarness { emoji in
            emoji.type("Thanks!")
            emoji.tap(.character("😀"))
            #expect(emoji.text == "Thanks! 😀")
        }
        try withHarness { closingQuote in
            closingQuote.field.autocapitalizationType = .sentences
            closingQuote.controller.textDidChange(nil)
            closingQuote.type("\"hi.\"next")
            #expect(closingQuote.text == "“hi.” Next")
        }
        try withHarness { prediction in
            prediction.type("hello,")
            prediction.controller.insertPrediction("world")
            #expect(prediction.text == "hello, world ")
        }
        try withHarness { deleted in
            deleted.type("hello.")
            deleted.tap(.backspace)
            #expect(deleted.text == "hello")
        }
    }

    @Test func popupSpecialCharactersGetAutoSpaceAfterSwipeAndDeferredPunctuation() throws {
        for char in ["§", "$", "€", "@", "#", "&", "¿", "«"] {
            try withHarness { keyboard in
                keyboard.swipe("See")
                keyboard.tap(.character(char))
                #expect(keyboard.text == "See \(char)", "after swipe: \(char)")
            }
        }
        for char in ["%", "°"] {
            try withHarness { keyboard in
                keyboard.swipe("50")
                keyboard.tap(.character(char))
                #expect(keyboard.text == "50\(char)", "stays tight: \(char)")
            }
        }
        try withHarness { keyboard in
            keyboard.swipe("it")
            keyboard.tap(.character("'"))
            #expect(keyboard.text == "it’")
        }
        for char in ["§", "№", "¿", "«"] {
            try withHarness { keyboard in
                keyboard.type("Done.")
                keyboard.tap(.character(char))
                #expect(keyboard.text == "Done. \(char)", "after period: \(char)")
            }
        }
        try withHarness { keyboard in
            keyboard.type("Done.")
            keyboard.tap(.character("»"))
            #expect(keyboard.text == "Done.»")
            #expect(keyboard.controller.pendingPunctuationSpace != nil)
        }
    }

    @Test func longPressPopupSectionSymbolInsertsSpaceAfterSwipedWord() throws {
        try withHarness { keyboard in
            let view = keyboard.controller.keyboardView
            view.padKeyWidth = nil
            view.frame = CGRect(
                x: 0, y: 0, width: 393,
                height: KeyboardView.preferredHeight(isLandscape: false) - KeyboardView.topBarHeight
            )
            view.layoutIfNeeded()
            keyboard.swipe("See")

            let keyS = view.letterKey("s")
            final class Touch: UITouch {
                var point: CGPoint
                init(_ point: CGPoint) { self.point = point; super.init() }
                override func location(in _: UIView?) -> CGPoint { point }
            }
            let touch = Touch(keyS.center)
            let id = ObjectIdentifier(touch)
            view.touchesBegan([touch], with: nil)
            view.showPopup(for: keyS, character: "s", touch: id, fingerX: keyS.center.x)
            let popup = try #require(view.popup)
            let index = try #require(popup.variants.firstIndex(of: "§"))
            let slot = popup.isRightToLeft ? popup.variants.count - 1 - index : index
            let cellWidth = (popup.bounds.width - 8) / CGFloat(popup.variants.count)
            touch.point = CGPoint(x: popup.frame.minX + 4 + (CGFloat(slot) + 0.5) * cellWidth, y: popup.frame.midY)
            view.touchesEnded([touch], with: nil)
            #expect(keyboard.text == "See §")
        }
    }
}
