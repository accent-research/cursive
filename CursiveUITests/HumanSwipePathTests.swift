import CoreGraphics
import Foundation
import XCTest

final class HumanSwipePathTests: XCTestCase {
    private let phoneKeySize = CGSize(width: 40, height: 52)

    private func qwertyCentres(for word: String, scale: CGFloat = 1) -> [CGPoint] {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let rowOffsets: [CGFloat] = [0, 0.5, 1.5]
        let keyWidth = phoneKeySize.width * scale
        let keyHeight = phoneKeySize.height * scale
        var lookup: [Character: CGPoint] = [:]
        for (rowIndex, letters) in rows.enumerated() {
            for (colIndex, letter) in letters.enumerated() {
                let x = (CGFloat(colIndex) + rowOffsets[rowIndex] + 0.5) * keyWidth
                let y = (CGFloat(rowIndex) + 0.5) * keyHeight
                lookup[letter] = CGPoint(x: x, y: y)
            }
        }
        return word.compactMap { lookup[$0] }
    }

    private func segmentSpeeds(_ samples: [HumanSwipeSample]) -> [Double] {
        zip(samples, samples.dropFirst()).map { first, second in
            let deltaTime = second.time - first.time
            guard deltaTime > 1e-9 else { return 0 }
            let dist = Double(hypot(second.point.x - first.point.x, second.point.y - first.point.y))
            return dist / deltaTime
        }
    }

    func testDeterminismAndOccurrenceVariation() {
        let centres = qwertyCentres(for: "no")
        let seedZero = HumanSwipePath.seed(for: "no", occurrence: 0)
        let first = HumanSwipePath.generate(through: centres, keySize: phoneKeySize, seed: seedZero)
        let second = HumanSwipePath.generate(through: centres, keySize: phoneKeySize, seed: seedZero)
        XCTAssertEqual(first, second)

        let seedOne = HumanSwipePath.seed(for: "no", occurrence: 1)
        XCTAssertNotEqual(seedZero, seedOne)
        let third = HumanSwipePath.generate(through: centres, keySize: phoneKeySize, seed: seedOne)
        XCTAssertNotEqual(first, third)
    }

    func testTimestampsStrictlyMonotonicAndFittsScaling() throws {
        let shortCentres = qwertyCentres(for: "no")
        let longCentres = qwertyCentres(for: "keyboard")
        let shortSamples = HumanSwipePath.generate(
            through: shortCentres, keySize: phoneKeySize, seed: HumanSwipePath.seed(for: "no")
        )
        let longSamples = HumanSwipePath.generate(
            through: longCentres, keySize: phoneKeySize, seed: HumanSwipePath.seed(for: "keyboard")
        )
        XCTAssertEqual(longSamples.first?.time, 0)
        for pair in zip(longSamples, longSamples.dropFirst()) {
            XCTAssertGreaterThan(pair.1.time, pair.0.time)
        }
        let shortDuration = try XCTUnwrap(shortSamples.last?.time)
        let longDuration = try XCTUnwrap(longSamples.last?.time)
        XCTAssertGreaterThan(longDuration, shortDuration * 3)

        let censorSamples = HumanSwipePath.generate(
            through: qwertyCentres(for: "censorship"),
            keySize: phoneKeySize,
            seed: HumanSwipePath.seed(for: "censorship")
        )
        for samples in [longSamples, censorSamples] {
            for pair in zip(samples, samples.dropFirst()) {
                XCTAssertGreaterThanOrEqual(pair.1.time - pair.0.time, 1.0 / 30.0 - 1e-6)
            }
        }

        let padScale: CGFloat = 2.2
        let padCentres = qwertyCentres(for: "keyboard", scale: padScale)
        let padKeySize = CGSize(width: phoneKeySize.width * padScale, height: phoneKeySize.height * padScale)
        let padSamples = HumanSwipePath.generate(
            through: padCentres, keySize: padKeySize, seed: HumanSwipePath.seed(for: "keyboard")
        )
        let padDuration = try XCTUnwrap(padSamples.last?.time)
        XCTAssertEqual(longDuration, padDuration, accuracy: 1e-9)
    }

    func testGeometryBoundsAndNoOvershoot() throws {
        let params = HumanSwipeParameters.default
        let words = ["swipe", "cursive", "telemetry", "censorship"]
        for word in words {
            let centres = qwertyCentres(for: word)
            let samples = HumanSwipePath.generate(
                through: centres, keySize: phoneKeySize, seed: HumanSwipePath.seed(for: word), parameters: params
            )
            XCTAssertGreaterThan(samples.count, centres.count)
            for sample in samples {
                XCTAssertTrue(sample.point.x.isFinite && sample.point.y.isFinite)
            }

            let first = try XCTUnwrap(samples.first).point
            let firstCentre = try XCTUnwrap(centres.first)
            XCTAssertLessThanOrEqual(
                hypot((first.x - firstCentre.x) / phoneKeySize.width, (first.y - firstCentre.y) / phoneKeySize.height),
                params.maxScatter + 1e-6
            )

            let last = try XCTUnwrap(samples.last).point
            let lastCentre = try XCTUnwrap(centres.last)
            XCTAssertLessThanOrEqual(
                hypot((last.x - lastCentre.x) / phoneKeySize.width, (last.y - lastCentre.y) / phoneKeySize.height),
                params.maxScatter + 1e-6
            )

            let minX = (centres.map(\.x).min() ?? 0) - phoneKeySize.width
            let maxX = (centres.map(\.x).max() ?? 0) + phoneKeySize.width
            let minY = (centres.map(\.y).min() ?? 0) - phoneKeySize.height
            let maxY = (centres.map(\.y).max() ?? 0) + phoneKeySize.height
            for sample in samples {
                XCTAssertGreaterThanOrEqual(sample.point.x, minX, "overshoot on \(word)")
                XCTAssertLessThanOrEqual(sample.point.x, maxX, "overshoot on \(word)")
                XCTAssertGreaterThanOrEqual(sample.point.y, minY, "overshoot on \(word)")
                XCTAssertLessThanOrEqual(sample.point.y, maxY, "overshoot on \(word)")
            }
        }
    }

    func testAngleAwareVelocityProfile() throws {
        // Across-keyboard spans (~9 key widths) give enough 28 Hz samples per segment to resolve
        // the deceleration ramp directly from finite differences.
        let collinear = [CGPoint(x: 40, y: 120), CGPoint(x: 400, y: 120), CGPoint(x: 760, y: 120)]
        let collinearSamples = HumanSwipePath.generate(
            through: collinear, keySize: phoneKeySize, seed: 42
        )
        let collinearSpeeds = segmentSpeeds(collinearSamples)
        let collinearPeak = try XCTUnwrap(collinearSpeeds.max())
        XCTAssertLessThan(try XCTUnwrap(collinearSpeeds.first), collinearPeak * 0.35)
        XCTAssertLessThan(try XCTUnwrap(collinearSpeeds.last), collinearPeak * 0.35)

        let collinearMid = try XCTUnwrap(
            collinearSamples.min { abs($0.point.x - 400) < abs($1.point.x - 400) }
        )
        let midIdx = try XCTUnwrap(collinearSamples.firstIndex(of: collinearMid))
        let speedNearMid = collinearSpeeds[min(max(midIdx - 1, 0), collinearSpeeds.count - 1)]
        XCTAssertGreaterThan(speedNearMid, collinearPeak * 0.50)

        let hairpin = [CGPoint(x: 40, y: 120), CGPoint(x: 400, y: 120), CGPoint(x: 40, y: 120)]
        let hairpinSamples = HumanSwipePath.generate(
            through: hairpin, keySize: phoneKeySize, seed: 42
        )
        let hairpinSpeeds = segmentSpeeds(hairpinSamples)
        let hairpinPeak = try XCTUnwrap(hairpinSpeeds.max())
        XCTAssertLessThan(try XCTUnwrap(hairpinSpeeds.first), hairpinPeak * 0.35)
        XCTAssertLessThan(try XCTUnwrap(hairpinSpeeds.last), hairpinPeak * 0.35)

        let turnIndex = try XCTUnwrap(
            hairpinSamples.enumerated().max { $0.element.point.x < $1.element.point.x }?.offset
        )
        let speedNearTurn = hairpinSpeeds[min(max(turnIndex - 1, 0), hairpinSpeeds.count - 1)]
        XCTAssertLessThan(speedNearTurn, hairpinPeak * 0.25)
    }

    func testTwoLetterWordHasGentleArc() {
        let centres = qwertyCentres(for: "no")
        let samples = HumanSwipePath.generate(
            through: centres, keySize: phoneKeySize, seed: HumanSwipePath.seed(for: "no")
        )
        guard let start = samples.first?.point, let end = samples.last?.point else {
            return XCTFail("expected start and end samples")
        }
        let chordX = end.x - start.x
        let chordY = end.y - start.y
        let chordLen = hypot(chordX, chordY)
        XCTAssertGreaterThan(chordLen, 10)
        let maxDeviation = samples.map { sample -> CGFloat in
            let cross = abs((sample.point.x - start.x) * chordY - (sample.point.y - start.y) * chordX)
            return cross / chordLen
        }.max() ?? 0
        XCTAssertGreaterThan(maxDeviation, 1.0)
        XCTAssertLessThan(maxDeviation, 0.3 * phoneKeySize.height)
    }

    func testDoubledLetterCreatesMicroLoop() throws {
        let single = HumanSwipePath.generate(
            through: qwertyCentres(for: "helo"), keySize: phoneKeySize, seed: 7
        )
        let doubled = HumanSwipePath.generate(
            through: qwertyCentres(for: "hello"), keySize: phoneKeySize, seed: 7
        )
        let singleDuration = try XCTUnwrap(single.last?.time)
        let doubledDuration = try XCTUnwrap(doubled.last?.time)
        XCTAssertGreaterThan(doubled.count, single.count)
        XCTAssertGreaterThan(doubledDuration, singleDuration + 0.05)

        let lCentre = try XCTUnwrap(qwertyCentres(for: "l").first)
        let nearL = doubled.filter { hypot($0.point.x - lCentre.x, $0.point.y - lCentre.y) < phoneKeySize.width }
        let lSpan = (nearL.map(\.point.x).max() ?? 0) - (nearL.map(\.point.x).min() ?? 0)
        XCTAssertGreaterThan(lSpan, 4)
    }

    func testCadenceAndDoubleSpaceRanges() {
        for index in 0 ..< 10 {
            let seed = HumanSwipePath.seed(for: "word", occurrence: index)
            let midPause = HumanSwipePath.wordPause(after: "keyboard", endOfSentence: false, seed: seed)
            XCTAssertGreaterThanOrEqual(midPause, 0.10)
            XCTAssertLessThanOrEqual(midPause, 0.35)

            let endPause = HumanSwipePath.wordPause(after: "keyboard", endOfSentence: true, seed: seed)
            XCTAssertGreaterThanOrEqual(endPause, 0.30)
            XCTAssertLessThanOrEqual(endPause, 0.45)

            let timing = HumanSwipePath.doubleSpaceTiming(seed: seed)
            XCTAssertGreaterThanOrEqual(timing.press1, 0.035)
            XCTAssertLessThanOrEqual(timing.press1, 0.075)
            XCTAssertGreaterThanOrEqual(timing.gap, 0.075)
            XCTAssertLessThanOrEqual(timing.gap, 0.125)
            XCTAssertGreaterThanOrEqual(timing.press2, 0.035)
            XCTAssertLessThanOrEqual(timing.press2, 0.075)
        }
    }
}
