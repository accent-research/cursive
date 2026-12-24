@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Double-loop and double-dip swipe-up `ALL CAPS` tests (`docs/roadmap.md` §5.1).
@MainActor
struct SwipeUpAllCapsTests {
    private final class DelegateSpy: KeyboardViewDelegate {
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
    }

    private func makeKeyboard() -> KeyboardView {
        let view = KeyboardView(theme: .amber)
        view.decodesInBackground = false
        view.settings.liveSwipePreview = false
        view.frame = CGRect(
            x: 0, y: 0, width: 430,
            height: KeyboardView.preferredHeight(isLandscape: false) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        return view
    }

    private func keyCap(_ letter: String, in view: KeyboardView) throws -> KeyCapView {
        try #require(view.keyViews.joined().first {
            if case let .character(char) = $0.spec.action { return char == letter }
            return false
        })
    }

    private func appendSegment(
        from start: CGPoint, to end: CGPoint, steps: Int,
        into samples: inout [(CGPoint, TimeInterval)], time: inout TimeInterval
    ) {
        for step in 1 ... steps {
            let frac = CGFloat(step) / CGFloat(steps)
            time += 0.012
            samples.append((
                CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac),
                time
            ))
        }
    }

    private func loopSamples(
        word: String, clockwise: Bool, in view: KeyboardView
    ) throws -> (samples: [(CGPoint, TimeInterval)], originKey: KeyCapView) {
        let letters = word.lowercased().map { String($0) }
        let keys = try letters.map { try keyCap($0, in: view) }
        let firstKey = try #require(keys.first)
        let capY = view.swipeUpCapY(for: firstKey)
        let centre = CGPoint(x: firstKey.center.x, y: capY - 12)
        let radiusX: CGFloat = 14
        let radiusY: CGFloat = 10
        var time: TimeInterval = 0
        var samples: [(CGPoint, TimeInterval)] = [(firstKey.center, time)]

        let entry = CGPoint(x: centre.x, y: centre.y + radiusY)
        appendSegment(from: firstKey.center, to: entry, steps: 5, into: &samples, time: &time)
        let steps = 16
        for step in 1 ... steps {
            let delta = (clockwise ? 1.0 : -1.0) * (2.0 * CGFloat.pi * CGFloat(step) / CGFloat(steps))
            let angle = CGFloat.pi / 2 + delta
            time += 0.010
            samples.append((CGPoint(x: centre.x + radiusX * cos(angle), y: centre.y + radiusY * sin(angle)), time))
        }
        var cursor = try #require(samples.last?.0)
        for nextKey in keys.dropFirst() {
            appendSegment(from: cursor, to: nextKey.center, steps: 6, into: &samples, time: &time)
            cursor = nextKey.center
        }
        return (samples, firstKey)
    }

    private func doubleDipSamples(
        word: String, in view: KeyboardView
    ) throws -> (samples: [(CGPoint, TimeInterval)], originKey: KeyCapView) {
        let letters = word.lowercased().map { String($0) }
        let keys = try letters.map { try keyCap($0, in: view) }
        let firstKey = try #require(keys.first)
        let capY = view.swipeUpCapY(for: firstKey)
        let apex = CGPoint(x: firstKey.center.x, y: capY - 4)
        var time: TimeInterval = 0
        var samples: [(CGPoint, TimeInterval)] = [(firstKey.center, time)]

        appendSegment(from: firstKey.center, to: apex, steps: 5, into: &samples, time: &time)
        appendSegment(from: apex, to: firstKey.center, steps: 5, into: &samples, time: &time)
        appendSegment(from: firstKey.center, to: apex, steps: 5, into: &samples, time: &time)
        var cursor = apex
        for nextKey in keys.dropFirst() {
            appendSegment(from: cursor, to: nextKey.center, steps: 6, into: &samples, time: &time)
            cursor = nextKey.center
        }
        return (samples, firstKey)
    }

    @Test func loopGeometryAcceptsFullLoopsAndRejectsDipsArchesJitterAndSCurves() {
        let keyWidth: CGFloat = 36
        func circle(clockwise: Bool, radiusX: CGFloat, radiusY: CGFloat) -> [CGPoint] {
            (0 ... 14).map { step in
                let theta = (clockwise ? 1.0 : -1.0) * (2.0 * CGFloat.pi * CGFloat(step) / 14.0)
                return CGPoint(x: radiusX * cos(theta), y: -24 + radiusY * sin(theta))
            }
        }
        #expect(
            SwipeUpCapitalization.detectsLoop(in: circle(clockwise: true, radiusX: 14, radiusY: 10), keyWidth: keyWidth)
        )
        #expect(
            SwipeUpCapitalization.detectsLoop(
                in: circle(clockwise: false, radiusX: 14, radiusY: 10), keyWidth: keyWidth
            )
        )

        let straightDip: [CGPoint] = [
            CGPoint(x: 0, y: -18), CGPoint(x: 0, y: -28), CGPoint(x: 0, y: -36),
            CGPoint(x: 1, y: -28), CGPoint(x: 1, y: -18),
        ]
        #expect(!SwipeUpCapitalization.detectsLoop(in: straightDip, keyWidth: keyWidth))

        let wideArch: [CGPoint] = (0 ... 10).map { step in
            let theta = CGFloat.pi * CGFloat(step) / 10.0
            return CGPoint(x: -18 * cos(theta), y: -18 - 14 * sin(theta))
        }
        #expect(!SwipeUpCapitalization.detectsLoop(in: wideArch, keyWidth: keyWidth))

        #expect(
            !SwipeUpCapitalization.detectsLoop(in: circle(clockwise: true, radiusX: 3, radiusY: 3), keyWidth: keyWidth)
        )

        let sCurve: [CGPoint] = [
            CGPoint(x: 0, y: -18), CGPoint(x: 10, y: -22), CGPoint(x: 0, y: -28),
            CGPoint(x: -10, y: -34), CGPoint(x: 0, y: -38), CGPoint(x: 10, y: -42),
        ]
        #expect(!SwipeUpCapitalization.detectsLoop(in: sCurve, keyWidth: keyWidth))
    }

    @Test func touchTrackingTriggersAllCapsOnLoopAndDoubleDipOnly() throws {
        let view = makeKeyboard()
        let delegate = DelegateSpy()
        view.delegate = delegate

        let (loop, loopOrigin) = try loopSamples(word: "can", clockwise: true, in: view)
        view.swipeUpHapticCount = 0
        view.beginSwipeTracking(id: ObjectIdentifier(NSObject()), at: loop[0].0, time: loop[0].1, on: loopOrigin)
        for sample in loop.dropFirst() {
            _ = view.trackSwipe([sample])
        }
        let loopTracking = try #require(view.swipeTracking)
        #expect(loopTracking.capitalizedBySwipeUp && loopTracking.allCapsBySwipeUp)
        #expect(view.swipeUpHapticCount == 2)
        view.swipeTracking = nil
        view.finishSwipe(loopTracking, lastTouch: nil)
        let loopDecoded = try #require(delegate.swipes.last)
        #expect(loopDecoded.path.capitalizesFirstLetter && loopDecoded.path.capitalizesAllLetters)
        #expect(loopDecoded.path.points.allSatisfy { $0.y >= 0 })

        let (dip, dipOrigin) = try doubleDipSamples(word: "can", in: view)
        view.swipeUpHapticCount = 0
        view.beginSwipeTracking(id: ObjectIdentifier(NSObject()), at: dip[0].0, time: dip[0].1, on: dipOrigin)
        for sample in dip.dropFirst() {
            _ = view.trackSwipe([sample])
        }
        let dipTracking = try #require(view.swipeTracking)
        #expect(dipTracking.capitalizedBySwipeUp && dipTracking.allCapsBySwipeUp)
        #expect(view.swipeUpHapticCount == 2)
        view.swipeTracking = nil
        view.finishSwipe(dipTracking, lastTouch: nil)
        let dipDecoded = try #require(delegate.swipes.last)
        #expect(dipDecoded.path.capitalizesFirstLetter && dipDecoded.path.capitalizesAllLetters)
        #expect(dipDecoded.path.points.allSatisfy { $0.y >= 0 })
    }

    @Test func singleDipAndMidWordOvershootDoNotTriggerAllCaps() throws {
        let view = makeKeyboard()
        let keyC = try keyCap("c", in: view), keyA = try keyCap("a", in: view), keyN = try keyCap("n", in: view)
        let capY = view.swipeUpCapY(for: keyC)
        let apex = CGPoint(x: keyC.center.x, y: capY - 4)
        var single: [(CGPoint, TimeInterval)] = [(keyC.center, 0)]
        var time: TimeInterval = 0
        appendSegment(from: keyC.center, to: apex, steps: 5, into: &single, time: &time)
        appendSegment(from: apex, to: keyA.center, steps: 5, into: &single, time: &time)
        appendSegment(from: keyA.center, to: keyN.center, steps: 5, into: &single, time: &time)
        view.swipeUpHapticCount = 0
        view.beginSwipeTracking(id: ObjectIdentifier(NSObject()), at: single[0].0, time: single[0].1, on: keyC)
        for sample in single.dropFirst() {
            _ = view.trackSwipe([sample])
        }
        let singleTracking = try #require(view.swipeTracking)
        #expect(singleTracking.capitalizedBySwipeUp && !singleTracking.allCapsBySwipeUp)
        #expect(view.swipeUpHapticCount == 1)
        view.swipeTracking = nil

        let keyE = try keyCap("e", in: view), keyS = try keyCap("s", in: view)
        view.beginSwipeTracking(id: ObjectIdentifier(NSObject()), at: keyA.center, time: 0, on: keyA)
        _ = view.trackSwipe([
            (keyS.center, 0.03), (keyE.center, 0.06),
            (CGPoint(x: keyE.center.x, y: capY - 8), 0.10), (keyE.center, 0.14),
        ])
        let overshoot = try #require(view.swipeTracking)
        #expect(!overshoot.capitalizedBySwipeUp && !overshoot.allCapsBySwipeUp)
        view.swipeTracking = nil
    }

    @Test func realEncoderAndControllerDecodeAllCapsWithUncasedAlternative() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeKeyboard()
        let delegate = DelegateSpy()
        view.delegate = delegate
        view.swipeDecoder = engine
        let keys = view.swipeKeys()

        for (word, useLoop) in [("Cursive", true), ("Can", true), ("Cursive", false), ("Can", false)] {
            let built = useLoop
                ? try loopSamples(word: word, clockwise: false, in: view)
                : try doubleDipSamples(word: word, in: view)
            let id = ObjectIdentifier(NSObject())
            view.beginSwipeTracking(id: id, at: built.samples[0].0, time: built.samples[0].1, on: built.originKey)
            for sample in built.samples.dropFirst() {
                _ = view.trackSwipe([sample])
            }
            let tracking = try #require(view.swipeTracking)
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
            let swipe = try #require(delegate.swipes.last)
            let decoded = engine.decode(swipe.path, keys: keys, context: [])
            let shown = try #require(SwipeSuggestions(candidates: decoded, casing: .upper, includeUncasedCurrent: true))
            #expect(shown.current == word.uppercased(), "\(word) loop=\(useLoop) decoded as \(decoded.prefix(5))")
            #expect(shown.alternatives.first == word.lowercased())
        }
    }

    @Test func controllerHandlesAllCapsPreviewAndUncasedRevert() throws {
        let harness = try KeyboardHarness(text: "hello ")
        harness.controller.keyboardView.shiftState = .off
        let keyW = try keyCap("w", in: harness.controller.keyboardView)
        let (loop, _) = try loopSamples(word: "world", clockwise: true, in: harness.controller.keyboardView)
        harness.controller.keyboardView.beginSwipeTracking(
            id: ObjectIdentifier(NSObject()), at: loop[0].0, time: 0, on: keyW
        )
        for sample in loop.dropFirst().prefix(22) {
            _ = harness.controller.keyboardView.trackSwipe([sample])
        }
        #expect(harness.controller.keyboardView.isCurrentSwipeAllCaps)
        harness.controller.keyboardView(harness.controller.keyboardView, previewSwipe: ["world"])
        #expect(harness.controller.suggestionBar.shownTitles.contains("WORLD"))
        harness.controller.keyboardView.swipeTracking = nil

        var allCapsPath = SwipePath(points: [], width: 1, height: 1)
        allCapsPath.capitalizesFirstLetter = true
        allCapsPath.capitalizesAllLetters = true
        harness.controller.keyboardView(
            harness.controller.keyboardView, didSwipe: allCapsPath, candidates: ["world", "would", "words"]
        )
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.text == "hello WORLD")
        #expect(harness.controller.suggestionBar.shownTitles == ["world", "WORLD", "WOULD"])
        harness.pick("world")
        #expect(harness.text == "hello world")
    }
}
