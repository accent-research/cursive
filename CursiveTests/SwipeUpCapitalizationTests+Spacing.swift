@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Chained single-letter swipe-up spacing and Backspace-over-space auto-space suppression.
@MainActor
extension SwipeUpCapitalizationIntegrationTests {
    @Test func singleLetterSwipeUpChainsWithoutSpacesAndHonorsExplicitSpace() throws {
        var capPath = SwipePath(points: [], width: 1, height: 1)
        capPath.capitalizesFirstLetter = true

        let standalone = try KeyboardHarness(text: "")
        standalone.controller.keyboardView.shiftState = .off
        standalone.controller.keyboardView(standalone.controller.keyboardView, didSwipe: capPath, candidates: ["p"])
        standalone.controller.textDidChange(nil)
        standalone.controller.keyboardView(standalone.controller.keyboardView, didSwipe: capPath, candidates: ["r"])
        standalone.controller.textDidChange(nil)
        #expect(standalone.text == "PR")

        let inSentence = try KeyboardHarness(text: "hello")
        inSentence.controller.keyboardView.shiftState = .off
        inSentence.controller.keyboardView(inSentence.controller.keyboardView, didSwipe: capPath, candidates: ["p"])
        inSentence.controller.textDidChange(nil)
        inSentence.controller.keyboardView(inSentence.controller.keyboardView, didSwipe: capPath, candidates: ["r"])
        inSentence.controller.textDidChange(nil)
        #expect(inSentence.text == "hello PR")
        let wordPath = SwipePath(points: [], width: 1, height: 1)
        inSentence.controller.keyboardView(
            inSentence.controller.keyboardView, didSwipe: wordPath, candidates: ["merged"]
        )
        inSentence.controller.textDidChange(nil)
        #expect(inSentence.text == "hello PR merged")

        let spaced = try KeyboardHarness(text: "")
        spaced.controller.keyboardView.shiftState = .off
        spaced.controller.keyboardView(spaced.controller.keyboardView, didSwipe: capPath, candidates: ["p"])
        spaced.controller.textDidChange(nil)
        spaced.tap(.space)
        spaced.controller.keyboardView(spaced.controller.keyboardView, didSwipe: capPath, candidates: ["r"])
        spaced.controller.textDidChange(nil)
        #expect(spaced.text == "P R")
    }

    @Test func backspaceOverSpaceSuppressesNextSwipeAutoSpaceAndRespectsCapsLock() throws {
        var capPath = SwipePath(points: [], width: 1, height: 1)
        capPath.capitalizesFirstLetter = true
        let wordPath = SwipePath(points: [], width: 1, height: 1)

        let acronym = try KeyboardHarness(text: "P ")
        acronym.controller.keyboardView.shiftState = .off
        acronym.tap(.backspace)
        acronym.controller.keyboardView(acronym.controller.keyboardView, didSwipe: capPath, candidates: ["r"])
        acronym.controller.textDidChange(nil)
        #expect(acronym.text == "PR")

        let mixedCase = try KeyboardHarness(text: "i ")
        mixedCase.controller.keyboardView.shiftState = .off
        mixedCase.tap(.backspace)
        mixedCase.controller.keyboardView(mixedCase.controller.keyboardView, didSwipe: capPath, candidates: ["o"])
        mixedCase.controller.textDidChange(nil)
        #expect(mixedCase.text == "iO")
        mixedCase.controller.keyboardView(mixedCase.controller.keyboardView, didSwipe: capPath, candidates: ["s"])
        mixedCase.controller.textDidChange(nil)
        #expect(mixedCase.text == "iOS")

        let compound = try KeyboardHarness(text: "black ")
        compound.controller.keyboardView.shiftState = .off
        compound.tap(.backspace)
        compound.controller.keyboardView(compound.controller.keyboardView, didSwipe: wordPath, candidates: ["bird"])
        compound.controller.textDidChange(nil)
        #expect(compound.text == "blackbird")

        let capsLocked = try KeyboardHarness(text: "HELLO")
        capsLocked.controller.keyboardView.shiftState = .locked
        capsLocked.controller.keyboardView(capsLocked.controller.keyboardView, didSwipe: capPath, candidates: ["a"])
        capsLocked.controller.textDidChange(nil)
        #expect(capsLocked.text == "HELLO A")
    }
}
