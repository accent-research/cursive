@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
private func makeSwipeUpKeyboard() -> KeyboardView {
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

@MainActor
private func swipeUpKeyCap(named letter: String, in view: KeyboardView) throws -> KeyCapView {
    try #require(view.keyViews.joined().first {
        if case let .character(char) = $0.spec.action { return char == letter }
        return false
    })
}

private func appendSwipeUpSegment(
    from start: CGPoint, to end: CGPoint, steps: Int,
    into samples: inout [(CGPoint, TimeInterval)], time: inout TimeInterval
) {
    let stepDuration: TimeInterval = 0.012
    for step in 1 ... steps {
        let frac = CGFloat(step) / CGFloat(steps)
        time += stepDuration
        samples.append((
            CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac),
            time
        ))
    }
}

@MainActor
private func buildSwipeUpSamples(
    word: String, peakY: CGFloat, endPoint: CGPoint? = nil, in view: KeyboardView
) throws -> (samples: [(CGPoint, TimeInterval)], originKey: KeyCapView) {
    let letters = word.lowercased().map { String($0) }
    let firstKey = try swipeUpKeyCap(named: try #require(letters.first), in: view)
    let capY = view.swipeUpCapY(for: firstKey)
    let apex = CGPoint(x: firstKey.center.x, y: min(peakY, capY - 2))
    var time: TimeInterval = 0
    var samples: [(CGPoint, TimeInterval)] = [(firstKey.center, time)]

    appendSwipeUpSegment(from: firstKey.center, to: apex, steps: 6, into: &samples, time: &time)
    let remaining = try letters.dropFirst().map { try swipeUpKeyCap(named: $0, in: view) }
    guard let secondKey = remaining.first else {
        return (samples, firstKey)
    }
    let targetSecond = (remaining.count == 1 ? endPoint : nil) ?? secondKey.center
    appendSwipeUpSegment(from: apex, to: targetSecond, steps: 6, into: &samples, time: &time)
    var cursor = targetSecond
    for (index, nextKey) in remaining.dropFirst().enumerated() {
        let nextPoint = (index == remaining.count - 2 ? endPoint : nil) ?? nextKey.center
        appendSwipeUpSegment(from: cursor, to: nextPoint, steps: 8, into: &samples, time: &time)
        cursor = nextPoint
    }
    return (samples, firstKey)
}

@MainActor
struct SwipeUpCapitalizationTests {
    private final class SpyDecoder: SwipeDecoder, @unchecked Sendable {
        private let lock = NSLock()
        private var storedDecodeCalls: [SwipePath] = []
        private var storedPreviewCalls: [SwipePath] = []
        let candidates = ["cursive", "curves", "curious"]

        var decodeCalls: [SwipePath] {
            lock.withLock { storedDecodeCalls }
        }

        var previewCalls: [SwipePath] {
            lock.withLock { storedPreviewCalls }
        }

        func decode(_ path: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            lock.withLock { storedDecodeCalls.append(path) }
            return candidates
        }

        func preview(_ path: SwipePath, keys _: [SwipeKey], context _: [String]) -> [String] {
            lock.withLock { storedPreviewCalls.append(path) }
            return candidates
        }
    }

    private final class DelegateSpy: KeyboardViewDelegate {
        var triggers: [KeyAction] = []
        var swipes: [(path: SwipePath, candidates: [String])] = []
        var previews: [[String]?] = []

        func keyboardView(_: KeyboardView, didTrigger action: KeyAction) {
            triggers.append(action)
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

        func keyboardView(_: KeyboardView, previewSwipe candidates: [String]?) {
            previews.append(candidates)
        }
    }

    @Test func capThresholdAndHorizontalDriftGuard() throws {
        let minCap = SwipeUpCapitalization.capY(topKeyMinY: 5.5, rowHeight: 44, topBarHeight: 40)
        #expect(minCap <= -16 && minCap >= -34)
        let allowed = SwipeUpCapitalization.allowsTrigger(
            at: CGPoint(x: 100, y: 30), originX: 100, keyWidth: 36, topKeyMinY: 5
        )
        let drifted = SwipeUpCapitalization.allowsTrigger(
            at: CGPoint(x: 170, y: 30), originX: 100, keyWidth: 36, topKeyMinY: 5
        )
        let aboveKeys = SwipeUpCapitalization.allowsTrigger(
            at: CGPoint(x: 170, y: -15), originX: 100, keyWidth: 36, topKeyMinY: 5
        )
        #expect(allowed)
        #expect(!drifted)
        #expect(aboveKeys)
    }

    @Test func excursionExcisionBridgesTimestampsAndRemovesNegativeY() {
        let originFrame = CGRect(x: 10, y: 5, width: 36, height: 44)
        let raw: [(CGPoint, TimeInterval)] = [
            (CGPoint(x: 28, y: 27), 0.00),
            (CGPoint(x: 28, y: 12), 0.02),
            (CGPoint(x: 28, y: -22), 0.08),
            (CGPoint(x: 40, y: 10), 0.14),
            (CGPoint(x: 50, y: 30), 0.16),
            (CGPoint(x: 90, y: 30), 0.24),
        ]
        let prepared = SwipeUpCapitalization.prepare(
            samples: raw,
            geometry: .init(
                originFrame: originFrame,
                originLetter: "q",
                topKeyMinY: 5,
                topRowMidY: 27
            ),
            visitsOtherKeyAfter: { _ in true }
        )
        guard case let .word(excised) = prepared else {
            Issue.record("Expected multi-key word trajectory")
            return
        }
        #expect(excised.allSatisfy { $0.0.y >= 5 })
        #expect(excised.count >= 5)
        #expect(zip(excised, excised.dropFirst()).allSatisfy { $1.1 >= $0.1 })
        #expect(excised[2].1 - excised[0].1 >= 0.035 - 1e-6)
        let last = excised.count - 1
        #expect(abs((excised[last].1 - excised[last - 1].1) - 0.08) < 1e-6)
        #expect(excised[last].1 < 0.24)
    }

    @Test func touchTrackingPromotesCrossRowSwipeUpAndCancelsHold() throws {
        let view = makeSwipeUpKeyboard()
        let delegate = DelegateSpy()
        let spyDecoder = SpyDecoder()
        view.delegate = delegate
        view.swipeDecoder = spyDecoder

        for letter in ["q", "t", "a", "c"] {
            let (samples, originKey) = try buildSwipeUpSamples(word: "\(letter)es", peakY: -26, in: view)
            let touchId = ObjectIdentifier(NSObject())
            view.beginSwipeTracking(id: touchId, at: samples[0].0, time: samples[0].1, on: originKey)
            view.startHold(touch: touchId, at: samples[0].0)
            for sample in samples.dropFirst() {
                _ = view.trackSwipe([sample])
                if view.swipeTracking?.capitalizedBySwipeUp == true {
                    #expect(view.swipeTracking?.isSwiping == true, "\(letter)")
                    #expect(view.holdCandidate == nil, "\(letter)")
                }
            }
            let tracking = try #require(view.swipeTracking)
            #expect(tracking.capitalizedBySwipeUp, "\(letter)")
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
            let decoded = try #require(delegate.swipes.last)
            #expect(decoded.path.capitalizesFirstLetter, "\(letter)")
            #expect(decoded.path.points.allSatisfy { $0.y >= 0 }, "excursion removed for \(letter)")
        }
        #expect(spyDecoder.decodeCalls.count == 4)
        #expect(spyDecoder.previewCalls.isEmpty)
    }

    @Test func midWordTopRowOvershootDoesNotCapitalize() throws {
        let view = makeSwipeUpKeyboard()
        let delegate = DelegateSpy()
        view.delegate = delegate
        let keyA = try swipeUpKeyCap(named: "a", in: view)
        let keyE = try swipeUpKeyCap(named: "e", in: view)
        let keyS = try swipeUpKeyCap(named: "s", in: view)
        let touchId = ObjectIdentifier(NSObject())
        view.beginSwipeTracking(id: touchId, at: keyA.center, time: 0, on: keyA)
        _ = view.trackSwipe([
            (keyS.center, 0.03),
            (keyE.center, 0.06),
            (CGPoint(x: keyE.center.x, y: -25), 0.10),
            (keyE.center, 0.14),
        ])
        let tracking = try #require(view.swipeTracking)
        #expect(!tracking.capitalizedBySwipeUp)
        view.swipeTracking = nil
        view.finishSwipe(tracking, lastTouch: nil)
        #expect(delegate.swipes.last?.path.capitalizesFirstLetter == false)
    }

    @Test func singleLetterSwipeUpSkipsDecoderAndOffersLowercaseInBar() throws {
        let view = makeSwipeUpKeyboard()
        view.settings.liveSwipePreview = true
        let delegate = DelegateSpy()
        let spyDecoder = SpyDecoder()
        view.delegate = delegate
        view.swipeDecoder = spyDecoder

        let keyT = try swipeUpKeyCap(named: "t", in: view)
        let capY = view.swipeUpCapY(for: keyT)
        let touchIdT = ObjectIdentifier(NSObject())
        view.beginSwipeTracking(id: touchIdT, at: keyT.center, time: 0, on: keyT)
        _ = view.trackSwipe([(CGPoint(x: keyT.center.x, y: capY - 4), 0.12)])
        #expect(delegate.previews.last == ["t"])
        let trackingT = try #require(view.swipeTracking)
        view.swipeTracking = nil
        view.finishSwipe(trackingT, lastTouch: nil)
        #expect(delegate.swipes.last?.candidates == ["t"])

        let keyQ = try swipeUpKeyCap(named: "q", in: view)
        let touchIdQ = ObjectIdentifier(NSObject())
        view.beginSwipeTracking(id: touchIdQ, at: keyQ.center, time: 0, on: keyQ)
        _ = view.trackSwipe([
            (CGPoint(x: keyQ.center.x, y: capY - 4), 0.05),
            (keyQ.center, 0.12),
        ])
        #expect(delegate.previews.last == ["q"])
        let trackingQ = try #require(view.swipeTracking)
        view.swipeTracking = nil
        view.finishSwipe(trackingQ, lastTouch: nil)
        #expect(delegate.swipes.last?.candidates == ["q"])
        #expect(spyDecoder.decodeCalls.isEmpty, "single-letter gesture should bypass Core ML decoder")
        #expect(spyDecoder.previewCalls.isEmpty, "single-letter live preview should bypass Core ML decoder")

        let harness = try KeyboardHarness(text: "hello ")
        harness.controller.keyboardView.shiftState = .off
        var capPath = SwipePath(points: [], width: 1, height: 1)
        capPath.capitalizesFirstLetter = true
        harness.controller.keyboardView(harness.controller.keyboardView, didSwipe: capPath, candidates: ["t"])
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.text == "hello T")
        #expect(harness.controller.suggestionBar.shownTitles.contains("t"))
    }
}

@MainActor
struct SwipeUpCapitalizationIntegrationTests {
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

    private struct EncoderCase {
        let word: String
        var endPoint: CGPoint?
        var hasLowercase = true
    }

    @Test func realEncoderDecodesSwipeUpWordsAcrossRowTransitions() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeSwipeUpKeyboard()
        let delegate = DelegateSpy()
        view.delegate = delegate
        view.swipeDecoder = engine

        let keyO = try swipeUpKeyCap(named: "o", in: view)
        let upperHalfO = CGPoint(x: keyO.center.x, y: keyO.frame.minY + keyO.frame.height * 0.28)
        let cases: [EncoderCase] = [
            EncoderCase(word: "Cursive"),
            EncoderCase(word: "Queen"),
            EncoderCase(word: "Rest"),
            EncoderCase(word: "Can"),
            EncoderCase(word: "California", hasLowercase: false),
            EncoderCase(word: "Alice", hasLowercase: false),
            EncoderCase(word: "To", endPoint: upperHalfO),
        ]
        let keys = view.swipeKeys()

        for testCase in cases {
            let (samples, originKey) = try buildSwipeUpSamples(
                word: testCase.word, peakY: -26, endPoint: testCase.endPoint, in: view
            )
            let touchId = ObjectIdentifier(NSObject())
            view.beginSwipeTracking(id: touchId, at: samples[0].0, time: samples[0].1, on: originKey)
            for sample in samples.dropFirst() {
                _ = view.trackSwipe([sample])
            }
            let tracking = try #require(view.swipeTracking)
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
            let swipe = try #require(delegate.swipes.last)
            let decoded = engine.decode(swipe.path, keys: keys, context: [])
            let shown = try #require(
                SwipeSuggestions(candidates: decoded, casing: .capitalized, includeUncasedCurrent: true)
            )
            #expect(shown.current == testCase.word, "\(testCase.word) decoded as \(decoded.prefix(5))")
            if testCase.hasLowercase {
                #expect(shown.alternatives.first == testCase.word.lowercased())
            } else {
                #expect(decoded.first == testCase.word)
            }
        }
    }

    @Test func controllerHonorsSwipeUpCasingPreviewBarPickCapsLockAndToggle() throws {
        let harness = try KeyboardHarness(text: "hello ")
        harness.controller.keyboardView.shiftState = .off
        let keyW = try swipeUpKeyCap(named: "w", in: harness.controller.keyboardView)
        let capY = harness.controller.keyboardView.swipeUpCapY(for: keyW)
        let touchId = ObjectIdentifier(NSObject())
        harness.controller.keyboardView.beginSwipeTracking(id: touchId, at: keyW.center, time: 0, on: keyW)
        _ = harness.controller.keyboardView.trackSwipe([(CGPoint(x: keyW.center.x, y: capY - 4), 0.12)])
        harness.controller.keyboardView(harness.controller.keyboardView, previewSwipe: ["world"])
        #expect(harness.controller.suggestionBar.shownTitles.contains("World"))
        harness.controller.keyboardView.swipeTracking = nil

        var capPath = SwipePath(points: [], width: 1, height: 1)
        capPath.capitalizesFirstLetter = true
        harness.controller.keyboardView(
            harness.controller.keyboardView, didSwipe: capPath, candidates: ["world", "would", "words"]
        )
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.text == "hello World")
        #expect(harness.controller.suggestionBar.shownTitles == ["world", "World", "Would"])
        harness.pick("world")
        #expect(harness.text == "hello world")

        harness.controller.keyboardView.shiftState = .locked
        harness.controller.keyboardView(harness.controller.keyboardView, didSwipe: capPath, candidates: ["world"])
        harness.controller.textDidChange(nil)
        harness.controller.flushBarWork()
        #expect(harness.text == "hello world WORLD")

        let disabledView = makeSwipeUpKeyboard()
        disabledView.settings.swipeUpToCapitalize = false
        let disabledDelegate = DelegateSpy()
        disabledView.delegate = disabledDelegate
        let (samples, originKey) = try buildSwipeUpSamples(word: "can", peakY: -26, in: disabledView)
        let offId = ObjectIdentifier(NSObject())
        disabledView.beginSwipeTracking(id: offId, at: samples[0].0, time: samples[0].1, on: originKey)
        for sample in samples.dropFirst() {
            _ = disabledView.trackSwipe([sample])
        }
        let offTracking = try #require(disabledView.swipeTracking)
        disabledView.swipeTracking = nil
        disabledView.finishSwipe(offTracking, lastTouch: nil)
        #expect(disabledDelegate.swipes.last?.path.capitalizesFirstLetter == false)
    }
}
