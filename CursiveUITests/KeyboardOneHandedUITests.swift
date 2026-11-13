import XCTest

/// Taps on the real keyboard narrowed to the narrowest one-handed width (65 %), on each side:
/// letters, backspace, the empty part of the strip, and the strip's move-across and
/// full-width buttons (user, 2026-11-13). Same requirements as `KeyboardBehaviorUITests`
/// (iPhone 14 Pro Max simulator, Cursive selected, software keyboard showing).
///
/// One-handed is kept in the keyboard's own defaults, so the test switches it on through the
/// keyboard's panel and leaves it off again (the full-width button), even after a failure.
@MainActor
final class KeyboardOneHandedUITests: XCTestCase {
    /// The keyboard's geometry on the 430 × 932 pt screen (see `KeyboardView.layoutSubviews`):
    /// the key area is 230 pt tall under the 40 pt top bar.
    private enum Geometry {
        static let screenWidth: CGFloat = 430
        static let keysTop: CGFloat = 626.25
        static let keysHeight: CGFloat = 230
        static let rowGap: CGFloat = 11
        static let keyGap: CGFloat = 6
        static let sideInset: CGFloat = 3
        static var rowHeight: CGFloat { (keysHeight - rowGap * 4) / 4 }

        static func rowCenterY(_ row: Int) -> CGFloat {
            keysTop + rowGap / 2 + CGFloat(row) * (rowHeight + rowGap) + rowHeight / 2
        }
    }

    private struct KeyArea {
        let minX: CGFloat
        let width: CGFloat

        var unit: CGFloat { (width - 2 * Geometry.sideInset - Geometry.keyGap * 9) / 10 }

        /// Top row (q…p), key `index`.
        func topRowKey(_ index: Int) -> CGPoint {
            let rowWidth = 10 * unit + 9 * Geometry.keyGap
            let start = minX + (width - rowWidth) / 2
            return CGPoint(x: start + CGFloat(index) * (unit + Geometry.keyGap) + unit / 2, y: Geometry.rowCenterY(0))
        }

        /// Third row: shift, z…m, backspace (shift and backspace 1.4 keys wide).
        private var thirdRowStart: CGFloat {
            let rowWidth = 9.8 * unit + 8 * Geometry.keyGap
            return minX + (width - rowWidth) / 2
        }

        func thirdRowLetter(_ index: Int) -> CGPoint {
            let x = thirdRowStart + 1.4 * unit + Geometry.keyGap + CGFloat(index) * (unit + Geometry.keyGap) + unit / 2
            return CGPoint(x: x, y: Geometry.rowCenterY(2))
        }

        var backspace: CGPoint {
            let rowWidth = 9.8 * unit + 8 * Geometry.keyGap
            return CGPoint(x: thirdRowStart + rowWidth - 0.7 * unit, y: Geometry.rowCenterY(2))
        }
    }

    private var app = XCUIApplication()
    private let width: CGFloat = 0.65

    /// The narrowest setting, but never narrower than keeps keys 24 pt wide (10 keys and 9
    /// gaps on QWERTY: `KeyboardView.minimumKeyAreaWidth`).
    private var narrowWidth: CGFloat {
        max((Geometry.screenWidth * width).rounded(), 10 * 24 + 9 * 6 + 6)
    }

    /// The strip's two buttons: move across above, full width below (`layoutOneHandedButtons`).
    private func stripButtons(stripMinX: CGFloat) -> (flip: CGPoint, expand: CGPoint) {
        let stripWidth = Geometry.screenWidth - narrowWidth
        let height = min(Geometry.keysHeight * 0.6, 140)
        let top = Geometry.keysTop + (Geometry.keysHeight - height) / 2
        let x = stripMinX + stripWidth / 2
        return (CGPoint(x: x, y: top + height / 4), CGPoint(x: x, y: top + height * 3 / 4))
    }

    override func setUp() {
        continueAfterFailure = false
    }

    func testNarrowestOneHandedKeyboard() {
        let field = launch(text: "test ")
        // Leave the keyboard full width for the other UI tests whatever happens below.
        addTeardownBlock { @MainActor [self] in
            if app.state == .runningForeground, let expand = expandButtonIfShown() {
                tap(expand)
            }
        }
        switchOneHandedOn()

        // Right hand: the keys sit on the right, the strip on the left.
        let right = KeyArea(minX: Geometry.screenWidth - narrowWidth, width: narrowWidth)
        tap(right.topRowKey(2)) // e
        tap(right.thirdRowLetter(1)) // x
        XCTAssertEqual(contents(of: field), "test ex", "letters on the right-hand keyboard")
        tap(right.backspace)
        XCTAssertEqual(contents(of: field), "test e", "backspace on the right-hand keyboard")

        // The strip's empty part types nothing.
        tap(CGPoint(x: 20, y: Geometry.rowCenterY(3)))
        XCTAssertEqual(contents(of: field), "test e", "a tap in the strip typed something")

        // Move across: the keys go to the left, the strip to the right.
        tap(stripButtons(stripMinX: 0).flip)
        let left = KeyArea(minX: 0, width: narrowWidth)
        tap(left.topRowKey(0)) // q
        tap(left.topRowKey(9)) // p
        XCTAssertEqual(contents(of: field), "test eqp", "letters on the left-hand keyboard")
        tap(left.backspace)
        XCTAssertEqual(contents(of: field), "test eq", "backspace on the left-hand keyboard")

        // Full width again: the letter keys span the screen.
        tap(stripButtons(stripMinX: narrowWidth).expand)
        let full = KeyArea(minX: 0, width: Geometry.screenWidth)
        tap(full.topRowKey(9)) // p, at the far right
        XCTAssertEqual(contents(of: field), "test eqp", "full-width keyboard after the full-width button")
        XCTAssertNil(expandButtonIfShown(), "the strip should be gone")
    }

    // MARK: - Helpers

    private func launch(text: String) -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments = [
            "-CursiveUITest", "YES", "-CursiveUITestText", text,
            "-\(KeyboardSettings.oneHandedWidthSpec.key)", "\(width)",
            "-\(Hand.key)", Hand.right.rawValue,
            // Nothing that could change what the taps type.
            "-\(KeyboardSettings.BoolKey.autocorrectEnabled)", "NO",
            "-\(KeyboardSettings.BoolKey.smartPunctuationEnabled)", "NO",
        ]
        app.launch()
        let field = app.descendants(matching: .any)["tryItField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Test field not found")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(contents(of: field), text, "Preset text didn't arrive (is the software keyboard showing?)")
        return field
    }

    /// Opens the keyboard's panel (sliders button, right end of the top bar) and taps its
    /// one-handed button, which also closes the panel.
    private func switchOneHandedOn() {
        tap(CGPoint(x: Geometry.screenWidth - 26, y: Geometry.keysTop - 20))
        Thread.sleep(forTimeInterval: 0.5)
        let button = app.descendants(matching: .any)["oneHandedButton"].firstMatch
        if button.waitForExistence(timeout: 2) {
            button.tap()
        } else {
            // Panel top bar, right hand: [one-handed][hide][Done] at the right end.
            tap(CGPoint(x: 302, y: Geometry.keysTop - 40 + 22))
        }
        Thread.sleep(forTimeInterval: 0.5)
        attachScreenshot("One-handed on")
    }

    private func expandButtonIfShown() -> CGPoint? {
        let expand = app.descendants(matching: .any)["oneHandedExpand"].firstMatch
        guard expand.exists, expand.isHittable else { return nil }
        let frame = expand.frame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func tap(_ point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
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
