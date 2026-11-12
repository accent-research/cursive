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

    @Test func fieldsThatTurnSmartPunctuationOffAreRespected() throws {
        let keyboard = try KeyboardHarness()
        keyboard.field.smartDashesType = .no
        keyboard.field.smartQuotesType = .no
        keyboard.type("wait-- \"hi\"")
        #expect(keyboard.text == "wait-- \"hi\"")
    }
}
