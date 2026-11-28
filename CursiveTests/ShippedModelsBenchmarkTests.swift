import CoreML
@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Time and memory of the models as the keyboard bundles them, on the phone (only with the user's
/// explicit permission, scope and time box: CLAUDE.md). Runs only when `CURSIVE_BENCH_SHIPPED` is
/// set, one mode per process for clean memory numbers: `context` (the neural context model alone:
/// load, first call, p50/p95 of 200 calls), `ngram` or `blended` (whole swipe decodes with the
/// real dictionary, encoder and context model: per-decode time by stage). One `BENCH` line each.
/// Synthetic swipes through key centres; no user data.
@MainActor
struct ShippedModelsBenchmarkTests {
    nonisolated static let mode = ProcessInfo.processInfo.environment["CURSIVE_BENCH_SHIPPED"]
    nonisolated static let appex = Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex")

    nonisolated static func percentile(_ values: [Double], _ percent: Int) -> String {
        let sorted = values.sorted()
        return String(format: "%.2f", 1000 * sorted[min(sorted.count - 1, sorted.count * percent / 100)])
    }

    nonisolated static func mb(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    @Test(.enabled(if: mode == "context")) func shippedContextModel() throws {
        let appex = try #require(Self.appex)
        let url = appex.appending(path: "CursiveContext.mlmodelc")
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let before = MemoryFootprint.megabytes()
        var start = ProcessInfo.processInfo.systemUptime
        let model = try MLModel(contentsOf: url, configuration: configuration)
        let load = ProcessInfo.processInfo.systemUptime - start
        let loaded = MemoryFootprint.megabytes()
        let tokens = try MLMultiArray(shape: [1, 16], dataType: .int32)
        var times: [Double] = []
        var first = 0.0
        for call in 0 ..< 201 {
            let words = 1 + call % 16
            for slot in 0 ..< 16 {
                let token: Int32 = slot < 16 - words ? 0 : slot == 16 - words ? 1 : Int32.random(in: 3 ..< 32768)
                tokens[slot] = NSNumber(value: token)
            }
            let input = try MLDictionaryFeatureProvider(dictionary: ["tokens": MLFeatureValue(multiArray: tokens)])
            start = ProcessInfo.processInfo.systemUptime
            _ = try model.prediction(from: input)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if call == 0 { first = elapsed } else { times.append(elapsed) }
        }
        let called = MemoryFootprint.megabytes()
        print("BENCH context\tload_ms \(String(format: "%.1f", 1000 * load))"
            + "\tfirst_ms \(String(format: "%.2f", 1000 * first))"
            + "\tp50_ms \(Self.percentile(times, 50))\tp95_ms \(Self.percentile(times, 95))"
            + "\tMB_before \(Self.mb(before))\tMB_load +\(Self.mb(loaded - before))"
            + "\tMB_calls +\(Self.mb(called - before))")
    }

    @Test(.enabled(if: mode == "ngram" || mode == "blended")) func shippedDecode() throws {
        let appex = try #require(Self.appex)
        let before = MemoryFootprint.megabytes()
        let start = ProcessInfo.processInfo.systemUptime
        let engine = try Self.shippedEngine(in: appex)
        let load = ProcessInfo.processInfo.systemUptime - start
        let loaded = MemoryFootprint.megabytes()

        let view = KeyboardView(theme: .amber)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let centres = Dictionary(keys.map { ($0.label, CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { a, _ in a }
        // Sentences swiped word by word: each word's context is new, as when typing.
        let sentences = [
            "i will see you there today", "thank you very much for the help", "what are you doing this weekend",
            "the meeting was moved to friday afternoon", "can you send me the file when you get home",
            "we should probably leave before the traffic gets bad", "my phone keeps running out of battery",
            "let me know if you need anything else", "the weather looks great for a walk", "how long will it take",
        ]
        var totals: [Double] = [], encoders: [Double] = [], searches: [Double] = [], contexts: [Double] = []
        var right = 0, count = 0
        for sentence in sentences {
            var before: [String] = []
            for word in sentence.split(separator: " ").map(String.init) {
                let out = engine.decode(Self.straightSwipe(word, centres: centres), keys: keys, context: before)
                if let timing = engine.lastTiming {
                    // Timing is in milliseconds; percentile() takes seconds.
                    totals.append(timing.total / 1000)
                    encoders.append(timing.inference / 1000)
                    searches.append(timing.search / 1000)
                    contexts.append(timing.context / 1000)
                }
                right += out.first == word ? 1 : 0
                count += 1
                before.append(word)
            }
        }
        let after = MemoryFootprint.megabytes()
        print("BENCH decode-\(Self.mode ?? "")\tswipes \(count)\ttop1 \(right)"
            + "\tload_ms \(String(format: "%.0f", 1000 * load))"
            + "\ttotal_p50 \(Self.percentile(totals, 50))\ttotal_p95 \(Self.percentile(totals, 95))"
            + "\tencoder_p50 \(Self.percentile(encoders, 50))\tsearch_p50 \(Self.percentile(searches, 50))"
            + "\tcontext_p50 \(Self.percentile(contexts, 50))\tcontext_p95 \(Self.percentile(contexts, 95))"
            + "\tMB_before \(Self.mb(before))\tMB_load +\(Self.mb(loaded - before))"
            + "\tMB_decodes +\(Self.mb(after - before))")
    }

    /// The decoder as the keyboard builds it from the app's bundled files (the n-gram table,
    /// blended with the neural context model when `mode` is "blended").
    private static func shippedEngine(in appex: URL) throws -> SwipeDecoderEngine {
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let ngram = try #require(NGramModel(contentsOf: appex.appending(path: "en-US.ngram"), lexicon: lexicon))
        var context: any ContextModel = ngram
        if mode == "blended" {
            let neural = try #require(NeuralContextModel(
                compiledModelURL: appex.appending(path: "CursiveContext.mlmodelc"),
                vocabularyURL: appex.appending(path: "CursiveContext-vocab.txt")
            ))
            context = BlendedContextModel(
                ngram: ngram, neural: neural, weight: KeyboardViewController.neuralContextWeight
            )
        }
        let encoderURL = appex.appending(path: "CursiveEncoder.mlmodelc")
        let encoder = try #require(CoreMLSwipeEncoder(compiledModelURL: encoderURL))
        return SwipeDecoderEngine(encoder: encoder, lexicon: lexicon, contextModel: context)
    }

    /// A straight-line swipe through `word`'s key centres, 8 points between letters, 12 ms apart.
    private static func straightSwipe(_ word: String, centres: [String: CGPoint]) -> SwipePath {
        var points: [SwipePoint] = []
        let letters = word.map { centres[String($0)] ?? .zero }
        for (from, to) in zip(letters, letters.dropFirst()) {
            for step in 0 ..< 8 {
                let t = Double(step) / 8
                points.append(SwipePoint(
                    x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t,
                    time: Double(points.count) * 0.012
                ))
            }
        }
        return SwipePath(points: points, width: 430, height: 230)
    }
}
