@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Runs steps 2–3 of "Adapt to my swiping" on swipes copied off a phone, with the real
/// encoder. Skipped unless the test runner gets `CURSIVE_SAMPLES` (a `samples.jsonl` path):
///
///     TEST_RUNNER_CURSIVE_SAMPLES=/path/samples.jsonl xcodebuild test … \
///         -only-testing:CursiveTests/SwipeAdaptationDeviceDataTests
///
/// Those files are personal data: keep them out of the repo and delete them after.
@MainActor
struct SwipeAdaptationDeviceDataTests {
    nonisolated static let samplesPath = ProcessInfo.processInfo.environment["CURSIVE_SAMPLES"]

    @Test(.enabled(if: samplesPath != nil))
    func stepsTwoAndThreeOnDeviceSwipes() throws {
        let url = try URL(fileURLWithPath: #require(Self.samplesPath))
        let samples = try SwipeSampleStore.decodeLines(Data(contentsOf: url))
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let decoder = try #require(FUTOSwipeDecoder(
            encoderPath: appex.appending(path: "honorable_sturgeon_fp32.pte").path, lexicon: lexicon, contextModel: nil
        ))

        // One swipe on a phone-sized keyboard sets up the encoder's key inputs.
        let view = KeyboardView(theme: .darkYellow)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let points = (0 ..< 20).map { SwipePoint(x: 0.1 + 0.04 * Double($0), y: 0.5, time: Double($0) * 0.02) }
        _ = decoder.decode(SwipePath(points: points, width: 430, height: 230), keys: keys, context: [])
        let centres = try #require(decoder.letterCentres)

        let start = ProcessInfo.processInfo.systemUptime
        var encodes = 0
        var encodeSeconds = 0.0
        let outcome = try #require(SwipePersonalizer.run(samples, tuning: nil, keyCentres: centres) { features in
            encodes += 1
            let before = ProcessInfo.processInfo.systemUptime
            defer { encodeSeconds += ProcessInfo.processInfo.systemUptime - before }
            return decoder.reencode(features)
        })
        print(String(format: "DEVICE-DATA encoder %.1f s of the total", encodeSeconds))
        let seconds = ProcessInfo.processInfo.systemUptime - start
        print(String(
            format: "DEVICE-DATA samples %d, train %d, held out %d; correct plain %d, calibrated %d, adapted %d; "
                + "calibration kept %@ (largest %.2f keys, mean x %.2f y %.2f); adapter kept %@ (change %.2f); "
                + "%d encodes, %.1f s",
            samples.count, outcome.trainingCount, outcome.heldOutCount, outcome.heldOutCorrectPlain,
            outcome.heldOutCorrectCalibrated, outcome.heldOutCorrectAdapted,
            outcome.calibration == nil ? "no" : "yes", outcome.calibrationLargestOffset,
            outcome.calibrationMeanOffset[0], outcome.calibrationMeanOffset[1],
            outcome.adapter == nil ? "no" : "yes", outcome.adapterChange, encodes, seconds
        ))
        // Re-encoding the stored path must reproduce what the phone's encoder saw.
        let first = try #require(samples.first)
        let again = try #require(decoder.reencode(SwipeSample.unpack(first.points)))
        let stored = SwipeSample.unpack(first.emissions)
        // Compare where it matters: entries with a probability above 5%.
        let difference = zip(again, stored).filter { max($0, $1) > log(0.05) }.map { abs($0 - $1) }.max() ?? 0
        let all = zip(again, stored).map { abs(max($0, -30) - max($1, -30)) }
        print("DEVICE-DATA re-encode max difference \(difference) where likely; overall max \(all.max() ?? 0), "
            + "mean \(all.reduce(0, +) / Float(all.count))")
        #expect(difference < 0.1)
    }
}
