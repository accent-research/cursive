import XCTest

/// The Try it field stays in view above the keyboard (2026-11-19: on the iPhone Duo's outer
/// screen the keyboard covered it, seen in the App Store shots). Run on a small screen, e.g. the
/// "Cursive Media iPhone Duo" simulator folded (its outer screen), with Cursive the keyboard
/// (`scripts/prepare-ui-test-simulator.sh`).
@MainActor
final class TryItFieldUITests: XCTestCase {
    func testTryItStaysAboveTheKeyboard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestText", "Cursive is your keyboard"]
        app.launchQuietly()
        let key = app.descendants(matching: .any)["key-q"].firstMatch
        guard key.waitForExistence(timeout: 10) else {
            throw XCTSkip("Cursive isn't the keyboard on this simulator (run prepare-ui-test-simulator.sh)")
        }
        Thread.sleep(forTimeInterval: 1.5)
        let field = app.descendants(matching: .any)["tryItField"].firstMatch
        let bar = app.descendants(matching: .any)["suggestionScroll"].firstMatch
        let keyboardTop = bar.exists ? bar.frame.minY : key.frame.minY
        XCTAssertLessThanOrEqual(
            field.frame.maxY, keyboardTop + 1,
            "Try it (\(field.frame)) is behind the keyboard (top \(keyboardTop))"
        )
    }
}
