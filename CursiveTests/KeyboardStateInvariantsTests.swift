@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Deterministic 64-bit PRNG for seeded test suites (`PairDecodingTests`, `KeyboardStateInvariantsTests`).
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        Int(next() % UInt64(upperBound))
    }
}

/// Seeded stateful invariant tests (Roadmap §1.2.4): exercises `KeyboardHarness` with deterministic
/// action sequences, lagged/windowed `FakeTextField` reports, `typeWithoutFlushing`, private/sensitive/
/// blind fields, and `endSession()` lifecycle boundaries.
@MainActor
struct KeyboardStateInvariantsTests {
    private static let letters = ["a", "e", "h", "l", "o", "t", "n", "s"]

    @Test func seededActionSequencesMaintainUniversalInvariants() throws {
        for seed: UInt64 in 1 ... 6 {
            var rng = SplitMix64(seed: seed)
            var settings = KeyboardSettings.defaults
            settings.learnPhrases = true
            let keyboard = try KeyboardHarness(settings: settings)
            for _ in 0 ..< 25 {
                performAction(&rng, on: keyboard)
            }
            keyboard.field.lagSteps = 0
            keyboard.field.contextWindow = nil
            keyboard.controller.flushBarWork()
            for (_, count) in keyboard.controller.learnedWords.counts {
                #expect(count >= 0)
            }
            // The keyboard goes away and the field lets go of it: nothing reads its traits after.
            keyboard.controller.viewWillDisappear(false)
            keyboard.field.isDetached = true
            keyboard.controller.endSession()
            #expect(keyboard.field.traitReadsWhileDetached == 0)
        }
    }

    private func performAction(_ rng: inout SplitMix64, on keyboard: KeyboardHarness) {
        switch rng.nextInt(upperBound: 7) {
        case 0, 1:
            keyboard.tap(.character(Self.letters[rng.nextInt(upperBound: Self.letters.count)]))
        case 2:
            keyboard.tap(.space)
        case 3:
            keyboard.backspace()
        case 4:
            keyboard.typeWithoutFlushing(Self.letters[rng.nextInt(upperBound: Self.letters.count)])
        case 5:
            keyboard.field.adjustTextPosition(byCharacterOffset: rng.nextInt(upperBound: 3) - 1)
            keyboard.controller.selectionDidChange(nil)
        default:
            keyboard.field.lagSteps = rng.nextInt(upperBound: 2)
            keyboard.field.contextWindow = rng.nextInt(upperBound: 2) == 0 ? 20 : nil
        }
    }

    @Test func privateSensitiveAndBlindFieldsNeverLearnOrRetainSession() throws {
        let manualPrivate = try KeyboardHarness()
        manualPrivate.controller.setPrivateMode(true)
        assertZeroRetention(in: manualPrivate)

        let secure = try KeyboardHarness()
        secure.field.isSecureTextEntry = true
        secure.controller.textDidChange(nil)
        assertZeroRetention(in: secure)

        let password = try KeyboardHarness()
        password.field.textContentType = .password
        password.controller.textDidChange(nil)
        assertZeroRetention(in: password)

        let blind = try KeyboardHarness()
        blind.field.reportedBefore = ""
        blind.field.reportedAfter = ""
        assertZeroRetention(in: blind)
    }

    private func assertZeroRetention(in keyboard: KeyboardHarness) {
        keyboard.type("xyzzy ")
        keyboard.type("xyzzy ")
        keyboard.controller.endSession()
        #expect(keyboard.controller.learnedWords.counts["xyzzy"] == nil)
        #expect(!keyboard.controller.sessionCache.contains("xyzzy"))
    }

    @Test func oneBackspaceUndoRestoresPreAutocorrectWord() throws {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let keyboard = try KeyboardHarness(text: "We ", settings: settings)
        let lexicon = try #require(keyboard.controller.lexicon)
        keyboard.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        keyboard.type("helo ")
        #expect(keyboard.text == "We hello ")
        keyboard.backspace()
        #expect(keyboard.text.contains("helo") && !keyboard.text.contains("hello"))
    }
}
