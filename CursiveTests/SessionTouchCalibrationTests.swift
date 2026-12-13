@testable import Cursive
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Unit and controller-lifecycle tests for `SessionTouchCalibration` (Roadmap §4 Priority 2):
/// the conjugate-prior per-half touch offsets, their geometry reset, the undone-autocorrection
/// guard, and the clears on document switch, Private Mode and session end.
@MainActor
struct SessionTouchCalibrationTests {
    private static let centres = LetterLayout.qwerty.keyCentres

    /// A `TapContext` for `word` whose taps sit at `(centre.x + dx, centre.y + priorMuY + dy)`.
    private func tapContext(
        for word: String, dx: Float = 0, dy: Float = 0, centres: [TapPoint] = Self.centres
    ) -> TapContext {
        let key = word.utf8.map { $0 - 97 }
        let points = key.map { char in
            let centre = centres[Int(char)]
            return TapPoint(x: centre.x + dx, y: centre.y + SessionTouchCalibration.priorMuY + dy)
        }
        return TapContext(points: points, keyCentres: centres)
    }

    @Test func coldCalibrationIsExactIdentity() {
        let calibration = SessionTouchCalibration.empty
        #expect(calibration.isEmpty)
        let context = tapContext(for: "the")
        let calibrated = calibration.calibrated(context)
        #expect(calibrated == context)
        #expect(calibrated.calibratedCentres == nil)
        #expect(calibrated.effectiveCentres == Self.centres)
        #expect(calibration.leftOffset() == TapPoint(x: 0, y: 0))
        #expect(calibration.rightOffset() == TapPoint(x: 0, y: 0))
    }

    @Test func conjugatePosteriorAdaptsIndependentlyPerHalfAndClampsOutliers() {
        var calibration = SessionTouchCalibration.empty
        // 20 confirmed right-half taps ("hill" x5), each shifted (+0.24, +0.16) on top of the
        // (0, +0.14) prior: mean = 20 * shift / (5 prior + 20 taps) = 0.80 of (+0.24, +0.16).
        for _ in 0 ..< 5 {
            calibration.recordConfirmedWord("hill", tapContext: tapContext(for: "hill", dx: 0.24, dy: 0.16))
        }
        let right = calibration.rightOffset()
        #expect(abs(right.x - 0.192) < 0.005)
        #expect(abs(right.y - 0.128) < 0.005)
        #expect(calibration.leftOffset() == TapPoint(x: 0, y: 0))

        // Wild outliers (rx = 1.2 > maxObservationResidual) are ignored entirely.
        var outlier = SessionTouchCalibration.empty
        outlier.recordConfirmedWord("hill", tapContext: tapContext(for: "hill", dx: 1.2, dy: 0))
        #expect(outlier.isEmpty)
        #expect(outlier.right == SessionTouchCalibration.HalfAccumulator())

        // Consistent large inlier shifts (0.70 <= 0.75) clamp at maxOffset (0.35).
        var clamped = SessionTouchCalibration.empty
        for _ in 0 ..< 25 {
            clamped.recordConfirmedWord("hill", tapContext: tapContext(for: "hill", dx: 0.70, dy: -0.70))
        }
        let cap = SessionTouchCalibration.maxOffset
        #expect(clamped.rightOffset() == TapPoint(x: cap, y: -cap))
    }

    @Test func geometryChangeResetsAdapter() {
        var calibration = SessionTouchCalibration.empty
        calibration.recordConfirmedWord("hill", tapContext: tapContext(for: "hill", dx: 0.24, dy: 0.16))
        #expect(calibration.right.count == 4)
        // The same word on geometry shifted by 0.2 pitches (> geometryTolerance) resets prior counts first.
        let shifted = Self.centres.map { TapPoint(x: $0.x + 0.2, y: $0.y) }
        calibration.recordConfirmedWord("hill", tapContext: tapContext(for: "hill", centres: shifted))
        #expect(calibration.left == SessionTouchCalibration.HalfAccumulator())
        #expect(calibration.right.count == 4)
        #expect(abs(calibration.rightOffset().x) < 1e-5)
        #expect(abs(calibration.rightOffset().y) < 1e-5)
    }

    private func makeHarness(text: String = "We said ") throws -> KeyboardHarness {
        var settings = KeyboardHarness.testSettings
        settings.autocorrectEnabled = true
        let harness = try KeyboardHarness(text: text, settings: settings)
        let lexicon = try #require(harness.controller.lexicon)
        harness.controller.decoderEngine = TestModels.engine(lexicon: lexicon)
        return harness
    }

    private func physicalType(_ text: String, in harness: KeyboardHarness, dx: CGFloat = 0, dy: CGFloat = 0) throws {
        let view = harness.controller.keyboardView
        for char in text {
            if char == " " {
                harness.tap(.space)
            } else {
                let target = String(char).lowercased()
                let key = try #require(view.keyViews.joined().first {
                    if case let .character(label) = $0.spec.action { return label.lowercased() == target }
                    return false
                })
                view.tap(at: CGPoint(x: key.center.x + dx, y: key.center.y + dy))
                harness.controller.textDidChange(nil)
                harness.controller.flushBarWork()
            }
        }
    }

    @Test func undoneAutocorrectionDoesNotPolluteCalibration() throws {
        let harness = try makeHarness()
        let controller = harness.controller
        // "hellp " (5 taps) autocorrects to "hello " (5 letters); backspace undoes and clears pendingTouchTurn.
        try physicalType("hellp ", in: harness, dx: 2)
        #expect(harness.text == "We said hello ")
        harness.tap(.backspace)
        #expect(harness.text == "We said hellp")
        try physicalType(" the world ", in: harness, dx: 2)
        // Only "the" (3 taps) was confirmed when "world " finished; undone "hellp" (5 taps) was dropped.
        #expect(controller.touchCalibration.left.count + controller.touchCalibration.right.count == 3)
    }

    @Test func clearsOnFieldSwitchPrivateModeAndEndSession() throws {
        let harness = try makeHarness()
        let controller = harness.controller
        // Finishing a second physically tapped word confirms the first word's taps in touchCalibration.
        try physicalType("hello world ", in: harness, dx: 2)
        #expect(!controller.touchCalibration.isEmpty)

        harness.environment.field = FakeTextField(text: "We said ")
        controller.textDidChange(nil)
        #expect(controller.touchCalibration.isEmpty)

        try physicalType("hello world ", in: harness, dx: 2)
        #expect(!controller.touchCalibration.isEmpty)
        controller.setPrivateMode(true)
        #expect(controller.touchCalibration.isEmpty)

        controller.setPrivateMode(false)
        try physicalType("hello world ", in: harness, dx: 2)
        #expect(!controller.touchCalibration.isEmpty)
        harness.close()
        #expect(controller.touchCalibration.isEmpty)
    }
}
