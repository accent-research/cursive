import XCTest

/// Taps on the real keyboard narrowed to the narrowest one-handed width, on each side:
/// letters, backspace, the empty part of the strip, and the strip's move-across and
/// full-width buttons (user, 2026-11-13). Keys and buttons are found by their accessibility
/// identifiers, so it runs on any iPhone. Same requirements as `KeyboardBehaviorUITests`
/// (Cursive selected, software keyboard showing).
///
/// One-handed is kept in the keyboard's own defaults, so the test switches it on through the
/// keyboard's panel and leaves it off again (the full-width button), even after a failure.
@MainActor
final class KeyboardOneHandedUITests: XCTestCase {
    private var app = XCUIApplication()
    private let width: CGFloat = 0.65
    private var restoredFullWidth = false

    override func setUp() {
        continueAfterFailure = false
        restoredFullWidth = false
    }

    func testNarrowestOneHandedKeyboard() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad has no one-handed keyboard")
        let field = launch(text: "test ")
        // Leave the keyboard full width for the other UI tests whatever happens below.
        addTeardownBlock { @MainActor [self] in
            guard !restoredFullWidth else { return }
            let expand = element("oneHandedExpand")
            if app.state == .runningForeground, expand.exists, expand.isHittable {
                expand.tap()
            }
        }
        let screenWidth = app.windows.firstMatch.frame.width
        let fullP = element("key-p").frame
        switchOneHandedOn()

        // Right hand: the keys sit on the right, the strip on the left.
        let qFrame = element("key-q").frame
        XCTAssertGreaterThan(qFrame.minX, screenWidth * 0.08, "keys should have moved right")
        tap("key-e")
        tap("key-x")
        XCTAssertEqual(contents(of: field), "test ex", "letters on the right-hand keyboard")
        tap("key-backspace")
        XCTAssertEqual(contents(of: field), "test e", "backspace on the right-hand keyboard")

        // The strip's empty part (below its buttons) types nothing.
        let expandFrame = element("oneHandedExpand").frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: expandFrame.midX, dy: expandFrame.maxY + 25)).tap()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(contents(of: field), "test e", "a tap in the strip typed something")

        // Move across: the keys go to the left.
        tap("oneHandedFlip")
        XCTAssertLessThan(element("key-p").frame.maxX, screenWidth * 0.92, "keys should have moved left")
        tap("key-q")
        tap("key-p")
        XCTAssertEqual(contents(of: field), "test eqp", "letters on the left-hand keyboard")
        tap("key-backspace")
        XCTAssertEqual(contents(of: field), "test eq", "backspace on the left-hand keyboard")

        // Full width again.
        tap("oneHandedExpand")
        XCTAssertEqual(element("key-p").frame.maxX, fullP.maxX, accuracy: 1, "keys should span the screen again")
        tap("key-p")
        XCTAssertEqual(contents(of: field), "test eqp", "full-width keyboard after the full-width button")
        XCTAssertFalse(element("oneHandedExpand").isHittable, "the strip should be gone")
        restoredFullWidth = true
    }

    // MARK: - Helpers

    private func launch(text: String) -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments = [
            "-CursiveUITest", "YES", "-CursiveUITestText", text,
            "-\(KeyboardSettings.oneHandedWidthSpec.key)", "\(width)",
            "-\(Hand.key)", Hand.right.rawValue,
            "-\(LetterLayout.key)", LetterLayout.qwerty.rawValue,
            // Nothing that could change what the taps type.
            "-\(KeyboardSettings.BoolKey.autocorrectEnabled)", "NO",
            "-\(KeyboardSettings.BoolKey.smartPunctuationEnabled)", "NO",
        ]
        app.launchQuietly()
        let field = app.descendants(matching: .any)["tryItField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Test field not found")
        app.bringUpKeyboard()
        XCTAssertTrue(
            element("key-e").waitForExistence(timeout: 5),
            "Cursive's keys not found: is it the keyboard showing?"
        )
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(contents(of: field), text, "Preset text didn't arrive")
        return field
    }

    /// Opens the keyboard's panel (the sliders button) and taps its one-handed button, which
    /// also closes the panel.
    private func switchOneHandedOn() {
        tap("keyboardSettings")
        tap("oneHandedButton")
        Thread.sleep(forTimeInterval: 0.3)
        attachScreenshot("One-handed on")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func tap(_ identifier: String) {
        let target = element(identifier)
        XCTAssertTrue(target.waitForExistence(timeout: 3), "\(identifier) not found")
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.3)
    }

    private func contents(of field: XCUIElement) -> String {
        field.value as? String ?? ""
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
