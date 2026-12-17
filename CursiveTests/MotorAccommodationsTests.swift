@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Coverage for Roadmap §5.2.5: Sticky Shift, Sticky 123 (tap for 1 char, hold or action to lock),
/// and configurable tap-drift thresholds for tremor tolerance.
@MainActor
@Suite(.serialized)
struct MotorAccommodationsTests {
    private final class SwipeSpyDelegate: KeyboardViewDelegate {
        var swipes: [SwipePath] = []
        var lockedNumbersCount = 0

        func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe path: SwipePath, candidates _: [String]) {
            swipes.append(path)
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }

        func keyboardViewLockNumbers(_ view: KeyboardView) {
            lockedNumbersCount += 1
            view.setLayer(.numbers)
        }
    }

    private func makeSwipeView(tapDriftThreshold: Double = 1.0) -> (KeyboardView, SwipeSpyDelegate) {
        let view = KeyboardView(theme: .amber)
        view.decodesInBackground = false
        view.settings.liveSwipePreview = false
        view.settings.swipeUpToCapitalize = false
        view.settings.tapDriftThreshold = tapDriftThreshold
        view.frame = CGRect(
            x: 0, y: 0, width: 393,
            height: KeyboardView.preferredHeight(isLandscape: false) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let delegate = SwipeSpyDelegate()
        view.delegate = delegate
        return (view, delegate)
    }

    private func keyCap(for action: KeyAction, in view: KeyboardView) throws -> KeyCapView {
        try #require(view.keyViews.joined().first { $0.spec.action == action })
    }

    // MARK: - Sticky Shift

    @Test func stickyShiftLocksCapsOnSlowSecondTapAndUnlocksOnThird() throws {
        var offSettings = KeyboardHarness.testSettings
        offSettings.stickyShift = false
        let regular = try KeyboardHarness(text: "hello ", settings: offSettings)
        #expect(regular.controller.keyboardView.shiftState == .off)
        regular.controller.keyboardView(regular.controller.keyboardView, didTrigger: .shift)
        #expect(regular.controller.keyboardView.shiftState == .once)
        regular.controller.lastShiftTap = Date(timeIntervalSinceNow: -0.45)
        regular.controller.keyboardView(regular.controller.keyboardView, didTrigger: .shift)
        #expect(regular.controller.keyboardView.shiftState == .off)

        var stickySettings = KeyboardHarness.testSettings
        stickySettings.stickyShift = true
        let sticky = try KeyboardHarness(text: "hello ", settings: stickySettings)
        #expect(sticky.controller.keyboardView.shiftState == .off)
        sticky.controller.keyboardView(sticky.controller.keyboardView, didTrigger: .shift)
        #expect(sticky.controller.keyboardView.shiftState == .once)
        sticky.controller.lastShiftTap = Date(timeIntervalSinceNow: -5.0)
        sticky.controller.keyboardView(sticky.controller.keyboardView, didTrigger: .shift)
        #expect(sticky.controller.keyboardView.shiftState == .locked)
        sticky.type("ab")
        #expect(sticky.text == "hello AB")
        sticky.controller.keyboardView(sticky.controller.keyboardView, didTrigger: .shift)
        #expect(sticky.controller.keyboardView.shiftState == .off)
    }

    @Test func shiftAccessibilityActionTogglesCapsLock() throws {
        let harness = try KeyboardHarness()
        let view = harness.controller.keyboardView
        view.shiftState = .once
        let shiftKey = try keyCap(for: .shift, in: view)
        let lockAction = try #require(shiftKey.accessibilityCustomActions?.first { $0.name == "Caps lock" })
        #expect(lockAction.actionHandler?(lockAction) == true)
        #expect(view.shiftState == .locked)

        let unlockAction = try #require(
            shiftKey.accessibilityCustomActions?.first { $0.name == "Turn off caps lock" }
        )
        #expect(unlockAction.actionHandler?(unlockAction) == true)
        #expect(view.shiftState == .off)
    }

    // MARK: - Sticky 123

    @Test func stickyNumbersReturnsAfterOneDigitOrSymbolEvenViaMoreSymbols() throws {
        var settings = KeyboardHarness.testSettings
        settings.stickyNumbers = true
        let harness = try KeyboardHarness(text: "Value ", settings: settings)
        let view = harness.controller.keyboardView

        harness.tap(.switchLayer(.numbers))
        #expect(view.currentLayer == .numbers)
        harness.tap(.character("5"))
        #expect(harness.text == "Value 5")
        #expect(view.currentLayer == .letters)

        harness.tap(.switchLayer(.numbers))
        #expect(view.currentLayer == .numbers)
        harness.tap(.backspace)
        #expect(harness.text == "Value ")
        #expect(view.currentLayer == .numbers)
        harness.tap(.switchLayer(.symbols))
        #expect(view.currentLayer == .symbols)
        harness.tap(.character("§"))
        #expect(harness.text == "Value §")
        #expect(view.currentLayer == .letters)
    }

    @Test func stickyNumbersCanLockViaDelegateHoldOrAccessibilityAction() throws {
        var settings = KeyboardHarness.testSettings
        settings.stickyNumbers = true
        let harness = try KeyboardHarness(text: "Pin ", settings: settings)
        let view = harness.controller.keyboardView

        let numbersKey = try keyCap(for: .switchLayer(.numbers), in: view)
        let lockAction = try #require(numbersKey.accessibilityCustomActions?.first { $0.name == "Lock numbers" })
        #expect(lockAction.actionHandler?(lockAction) == true)
        #expect(view.currentLayer == .numbers)
        harness.type("50")
        #expect(harness.text == "Pin 50")
        #expect(view.currentLayer == .numbers)

        harness.tap(.space)
        #expect(view.currentLayer == .letters)

        // Holding 123 triggers lock delegate without one-shot auto-return.
        view.setLayer(.letters)
        let keyAgain = try keyCap(for: .switchLayer(.numbers), in: view)
        let dummyTouch = UITouch()
        let id = ObjectIdentifier(dummyTouch)
        view.activeTouches[id] = keyAgain
        view.holdCandidate = KeyboardView.HoldCandidate(touch: id, origin: keyAgain.center)
        view.holdFired()
        #expect(view.currentLayer == .numbers)
        harness.type("12")
        #expect(view.currentLayer == .numbers)
    }

    @Test func numbersAndPunctuationFieldStartsLockedEvenWhenStickyNumbersIsOn() throws {
        var settings = KeyboardHarness.testSettings
        settings.stickyNumbers = true
        let harness = try KeyboardHarness(settings: settings)
        harness.field.keyboardType = .numbersAndPunctuation
        harness.controller.textDidChange(nil)
        #expect(harness.controller.keyboardView.currentLayer == .numbers)
        harness.type("42")
        #expect(harness.controller.keyboardView.currentLayer == .numbers)
    }

    // MARK: - Tap Drift Threshold

    @Test func tapDriftThresholdFiltersTremorDriftWithoutBlockingSwipes() throws {
        let (defaultView, defaultSpy) = makeSwipeView(tapDriftThreshold: 1.0)
        let keyGDefault = try keyCap(for: .character("g"), in: defaultView)
        let keyHDefault = try keyCap(for: .character("h"), in: defaultView)
        let driftOffset = keyGDefault.bounds.width * 1.2
        defaultView.beginSwipeTracking(
            id: ObjectIdentifier(defaultView), at: keyGDefault.center, time: 0, on: keyGDefault
        )
        let driftPoint = CGPoint(x: keyGDefault.center.x + driftOffset, y: keyGDefault.center.y)
        #expect(defaultView.trackSwipe([(driftPoint, 0.05), (keyHDefault.center, 0.08)]))
        if let tracking = defaultView.swipeTracking {
            defaultView.finishSwipe(tracking, lastTouch: nil)
        }
        #expect(defaultSpy.swipes.count == 1)

        let (tolerantView, tolerantSpy) = makeSwipeView(tapDriftThreshold: 1.6)
        #expect(tolerantView.effectiveHoldSlop == KeyboardView.holdSlop * 1.6)
        let keyF = try keyCap(for: .character("f"), in: tolerantView)
        let keyG = try keyCap(for: .character("g"), in: tolerantView)
        let keyP = try keyCap(for: .character("p"), in: tolerantView)

        // 1.2-key oscillation stays a tap rather than firing a spurious swipe.
        tolerantView.beginSwipeTracking(id: ObjectIdentifier(tolerantView), at: keyF.center, time: 0, on: keyF)
        let tolerantDrift = CGPoint(x: keyF.center.x + keyF.bounds.width * 1.2, y: keyF.center.y)
        #expect(!tolerantView.trackSwipe([(tolerantDrift, 0.04), (keyG.center, 0.08), (keyF.center, 0.12)]))
        #expect(tolerantSpy.swipes.isEmpty)

        // A deliberate multi-key swipe beyond 1.6 key widths still triggers and decodes.
        tolerantView.beginSwipeTracking(id: ObjectIdentifier(tolerantView), at: keyF.center, time: 0, on: keyF)
        #expect(tolerantView.trackSwipe([(keyG.center, 0.05), (keyP.center, 0.15)]))
        if let tracking = tolerantView.swipeTracking {
            tolerantView.finishSwipe(tracking, lastTouch: nil)
        }
        #expect(tolerantSpy.swipes.count == 1)
    }
}
