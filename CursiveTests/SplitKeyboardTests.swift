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
        let r = try #require(keys.first { $0.label == "r" })
        // On screen t and y are a gap apart; to the model they're neighbours like r and t.
        let pitch = (t.frame.midX - r.frame.midX) * width
        #expect(abs((y.frame.midX - t.frame.midX) * width - pitch) < 1)
        // And all of it fits the block the halves came from.
        let span = (keys.map(\.frame.maxX).max()! - keys.map(\.frame.minX).min()!) * width
        #expect(span <= KeyboardView.splitBlockWidth)
    }

    @Test func aPathAcrossTheGapIsUnsplit() throws {
        let view = view(width: 1080)
        let t = try #require(view.keyViews.joined().first { $0.spec.action == .character("t") })
        let y = try #require(view.keyViews.joined().first { $0.spec.action == .character("y") })
        let path = view.normalizedPath([(t.center, 0), (CGPoint(x: 540, y: t.center.y), 0.05), (y.center, 0.1)], startTime: 0)
        let xs = path.points.map { $0.x * 1080 }
        // Increasing, and the gap's middle maps between the two keys.
        #expect(xs[0] < xs[1] && xs[1] < xs[2])
        #expect(xs[2] - xs[0] < 60)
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
    @Test func aThumbAcrossTheFoldJoinsTheWord() throws {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.testFoldGap = CGRect(x: 455, y: 0, width: 41, height: 230)
        view.frame = CGRect(x: 0, y: 0, width: 951, height: 230)
        view.layoutIfNeeded()
        let key = { (letter: String) in view.keyViews.joined().first { $0.spec.action == .character(letter) }! }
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
    /// landscape it's split whatever the setting; flat, the setting decides; never in portrait.
    @Test func theDuoSplitsWhenPartlyFoldedWhateverTheSetting() {
        #expect(KeyboardViewController.usesWideSplit(isWideLandscape: true, setting: .fullWidth, isPartlyFolded: true))
        #expect(!KeyboardViewController.usesWideSplit(isWideLandscape: true, setting: .fullWidth, isPartlyFolded: false))
        #expect(KeyboardViewController.usesWideSplit(isWideLandscape: true, setting: .split, isPartlyFolded: false))
        #expect(!KeyboardViewController.usesWideSplit(isWideLandscape: false, setting: .split, isPartlyFolded: true))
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
    @Test func everyIPadLayoutHasAHideKey() {
        for pad in [false, true] {
            let rows = KeyboardLayout.rows(for: .letters, showGlobe: true, pad: pad, dismissKey: !pad)
            #expect(rows.last?.contains { $0.action == .dismissKeyboard } == true)
            let units = rows.last!.reduce(0) { $0 + $1.width }
            let plain = KeyboardLayout.rows(for: .letters, showGlobe: true, pad: pad).last!.reduce(0) { $0 + $1.width }
            #expect(abs(units - plain) < 0.01, "the row keeps its width")
        }
        #expect(KeyboardLayout.rows(for: .letters, showGlobe: true).last?.contains { $0.action == .dismissKeyboard } == false)
    }

    /// The panel's split button (user, 2026-11-14): kept in the keyboard, it holds until the
    /// app's setting changes.
    @Test func theSplitButtonHoldsUntilTheAppsSettingChanges() throws {
        let keyboard = try KeyboardHarness()
        let controller = keyboard.controller
        defer { UserDefaults.standard.removeObject(forKey: KeyboardViewController.splitOverrideKey) }
        UserDefaults.standard.removeObject(forKey: KeyboardViewController.splitOverrideKey)
        #expect(controller.padKeyWidth(app: .compact) == .compact)
        UserDefaults.standard.set(["split": true, "basis": "pad:compact"], forKey: KeyboardViewController.splitOverrideKey)
        #expect(controller.padKeyWidth(app: .compact) == .split)
        #expect(controller.padKeyWidth(app: .fullWidth) == .fullWidth, "the app's setting changed: it wins")
        UserDefaults.standard.set(["split": false, "basis": "pad:split"], forKey: KeyboardViewController.splitOverrideKey)
        #expect(controller.padKeyWidth(app: .split) == .fullWidth)
    }
}
