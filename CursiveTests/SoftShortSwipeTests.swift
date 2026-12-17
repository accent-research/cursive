@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

/// Priority 5.3b coverage: key-aspect distance on wide-and-short grid keys, soft 2-key
/// short-swipe resolution (`0.55–1.0` key units), tap fallbacks, and async outbox ordering.
@MainActor
struct SoftShortSwipeTests {
    private final class SpyDelegate: KeyboardViewDelegate {
        var triggered: [KeyAction] = []
        var swipes: [(path: SwipePath, candidates: [String])] = []

        func keyboardView(_: KeyboardView, didTrigger action: KeyAction) {
            triggered.append(action)
        }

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

    private func makeKeyboard(
        layout: LetterLayout = .qwerty, inBackground: Bool = false
    ) -> (KeyboardView, SpyDelegate) {
        let view = KeyboardView(theme: .amber, showGlobe: true)
        view.letterLayout = layout
        view.decodesInBackground = inBackground
        view.settings.liveSwipePreview = false
        view.frame = CGRect(
            x: 0, y: 0, width: 393,
            height: KeyboardView.preferredHeight(isLandscape: false, layout: layout) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let delegate = SpyDelegate()
        view.delegate = delegate
        return (view, delegate)
    }

    private func letterKey(_ letter: String, in view: KeyboardView) throws -> KeyCapView {
        try #require(view.keyViews.joined().first {
            if case let .character(char) = $0.spec.action { return char.lowercased() == letter }
            return false
        })
    }

    private func straightSamples(
        from start: CGPoint, to end: CGPoint, count: Int = 6, duration: TimeInterval = 0.16, startTime: TimeInterval = 1
    ) -> [(CGPoint, TimeInterval)] {
        (0 ..< count).map { index in
            let frac = CGFloat(index) / CGFloat(max(count - 1, 1))
            let point = CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac)
            return (point, startTime + duration * Double(frac))
        }
    }

    @Test func wideAndShortGridKeysDetectVerticalCrossRowSwipesAboveOneKeyHeight() throws {
        let view = KeyboardView(theme: .amber, showGlobe: true)
        view.letterLayout = .clearflow
        view.settings.liveSwipePreview = false
        view.frame = CGRect(
            x: 0, y: 0, width: 750,
            height: KeyboardView.preferredHeight(isLandscape: true, layout: .clearflow) - KeyboardView.topBarHeight
        )
        view.layoutIfNeeded()
        let topKey = try letterKey("i", in: view)
        // Find the key directly below `i` on the landscape ClearFlow grid (wide and short keys).
        let belowPoint = CGPoint(x: topKey.center.x, y: topKey.center.y + topKey.bounds.height * 1.15)
        let belowKey = try #require(view.key(at: belowPoint))
        #expect(belowKey !== topKey)
        #expect(topKey.bounds.width > topKey.bounds.height)

        view.beginSwipeTracking(id: ObjectIdentifier(view), at: topKey.center, time: 1.0, on: topKey)
        let dxRatio = abs(belowPoint.x - topKey.center.x) / topKey.bounds.width
        let dyRatio = abs(belowPoint.y - topKey.center.y) / topKey.bounds.width
        #expect(hypot(dxRatio, dyRatio) < 1.0, "precondition: < 1.0 key width")
        #expect(view.trackSwipe([(belowPoint, 1.12)]), "aspect-scaled vertical threshold must trigger swipe")
    }

    @Test func softShortSwipeDecodesCommonTwoLetterWordsWithRealEngine() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let (view, delegate) = makeKeyboard(layout: .qwerty)
        view.swipeDecoder = engine

        let keyW = try letterKey("w", in: view)
        let keyE = try letterKey("e", in: view)
        let start = CGPoint(x: keyW.center.x + keyW.bounds.width * 0.25, y: keyW.center.y)
        let end = CGPoint(x: keyE.center.x - keyE.bounds.width * 0.15, y: keyE.center.y)
        #expect(SoftShortSwipe.aspectDistance(from: start, to: end, keySize: keyW.bounds.size) < 1.0)
        #expect(SoftShortSwipe.aspectDistance(from: start, to: end, keySize: keyW.bounds.size) >= 0.55)

        let samples = straightSamples(from: start, to: end, count: 6, duration: 0.16)
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: samples[0].0, time: samples[0].1, on: keyW)
        #expect(!view.trackSwipe(Array(samples.dropFirst())))
        let tracking = try #require(view.swipeTracking)
        view.swipeTracking = nil

        #expect(view.tryFinishSoftShortSwipe(tracking, endKey: keyE, endSample: samples.last))
        #expect(delegate.swipes.count == 1)
        #expect(delegate.swipes.first?.candidates.first?.lowercased() == "we")
        #expect(delegate.triggered.isEmpty)
    }

    @Test func nonWordShortSlideFallsBackToTapWithTapContext() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let (view, delegate) = makeKeyboard(layout: .qwerty)
        view.swipeDecoder = engine

        let keyQ = try letterKey("q", in: view)
        let keyW = try letterKey("w", in: view)
        let start = CGPoint(x: keyQ.center.x + keyQ.bounds.width * 0.2, y: keyQ.center.y)
        let end = CGPoint(x: keyW.center.x - keyW.bounds.width * 0.1, y: keyW.center.y)
        let samples = straightSamples(from: start, to: end, count: 6, duration: 0.16)

        view.beginSwipeTracking(id: ObjectIdentifier(view), at: samples[0].0, time: samples[0].1, on: keyQ)
        #expect(!view.trackSwipe(Array(samples.dropFirst())))
        let tracking = try #require(view.swipeTracking)
        view.swipeTracking = nil

        #expect(view.tryFinishSoftShortSwipe(tracking, endKey: keyW, endSample: samples.last))
        #expect(delegate.swipes.isEmpty)
        #expect(delegate.triggered == [.character("w")])
        #expect(view.wordTaps.points.count == 1)
    }

    @Test func midWordTapDriftFastBallisticTapAndScaledThresholdStayTaps() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let (view, delegate) = makeKeyboard(layout: .qwerty)
        view.swipeDecoder = engine

        let keyA = try letterKey("a", in: view)
        let keyS = try letterKey("s", in: view)
        let start = CGPoint(x: keyA.center.x + keyA.bounds.width * 0.2, y: keyA.center.y)
        let end = CGPoint(x: keyS.center.x - keyS.bounds.width * 0.1, y: keyS.center.y)

        // 1. Mid-word drift (after tapping 't'): rejected by wordTaps.points.isEmpty.
        view.trigger(.character("t"), at: try letterKey("t", in: view).center)
        let midSamples = straightSamples(from: start, to: end, count: 6, duration: 0.16)
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: midSamples[0].0, time: midSamples[0].1, on: keyA)
        let midTracking = try #require(view.swipeTracking)
        view.swipeTracking = nil
        #expect(!view.tryFinishSoftShortSwipe(midTracking, endKey: keyS, endSample: midSamples.last))
        view.clearWordTaps()

        // 2. Fast ballistic bounce (< 95 ms) stays a tap.
        let fastSamples = straightSamples(from: start, to: end, count: 6, duration: 0.05)
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: fastSamples[0].0, time: fastSamples[0].1, on: keyA)
        var copy = try #require(view.swipeTracking)
        copy.samples = fastSamples
        view.swipeTracking = nil
        #expect(!view.tryFinishSoftShortSwipe(copy, endKey: keyS, endSample: fastSamples.last))

        // 3. Elevated tapDriftThreshold scales the soft floor (0.55 * 1.8 = 0.99).
        view.settings.tapDriftThreshold = 1.8
        let medSamples = straightSamples(from: start, to: end, count: 6, duration: 0.16)
        view.beginSwipeTracking(id: ObjectIdentifier(view), at: medSamples[0].0, time: medSamples[0].1, on: keyA)
        var medTracking = try #require(view.swipeTracking)
        medTracking.samples = medSamples
        view.swipeTracking = nil
        #expect(!view.tryFinishSoftShortSwipe(medTracking, endKey: keyS, endSample: medSamples.last))
        #expect(delegate.swipes.isEmpty)
    }

    @Test func backgroundShortSwipePreservesFollowingSpaceOrdering() async throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let (view, delegate) = makeKeyboard(layout: .qwerty, inBackground: true)
        view.swipeDecoder = engine

        let keyA = try letterKey("a", in: view)
        let keyS = try letterKey("s", in: view)
        let start = CGPoint(x: keyA.center.x + keyA.bounds.width * 0.2, y: keyA.center.y)
        let end = CGPoint(x: keyS.center.x - keyS.bounds.width * 0.1, y: keyS.center.y)
        let samples = straightSamples(from: start, to: end, count: 6, duration: 0.16)

        view.beginSwipeTracking(id: ObjectIdentifier(view), at: samples[0].0, time: samples[0].1, on: keyA)
        _ = view.trackSwipe(Array(samples.dropFirst()))
        let tracking = try #require(view.swipeTracking)
        view.swipeTracking = nil

        #expect(view.tryFinishSoftShortSwipe(tracking, endKey: keyS, endSample: samples.last))
        view.trigger(.space)
        try await Task.sleep(for: .milliseconds(250))

        #expect(delegate.swipes.count == 1)
        #expect(delegate.swipes.first?.candidates.first?.lowercased() == "as")
        #expect(delegate.triggered == [.space])
    }
}
