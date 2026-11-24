@testable import CursiveKeyboardKit
import Testing
import UIKit

/// User, 2026-11-24: the settings icon looked too close to the keyboard's rounded top corner
/// (measured ~9 pt from the 20 pt curve, 11 pt from the top, 15.5 pt from the side). iOS 26's
/// concentricity: the icon should be no closer to the curve than to the straight edges.
extension ReportedCornerCaseTests {
    /// Gaps (points) from a glyph to the top edge, the near side and the rounded corner of a
    /// container `width` wide with top corners of `radius` (circular approximation).
    struct Gaps {
        var top: CGFloat
        var side: CGFloat
        var corner: CGFloat
    }

    static func cornerGaps(_ glyph: CGRect, width: CGFloat, radius: CGFloat) -> Gaps {
        let onRight = glyph.midX > width / 2
        let side = onRight ? width - glyph.maxX : glyph.minX
        let top = glyph.minY
        // Distance from the glyph's outer top corner to the corner arc's centre.
        let dx = max(radius - side, 0), dy = max(radius - top, 0)
        let corner = dx > 0 && dy > 0 ? radius - (dx * dx + dy * dy).squareRoot() : min(top, side)
        return Gaps(top: top, side: side, corner: corner)
    }

    @Test(arguments: [Hand.right, .left])
    func theSettingsIconKeepsClearOfTheRoundedCorner(_ hand: Hand) throws {
        var settings = KeyboardHarness.testSettings
        settings.hand = hand
        let keyboard = try KeyboardHarness(settings: settings)
        let controller = keyboard.controller
        controller.view.frame = CGRect(x: 0, y: 0, width: 430, height: 300)
        controller.view.layoutIfNeeded()
        let button = controller.settingsButton
        let image = try #require(button.imageView)
        let glyph = image.convert(image.bounds, to: controller.view)
        let gaps = Self.cornerGaps(glyph, width: 430, radius: KeyboardViewController.cornerRadius)
        #expect(gaps.corner >= min(gaps.top, gaps.side) - 0.5, "\(hand): \(gaps)")
    }

    @Test func thePickersSettingsIconKeepsClearOfTheRoundedCorner() throws {
        let keyboard = try KeyboardHarness(text: "")
        keyboard.tap(.emoji)
        let picker = try #require(keyboard.controller.emojiPicker)
        picker.frame = CGRect(x: 0, y: 0, width: 430, height: 270)
        picker.layoutIfNeeded()
        let image = try #require(picker.settingsButton.imageView)
        let glyph = image.convert(image.bounds, to: picker)
        let gaps = Self.cornerGaps(glyph, width: 430, radius: KeyboardViewController.cornerRadius)
        #expect(gaps.corner >= min(gaps.top, gaps.side) - 0.5, "\(gaps)")
    }
}
