@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Smart punctuation ("--" → "—", "..." → "…", curly quotes) through the real controller
/// (user report, 2026-11-12: it had stopped working).
extension KeyboardBehaviorTests {
    @Test func twoHyphensBecomeAnEmDash() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("wait--")
        #expect(keyboard.text == "wait—")
    }

    @Test func threePeriodsBecomeAnEllipsis() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("so...")
        // Post-punctuation space is deferred until the next word or opening quote/bracket.
        #expect(keyboard.text == "so…")
    }

    @Test func straightQuotesBecomeCurly() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("she said \"hi\" and it's")
        #expect(keyboard.text == "she said “hi” and it’s")
    }

    @Test func smartPunctuationOffLeavesThemStraight() throws {
        var settings = KeyboardHarness.testSettings
        settings.smartPunctuationEnabled = false
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.type("wait-- so... \"hi\" it's")
        #expect(keyboard.text == "wait-- so... \"hi\" it's")
    }

    @Test func fieldsThatTurnSmartPunctuationOffAreRespected() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.smartDashesType = .no
        keyboard.field.smartQuotesType = .no
        keyboard.type("wait-- \"hi\"")
        #expect(keyboard.text == "wait-- \"hi\"")
    }
}

/// Double space for period and automatic capitals after closing brackets and quotes (user
/// report, 2026-11-12: they didn't work after ")" or a quote).
extension KeyboardBehaviorTests {
    @Test func doubleSpaceAddsAPeriodAfterAClosingBracketOrQuote() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("(see this)  ")
        #expect(keyboard.text == "(see this).")
        let quoted = try KeyboardHarness()
        quoted.type("she said \"hi\"  ")
        #expect(quoted.text == "she said “hi”.")
    }

    @Test func doubleSpaceAddsNoSecondPeriodAfterAQuotedSentence() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("she said \"hi.\"  ")
        #expect(keyboard.text == "she said “hi.”  ")
    }

    /// A backspace right after puts the two spaces back, like undoing a correction (user,
    /// 2026-11-17: two spaces are wanted at times, e.g. to insert a word mid-sentence).
    @Test func aBackspaceRightAfterADoubleSpacePeriodPutsTheSpacesBack() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("the cat  ")
        #expect(keyboard.text == "the cat.")
        keyboard.backspace()
        #expect(keyboard.text == "the cat  ")
        // Once: the next backspace deletes as usual.
        keyboard.backspace()
        #expect(keyboard.text == "the cat ")
    }

    @Test func aDoubleSpacePeriodUndoneMidSentence() throws {
        let keyboard = try KeyboardHarness(text: "the cat sat")
        try keyboard.moveCursor(after: "cat")
        keyboard.type("  ")
        #expect(keyboard.text == "the cat. sat")
        keyboard.backspace()
        #expect(keyboard.text == "the cat   sat")
        #expect(keyboard.field.cursor == "the cat  ".count)
    }

    @Test func onlyRightAfterTheDoubleSpacePeriod() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("the cat  a")
        keyboard.backspace()
        #expect(keyboard.text == "the cat. ")
        keyboard.backspace()
        #expect(keyboard.text == "the cat.")
    }

    @Test func aSentenceEndingInAQuoteOrBracketCapitalisesTheNextWord() throws {
        for text in ["she said \"hi.\"", "she said \"hi.\" ", "(see this.)", "(see this.) ", "done.", "done. "] {
            let keyboard = try KeyboardHarness()
            keyboard.field.autocapitalizationType = .sentences
            keyboard.controller.textDidChange(nil)
            keyboard.type(text)
            #expect(keyboard.controller.keyboardView.shiftState == .once, "\(text)")
        }
    }
}

/// Abbreviations with periods in the dictionary (2026-11-12).
extension KeyboardBehaviorTests {
    @Test func aPeriodTypedAfterASwipedAbbreviationIsNotDoubled() throws {
        let keyboard = try KeyboardHarness()
        keyboard.swipe("Mr.", "Mr")
        keyboard.type(".")
        #expect(keyboard.text == "Mr.", "duplicate period is swallowed and defers trailing space")
        keyboard.type("smith")
        #expect(keyboard.text == "Mr. smith", "deferred space materializes before the next word")
        let plain = try KeyboardHarness()
        plain.swipe("hello")
        plain.type(".")
        #expect(plain.text == "hello.", "trailing space is deferred until the next word")
    }
}
