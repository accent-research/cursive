import XCTest

/// Drives the real Cursive keyboard and measures what it does at the settings' extremes,
/// against what the settings ask for (`BackspaceRepeat`, compiled in from `Shared/`). The
/// point is to find where iOS itself (timers, the text proxy, touch delivery) can't keep up.
///
/// Requirements: any iPhone simulator (keys are found by identifier), Cursive added as a
/// keyboard and currently selected, and the software keyboard showing (Simulator → I/O →
/// Keyboard → Connect Hardware Keyboard off).
///
/// Each measurement is logged as an activity named "Measured: …" in the test report.
@MainActor
final class KeyboardBehaviorUITests: XCTestCase {
    /// Keys by their accessibility identifiers (`KeyCapView.identifier`), so the tests run on
    /// any iPhone (2026-11-13; they had hard-coded positions for the 14 Pro Max).
    private enum KeyPoint {
        static let backspace = "key-backspace"
        static let letterE = "key-e"
        static let letterX = "key-x"
        static let space = "key-space"
        static let letterQ = "key-q"
        static let letterP = "key-p"
    }

    private var app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
    }

    // MARK: - Character repeat

    func testCharacterRepeatSlowest() {
        measureCharacterRepeat(delay: 1.0, rate: 5, hold: 2.5)
    }

    func testCharacterRepeatDefault() {
        measureCharacterRepeat(delay: 0.2, rate: 25, hold: 2.0)
    }

    func testCharacterRepeatFastest() {
        measureCharacterRepeat(delay: 0.1, rate: 40, hold: 2.0)
    }

    // MARK: - Word delete

    func testWordDeleteSlowest() {
        var settings = KeyboardSettings()
        settings.keyRepeatDelay = 1.0
        settings.keyRepeatRate = 5
        settings.wordDeleteDelay = 3.0
        settings.wordDeleteStartRate = 1
        settings.wordDeleteAcceleration = 0
        settings.wordDeleteMaxRate = 1
        measureWordDelete(settings, hold: 6.5)
    }

    func testWordDeleteDefault() {
        measureWordDelete(KeyboardSettings(), hold: 3.0)
    }

    func testWordDeleteFastest() {
        var settings = KeyboardSettings()
        settings.keyRepeatDelay = 0.1
        settings.keyRepeatRate = 40
        settings.wordDeleteDelay = 0.2
        settings.wordDeleteStartRate = 20
        settings.wordDeleteAcceleration = 30
        settings.wordDeleteMaxRate = 30
        measureWordDelete(settings, hold: 3.0)
    }

    func testWordDeleteTopRateBelowStart() {
        var settings = KeyboardSettings()
        settings.keyRepeatDelay = 0.1
        settings.wordDeleteDelay = 0.2
        settings.wordDeleteStartRate = 20
        settings.wordDeleteAcceleration = 0
        settings.wordDeleteMaxRate = 1
        measureWordDelete(settings, hold: 2.0)
    }

    // MARK: - Hold time (pop-ups)

    func testHoldTimeShortest() {
        checkHoldTime(0.15)
    }

    func testHoldTimeDefault() {
        checkHoldTime(0.3)
    }

    func testHoldTimeLongest() {
        checkHoldTime(1.0)
    }

    // MARK: - Space-bar cursor speed

    func testCursorSpeedSlowest() {
        measureCursor(speed: 0.25)
    }

    func testCursorSpeedDefault() {
        measureCursor(speed: 1.0)
    }

    func testCursorSpeedFastest() {
        measureCursor(speed: 4.0)
    }

    // MARK: - Helpers

    /// Launches the app with these settings and text, focused, with the keyboard up.
    @discardableResult
    private func launch(_ settings: KeyboardSettings, text: String) -> XCUIElement {
        app = XCUIApplication()
        var arguments = ["-CursiveUITest", "YES", "-CursiveUITestText", text]
        for (key, value) in launchArguments(for: settings) {
            arguments += ["-\(key)", value]
        }
        app.launchArguments = arguments
        app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" // see `quietLogs`
        app.launch()
        let field = app.descendants(matching: .any)["tryItField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Test field not found")
        // The app focuses the field itself (cursor at the end); wait for the keyboard.
        Thread.sleep(forTimeInterval: 1.5)
        app.bringUpKeyboard()
        // Warm-up: a freshly installed keyboard pauses once on first use (reading its dictionary,
        // first bar update), which cost the first timed hold of a run ~0.3 s (2026-11-11). Type
        // and delete one letter so that's paid before anything is measured.
        screen(KeyPoint.letterX).tap()
        screen(KeyPoint.backspace).tap()
        Thread.sleep(forTimeInterval: 0.5)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "After launch"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(contents(of: field).count, text.count, "Preset text didn't arrive")
        return field
    }

    private func launchArguments(for settings: KeyboardSettings) -> [(String, String)] {
        [
            (KeyboardSettings.keyRepeatDelaySpec.key, "\(settings.keyRepeatDelay)"),
            (KeyboardSettings.keyRepeatRateSpec.key, "\(settings.keyRepeatRate)"),
            (KeyboardSettings.BoolKey.wordDeleteEnabled, settings.wordDeleteEnabled ? "YES" : "NO"),
            (KeyboardSettings.wordDeleteDelaySpec.key, "\(settings.wordDeleteDelay)"),
            (KeyboardSettings.wordDeleteStartRateSpec.key, "\(settings.wordDeleteStartRate)"),
            (KeyboardSettings.wordDeleteAccelerationSpec.key, "\(settings.wordDeleteAcceleration)"),
            (KeyboardSettings.wordDeleteMaxRateSpec.key, "\(settings.wordDeleteMaxRate)"),
            (KeyboardSettings.longPressDelaySpec.key, "\(settings.longPressDelay)"),
            (KeyboardSettings.spaceCursorSpeedSpec.key, "\(settings.spaceCursorSpeed)"),
        ]
    }

    /// The centre of the key with this identifier.
    private func screen(_ key: String) -> XCUICoordinate {
        let element = app.descendants(matching: .any)[key].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 3), "\(key) not found: is Cursive the keyboard showing?")
        return element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func contents(of field: XCUIElement) -> String {
        field.value as? String ?? ""
    }

    private func report(_ message: String) {
        XCTContext.runActivity(named: "Measured: \(message)") { _ in }
        print("CURSIVE-MEASURE \(name): \(message)")
    }

    private func measureCharacterRepeat(delay: Double, rate: Double, hold: TimeInterval) {
        var settings = KeyboardSettings()
        settings.keyRepeatDelay = delay
        settings.keyRepeatRate = rate
        settings.wordDeleteEnabled = false
        let expected = BackspaceRepeat(settings: settings).expectedDeletions(holding: hold).characters
        let original = String(repeating: "a", count: 300)

        let field = launch(settings, text: original)
        screen(KeyPoint.backspace).press(forDuration: hold)
        Thread.sleep(forTimeInterval: 0.5)
        let deleted = original.count - contents(of: field).count

        let achievedRate = Double(deleted - 1) / max(hold - delay, 0.001)
        report(
            "delay \(delay) s, rate \(rate)/s, hold \(hold) s → deleted \(deleted), expected \(expected) "
                + "(≈\(String(format: "%.1f", achievedRate))/s achieved)"
        )
        // Press timing in the simulator is only good to about ±0.1 s.
        let tolerance = 2 + rate * 0.12 + Double(expected) * 0.05
        XCTAssertEqual(Double(deleted), Double(expected), accuracy: tolerance)
    }

    private func measureWordDelete(_ settings: KeyboardSettings, hold: TimeInterval) {
        let expected = BackspaceRepeat(settings: settings).expectedDeletions(holding: hold)
        let original = String(repeating: "ab ", count: 600)
        // Replay the expected deletes on the same text to get the expected result.
        var expectedText = Substring(original).dropLast(expected.characters)
        for _ in 0 ..< expected.words {
            expectedText = expectedText.dropLast(BackspaceRepeat.wordDeleteLength(before: String(expectedText)))
        }

        let field = launch(settings, text: original)
        screen(KeyPoint.backspace).press(forDuration: hold)
        Thread.sleep(forTimeInterval: 0.5)
        let remaining = contents(of: field)
        let deleted = original.count - remaining.count
        let deletedWords = Double(deleted - expected.characters) / 3
        let expectedWords = Double(original.count - expectedText.count - expected.characters) / 3

        report(
            "word delay \(settings.wordDeleteDelay) s, start \(settings.wordDeleteStartRate)/s, "
                + "accel \(settings.wordDeleteAcceleration), top \(settings.wordDeleteMaxRate)/s, hold \(hold) s → "
                + "deleted \(deleted) chars (≈\(String(format: "%.1f", deletedWords)) words), "
                + "expected \(original.count - expectedText.count) (≈\(String(format: "%.1f", expectedWords)) words)"
        )
        XCTAssertTrue(
            remaining.isEmpty || remaining.hasSuffix(" ") || remaining.hasSuffix("b"),
            "Text should end on a boundary, got …\(remaining.suffix(6))"
        )
        let topRate = max(settings.wordDeleteMaxRate, settings.wordDeleteStartRate)
        let toleranceWords = 2 + topRate * 0.12 + expectedWords * 0.05
        XCTAssertEqual(deletedWords, expectedWords, accuracy: toleranceWords)
    }

    /// Holding the keys at the screen's edges (q, p) opens their pop-ups like any other key
    /// (user, 2026-11-13: they often didn't, because iOS holds back touches near the edges).
    func testHoldEdgeKeys() {
        var settings = KeyboardSettings()
        settings.longPressDelay = 0.2
        let field = launch(settings, text: "test ")
        var typed: [String] = []
        for _ in 0 ..< 5 {
            for (key, symbol) in [(KeyPoint.letterQ, "1"), (KeyPoint.letterP, "0")] {
                let before = contents(of: field)
                screen(key).press(forDuration: 0.6)
                Thread.sleep(forTimeInterval: 0.3)
                let added = String(contents(of: field).dropFirst(before.count))
                typed.append(added)
                XCTAssertEqual(added, symbol, "holding an edge key")
            }
        }
        report("edge holds typed \(typed)")
    }

    private func checkHoldTime(_ holdTime: TimeInterval) {
        var settings = KeyboardSettings()
        settings.longPressDelay = holdTime
        let field = launch(settings, text: "test ")

        // Shorter than the hold time: a plain letter.
        screen(KeyPoint.letterE).press(forDuration: max(0.05, holdTime - 0.1))
        Thread.sleep(forTimeInterval: 0.3)
        let afterTap = contents(of: field)
        // Longer: the pop-up opens with the first variant under the finger.
        screen(KeyPoint.letterE).press(forDuration: holdTime + 0.3)
        Thread.sleep(forTimeInterval: 0.3)
        let afterHold = contents(of: field)

        report("hold time \(holdTime) s → short press gave \"\(afterTap)\", long press gave \"\(afterHold)\"")
        XCTAssertEqual(afterTap, "test e")
        // Holding "e" offers its symbol "3" first (Gboard's map, 2026-11-12), then accents.
        XCTAssertEqual(afterHold, "test e3")
    }

    private func measureCursor(speed: Double) {
        var settings = KeyboardSettings()
        settings.spaceCursorSpeed = speed
        let original = String(repeating: "0123456789", count: 10)
        let field = launch(settings, text: original)

        let distance: CGFloat = 120
        // Centred on the space bar, so the drag stays on it on narrow phones too.
        let start = screen(KeyPoint.space).withOffset(CGVector(dx: distance / 2, dy: 0))
        let end = start.withOffset(CGVector(dx: -distance, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: 200, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 0.3)
        screen(KeyPoint.letterX).tap()
        Thread.sleep(forTimeInterval: 0.3)

        let result = contents(of: field)
        guard let marker = result.firstIndex(of: "x") else {
            return XCTFail("No x inserted; got \(result)")
        }
        let moved = result.distance(from: marker, to: result.endIndex) - 1
        // Movement starts once the finger has gone 10 pt, so that much travel doesn't count.
        let expected = Int((Double(distance) - 10) / settings.spaceCursorStep)
        report(
            "speed \(speed)× (\(settings.spaceCursorStep) pt/char), dragged \(distance) pt → "
                + "moved \(moved), expected ≈\(expected)"
        )
        XCTAssertEqual(result.count, original.count + 1, "Dragging the space bar must not type a space")
        XCTAssertEqual(Double(moved), Double(expected), accuracy: 2 + Double(expected) * 0.2)
    }
}
