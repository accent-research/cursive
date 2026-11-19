@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The hand setting and the one-handed keyboard (user, 2026-11-13).
@MainActor
struct KeyboardViewOneHandedTests {
    private func makeView(width: CGFloat = 430, height: CGFloat = 230) -> KeyboardView {
        let view = KeyboardView(theme: .light)
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        return view
    }

    private var allFrames: (KeyboardView) -> [CGRect] {
        { $0.keyViews.joined().map(\.frame) }
    }

    @Test func oneHandedNarrowsTheKeysTowardTheHand() {
        let view = makeView()
        view.oneHandedSide = .right
        view.layoutIfNeeded()
        let width = (430 * KeyboardSettings.defaults.oneHandedWidth).rounded()
        #expect(allFrames(view).allSatisfy { $0.minX >= 430 - width && $0.maxX <= 430 })
        #expect(view.key(at: CGPoint(x: 20, y: 100)) == nil) // the button strip
        #expect(!view.oneHandedButtons.isHidden)

        view.oneHandedSide = .left
        view.layoutIfNeeded()
        #expect(allFrames(view).allSatisfy { $0.minX >= 0 && $0.maxX <= width })
    }

    @Test func buttonsFlipSidesAndWiden() {
        let view = makeView()
        var reported: [Hand?] = []
        view.onOneHandedChange = { reported.append($0) }
        view.oneHandedSide = .right
        view.layoutIfNeeded()
        let buttons = view.oneHandedButtons.arrangedSubviews.compactMap { $0 as? UIButton }
        buttons[0].sendActions(for: .touchUpInside)
        #expect(view.oneHandedSide == .left)
        buttons[1].sendActions(for: .touchUpInside)
        #expect(view.oneHandedSide == nil)
        #expect(reported == [.left, nil])
    }

    @Test func landscapeStaysFullWidth() {
        let view = makeView(width: 932, height: 160)
        view.oneHandedSide = .right
        view.layoutIfNeeded()
        #expect(view.keyArea == view.bounds)
        #expect(view.oneHandedButtons.isHidden)
    }

    @Test func leftHandPutsReturnFirstOnTheBottomRow() throws {
        let view = makeView()
        view.isMirrored = true
        view.layoutIfNeeded()
        let bottom = try #require(view.keyViews.last?.sorted { $0.frame.minX < $1.frame.minX })
        #expect(bottom.first?.spec.action == .returnKey)
        #expect(view.keyViews[2].first?.spec.action == .shift) // letter rows unchanged
    }

    @Test func swipeKeysFollowTheNarrowedKeys() throws {
        let view = makeView()
        view.oneHandedSide = .right
        view.layoutIfNeeded()
        let qKey = try #require(view.swipeKeys().first { $0.label == "q" })
        #expect(qKey.frame.minX >= 1 - KeyboardSettings.defaults.oneHandedWidth - 0.01)
    }
}

/// The panel's one-handed button (user, 2026-11-13).
@MainActor
struct OneHandedButtonTests {
    @Test func buttonTogglesTowardTheHand() throws {
        var settings = KeyboardHarness.testSettings
        settings.hand = .left
        let harness = try KeyboardHarness(settings: settings)
        let controller = harness.controller
        controller.setOneHanded(false)
        defer { controller.setOneHanded(false) }
        controller.panel.oneHandedButton.sendActions(for: .touchUpInside)
        #expect(controller.keyboardView.oneHandedSide == .left)
        #expect(controller.keyboardView.isMirrored)
        controller.panel.oneHandedButton.sendActions(for: .touchUpInside)
        #expect(controller.keyboardView.oneHandedSide == nil)
    }
}
