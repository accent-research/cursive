import XCTest

/// The app's Learning page (user, 2026-11-26): turning on Include in device backups asks first,
/// since backups without Advanced Data Protection can be read by Apple; turning it off doesn't.
@MainActor
final class LearningSettingsUITests: XCTestCase {
    func testBackupsAskBeforeTurningOn() {
        let app = XCUIApplication()
        app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestNoFocus", "YES", "-CursiveUITestText", ""]
        app.launchQuietly()
        let learning = app.descendants(matching: .any)["learningLink"].firstMatch
        for _ in 0 ..< 4 where !(learning.waitForExistence(timeout: 1) && learning.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(learning.waitForExistence(timeout: 5))
        learning.tap()

        let toggle = app.switches["learnedDataInBackupsToggle"].firstMatch
        // On a small screen (iPhone SE) the row is below the fold of a lazy list: it doesn't
        // exist until scrolled to.
        for _ in 0..<6 where !(toggle.waitForExistence(timeout: 1) && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.exists)
        if toggle.value as? String == "1" {  // left on by an earlier run: off never asks
            flip(toggle)
            XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        }
        XCTAssertEqual(toggle.value as? String, "0")

        // On asks; Cancel leaves it off.
        flip(toggle)
        let alert = app.alerts["Include learned data in backups?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Advanced Data Protection'"))
            .firstMatch.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(toggle.value as? String, "0")

        // Confirming turns it on.
        flip(toggle)
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["Include in Backups"].tap()
        XCTAssertEqual(toggle.value as? String, "1")

        // Off doesn't ask.
        flip(toggle)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        XCTAssertEqual(toggle.value as? String, "0")
    }

    /// Taps the switch itself, not its label (a tap on the row's middle can miss it).
    private func flip(_ toggle: XCUIElement) {
        let knob = toggle.switches.firstMatch
        (knob.exists ? knob : toggle).tap()
    }
}
