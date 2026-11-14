@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Two thumbs on the split keyboard (user, 2026-11-14): a thumb landing on the other half
/// joins the word, the moving thumb leads, and overlapping quick taps stay taps.
@MainActor
struct TwoThumbSwipeTests {
    final class Recorder: KeyboardViewDelegate {
        var swipes: [SwipePath] = []
        func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe path: SwipePath, candidates _: [String]) {
            swipes.append(path)
        }
        func keyboardViewSwipeContext(_: KeyboardView) -> [String] { [] }
    }

    /// Stand-ins for two fingers, kept alive so their identifiers differ.
    private let leftFinger = NSObject()
    private let rightFinger = NSObject()
    private var left: ObjectIdentifier { ObjectIdentifier(leftFinger) }
    private var right: ObjectIdentifier { ObjectIdentifier(rightFinger) }

    private func setUp() throws -> (KeyboardView, Recorder, (String) -> KeyCapView) {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.padKeyWidth = .split
        view.frame = CGRect(x: 0, y: 0, width: 1080, height: 230)
        view.layoutIfNeeded()
        let recorder = Recorder()
        view.delegate = recorder
        var settings = KeyboardSettings.defaults
        settings.liveSwipePreview = false
        view.settings = settings
        let key = { (letter: String) in view.keyViews.joined().first { $0.spec.action == .character(letter) }! }
        return (view, recorder, key)
    }

    @Test func aWordAcrossBothThumbsIsOneSwipe() throws {
        let (view, recorder, key) = try setUp()
        // "the": left thumb rests on t, right thumb lands on h, left slides from t to e.
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(view.joinSwipe(id: right, at: key("h").center, time: 0.1))
        view.trackOtherThumb(id: left, at: key("t").center.applying(.init(translationX: -12, y: 0)), time: 0.2)
        #expect(view.swipeTracking?.isSwiping == true)
        #expect(view.trackSwipe([(key("e").center, 0.3)]))
        #expect(view.liftThumb(id: left, at: key("e").center, time: 0.35))
        #expect(recorder.swipes.isEmpty, "the right thumb is still down")
        #expect(view.liftThumb(id: right, at: key("h").center, time: 0.4))
        let path = try #require(recorder.swipes.first)
        // Unsplit, the path goes t → h → (back left) → e, all within the keys' block.
        let xs = path.points.map { $0.x * 1080 }
        let block = KeyboardView.splitBlockWidth
        #expect(xs.allSatisfy { $0 >= (1080 - block) / 2 - 1 && $0 <= (1080 + block) / 2 + 1 })
        #expect(xs[1] > xs[0], "h is right of t")
        #expect(xs.last! < xs[1], "then back left to e")
    }

    @Test func overlappingTapsStayTaps() throws {
        let (view, recorder, key) = try setUp()
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(view.joinSwipe(id: right, at: key("h").center, time: 0.05))
        // Neither thumb moves: each lift types its key.
        #expect(!view.liftThumb(id: left, at: key("t").center, time: 0.08))
        #expect(!view.liftThumb(id: right, at: key("h").center, time: 0.12))
        #expect(recorder.swipes.isEmpty)
        #expect(view.swipeTracking == nil)
    }

    @Test func aThumbOnTheSameHalfDoesntJoin() throws {
        let (view, _, key) = try setUp()
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(!view.joinSwipe(id: right, at: key("e").center, time: 0.1))
    }

    @Test func notWithoutTheSplit() throws {
        let (view, _, key) = try setUp()
        view.padKeyWidth = .fullWidth
        view.layoutIfNeeded()
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(!view.joinSwipe(id: right, at: key("h").center, time: 0.1))
    }
}
