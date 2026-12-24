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

        var decodeDelay: TimeInterval = 0

        func decode(_: SwipePath, keys _: [SwipeKey], context: [String]) -> [String] {
            Thread.sleep(forTimeInterval: decodeDelay)
            return ["final" + context.joined()]
        }

        func preview(_: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            Thread.sleep(forTimeInterval: delay)
            return ["preview"]
        }
    }

    private final class Recorder: KeyboardViewDelegate {
        var previews: [[String]?] = []
        var swipes: [[String]] = []
        /// Swipes, keys and context requests in the order they reached the delegate.
        var events: [String] = []
        /// The text so far, as the context the next swipe is read with.
        var typed = ""
        func keyboardView(_: KeyboardView, didTrigger action: KeyAction) {
            switch action {
            case .space:
                events.append("space")
                typed += " "
            case let .character(char):
                events.append(char)
                typed += char
            default:
                events.append("other")
            }
        }

        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe _: SwipePath, candidates: [String]) {
            swipes.append(candidates)
            events.append("swipe " + (candidates.first ?? ""))
            typed += candidates.first ?? ""
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            typed.isEmpty ? [] : [typed]
        }

        func keyboardView(_: KeyboardView, previewSwipe candidates: [String]?) {
            previews.append(candidates)
        }
    }

    private func setUp(
        delay: TimeInterval, decodeDelay: TimeInterval = 0, inBackground: Bool = false
    ) -> (KeyboardView, Recorder) {
        let view = KeyboardView(theme: .light)
        view.decodesInBackground = inBackground
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        view.layoutIfNeeded()
        let recorder = Recorder()
        view.delegate = recorder
        let decoder = SlowDecoder(delay: delay)
        decoder.decodeDelay = decodeDelay
        view.swipeDecoder = decoder
        var settings = KeyboardSettings.defaults
        settings.liveSwipePreview = true
        view.settings = settings
        return (view, recorder)
    }

    /// Lets the main queue deliver what the background queues sent back, until `done`. Counts
    /// its own turns on the main thread (up to 3,000, 10 ms apart) rather than wall time: in
    /// the full suite other tests hold the main thread for most of a minute, and a wall-clock
    /// limit ran out before this test got a turn (2026-11-18).
    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0 ..< 3000 where !done() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aSlowPreviewDoesNotHoldUpTheSwipe() async throws {
        let (view, recorder) = setUp(delay: 0.3)
        let key = view.letterKey
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: 0, on: key("q"))
        let start = ProcessInfo.processInfo.systemUptime
        #expect(view.trackSwipe([(key("p").center, 0.2)]))
        #expect(view.trackSwipe([(key("o").center, 0.25)]))
        #expect(ProcessInfo.processInfo.systemUptime - start < 0.25, "touches were handled while the preview ran")
        #expect(recorder.previews.isEmpty)
        try await waitUntil { !recorder.previews.isEmpty }
        #expect(recorder.previews == [["preview"]])
    }

    /// A preview finishing after its swipe ended doesn't reach the bar over the swiped word.
    @Test func aLatePreviewIsDropped() async throws {
        let (view, recorder) = setUp(delay: 0.2)
        let key = view.letterKey
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: 0, on: key("q"))
        #expect(view.trackSwipe([(key("p").center, 0.2)]))
        let tracking = try #require(view.swipeTracking)
        view.swipeTracking = nil
        view.finishSwipe(tracking, lastTouch: nil)
        #expect(recorder.swipes == [["final"]])
        try await waitUntil { !view.previews.isRunning }
        #expect(!view.previews.isRunning, "the dropped preview finished")
        #expect(recorder.previews.isEmpty)
        // The next swipe still gets its previews.
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: 1, on: key("q"))
        #expect(view.trackSwipe([(key("p").center, 1.2)]))
        #expect(view.previews.isRunning || !recorder.previews.isEmpty, "a preview was requested")
        try await waitUntil { !recorder.previews.isEmpty }
        #expect(recorder.previews == [["preview"]])
    }

    /// The real engine with previews running on another thread while swipes finish: every
    /// finished swipe reads the same as with no previews at all (they share the search's state,
    /// so this checks they never overlap), and previews give way (nothing) or read right.
    @Test func previewsOnAnotherThreadDoNotDisturbDecoding() async throws {
        let harness = try KeyboardHarness(text: "")
        let lexicon = try #require(harness.controller.lexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon))
        let keyboard = KeyboardView(theme: .amber)
        keyboard.frame = CGRect(x: 0, y: 0, width: 430, height: 230)
        keyboard.layoutIfNeeded()
        let keys = keyboard.swipeKeys()
        func path(_ word: String) -> SwipePath {
            let centres = word.compactMap { char in keys.first { $0.label == String(char) }?.center }
            var points: [SwipePoint] = []
            for (index, (start, end)) in zip(centres, centres.dropFirst()).enumerated() {
                for step in 0 ..< 10 {
                    let frac = Double(step) / 10
                    points.append(SwipePoint(
                        x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac,
                        time: Double(index * 10 + step) * 0.01
                    ))
                }
            }
            return SwipePath(points: points, width: 430, height: 230)
        }
        let words = ["hello", "world", "keyboard", "swipe"]
        let expected = words.map { engine.decode(path($0), keys: keys, context: []) }
        let previewPath = path("keyboard")
        let previewExpected = engine.preview(previewPath, keys: keys, context: [])
        #expect(SwipeDecoderEngine.previewBeamWidth == 32)
        #expect(engine.preview(path("hello"), keys: keys, context: []).first == "hello")
        let previewer = Task.detached {
            var results: [[String]] = []
            for _ in 0 ..< 40 {
                results.append(engine.preview(previewPath, keys: keys, context: []))
            }
            return results
        }
        for _ in 0 ..< 5 {
            for (word, want) in zip(words, expected) {
                #expect(engine.decode(path(word), keys: keys, context: []) == want)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        for result in await previewer.value {
            #expect(result.isEmpty || result == previewExpected)
        }
    }

    private func swipe(_ view: KeyboardView, _ key: (String) -> KeyCapView, at time: TimeInterval) throws {
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: key("q").center, time: time, on: key("q"))
        #expect(view.trackSwipe([(key("p").center, time + 0.05)]))
        let tracking = try #require(view.swipeTracking)
        view.swipeTracking = nil
        view.finishSwipe(tracking, lastTouch: nil)
    }

    /// The finished swipe is decoded off the main thread (item 19): lifting doesn't wait for
    /// it, and keys tapped meanwhile go in after its word, in order.
    @Test func keysTappedWhileASwipeIsReadGoInAfterItsWord() async throws {
        let (view, recorder) = setUp(delay: 0, decodeDelay: 0.5, inBackground: true)
        let key = view.letterKey
        var settings = view.settings
        settings.liveSwipePreview = false
        view.settings = settings
        let start = ProcessInfo.processInfo.systemUptime
        try swipe(view, key, at: 0)
        view.trigger(.space)
        view.trigger(.character("a"))
        #expect(ProcessInfo.processInfo.systemUptime - start < 0.3, "lifting didn't wait for the decode")
        #expect(recorder.events.isEmpty)
        try await waitUntil { recorder.events.count >= 3 }
        #expect(recorder.events == ["swipe final", "space", "a"])
    }

    /// A second swipe is read with the text as it is once everything before it has gone in.
    @Test func aSecondSwipeIsReadAfterTheFirstWordIsIn() async throws {
        let (view, recorder) = setUp(delay: 0, decodeDelay: 0.1, inBackground: true)
        let key = view.letterKey
        var settings = view.settings
        settings.liveSwipePreview = false
        view.settings = settings
        try swipe(view, key, at: 0)
        view.trigger(.space)
        try swipe(view, key, at: 1)
        try await waitUntil { recorder.events.count >= 3 }
        #expect(recorder.events == ["swipe final", "space", "swipe finalfinal "])
    }

    /// Shift changes redraw only the keys that show them, and only when shift changes.
    @Test func shiftRedrawsOnlyLetterAndShiftKeys() {
        let (view, _) = setUp(delay: 0)
        let key = view.letterKey
        view.shiftState = .off
        let keys = Array(view.keyViews.joined())
        let before = keys.map(\.shiftConfigurations)
        view.shiftState = .off
        #expect(keys.map(\.shiftConfigurations) == before, "no change, no redraw")
        view.shiftState = .once
        #expect(key("q").labelText == "Q")
        for (cap, count) in zip(keys, before) {
            switch cap.spec.action {
            case .character, .shift, .capsLock:
                #expect(cap.shiftConfigurations == count + 1)
            default:
                #expect(cap.shiftConfigurations == count, "\(cap.spec.action)")
            }
        }
    }
}
