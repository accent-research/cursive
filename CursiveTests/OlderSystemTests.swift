@testable import CursiveKeyboardKit
import Testing
import UIKit

/// iOS 26.0 is the oldest supported system for `1.2+` (required for Apple-hosted Managed Background
/// Assets; was iOS 18.0 for `1.0`–`1.1`).
@MainActor
struct OlderSystemTests {
    /// iOS 26 draws every keyboard on a rounded glass panel.
    @Test func theTopCornersAreRoundedOnIOS26() throws {
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        controller.view.frame = CGRect(x: 0, y: 0, width: 430, height: 300)
        controller.viewWillLayoutSubviews()
        #expect(KeyboardViewController.roundsTopCorners == true)
        let radius = controller.inputView?.layer.cornerRadius ?? 0
        #expect(radius == KeyboardViewController.cornerRadius)
    }

    /// Scroll edge effects are turned off on the keyboard's scroll views.
    @Test func hidingEdgeEffectsWorks() {
        let bar = SuggestionBarView(theme: .light)
        SuggestionBarView.hideEdgeEffects(bar.scroll)
        #expect(bar.scroll.topEdgeEffect.isHidden && bar.scroll.leftEdgeEffect.isHidden)
    }

    /// The minimum the app is built for.
    @Test func theAppRunsFromIOS26() throws {
        let minimum = try #require(Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String)
        #expect(minimum == "26.0")
    }
}
