import Foundation
import Testing

/// "Adapt to my swiping" was removed (2026-11-14): the keyboard deletes what it had stored.
@MainActor
struct RemovedSwipeDataTests {
    @Test func theKeptSwipesAndTheirSettingsAreDeleted() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "removed-\(UUID().uuidString)")
        let defaults = try #require(UserDefaults(suiteName: "removed-\(UUID().uuidString)"))
        for folder in ["SwipeLearning/kasroz", "SwipeLog"] {
            try FileManager.default.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: base.appending(path: "SwipeLearning/samples.jsonl"))
        defaults.set(2, forKey: "swipeModelGeneration")
        defaults.set(1.0, forKey: "swipeModelSince")
        KeyboardViewController.removedSwipeData = false
        KeyboardViewController.removeSwipeLearningData(base: base, defaults: defaults)
        #expect(!FileManager.default.fileExists(atPath: base.appending(path: "SwipeLearning").path))
        #expect(!FileManager.default.fileExists(atPath: base.appending(path: "SwipeLog").path))
        #expect(defaults.object(forKey: "swipeModelGeneration") == nil)
        #expect(defaults.object(forKey: "swipeModelSince") == nil)
        try? FileManager.default.removeItem(at: base)
    }
}
