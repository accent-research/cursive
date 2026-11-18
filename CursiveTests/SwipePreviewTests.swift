@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Live previews run off the main thread (item 19, 2026-11-18: on it they held up touch
/// delivery by more than 25 ms in 37 % of swipes on the phone).
@MainActor
struct SwipePreviewTests {
    /// A decoder whose previews take `delay` (a slow phone, or a long swipe).
    private final class SlowDecoder: SwipeDecoder, @unchecked Sendable {
        let delay: TimeInterval
        init(delay: TimeInterval) {
            self.delay = delay
        }

        func decode(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            ["final"]
        }

        func preview(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            Thread.sleep(forTimeInterval: delay)
            return ["preview"]
        }
    }

    private final class Recorder: KeyboardViewDelegate {
        var previews: [[String]?] = []
        var swipes: [[String]] = []
        func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe _: SwipePath, candidates: [String]) {
            swipes.append(candidates)
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }

        func keyboardView(_: KeyboardView, previewSwipe candidates: [String]?) {
            previews.append(candidates)
        }
    }

    private func setUp(delay: TimeInterval) -> (KeyboardView, Recorder, (String) -> KeyCapView) {
        let view = KeyboardView(theme: .light)
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let recorder = Recorder()
        view.delegate = recorder
        view.swipeDecoder = SlowDecoder(delay: delay)
        var settings = KeyboardSettings.defaults
        settings.liveSwipePreview = true
        view.settings = settings
        let key = { (letter: String) in view.keyViews.joined().first { $0.spec.action == .character(letter) }! }
        return (view, recorder, key)
    }

    /// Lets the main queue deliver what the preview queue sent back.
    private func settle(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    @Test func aSlowPreviewDoesNotHoldUpTheSwipe() async throws {
        let (view, recorder, key) = setUp(delay: 0.3)
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: 0, on: key("q"))
        let start = ProcessInfo.processInfo.systemUptime
        #expect(view.trackSwipe([(key("p").center, 0.2)]))
        #expect(view.trackSwipe([(key("o").center, 0.25)]))
        #expect(ProcessInfo.processInfo.systemUptime - start < 0.1, "touches were handled while the preview ran")
        #expect(recorder.previews.isEmpty)
        try await settle(0.6)
        #expect(recorder.previews == [["preview"]])
    }

    /// A preview finishing after its swipe ended doesn't reach the bar over the swiped word.
    @Test func aLatePreviewIsDropped() async throws {
        let (view, recorder, key) = setUp(delay: 0.2)
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: 0, on: key("q"))
        #expect(view.trackSwipe([(key("p").center, 0.2)]))
        let tracking = try #require(view.swipeTracking)
        view.swipeTracking = nil
        view.finishSwipe(tracking, lastTouch: nil)
        #expect(recorder.swipes == [["final"]])
        try await settle(0.5)
        #expect(recorder.previews.isEmpty)
        // The next swipe still gets its previews.
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: 1, on: key("q"))
        #expect(view.trackSwipe([(key("p").center, 1.2)]))
        try await settle(0.5)
        #expect(recorder.previews == [["preview"]])
    }
}
