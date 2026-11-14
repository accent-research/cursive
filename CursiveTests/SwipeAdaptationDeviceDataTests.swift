@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Runs step 2 of "Adapt to my swiping" on swipes copied off a phone, with the real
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
    func touchCalibrationOnDeviceSwipes() throws {
        let url = try URL(fileURLWithPath: #require(Self.samplesPath))
        let samples = try SwipeSampleStore.decodeLines(Data(contentsOf: url))
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let decoder = try #require(TestModels.engine(lexicon: lexicon))

        // One swipe on a phone-sized keyboard sets up the encoder's key inputs.
        let view = KeyboardView(theme: .amber)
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
            format: "DEVICE-DATA samples %d, train %d, held out %d; correct plain %d, calibrated %d; "
                + "calibration kept %@ (largest %.2f keys, mean x %.2f y %.2f); %d encodes, %.1f s",
            samples.count, outcome.trainingCount, outcome.heldOutCount, outcome.heldOutCorrectPlain,
            outcome.heldOutCorrectCalibrated,
            outcome.calibration == nil ? "no" : "yes", outcome.calibrationLargestOffset,
            outcome.calibrationMeanOffset[0], outcome.calibrationMeanOffset[1],
            encodes, seconds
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

    /// The thorough check (user, 2026-11-14, before deciding whether "Adapt to my swiping"
    /// stays): five folds by word, so every swipe is tested once and only against fits made
    /// without any swipe of its word; both steps (ranking weights, touch calibration) against
    /// the plain model, paired per swipe, with a bootstrap 95 % interval on the difference and
    /// a learning curve (fits on 25, 50 and 100 % of each fold's training swipes). Prints
    /// aggregate numbers only.
    @Test(.enabled(if: samplesPath != nil))
    func adaptationAcrossFolds() throws {
        let url = try URL(fileURLWithPath: #require(Self.samplesPath))
        let all = try SwipeSampleStore.decodeLines(Data(contentsOf: url))
        let samples = all.filter { $0.labelSpelling != nil }.sorted { $0.date < $1.date }
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let decoder = try #require(TestModels.engine(lexicon: lexicon))
        let view = KeyboardView(theme: .amber)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let points = (0 ..< 20).map { SwipePoint(x: 0.1 + 0.04 * Double($0), y: 0.5, time: Double($0) * 0.02) }
        _ = decoder.decode(SwipePath(points: points, width: 430, height: 230), keys: view.swipeKeys(), context: [])
        let centres = try #require(decoder.letterCentres)

        func fold(_ word: String) -> Int {
            var hash: UInt32 = 2_166_136_261
            for byte in word.lowercased().utf8 {
                hash = (hash ^ UInt32(byte)) &* 16_777_619
            }
            return Int(hash % 5)
        }
        let folds = samples.map { fold($0.labelSpelling ?? "") }
        let words = Set(samples.compactMap { $0.labelSpelling?.lowercased() })
        print("ADAPT samples \(samples.count) (of \(all.count) stored), words \(words.count), "
            + "with context \(samples.count(where: \.usedContext)), folds \((0 ..< 5).map { f in folds.count(where: { $0 == f }) })")

        func defaults(_ sample: SwipeSample) -> SwipeWeights {
            sample.usedContext ? .withContextModel : .encoderOnly
        }
        func rankedFirst(_ sample: SwipeSample, _ weights: SwipeWeights) -> Bool {
            SwipeTuner.ReplaySet([sample], usingContext: sample.usedContext).evaluate(weights).correct == 1
        }
        let unpack = { (sample: SwipeSample) in SwipeSample.unpack(sample.points) }
        let plainEmissions = samples.map { decoder.reencode(unpack($0)) }
        func calibratedFirst(_ index: Int, _ calibration: TouchCalibration) -> Bool {
            let sample = samples[index]
            guard let emissions = decoder.reencode(calibration.apply(to: unpack(sample), keyCentres: centres))
            else { return false }
            return SwipeReplay.example(sample, emissions: emissions, weights: defaults(sample))?.isCorrect() ?? false
        }
        let plain = samples.indices.map { index in
            plainEmissions[index].flatMap {
                SwipeReplay.example(samples[index], emissions: $0, weights: defaults(samples[index]))?.isCorrect()
            } ?? false
        }
        let asRecorded = samples.map { rankedFirst($0, defaults($0)) }

        var tuned = [[Bool]](repeating: Array(repeating: false, count: samples.count), count: 3)
        var calibrated = tuned
        let fractions = [0.25, 0.5, 1.0]
        for f in 0 ..< 5 {
            let test = samples.indices.filter { folds[$0] == f }
            let train = samples.indices.filter { folds[$0] != f }
            for (level, fraction) in fractions.enumerated() {
                let part = Array(train.prefix(Int(Double(train.count) * fraction)))
                // Step 1: ranking weights, per kind of swipe.
                for usingContext in [true, false] {
                    let fitSet = part.map { samples[$0] }.filter { $0.usedContext == usingContext }
                    let start: SwipeWeights = usingContext ? .withContextModel : .encoderOnly
                    let weights = fitSet.isEmpty ? start : SwipeTuner.search(
                        SwipeTuner.ReplaySet(fitSet, usingContext: usingContext), from: start, usingContext: usingContext
                    )
                    for index in test where samples[index].usedContext == usingContext {
                        tuned[level][index] = rankedFirst(samples[index], weights)
                    }
                }
                // Step 2: touch calibration.
                let calibration = TouchCalibration.fit(
                    part.compactMap { index in samples[index].labelSpelling.map { (unpack(samples[index]), $0) } },
                    keyCentres: centres
                )
                for index in test {
                    calibrated[level][index] = calibratedFirst(index, calibration)
                }
            }
        }

        func report(_ name: String, _ base: [Bool], _ other: [Bool]) {
            let n = base.count
            let gained = zip(base, other).count { !$0 && $1 }
            let lost = zip(base, other).count { $0 && !$1 }
            var generator = SystemRandomNumberGenerator()
            var differences: [Double] = []
            for _ in 0 ..< 2000 {
                var sum = 0
                for _ in 0 ..< n {
                    let i = Int.random(in: 0 ..< n, using: &generator)
                    sum += (other[i] ? 1 : 0) - (base[i] ? 1 : 0)
                }
                differences.append(100 * Double(sum) / Double(n))
            }
            differences.sort()
            print(String(
                format: "ADAPT %@: %d vs %d right of %d (%.2f vs %.2f %%), gained %d, lost %d, "
                    + "difference %.2f points, 95%% interval %.2f to %.2f",
                name, other.count(where: \.self), base.count(where: \.self), n,
                100 * Double(other.count(where: \.self)) / Double(n), 100 * Double(base.count(where: \.self)) / Double(n),
                gained, lost, 100 * Double(gained - lost) / Double(n), differences[50], differences[1949]
            ))
        }
        print("ADAPT plain re-encoded \(plain.count(where: \.self)), as recorded \(asRecorded.count(where: \.self)) of \(samples.count)")
        for (level, fraction) in fractions.enumerated() {
            report("ranking weights, \(Int(fraction * 100)) % of training", asRecorded, tuned[level])
            report("touch calibration, \(Int(fraction * 100)) % of training", plain, calibrated[level])
        }
    }
}
