import XCTest

/// Opens the real keyboard many times in a row, typing and swiping a little each time, so the
/// keyboard process's memory can be watched across sessions from outside (iOS keeps the
/// process alive across apps and makes a new controller each time; on the device it grew
/// until the 77 MB limit killed it, 2026-11-12). Measure with, while this runs:
/// `while :; do footprint -p "$(pgrep -n CursiveKeyboard)" | grep -m1 Footprint; sleep 2; done`
///
/// Requirements as in `KeyboardBehaviorUITests` (iPhone 14 Pro Max simulator, Cursive
/// selected, software keyboard showing).
///
/// A measuring tool, run by hand: it's skipped unless `CURSIVE_SESSIONS` is set (pass it to the
/// test runner as `TEST_RUNNER_CURSIVE_SESSIONS=30 xcodebuild test …`). In the nightly UI run its
/// 30 launches crashed XCTest's own support library inside the app on iOS 18.0 (logging
/// throttled, then a null string in its log callback; 2026-11-29), and it checks nothing.
@MainActor
final class KeyboardMemoryUITests: XCTestCase {
    /// Keys by their accessibility identifiers (`KeyCapView.identifier`): any iPhone.
    private enum KeyPoint {
        static let letterE = "key-e"
        static let letterX = "key-x"
        static let letterH = "key-h"
        static let letterO = "key-o"
        static let space = "key-space"
    }

    func testManySessions() throws {
        guard let sessions = Int(ProcessInfo.processInfo.environment["CURSIVE_SESSIONS"] ?? "") else {
            throw XCTSkip("A measuring tool: set CURSIVE_SESSIONS to run it")
        }
        for index in 1 ... sessions {
            let app = XCUIApplication()
            app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestText", ""]
            app.launchQuietly()
            XCTAssertTrue(app.descendants(matching: .any)["tryItField"].firstMatch.waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 1.0)
            app.bringUpKeyboard()
            // A fresh simulator's system keyboard shows a one-time "slide to type" sheet.
            let onboarding = app.buttons["Continue"]
            if onboarding.exists {
                onboarding.tap()
                Thread.sleep(forTimeInterval: 1.0)
            }
            for point in [KeyPoint.letterH, KeyPoint.letterE, KeyPoint.letterX, KeyPoint.space] {
                screen(point).tap()
            }
            // A swipe: h → e → o.
            screen(KeyPoint.letterH).press(
                forDuration: 0.05, thenDragTo: screen(KeyPoint.letterE),
                withVelocity: 600, thenHoldForDuration: 0
            )
            screen(KeyPoint.letterE).press(
                forDuration: 0.01, thenDragTo: screen(KeyPoint.letterO),
                withVelocity: 600, thenHoldForDuration: 0
            )
            screen(KeyPoint.space).tap()
            Thread.sleep(forTimeInterval: 0.5)
            // `CURSIVE_EMOJI=1`: open the emoji picker and go back to the letters each session
            // (2026-11-20: the phone's keyboard held ~20 MB more than the simulator's).
            if ProcessInfo.processInfo.environment["CURSIVE_EMOJI"] != nil {
                app.descendants(matching: .any)["key-emoji"].firstMatch.tap()
                Thread.sleep(forTimeInterval: 1.5)
                app.descendants(matching: .any)["emojiLetters"].firstMatch.tap()
                Thread.sleep(forTimeInterval: 0.5)
            }
            print("Session \(index) done at \(Date().timeIntervalSince1970)")
            app.terminate()
            Thread.sleep(forTimeInterval: 0.5)
        }
        // Optionally keep the keyboard process alive for inspection (`heap`, `footprint`).
        if let hold = Double(ProcessInfo.processInfo.environment["CURSIVE_HOLD"] ?? "") {
            print("Holding for \(hold) s")
            Thread.sleep(forTimeInterval: hold)
        }
    }

    /// The centre of the key with this identifier.
    private func screen(_ key: String) -> XCUICoordinate {
        let element = XCUIApplication().descendants(matching: .any)[key].firstMatch
        _ = element.waitForExistence(timeout: 3)
        return element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }
}
