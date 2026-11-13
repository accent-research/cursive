@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Automatic correction through the real keyboard controller: a tapped typo is corrected when
/// it's finished by the space bar or by punctuation (user report 2026-11-13 that punctuation
/// didn't; the controller does, so this guards it).
@MainActor
struct AutocorrectBehaviorTests {
    private func harness() throws -> KeyboardHarness {
        var settings = KeyboardHarness.adaptingSettings
        settings.autocorrectEnabled = true
        let harness = try KeyboardHarness(text: "We said ", settings: settings)
        let lexicon = try #require(harness.controller.lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    @Test(arguments: [KeyAction.space, .character("."), .character(","), .character("?"), .character("!")])
    func correctsBeforeTheSeparator(_ separator: KeyAction) throws {
        let harness = try harness()
        harness.type("helo")
        harness.tap(separator)
        #expect(harness.text.hasPrefix("We said hello"), "got \\(harness.text)")
    }

    @Test func splitsALetterTappedForTheSpaceBar() throws {
        let harness = try harness()
        harness.type("hellonworld")
        harness.tap(.space)
        #expect(harness.text == "We said hello world ")
        harness.tap(.backspace) // a backspace right after puts the original back
        #expect(harness.text == "We said hellonworld")
    }
}
