import Foundation
import Testing

/// "Adapt to my swiping" (removed 2026-11-14) and the development builds' swipe collection
/// (removed 2026-11-21): the keyboard deletes what they had stored.
@MainActor
struct RemovedSwipeDataTests {
    @Test func theKeptSwipesAndTheirSettingsAreDeleted() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "removed-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: "removed-\(UUID().uuidString)"))
        for folder in ["SwipeLearning/kasroz", "SwipeLog", "SwipeCollection"] {
            try FileManager.default.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: base.appending(path: "SwipeLearning/samples.jsonl"))
        defaults.set(2, forKey: "swipeModelGeneration")
        defaults.set(1.0, forKey: "swipeModelSince")
        try Data("{}".utf8).write(to: base.appending(path: "SwipeCollection/swipes.jsonl"))
        for key in ["swipeCollectionEnabled", "swipeCollectionCount", "swipeCollectionNextID", "swipeCollectionStart"] {
            defaults.set(1, forKey: key)
        }
        KeyboardViewController.removedSwipeData = false
        KeyboardViewController.removeSwipeLearningData(base: base, defaults: defaults)
        #expect(!FileManager.default.fileExists(atPath: base.appending(path: "SwipeLearning").path))
        #expect(!FileManager.default.fileExists(atPath: base.appending(path: "SwipeLog").path))
        #expect(defaults.object(forKey: "swipeModelGeneration") == nil)
        #expect(defaults.object(forKey: "swipeModelSince") == nil)
        #expect(!FileManager.default.fileExists(atPath: base.appending(path: "SwipeCollection").path))
        #expect(defaults.object(forKey: "swipeCollectionEnabled") == nil)
        #expect(defaults.object(forKey: "swipeCollectionStart") == nil)
        try? FileManager.default.removeItem(at: base)
    }
}
