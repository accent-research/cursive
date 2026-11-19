@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// TEMPORARY: the swipe collection of the 0.3 test builds (remove with it in 0.3.1).
@MainActor
struct SwipeCollectionTests {
    private func scratch() throws -> (SwipeCollection, URL) {
        let base = FileManager.default.temporaryDirectory.appending(path: "collection-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: base.lastPathComponent))
        return (SwipeCollection(base: base, defaults: defaults), base)
    }

    private func lines(_ collection: SwipeCollection) throws -> [[String: Any]] {
        collection.flush()
        let text = try String(contentsOf: collection.fileURL, encoding: .utf8)
        return try text.split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func storesOutsideBackupsAndDeletesEverything() throws {
        let (collection, base) = try scratch()
        defer { try? FileManager.default.removeItem(at: base) }
        collection.isEnabled = true
        let id = collection.nextID()
        collection.append(.init(id: id, t: collection.elapsed(), kind: .delete))
        collection.append(.init(id: id, t: collection.elapsed(), kind: .kept, word: "hello"))
        #expect(try lines(collection).map { $0["kind"] as? String } == ["delete", "kept"])
        let folder = collection.fileURL.deletingLastPathComponent()
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        collection.delete()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(collection.swipeCount == 0)
        #expect(collection.nextID() == 1)
    }

    /// A real swipe through the harness: stored with its context (two words), score parts that
    /// add up, and what happened to the word afterwards.
    @Test func aSwipeIsStoredWithItsScorePartsAndOutcomes() throws {
        let harness = try KeyboardHarness(text: "We said ")
        let controller = harness.controller
        let lexicon = try #require(controller.lexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        controller.decoderEngine = engine
        let collection = KeyboardViewController.swipeCollection
        collection.isEnabled = true

        let keyboard = KeyboardView(theme: .amber)
        keyboard.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        keyboard.layoutIfNeeded()
        let keys = keyboard.swipeKeys()
        let centers = "hello".compactMap { char in keys.first { $0.label == String(char) }?.center }
        var points: [SwipePoint] = []
        for (index, (start, end)) in zip(centers, centers.dropFirst()).enumerated() {
            for step in 0 ..< 10 {
                let frac = Double(step) / 10
                points.append(SwipePoint(
                    x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac,
                    time: Double(index * 10 + step) * 0.01
                ))
            }
        }
        let path = SwipePath(points: points, width: 430, height: 230)

        let context = controller.keyboardViewSwipeContext(controller.keyboardView)
        let candidates = engine.decode(path, keys: keys, context: context)
        controller.keyboardView.lastSwipeCapture = KeyboardView.SwipeCapture(
            split: false, twoThumbs: false, touchSamples: points.count, maxDeliveryGap: 9, longDeliveryGaps: 0,
            keys: keys, width: 430, height: 230, liftTime: ProcessInfo.processInfo.systemUptime
        )
        controller.keyboardView(controller.keyboardView, didSwipe: path, candidates: candidates)
        controller.textDidChange(nil)
        let inserted = try #require(candidates.first)
        #expect(harness.text == "We said \(inserted)")
        // Finishing the next word confirms the swiped one.
        harness.type(" world ")

        let records = try lines(collection)
        let swipe = try #require(records.first { $0["type"] as? String == "swipe" })
        #expect(swipe["context"] as? [String] == ["We", "said"])
        #expect(swipe["inserted"] as? String == inserted)
        #expect((swipe["points"] as? [[Double]])?.count == points.count)
        #expect((swipe["keys"] as? [Any])?.count == 26)
        let alpha = try #require(swipe["alpha"] as? Double)
        let parts = try #require(swipe["candidates"] as? [[String: Any]])
        #expect(parts.first?["word"] as? String == inserted)
        for part in parts {
            let base = try #require(part["base"] as? Double)
            let context = part["lm"] as? Double ?? 0
            let score = try #require(part["score"] as? Double)
            #expect(abs(base + alpha * context - score) < 0.001)
        }
        let timing = try #require(swipe["timing"] as? [String: Any])
        #expect((timing["inference"] as? Double ?? 0) > 0)
        #expect(records.contains { $0["kind"] as? String == "kept" && $0["word"] as? String == inserted })
        #expect(collection.swipeCount == 1)
    }

    @Test func nothingIsStoredInPrivateModeOrWhenOff() throws {
        let harness = try KeyboardHarness(text: "We said ")
        let collection = KeyboardViewController.swipeCollection
        collection.isEnabled = false
        #expect(!harness.controller.collectsSwipesHere)
        collection.isEnabled = true
        #expect(harness.controller.collectsSwipesHere)
        harness.controller.setPrivateMode(true)
        #expect(!harness.controller.collectsSwipesHere)
    }
}
