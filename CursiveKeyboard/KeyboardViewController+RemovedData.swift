import Foundation

/// "Adapt to my swiping" was removed (user, 2026-11-14, after a five-fold check showed no
/// benefit; `docs/swipe-adaptation-findings.md`). Its kept swipes and tuning files, the older
/// swipe log and their defaults are deleted the first time the keyboard runs without it. So is
/// the development builds' swipe collection (removed 2026-11-21, user).
extension KeyboardViewController {
    static var removedSwipeData = false

    static func removeSwipeLearningData(
        base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        defaults: UserDefaults = .standard
    ) {
        guard !removedSwipeData else { return }
        removedSwipeData = true
        for folder in ["SwipeLearning", "SwipeLog", "SwipeCollection"] {
            try? FileManager.default.removeItem(at: base.appending(path: folder))
        }
        for key in [
            "swipeModelGeneration", "swipeModelSince", "swipeLoggingEnabled", "learnFromSwipesEnabled",
            "swipeCollectionEnabled", "swipeCollectionCount", "swipeCollectionNextID", "swipeCollectionStart",
        ] {
            defaults.removeObject(forKey: key)
        }
    }
}
