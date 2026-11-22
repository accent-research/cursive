@testable import CursiveKeyboardKit
import Testing
import UIKit

/// iOS 18.0 is the oldest supported system (user, 2026-11-22). What differs there is checked
/// on whichever system the tests run on: run them on the "Cursive iOS18" simulator as well as
/// iOS 26.
@MainActor
struct OlderSystemTests {
    var isIOS26: Bool {
        if #available(iOS 26.0, *) { true } else { false }
    }

    /// iOS 26 draws every keyboard on a rounded glass panel; iOS 18's keyboard is square.
    @Test func theTopCornersAreRoundedOnlyOnIOS26() throws {
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        controller.view.frame = CGRect(x: 0, y: 0, width: 430, height: 300)
        controller.viewWillLayoutSubviews()
        #expect(KeyboardViewController.roundsTopCorners == isIOS26)
        let radius = controller.inputView?.layer.cornerRadius ?? 0
        #expect(radius == (isIOS26 ? KeyboardViewController.cornerRadius : 0))
    }

    /// Scroll edge effects are iOS 26's; turning them off must be harmless on iOS 18.
    @Test func hidingEdgeEffectsWorksOnEverySystem() {
        let bar = SuggestionBarView(theme: .light)
        SuggestionBarView.hideEdgeEffects(bar.scroll)
        if #available(iOS 26.0, *) {
            #expect(bar.scroll.topEdgeEffect.isHidden && bar.scroll.leftEdgeEffect.isHidden)
        }
    }

    /// The minimum the app is built for.
    @Test func theAppRunsFromIOS18() throws {
        let minimum = try #require(Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String)
        #expect(minimum == "18.0")
    }
}
