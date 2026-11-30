import XCTest

/// Emoji search's word row in the real keyboard (user, 2026-11-20): typed letters offer words
/// from the emoji names, a tapped word finishes the search. Requirements as in
/// `KeyboardBehaviorUITests` (iPhone 14 Pro Max simulator, Cursive selected, software keyboard
/// showing). Screenshots are attached to the result.
@MainActor
final class EmojiSearchUITests: XCTestCase {
    func testTypedLettersOfferWordsFromTheEmojiNames() {
        let app = XCUIApplication()
        app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestText", ""]
        app.launchQuietly()
        XCTAssertTrue(app.descendants(matching: .any)["tryItField"].firstMatch.waitForExistence(timeout: 5))
        app.bringUpKeyboard()
        let onboarding = app.buttons["Continue"]
        if onboarding.waitForExistence(timeout: 1) {
            onboarding.tap()
        }
        element("key-emoji").tap()
        element("emojiSearch").tap()
        for key in ["key-h", "key-e", "key-a"] {
            element(key).tap()
        }
        // The best word sits in the middle slot of the bar.
        let word = app.descendants(matching: .any)["emojiSearchWords"].buttons["suggestion1"]
        XCTAssertTrue(word.waitForExistence(timeout: 3))
        XCTAssertEqual(word.label, "heart")
        attach("1-typed")
        word.tap()
        XCTAssertEqual(element("emojiSearchQuery").label, "heart ")
        attach("2-picked")
    }

    /// Private mode's eye shows beside the settings icon, not instead of it (user, 2026-11-20).
    func testPrivateModeShowsTheEyeBesideTheSettingsIcon() {
        let app = XCUIApplication()
        app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestText", ""]
        app.launchQuietly()
        XCTAssertTrue(app.descendants(matching: .any)["tryItField"].firstMatch.waitForExistence(timeout: 5))
        app.bringUpKeyboard()
        let settings = element("keyboardSettings")
        let plainWidth = settings.frame.width
        settings.tap()
        element("privateModeSwitch").tap()
        element("panelDone").tap()
        XCTAssertGreaterThan(element("keyboardSettings").frame.width, plainWidth)
        attach("3-private-mode")
        element("keyboardSettings").tap()
        element("privateModeSwitch").tap()
        element("panelDone").tap()
    }

    private func element(_ id: String) -> XCUIElement {
        let element = XCUIApplication().descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 3), id)
        return element
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
