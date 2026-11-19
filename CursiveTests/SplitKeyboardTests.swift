@testable import CursiveKeyboardKit
import Testing
import UIKit

/// The iPad's split keyboard (user, 2026-11-14): the swipe model reads keys and paths as if
/// the halves were still together, so a swipe across the gap is an ordinary swipe.
@MainActor
struct SplitKeyboardTests {
    private func view(width: CGFloat) -> KeyboardView {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.padKeyWidth = .split
        view.frame = CGRect(x: 0, y: 0, width: width, height: 230)
        view.layoutIfNeeded()
        return view
    }

    @Test(arguments: [810.0, 1080, 1376])
    func theModelSeesTheKeysTogether(_ width: Double) throws {
        let view = view(width: width)
        #expect(view.splitShift != nil)
        let keys = view.swipeKeys()
        let t = try #require(keys.first { $0.label == "t" })
        let y = try #require(keys.first { $0.label == "y" })
        let rKey = try #require(keys.first { $0.label == "r" })
        // On screen t and y are a gap apart; to the model they're neighbours like r and t.
        let pitch = (t.frame.midX - rKey.frame.midX) * width
        #expect(abs((y.frame.midX - t.frame.midX) * width - pitch) < 1)
        // And all of it fits the block the halves came from.
        let span = try (#require(keys.map(\.frame.maxX).max()) - #require(keys.map(\.frame.minX).min())) * width
        #expect(span <= KeyboardView.splitBlockWidth)
    }

    @Test func aPathAcrossTheGapIsUnsplit() throws {
        let view = view(width: 1080)
        let t = try #require(view.keyViews.joined().first { $0.spec.action == .character("t") })
        let y = try #require(view.keyViews.joined().first { $0.spec.action == .character("y") })
        let path = view.normalizedPath(
            [(t.center, 0), (CGPoint(x: 540, y: t.center.y), 0.05), (y.center, 0.1)],
            startTime: 0
        )
        let xPositions = path.points.map { $0.x * 1080 }
        // Increasing, and the gap's middle maps between the two keys.
        #expect(xPositions[0] < xPositions[1] && xPositions[1] < xPositions[2])
        #expect(xPositions[2] - xPositions[0] < 60)
    }

    @Test func notSplitOnAScreenTooNarrowForAGap() {
        let view = view(width: 480)
        #expect(view.splitShift == nil)
    }

    /// The iPhone Duo partly folded in landscape (inner screen 951 pt wide): the keys split
    /// around the fold, and the model still sees them together.
    @Test func theKeysSplitAroundTheDuosFold() throws {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        let fold = CGRect(x: 455, y: 0, width: 41, height: 160)
        view.testFoldGap = fold
        view.frame = CGRect(x: 0, y: 0, width: 951, height: 160)
        view.layoutIfNeeded()
        for key in view.keyViews.joined() where key.spec.action != .space {
            #expect(!key.frame.insetBy(dx: 0.5, dy: 0).intersects(fold), "\(key.spec.action) on the fold")
            #expect(key.frame.width >= KeyboardView.minimumKeyWidth, "\(key.spec.action) too narrow")
        }
        let t = try #require(view.keyViews.joined().first { $0.spec.action == .character("t") })
        let flatT = t.frame
        view.testFoldGap = nil
        view.setNeedsLayout()
        view.layoutIfNeeded()
        #expect(t.frame.minX > flatT.minX, "flat again: keys back where they were")
    }

    /// The iPhone Duo partly folded: a thumb on the other side of the fold joins the word, as
    /// on the split keyboard (user, 2026-11-14).
    @Test func aThumbAcrossTheFoldJoinsTheWord() {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.testFoldGap = CGRect(x: 455, y: 0, width: 41, height: 230)
        view.frame = CGRect(x: 0, y: 0, width: 951, height: 230)
        view.layoutIfNeeded()
        let key = { (letter: String) in view.letterKey(letter) }
        let left = NSObject(), right = NSObject()
        view.beginSwipeTracking(id: ObjectIdentifier(left), at: key("t").center, time: 0, on: key("t"))
        #expect(view.joinSwipe(id: ObjectIdentifier(right), at: key("h").center, time: 0.1))
        let third = NSObject()
        // The lead is now on the right (h): another finger on the right doesn't join.
        #expect(!view.joinSwipe(id: ObjectIdentifier(third), at: key("j").center, time: 0.2))
        _ = third
        _ = (left, right)
    }

    /// 2026-11-14 (user, from a video of Apple's keyboard on the Duo): partly folded in
    /// landscape it's split whatever the setting; flat, the setting decides. Portrait was never
    /// split until 2026-11-16 (user: 669 pt is too wide for one thumb); now its own setting
    /// decides, folded or not. Never on a phone-sized screen.
    @Test func theDuoSplitsWhenPartlyFoldedWhateverTheSetting() {
        let split = KeyboardViewController.usesWideSplit
        #expect(split(true, true, .fullWidth, true))
        #expect(!split(true, true, .fullWidth, false))
        #expect(split(true, true, .split, false))
        #expect(split(true, false, .split, false), "portrait set to Split")
        #expect(split(true, false, .split, true))
        #expect(!split(true, false, .fullWidth, false), "portrait's default")
        #expect(!split(true, false, .fullWidth, true), "partly folded in portrait keeps its setting")
        #expect(!split(false, true, .split, true))
        #expect(!split(false, false, .split, false))
    }

    /// Portrait's default is Full width, like Apple's keyboard; landscape's stays Split.
    @Test func portraitDefaultsToFullWidth() {
        #expect(KeyboardSettings.defaults.wideScreenKeys == .split)
        #expect(KeyboardSettings.defaults.wideScreenPortraitKeys == .fullWidth)
        #expect(WideScreenKeys.key != WideScreenKeys.portraitKey)
    }

    /// The Duo's inner screen split in portrait (user, 2026-11-16): two 240 pt halves at the
    /// edges of 669 pt, a gap of about 190 pt with only the space bar in it, and the model
    /// still sees the keys together.
    @Test func theDuoSplitsInPortrait() throws {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.isWideScreen = true
        view.padKeyWidth = .split
        let height = KeyboardView.preferredHeight(isLandscape: false, isSplit: true) - KeyboardView.topBarHeight
        view.frame = CGRect(x: 0, y: 0, width: 669, height: height)
        view.layoutIfNeeded()
        let shift = try #require(view.splitShift)
        #expect(abs(shift.right - shift.left - (669 - KeyboardView.splitBlockWidth)) < 1)
        let letters = view.keyViews.joined().filter { $0.spec.action != .space }
        let keyT = try #require(letters.first { $0.spec.action == .character("t") })
        let keyY = try #require(letters.first { $0.spec.action == .character("y") })
        #expect(keyY.frame.minX - keyT.frame.maxX > 180, "the gap between the halves")
        let left = try #require(letters.map(\.frame.minX).min())
        let right = try #require(letters.map(\.frame.maxX).max())
        #expect(left <= 4 && right >= 665, "halves at the edges")
        #expect(view.key(at: CGPoint(x: 334, y: keyT.frame.midY)) == nil, "a tap in the gap types nothing")
        let model = view.swipeKeys()
        let modelR = try #require(model.first { $0.label == "r" })
        let modelT = try #require(model.first { $0.label == "t" })
        let modelY = try #require(model.first { $0.label == "y" })
        #expect(abs((modelY.frame.midX - modelT.frame.midX) - (modelT.frame.midX - modelR.frame.midX)) * 669 < 1)
        #expect(view.effectiveOneHandedSide == nil)
    }

    /// Two thumbs in portrait split: a thumb on the other half joins the word, as in landscape.
    @Test func aThumbOnTheOtherHalfJoinsInPortrait() throws {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.isWideScreen = true
        view.padKeyWidth = .split
        view.frame = CGRect(x: 0, y: 0, width: 669, height: 230)
        view.layoutIfNeeded()
        let keys = view.keyViews.joined()
        let keyT = try #require(keys.first { $0.spec.action == .character("t") })
        let keyH = try #require(keys.first { $0.spec.action == .character("h") })
        let left = NSObject(), right = NSObject()
        view.beginSwipeTracking(id: ObjectIdentifier(left), at: keyT.center, time: 0, on: keyT)
        #expect(view.joinSwipe(id: ObjectIdentifier(right), at: keyH.center, time: 0.1))
        _ = (left, right)
    }

    /// The split button on the Duo (user, 2026-11-16: in portrait too): each orientation keeps
    /// its own choice, against its own setting.
    @Test func theSplitButtonKeepsAChoicePerOrientation() throws {
        var settings = KeyboardHarness.testSettings
        settings.wideScreenKeys = .split
        settings.wideScreenPortraitKeys = .fullWidth
        let keyboard = try KeyboardHarness(settings: settings)
        let controller = keyboard.controller
        let keys = [KeyboardViewController.splitOverrideKey, KeyboardViewController.portraitSplitOverrideKey]
        defer { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }
        keys.forEach(UserDefaults.standard.removeObject(forKey:))
        controller.keyboardView.settings = settings
        controller.isWideLandscape = false
        #expect(controller.wideSplitBasis == "wideportrait:fullWidth")
        #expect(controller.splitOverride(basis: controller.wideSplitBasis) == nil)
        // Split in portrait; unsplit in landscape. Neither undoes the other.
        UserDefaults.standard.set(
            ["split": true, "basis": "wideportrait:fullWidth"], forKey: KeyboardViewController.portraitSplitOverrideKey
        )
        UserDefaults.standard.set(
            ["split": false, "basis": "wide:split"], forKey: KeyboardViewController.splitOverrideKey
        )
        #expect(controller.splitOverride(basis: controller.wideSplitBasis) == true)
        controller.isWideLandscape = true
        #expect(controller.wideSplitBasis == "wide:split")
        #expect(controller.splitOverride(basis: controller.wideSplitBasis) == false)
        // The app's portrait setting changes: it wins over the button.
        controller.isWideLandscape = false
        controller.keyboardView.settings.wideScreenPortraitKeys = .split
        #expect(controller.splitOverride(basis: controller.wideSplitBasis) == nil)
        #expect(KeyboardViewController.splitOverrideKey(basis: "pad:split") == KeyboardViewController.splitOverrideKey)
    }

    /// Partly folded and split: the fold sits in the split's gap, not under squeezed keys.
    @Test func theFoldFallsInTheSplitsGap() throws {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.padKeyWidth = .split
        let fold = CGRect(x: 455, y: 0, width: 41, height: 230)
        view.testFoldGap = fold
        view.frame = CGRect(x: 0, y: 0, width: 951, height: 230)
        view.layoutIfNeeded()
        #expect(view.splitShift != nil)
        let letters = view.keyViews.joined().filter { $0.spec.action != .space }
        #expect(!letters.contains { $0.frame.intersects(fold) })
        let t = try #require(letters.first { $0.spec.action == .character("t") })
        let y = try #require(letters.first { $0.spec.action == .character("y") })
        #expect(y.frame.minX - t.frame.maxX > 200, "a split's wide gap, not the fold's narrow one")
    }

    /// The Duo's inner screen has no one-handed keyboard in either orientation (user,
    /// 2026-11-14); the outer screen keeps it.
    @Test func noOneHandedKeyboardOnTheInnerScreen() {
        let view = KeyboardView(theme: .light)
        view.oneHandedSide = .left
        view.frame = CGRect(x: 0, y: 0, width: 669, height: 270)
        view.layoutIfNeeded()
        #expect(view.effectiveOneHandedSide == .left, "a plain wide view still allows it")
        view.isWideScreen = true
        #expect(view.effectiveOneHandedSide == nil)
    }

    /// 2026-11-14 (user, iPad Air): Compact and Split get a hide-keyboard key like Full width,
    /// so the panel's hide button can go on the iPad.
    @Test func everyIPadLayoutHasAHideKey() throws {
        for pad in [false, true] {
            let rows = KeyboardLayout.rows(for: .letters, showGlobe: true, pad: pad, dismissKey: !pad)
            #expect(rows.last?.contains { $0.action == .dismissKeyboard } == true)
            let units = try #require(rows.last?.reduce(0) { $0 + $1.width })
            let plain = try #require(KeyboardLayout.rows(for: .letters, showGlobe: true, pad: pad).last?
                .reduce(0) { $0 + $1.width })
            #expect(abs(units - plain) < 0.01, "the row keeps its width")
        }
        #expect(KeyboardLayout.rows(for: .letters, showGlobe: true).last?
            .contains { $0.action == .dismissKeyboard } == false)
    }

    /// The panel's split button (user, 2026-11-14): kept in the keyboard, it holds until the
    /// app's setting changes.
    @Test func theSplitButtonHoldsUntilTheAppsSettingChanges() throws {
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        defer { UserDefaults.standard.removeObject(forKey: KeyboardViewController.splitOverrideKey) }
        UserDefaults.standard.removeObject(forKey: KeyboardViewController.splitOverrideKey)
        #expect(controller.padKeyWidth(app: .compact) == .compact)
        UserDefaults.standard.set(
            ["split": true, "basis": "pad:compact"],
            forKey: KeyboardViewController.splitOverrideKey
        )
        #expect(controller.padKeyWidth(app: .compact) == .split)
        #expect(controller.padKeyWidth(app: .fullWidth) == .fullWidth, "the app's setting changed: it wins")
        UserDefaults.standard.set(
            ["split": false, "basis": "pad:split"],
            forKey: KeyboardViewController.splitOverrideKey
        )
        #expect(controller.padKeyWidth(app: .split) == .fullWidth)
    }
}
