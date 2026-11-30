import XCTest

/// The keys each field type gets (user, 2026-11-26: "Should any other special keyboard layouts be
/// added such as a number pad or does the first party keyboard always take that over?"). Checked
/// on the simulator: iOS shows its own keyboard only in phone fields (phone pad, name-phone pad);
/// number, digits-only and decimal pads come to Cursive, which showed its letters there. Now
/// they get a number pad, and numbers-and-punctuation fields open on the 123 keys. The Try it
/// field takes each type from `-CursiveUITestKeyboardType`.
@MainActor
final class FieldTypeUITests: XCTestCase {
    // XCTest's usual set-up: each test assigns it in open() before using it.
    // swiftlint:disable:next implicitly_unwrapped_optional
    private var app: XCUIApplication!

    private func open(_ type: String) {
        app = XCUIApplication()
        app.launchArguments = ["-CursiveUITest", "YES", "-CursiveUITestText", "", "-CursiveUITestKeyboardType", type]
        app.launchQuietly()
        app.bringUpKeyboard(probe: "key-backspace")
    }

    /// The iPad's full-width keyboard opens the 123 keys in number fields and keeps its own
    /// bottom row in web-address, email and web-search fields, by design (`applyFieldLayer`;
    /// `decisions.md`, 2026-11-28). The first nightly UI run found these tests expecting the
    /// iPhone's keys there.
    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private func key(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private var text: String {
        let field = app.descendants(matching: .any)["tryItField"].firstMatch
        let value = field.value as? String ?? ""
        return value == "Type here" ? "" : value
    }

    func testPhoneFieldsGetTheSystemKeyboard() {
        for type in ["phonePad", "namePhonePad"] {
            open(type)
            XCTAssertFalse(key("key-backspace").waitForExistence(timeout: 2), type)
            app.terminate()
        }
    }

    func testNumberPadsShowDigits() {
        for type in ["numberPad", "asciiCapableNumberPad"] {
            open(type)
            XCTAssertTrue(key("key-5").waitForExistence(timeout: 3), type)
            XCTAssertFalse(key("key-q").exists, type)
            if isPad {
                XCTAssertTrue(key("key-$").exists, "\(type): the 123 keys on the iPad")
            } else {
                XCTAssertFalse(key("key-.").exists, "\(type): no decimal key")
            }
            app.terminate()
        }
    }

    func testDecimalPadTypesADecimal() {
        open("decimalPad")
        for id in ["key-3", "key-.", "key-5"] {
            XCTAssertTrue(key(id).waitForExistence(timeout: 3), id)
            key(id).tap()
        }
        XCTAssertEqual(text, "3.5")
        attach("decimal-pad")
    }

    /// A swipe on the pad types its ends, not the keys it crosses (`DigitSwipeTests` has the knees).
    func testSwipingThePadTypesItsEnds() throws {
        try XCTSkipIf(isPad, "the iPad opens the 123 keys, not the number pad")
        open("numberPad")
        XCTAssertTrue(key("key-1").waitForExistence(timeout: 3))
        key("key-1").press(forDuration: 0.05, thenDragTo: key("key-9"))
        XCTAssertEqual(text, "19")
    }

    /// Try it's Keys picker (user, 2026-11-26: "Add a number pad to the Try it field for testing").
    /// The picker puts the keyboard away and brings it back (`ContentView`). Its failures in the
    /// nightly iPhone SE (iOS 18.0) runs of 2026-11-29 and -30 were the app crashing in XCTest's
    /// logging (`quietLogs`), not the keyboard being slow; the 10 s wait stays as slack.
    func testTryItSwitchesToTheNumberPad() {
        open("default")
        XCTAssertTrue(key("key-q").waitForExistence(timeout: 3))
        app.buttons["Number pad"].tap()
        XCTAssertTrue(key("key-5").waitForExistence(timeout: Self.keyboardComesBack))
        XCTAssertFalse(key("key-q").exists)
        app.buttons["Letters"].tap()
        XCTAssertTrue(key("key-q").waitForExistence(timeout: Self.keyboardComesBack))
    }

    /// How long the keyboard may take to go away and come back up.
    private static let keyboardComesBack: TimeInterval = 10

    /// ABC on the pad brings the letters for a field that asks for the wrong pad.
    func testNumberPadSwitchesToLetters() {
        open("numberPad")
        XCTAssertTrue(key("key-layer-letters").waitForExistence(timeout: 3))
        key("key-layer-letters").tap()
        XCTAssertTrue(key("key-q").waitForExistence(timeout: 3))
    }

    func testNumbersAndPunctuationOpensOn123() {
        open("numbersAndPunctuation")
        XCTAssertTrue(key("key-1").waitForExistence(timeout: 3))
        XCTAssertTrue(key("key-$").exists)
        XCTAssertFalse(key("key-q").exists)
    }

    func testOrdinaryFieldsShowLetters() {
        for type in ["default", "emailAddress", "URL", "webSearch"] {
            open(type)
            XCTAssertTrue(key("key-q").waitForExistence(timeout: 3), type)
            app.terminate()
        }
    }

    /// Web-address, email and web-search fields get their own bottom row (user, 2026-11-28).
    func testFieldBottomRows() throws {
        try XCTSkipIf(isPad, "the iPad's full-width keyboard keeps its own bottom row")
        open("URL")
        XCTAssertTrue(key("key-.com").waitForExistence(timeout: 3))
        key("key-/").tap()
        key("key-.com").tap()
        XCTAssertEqual(text, "/.com")
        XCTAssertFalse(key("key-space").exists)
        attach("url-keys")
        app.terminate()
        open("emailAddress")
        XCTAssertTrue(key("key-@").waitForExistence(timeout: 3))
        XCTAssertTrue(key("key-space").exists)
        app.terminate()
        open("webSearch")
        XCTAssertTrue(key("key-.").waitForExistence(timeout: 3))
        XCTAssertTrue(key("key-space").exists)
        XCTAssertFalse(key("key-@").exists)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
