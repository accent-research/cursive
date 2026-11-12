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
        #expect(keyboard.text == "so…")
    }

    @Test func straightQuotesBecomeCurly() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("she said \"hi\" and it's")
        #expect(keyboard.text == "she said “hi” and it’s")
    }

    @Test func smartPunctuationOffLeavesThemStraight() throws {
        var settings = KeyboardHarness.adaptingSettings
        settings.smartPunctuationEnabled = false
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.type("wait-- so... \"hi\" it's")
        #expect(keyboard.text == "wait-- so... \"hi\" it's")
    }

    @Test func evenWhereAppsTurnItOffOverridesTheField() throws {
        // User, 2026-11-12: the Claude app and some websites report "off" ("smart -n").
        var settings = KeyboardHarness.adaptingSettings
        settings.smartPunctuationEverywhere = true
        let keyboard = try KeyboardHarness(settings: settings)
        keyboard.field.smartDashesType = .no
        keyboard.field.smartQuotesType = .no
        keyboard.type("wait-- \"hi\"")
        #expect(keyboard.text == "wait— “hi”")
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
        #expect(keyboard.text == "(see this). ")
        let quoted = try KeyboardHarness()
        quoted.type("she said \"hi\"  ")
        #expect(quoted.text == "she said “hi”. ")
    }

    @Test func doubleSpaceAddsNoSecondPeriodAfterAQuotedSentence() throws {
        let keyboard = try KeyboardHarness()
        keyboard.type("she said \"hi.\"  ")
        #expect(keyboard.text == "she said “hi.”  ")
    }

    @Test func aSentenceEndingInAQuoteOrBracketCapitalisesTheNextWord() throws {
        for text in ["she said \"hi.\" ", "(see this.) ", "done. "] {
            let keyboard = try KeyboardHarness()
            keyboard.field.autocapitalizationType = .sentences
            keyboard.controller.textDidChange(nil)
            keyboard.type(text)
            #expect(keyboard.controller.keyboardView.shiftState == .once, "\(text)")
        }
    }
}
