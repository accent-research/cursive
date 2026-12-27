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

        // Consistent large inlier shifts (0.70 <= 0.80) clamp at maxOffset (0.65).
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

/// Tests for `T2.1`: Stage-2 regularized 2×2 affine adaptation, innovation-gated drift tracking,
/// and non-Latin `CVLX` v2 spatial tap calibration (`.nan`-padded layouts, 24-key Greek, Hangul).
@MainActor
struct AffineAndNonLatinTouchCalibrationTests {
    private static let latinCentres = LetterLayout.qwerty.keyCentres

    private func makeContext(
        word: String,
        script: ScriptAlphabet = .latin,
        centres: [TapPoint],
        shift: (TapPoint) -> (Float, Float)
    ) throws -> TapContext {
        let key = try #require(script.key(for: word))
        let points = key.map { idx -> TapPoint in
            let centre = centres[Int(idx)]
            let (dx, dy) = shift(centre)
            return TapPoint(x: centre.x + dx, y: centre.y + SessionTouchCalibration.priorMuY + dy)
        }
        return TapContext(points: points, keyCentres: centres)
    }

    @Test func affineJacobianLearnsRadialCompressionAndVerticalShear() throws {
        var calibration = SessionTouchCalibration.empty
        let centres = Self.latinCentres
        let warp: (TapPoint) -> (Float, Float) = { point in
            // Outer keys pull inward toward x=4.5; top row taps high, bottom row taps low.
            (Float(-0.08) * (point.x - 4.5), Float(0.14) * (point.y - 1.0))
        }
        for word in ["qaz", "plm", "top", "bot", "quiz", "palm", "qaz", "plm", "top", "bot"] {
            let ctx = try makeContext(word: word, centres: centres, shift: warp)
            calibration.recordConfirmedWord(word, tapContext: ctx)
        }
        let jac = calibration.affineJacobian()
        #expect(jac.jXX < -0.05)
        #expect(jac.jYY > 0.04)

        func shift(of letter: Character) throws -> TapPoint {
            let index = Int(try #require(letter.asciiValue) - 97)
            return calibration.offset(for: centres[index], in: centres)
        }
        let qShift = try shift(of: "q")
        let tShift = try shift(of: "t")
        let pShift = try shift(of: "p")
        let yShift = try shift(of: "y")
        let bShift = try shift(of: "b")
        #expect(qShift.x > tShift.x)
        #expect(pShift.x < yShift.x)
        #expect(qShift.y < bShift.y)
    }

    @Test func innovationGateTracksProgressiveDriftPastOldCapWhileRejectingOutlier() throws {
        var calibration = SessionTouchCalibration.empty
        let centres = Self.latinCentres
        for drift in [Float(0.25), 0.35, 0.45, 0.55] {
            for _ in 0 ..< 4 {
                let ctx = try makeContext(word: "hill", centres: centres) { _ in (drift, 0) }
                calibration.recordConfirmedWord("hill", tapContext: ctx)
            }
        }
        let adapted = calibration.rightOffset().x
        #expect(adapted > 0.36)
        #expect(adapted <= SessionTouchCalibration.maxOffset)

        let before = calibration
        let wild = try makeContext(word: "hill", centres: centres) { _ in (adapted + 1.3, 0) }
        calibration.recordConfirmedWord("hill", tapContext: wild)
        #expect(calibration.right.count == before.right.count)
    }

    @Test func nanPaddedCyrillicArabicHebrewAccumulateAndRescueHighIndexLetters() throws {
        struct LayoutSample {
            let layout: LetterLayout
            let script: ScriptAlphabet
            let words: [String]
            let expectsNaN: Bool
        }
        let samples: [LayoutSample] = [
            .init(layout: .jcuken, script: .cyrillic, words: ["привет", "яблоко"], expectsNaN: true),
            .init(layout: .arabic, script: .arabic, words: ["سلام", "يوم"], expectsNaN: true),
            .init(layout: .hebrew, script: .hebrew, words: ["שלום", "ילד"], expectsNaN: false),
        ]
        for sample in samples {
            let centres = sample.layout.keyCentres
            #expect(centres.contains { $0.x.isNaN || $0.y.isNaN } == sample.expectsNaN)
            let split = SessionTouchCalibration.splitX(for: centres)
            #expect(!split.isNaN)

            var calibration = SessionTouchCalibration.empty
            let firstCtx = try makeContext(word: sample.words[0], script: sample.script, centres: centres) { _ in
                (0.15, 0.05)
            }
            calibration.recordConfirmedWord(sample.words[0], tapContext: firstCtx, script: sample.script)
            let countAfterFirst = calibration.left.count + calibration.right.count
            #expect(countAfterFirst > 0)

            let secondCtx = try makeContext(word: sample.words[1], script: sample.script, centres: centres) { _ in
                (0.15, 0.05)
            }
            calibration.recordConfirmedWord(sample.words[1], tapContext: secondCtx, script: sample.script)
            let countAfterSecond = calibration.left.count + calibration.right.count
            #expect(countAfterSecond > countAfterFirst)
            #expect(calibration.calibrated(secondCtx).calibratedCentres != nil)
        }

        // High-index (>= 26) Cyrillic rescue via spatial candidate search.
        let ruCentres = LetterLayout.jcuken.keyCentres
        let ruKey = try #require(ScriptAlphabet.cyrillic.key(for: "яю"))
        #expect(ruKey.allSatisfy { $0 >= 26 })
        let ruData = try LexiconBuilder.build([.init(spelling: "яю", count: 500_000)], script: .cyrillic)
        let ruLex = try #require(Lexicon(data: ruData))
        let ruTaps = try makeContext(word: "яю", script: .cyrillic, centres: ruCentres) { _ in (0, 0) }
        let blendIdx = ruKey[0]
        let wrongChar: Character = "ч"
        let typed = "\(wrongChar)ю"
        let wrongKey = try #require(ScriptAlphabet.cyrillic.key(for: typed))
        let blendPt = TapPoint(
            x: (ruCentres[Int(blendIdx)].x + ruCentres[Int(wrongKey[0])].x) * 0.5,
            y: ruCentres[Int(blendIdx)].y + SessionTouchCalibration.priorMuY
        )
        let spatial = TapContext(points: [blendPt, ruTaps.points[1]], keyCentres: ruCentres)
        #expect(Autocorrection.spatialPlausibleCandidates(
            for: wrongKey, tapContext: spatial, lexicons: [ruLex], model: .standard
        ).keys.contains("яю"))
    }

    @Test func greekTwentyFourKeyLayoutAndSpaceSeamRunWithoutBoundsCrash() throws {
        let centres = LetterLayout.greek.keyCentres
        #expect(centres.count == 24)
        let lexData = try LexiconBuilder.build(
            [.init(spelling: "και", count: 900_000), .init(spelling: "ναι", count: 500_000)], script: .greek
        )
        let greekLex = try #require(Lexicon(data: lexData))
        var calibration = SessionTouchCalibration.empty
        let ctx = try makeContext(word: "και", script: .greek, centres: centres) { _ in (0.12, 0.0) }
        calibration.recordConfirmedWord("και", tapContext: ctx, script: .greek)
        let calibrated = calibration.calibrated(ctx)
        #expect(calibrated.calibratedCentres?.count == 24)
        #expect(Autocorrection.spaceSeamGeometry(for: ctx, tapCount: 3) != nil)

        let greekKey = try #require(ScriptAlphabet.greek.key(for: "ναο"))
        let nuIdx = Int(try #require(ScriptAlphabet.greek.primaryKeyIndex(for: "ν")))
        let alphaIdx = Int(try #require(ScriptAlphabet.greek.primaryKeyIndex(for: "α")))
        let iotaIdx = Int(try #require(ScriptAlphabet.greek.primaryKeyIndex(for: "ι")))
        let omicronIdx = Int(try #require(ScriptAlphabet.greek.primaryKeyIndex(for: "ο")))
        let blend = TapPoint(
            x: (centres[omicronIdx].x + centres[iotaIdx].x) * 0.5,
            y: centres[iotaIdx].y + SessionTouchCalibration.priorMuY
        )
        let pts = [
            TapPoint(x: centres[nuIdx].x, y: centres[nuIdx].y + SessionTouchCalibration.priorMuY),
            TapPoint(x: centres[alphaIdx].x, y: centres[alphaIdx].y + SessionTouchCalibration.priorMuY),
            blend,
        ]
        let spatial = TapContext(points: pts, keyCentres: centres)
        let rescued = Autocorrection.evaluateTapTurn(
            for: "ναο", lexicons: [greekLex], strength: .balanced, atSentenceStart: false, tapContext: spatial
        ).outcome?.replacement
        #expect(rescued == "ναι" || Autocorrection.spatialPlausibleCandidates(
            for: greekKey, tapContext: spatial, lexicons: [greekLex], model: .standard
        ).keys.contains("ναι"))
    }

    @Test func koreanHangulComposedSyllableCapturesThreeJamoTapsAndCalibrates() throws {
        var settings = KeyboardHarness.testSettings
        settings.primaryLanguage = .ko
        settings.enabledLanguages = [.ko]
        let harness = try KeyboardHarness(text: "", settings: settings)
        let view = harness.controller.keyboardView
        harness.controller.activeLanguage = .ko
        view.language = .ko
        view.letterLayout = .korean2Beolsik
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 260)
        view.layoutIfNeeded()

        for jamo in ["ㅎ", "ㅏ", "ㄴ"] {
            let key = try #require(view.keyViews.joined().first {
                if case let .character(label) = $0.spec.action { return label == jamo }
                return false
            })
            view.tap(at: key.center)
            harness.controller.textDidChange(nil)
        }
        #expect(harness.text == "한")
        let tapContext = try #require(view.takeWordTapContext(for: "한"))
        #expect(tapContext.points.count == 3)
        var calibration = SessionTouchCalibration.empty
        calibration.recordConfirmedWord("한", tapContext: tapContext, script: .hangul)
        #expect(calibration.left.count + calibration.right.count == 3)
    }
}
