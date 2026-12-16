import XCTest

/// `quietLogs`: XCTest's screen queries make it log inside the app, and over a long run the
/// system throttles the app's logging; on the iOS 18 simulator XCTest's own handler then crashes
/// the app (`XCTAutomationSupport runtime_issue_os_log_fault_callback`, a null `strcmp`; 2026-11-22,
/// and the nightly iPhone SE iOS 18.0 runs of 2026-11-29 and -30, late in `FieldTypeUITests`).
/// So every UI test launches with `launchQuietly()` (`OS_ACTIVITY_MODE=disable`); SwiftLint's
/// `ui_tests_launch_quietly` rule keeps plain `launch()` out of `CursiveUITests`.
extension XCUIApplication {
    /// Launches with the app's logging off (see `quietLogs`).
    @MainActor
    func launchQuietly() {
        launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        launch()
    }

    /// Makes sure the keyboard is on screen for the Try it field. The app focuses the field
    /// itself in UI tests, but on a fresh iOS 18 simulator that focus doesn't bring the keyboard
    /// up (its keys are found below the screen; 2026-11-22). Then a tap at the field's end does,
    /// leaving the cursor after any preset text.
    @MainActor
    func bringUpKeyboard(probe: String = "key-space") {
        let field = descendants(matching: .any)["tryItField"].firstMatch
        _ = field.waitForExistence(timeout: 5)
        let key = descendants(matching: .any)[probe].firstMatch
        if key.waitForExistence(timeout: 2), key.isHittable {
            return
        }
        dismissKeyboardOnboardingIfPresent()
        if key.exists, key.isHittable {
            return
        }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.95)).tap()
        dismissKeyboardOnboardingIfPresent(wait: 1)
        // A freshly booted or newly created simulator can take >5 s on its very first
        // PlugInKit keyboard-extension attach (see AppStoreMediaUITests.openTryIt).
        if key.waitForExistence(timeout: 12), key.isHittable {
            return
        }
        dismissKeyboardOnboardingIfPresent()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.95)).tap()
        _ = key.waitForExistence(timeout: 8)
    }

    /// Dismisses iOS's one-time "Slide to Type" keyboard onboarding sheet ("Continue") if shown
    /// on a freshly created or reset simulator before Cursive attaches.
    @MainActor
    func dismissKeyboardOnboardingIfPresent(wait: TimeInterval = 0) {
        let onboarding = buttons["Continue"]
        if wait > 0 ? onboarding.waitForExistence(timeout: wait) : onboarding.exists {
            onboarding.tap()
        }
    }
}
