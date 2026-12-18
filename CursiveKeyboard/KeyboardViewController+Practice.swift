import CursiveKeyboardKit
import UIKit

/// The practice game's hint, read from the App Group while the keyboard is up and tinted on the
/// keys (`PracticeHint`; user, 2026-11-25). A file's date is checked five times a second (cheap);
/// it's only read when that changes. Nothing is written from here.
extension KeyboardViewController {
    func startPracticeWatch() {
        practiceTimer?.invalidate()
        guard PracticeHint.url != nil else { return }
        checkPracticeHint()
        practiceTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPracticeHint() }
        }
    }

    func stopPracticeWatch() {
        practiceTimer?.invalidate()
        practiceTimer = nil
        practiceHintDate = nil
        keyboardView.practiceHint = nil
    }

    func checkPracticeHint(now: Date = Date()) {
        let modified = PracticeHint.modified()
        if modified == practiceHintDate {
            // Unchanged; one the app forgot to clear goes stale.
            if let hint = keyboardView.practiceHint, now.timeIntervalSince(hint.written) >= PracticeHint.lifetime {
                keyboardView.practiceHint = nil
            }
            return
        }
        practiceHintDate = modified
        _ = refreshSystemAccessibilityIfChanged()
        keyboardView.practiceHint = modified == nil ? nil : PracticeHint.read(now: now)
    }
}
