import XCTest

/// `quietLogs`: tests that query the screen in tight loops make XCTest log so much inside the
/// app that the system throttles it, and on the iOS 18 simulator XCTest's own handler then
/// crashes the app (`XCTAutomationSupport runtime_issue_os_log_fault_callback`, 2026-11-22).
/// Those tests launch the app with `OS_ACTIVITY_MODE=disable`.
extension XCUIApplication {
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
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.95)).tap()
        _ = key.waitForExistence(timeout: 3)
    }
}
