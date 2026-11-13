@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// How much memory "Adapt to my swiping"'s background retune takes with a full swipe store,
/// using synthetic swipes decoded by the real encoder (no personal data). The keyboard has a
/// 77 MB limit on the device, and was killed mid-typing on 2026-11-12.
@MainActor
struct SwipeRetuneMemoryTests {
    static let words = [
        "hello", "world", "there", "about", "would", "people", "thanks", "really", "think", "going",
        "should", "could", "something", "because", "little", "great", "where", "right", "today", "again",
    ]

    @Test func retuneMemoryWithAFullStore() throws {
        let appex = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "CursiveKeyboard.appex"))
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        let decoder = try #require(FUTOSwipeDecoder(
            encoderPath: appex.appending(path: "honorable_sturgeon_fp32.pte").path, lexicon: lexicon, contextModel: nil
        ))
        decoder.recordsSamples = true
        let view = KeyboardView(theme: .amber)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let keys = view.swipeKeys()
        let centres = Dictionary(keys.map { ($0.label, CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { a, _ in a }

        let directory = FileManager.default.temporaryDirectory.appending(path: "retune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaultsName = "CursiveTests.retune.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: defaultsName) }
        let store = try SwipeSampleStore(directory: directory, defaults: #require(UserDefaults(suiteName: defaultsName)))

        // A full store: capacity + 10 %, the most the keyboard keeps before pruning.
        var count = 0
        for index in 0 ..< SwipeSampleStore.pruneThreshold {
            let word = Self.words[index % Self.words.count]
            let jitter = Double(index % 7) * 0.003
            var points: [SwipePoint] = []
            let letters = word.map { centres[String($0)] ?? .zero }
            for (from, to) in zip(letters, letters.dropFirst()) {
                for step in 0 ..< 8 {
                    let t = Double(step) / 8
                    points.append(SwipePoint(
                        x: from.x + (to.x - from.x) * t + jitter, y: from.y + (to.y - from.y) * t,
                        time: Double(points.count) * 0.012
                    ))
                }
            }
            _ = decoder.decode(SwipePath(points: points, width: 430, height: 230), keys: keys, context: [])
            if let sample = decoder.lastSample {
                count = store.append(sample, count: count)
            }
        }
        let keyCentres = try #require(decoder.letterCentres)

        let baseline = MemoryFootprint.megabytes()
        var peak = baseline
        let samples = store.samples()
        let afterLoad = MemoryFootprint.megabytes()
        let tuning = SwipeTuner.tune(samples)
        let afterTune = MemoryFootprint.megabytes()
        _ = SwipePersonalizer.run(samples, tuning: tuning, keyCentres: keyCentres) { features in
            peak = max(peak, MemoryFootprint.megabytes())
            return decoder.reencode(features)
        }
        let afterRun = MemoryFootprint.megabytes()
        let bytes = (try? Data(contentsOf: directory.appending(path: "samples.jsonl")).count) ?? 0
        print(String(
            format: "RETUNE-MEMORY samples %d (file %.1f MB): baseline %.1f MB, loaded %.1f, tuned %.1f, "
                + "peak while re-encoding %.1f, after %.1f",
            samples.count, Double(bytes) / 1_048_576, baseline, afterLoad, afterTune, peak, afterRun
        ))
        #expect(samples.count > 1000)
    }
}
