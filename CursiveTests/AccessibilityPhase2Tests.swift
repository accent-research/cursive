@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Accessibility Phase 2 coverage: live Reduce Transparency foreground refresh, Button Shapes,
/// Differentiate Without Color, Reduce Motion trail/preview suppression, Dynamic Type key cap
/// scaling, `uppercaseKeys`, VoiceOver swipe announcements, and swipe-up capitalization haptics.
@MainActor
@Suite(.serialized)
struct AccessibilityPhase2Tests {
    private final class SwipeSpyDelegate: KeyboardViewDelegate {
        var previews: [[String]?] = []
        var swipes: [(path: SwipePath, candidates: [String])] = []

        func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}

        func keyboardView(_: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
            swipes.append((path, candidates))
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }

        func keyboardView(_: KeyboardView, previewSwipe candidates: [String]?) {
            previews.append(candidates)
        }
    }

    private final class StaticDecoder: SwipeDecoder, @unchecked Sendable {
        func decode(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            ["word"]
        }

        func preview(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            ["wo"]
        }
    }

    private func makeKeyboard() -> (KeyboardView, SwipeSpyDelegate) {
        let view = KeyboardView(theme: .amber, showGlobe: true)
        view.decodesInBackground = false
        view.frame = CGRect(
            x: 0, y: 0, width: 393,
            height: KeyboardView.preferredHeight(isLandscape: false) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let delegate = SwipeSpyDelegate()
        view.delegate = delegate
        view.swipeDecoder = StaticDecoder()
        return (view, delegate)
    }

    private func underlineStyle(on button: UIButton) -> Int? {
        guard let title = button.attributedTitle(for: .normal), title.length > 0 else { return nil }
        return title.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int
    }

    @Test func reduceTransparencyRestoresOnForegroundWithoutClosingKeyboard() throws {
        let harness = try KeyboardHarness()
        harness.environment.reduceTransparencyOverride = true
        NotificationCenter.default.post(
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil
        )
        #expect(!harness.controller.theme.liquidGlass)
        #expect(!harness.controller.keyboardView.theme.liquidGlass)

        harness.environment.reduceTransparencyOverride = false
        NotificationCenter.default.post(name: .NSExtensionHostWillEnterForeground, object: nil)
        #expect(harness.controller.theme.liquidGlass)
        #expect(harness.controller.keyboardView.theme.liquidGlass)
    }

    @Test func buttonShapesStyleInteractiveBarSlotsAndIconControls() throws {
        let harness = try KeyboardHarness()
        let bar = harness.controller.suggestionBar
        bar.showWords(["hello", "world", "there"])
        #expect(underlineStyle(on: bar.buttons[1]) == nil)

        harness.environment.buttonShapesOverride = true
        harness.environment.differentiateWithoutColorOverride = false
        NotificationCenter.default.post(
            name: UIAccessibility.buttonShapesEnabledStatusDidChangeNotification, object: nil
        )
        #expect(harness.controller.keyboardView.showsButtonShapes)
        #expect(bar.showsButtonShapes)
        #expect(underlineStyle(on: bar.buttons[0]) == NSUnderlineStyle.single.rawValue)
        #expect(harness.controller.settingsButton.layer.borderWidth > 0)

        bar.showPreview(try #require(SwipeSuggestions(candidates: ["hello", "help"], casing: .asIs)))
        #expect(underlineStyle(on: bar.buttons[0]) == nil, "non-interactive live previews stay un-underlined")

        let (view, _) = makeKeyboard()
        view.oneHandedSide = .left
        view.layoutIfNeeded()
        view.showsButtonShapes = true
        for subview in view.oneHandedButtons.arrangedSubviews {
            let button = try #require(subview as? UIButton)
            #expect(button.layer.borderWidth > 0)
        }

        let panel = harness.controller.panel
        #expect(panel.showsButtonShapes)
        #expect(underlineStyle(on: panel.doneButton) == NSUnderlineStyle.single.rawValue)
        #expect(panel.hideKeyboardButton.layer.borderWidth > 0)
        #expect(panel.oneHandedButton.layer.borderWidth > 0)
    }

    @Test func differentiateWithoutColorMarksWordTargetsAndCenterSuggestion() throws {
        let (view, _) = makeKeyboard()
        let keyA = try #require(view.keyViews.joined().first {
            if case .character("a") = $0.spec.action { return true }
            return false
        })
        keyA.practiceMark = .word
        #expect(!keyA.showsPracticeDashBorder)

        view.differentiatesWithoutColor = true
        #expect(keyA.showsPracticeDashBorder)
        keyA.practiceMark = .start
        #expect(!keyA.showsPracticeDashBorder)
        #expect(keyA.layer.borderWidth == 2.5)

        let bar = SuggestionBarView(theme: .amber)
        bar.differentiatesWithoutColor = true
        bar.showTyping("teh", suggestions: ["the", "ten"], isKnown: false)
        #expect(underlineStyle(on: bar.buttons[0]) == nil)
        #expect(underlineStyle(on: bar.buttons[1]) == NSUnderlineStyle.single.rawValue)
        #expect(underlineStyle(on: bar.buttons[2]) == nil)
    }

    @Test func reduceMotionSuppressesTrailAndLivePreviewWhileKeepingDecode() throws {
        let (view, delegate) = makeKeyboard()
        view.settings.liveSwipePreview = true
        view.reducesMotion = true

        let keys = view.keyViews[1].prefix(5)
        let first = try #require(keys.first)
        let last = try #require(keys.last)
        let touchID = ObjectIdentifier(UIView())
        var time: TimeInterval = 10.0

        view.beginSwipeTracking(id: touchID, at: first.center, time: time, on: first)
        for index in 1 ... 8 {
            time += 0.03
            let fraction = CGFloat(index) / 8
            let point = CGPoint(
                x: first.center.x + (last.center.x - first.center.x) * fraction,
                y: first.center.y
            )
            _ = view.trackSwipe([(point, time)])
        }

        #expect(view.trailView.segments(at: time).isEmpty)
        #expect(delegate.previews.isEmpty)

        if let tracking = view.swipeTracking {
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
        }
        #expect(delegate.swipes.count == 1)
    }

    @Test func dynamicTypeScalesKeyCapLabelsAndHintsSafely() {
        let spec = KeySpec(.character("q"))
        let defaultCap = KeyCapView(spec: spec, theme: .amber)
        defaultCap.hint = "1"
        defaultCap.configure(shift: .off)

        #expect(defaultCap.labelFont.pointSize == 23)
        #expect(defaultCap.hintFont.pointSize == 10)

        let largeCap = KeyCapView(spec: spec, theme: .amber)
        largeCap.traitOverrides[UITraitPreferredContentSizeCategory.self] = .accessibilityExtraExtraExtraLarge
        largeCap.frame = CGRect(x: 0, y: 0, width: 38, height: 50)
        largeCap.updateTraitsIfNeeded()
        largeCap.hint = "1"
        largeCap.configure(shift: .off)
        largeCap.layoutIfNeeded()

        #expect(largeCap.labelFont.pointSize > defaultCap.labelFont.pointSize)
        #expect(largeCap.labelFont.pointSize <= 28)
        #expect(largeCap.hintFont.pointSize > defaultCap.hintFont.pointSize)
        #expect(largeCap.hintFont.pointSize <= 13)
    }

    @Test func uppercaseKeysDrawsCapitalsWithoutExtraShiftDrawsOrVoiceOverChange() throws {
        var stored = KeyboardSettings()
        stored.uppercaseKeys = true
        let storeName = "CursiveTests.uppercase.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: storeName))
        defer { UserDefaults.standard.removePersistentDomain(forName: storeName) }
        stored.save(to: store)
        #expect(KeyboardSettings.load(from: store).uppercaseKeys)

        let (view, _) = makeKeyboard()
        view.shiftState = .off
        let keyA = try #require(view.keyViews.joined().first {
            if case .character("a") = $0.spec.action { return true }
            return false
        })
        let drawsBefore = keyA.shiftConfigurations
        #expect(keyA.labelText == "a")
        #expect(keyA.accessibilityLabel == "a")

        view.settings.uppercaseKeys = true
        #expect(keyA.labelText == "A")
        #expect(keyA.accessibilityLabel == "a", "VoiceOver continues speaking unshifted insertion case")
        #expect(keyA.shiftConfigurations == drawsBefore)

        view.shiftState = .once
        #expect(keyA.accessibilityLabel == "A")
    }

    @Test func finishedSwipeAnnouncementRespectsPrivacyAndSensitivity() throws {
        let harness = try KeyboardHarness(text: "Try ")
        harness.swipe("cursive", "curves")
        #expect(harness.environment.announcements == ["cursive"])

        harness.environment.announcements.removeAll()
        harness.controller.setPrivateMode(true)
        harness.swipe("secret")
        #expect(harness.environment.announcements.isEmpty)
        harness.controller.setPrivateMode(false)

        harness.field.isSecureTextEntry = true
        harness.controller.textDidChange(nil)
        harness.swipe("password")
        #expect(harness.environment.announcements.isEmpty)
        harness.field.isSecureTextEntry = false

        harness.field.autocorrectionType = .no
        harness.controller.textDidChange(nil)
        harness.swipe("code")
        #expect(harness.environment.announcements.isEmpty)
    }

    @Test func swipeUpCapitalizeThresholdTicksOncePerStrokeWhenEnabled() throws {
        let (view, _) = makeKeyboard()
        let keyC = try #require(view.keyViews.joined().first {
            if case .character("c") = $0.spec.action { return true }
            return false
        })
        let capY = view.swipeUpCapY(for: keyC)
        let touchID = ObjectIdentifier(UIView())
        view.beginSwipeTracking(id: touchID, at: keyC.center, time: 1.0, on: keyC)

        _ = view.trackSwipe([(CGPoint(x: keyC.center.x, y: capY - 2), 1.02)])
        _ = view.trackSwipe([(CGPoint(x: keyC.center.x, y: capY - 8), 1.04)])
        #expect(view.swipeUpHapticCount == 1)

        view.swipeUpHapticCount = 0
        view.settings.swipeUpToCapitalize = false
        view.swipeTracking = nil
        view.beginSwipeTracking(id: touchID, at: keyC.center, time: 2.0, on: keyC)
        _ = view.trackSwipe([(CGPoint(x: keyC.center.x, y: capY - 2), 2.02)])
        #expect(view.swipeUpHapticCount == 0)
    }
}
