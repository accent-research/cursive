@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@MainActor
struct SwipeUpExcisionCornerCaseTests {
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

    private func keyCap(named letter: String, in view: KeyboardView) throws -> KeyCapView {
        try #require(view.keyViews.joined().first {
            if case let .character(char) = $0.spec.action { return char == letter }
            return false
        })
    }

    private func appendSegment(
        from start: CGPoint,
        to end: CGPoint,
        steps: Int,
        stepDuration: TimeInterval = 0.008,
        into samples: inout [(CGPoint, TimeInterval)],
        time: inout TimeInterval
    ) {
        for step in 1 ... steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            time += stepDuration
            samples.append((
                CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction),
                time
            ))
        }
    }

    private func decodePrepared(
        samples: [(CGPoint, TimeInterval)],
        originKey: KeyCapView,
        in view: KeyboardView,
        engine: SwipeDecoderEngine
    ) throws -> (candidates: [String], path: SwipePath) {
        let delegate = DelegateSpy()
        view.delegate = delegate
        view.swipeDecoder = engine
        let touchId = ObjectIdentifier(NSObject())
        view.beginSwipeTracking(id: touchId, at: samples[0].0, time: samples[0].1, on: originKey)
        for sample in samples.dropFirst() {
            _ = view.trackSwipe([sample])
        }
        let tracking = try #require(view.swipeTracking)
        #expect(tracking.capitalizedBySwipeUp)
        view.swipeTracking = nil
        view.finishSwipe(tracking, lastTouch: nil)
        let swipe = try #require(delegate.swipes.last)
        return (engine.decode(swipe.path, keys: view.swipeKeys(), context: []), swipe.path)
    }

    @Test func diagonalReentryThroughTopRowDecodesSecondLetterCleanly() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeKeyboard()

        for word in ["Sat", "Sam", "Am", "Pan"] {
            let letters = word.lowercased().map(String.init)
            let first = try keyCap(named: letters[0], in: view)
            let second = try keyCap(named: letters[1], in: view)
            let capY = view.swipeUpCapY(for: first)
            let apex = CGPoint(x: first.center.x + 0.30 * (second.center.x - first.center.x), y: capY - 8)
            var time: TimeInterval = 0
            var samples: [(CGPoint, TimeInterval)] = [(first.center, 0)]
            appendSegment(from: first.center, to: apex, steps: 6, into: &samples, time: &time)
            appendSegment(from: apex, to: second.center, steps: 8, into: &samples, time: &time)
            var cursor = second.center
            for nextLetter in letters.dropFirst(2) {
                let nextKey = try keyCap(named: nextLetter, in: view)
                appendSegment(from: cursor, to: nextKey.center, steps: 8, into: &samples, time: &time)
                cursor = nextKey.center
            }
            samples.append((cursor, time + 0.016))
            samples.append((cursor, time + 0.032))
            let (decoded, path) = try decodePrepared(samples: samples, originKey: first, in: view, engine: engine)
            let shown = try #require(
                SwipeSuggestions(candidates: decoded, casing: .capitalized, includeUncasedCurrent: true)
            )
            #expect(shown.current == word, "diagonal \(word) decoded as \(decoded.prefix(5))")
            #expect(path.points.allSatisfy { $0.y >= 0 })
        }
    }

    @Test func preCapTopEdgeWobbleStillExcisesSuggestionsBarLoop() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeKeyboard()
        let topKeyMinY = view.keyViews.first?.first?.frame.minY ?? 0
        let topRowMidY = view.keyViews.first?.first?.frame.midY ?? 20

        for word in ["Queen", "Rest"] {
            let letters = word.lowercased().map(String.init)
            let first = try keyCap(named: letters[0], in: view)
            let second = try keyCap(named: letters[1], in: view)
            let capY = view.swipeUpCapY(for: first)
            let apex = CGPoint(x: first.center.x + 0.25 * (second.center.x - first.center.x), y: capY - 8)
            var time: TimeInterval = 0.02
            var samples: [(CGPoint, TimeInterval)] = [
                (first.center, 0.00),
                (CGPoint(x: first.center.x, y: topKeyMinY - 1.5), 0.01),
                (CGPoint(x: first.center.x + 2, y: topKeyMinY + 2.0), 0.02),
            ]
            appendSegment(from: samples[2].0, to: apex, steps: 5, into: &samples, time: &time)
            appendSegment(from: apex, to: second.center, steps: 6, into: &samples, time: &time)
            var cursor = second.center
            for nextLetter in letters.dropFirst(2) {
                let nextKey = try keyCap(named: nextLetter, in: view)
                appendSegment(from: cursor, to: nextKey.center, steps: 8, into: &samples, time: &time)
                cursor = nextKey.center
            }
            let prepared = SwipeUpCapitalization.prepare(
                samples: samples,
                geometry: .init(
                    originFrame: first.frame, originLetter: letters[0],
                    topKeyMinY: topKeyMinY, topRowMidY: topRowMidY, capY: capY,
                    keyWidth: first.bounds.width, rowHeight: view.keyViews.first?.first?.frame.height ?? 44
                ),
                visitsOtherKeyAfter: { start in
                    samples[start...].contains { point, _ in view.key(at: point).map { $0 !== first } ?? false }
                }
            )
            guard case let .word(excised) = prepared else {
                Issue.record("Expected word trajectory for \(word)")
                continue
            }
            #expect(excised.allSatisfy { $0.0.y >= topKeyMinY })
            let (decoded, _) = try decodePrepared(samples: samples, originKey: first, in: view, engine: engine)
            let shown = try #require(
                SwipeSuggestions(candidates: decoded, casing: .capitalized, includeUncasedCurrent: true)
            )
            #expect(shown.current == word, "wobble \(word) decoded as \(decoded.prefix(5))")
        }
    }

    @Test func fastOneSampleFlickAndUpperHalfTwoLetterLiftDecodeCleanly() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeKeyboard()

        for word in ["Must", "Music", "Gold"] {
            let letters = word.lowercased().map(String.init)
            let first = try keyCap(named: letters[0], in: view)
            let second = try keyCap(named: letters[1], in: view)
            let capY = view.swipeUpCapY(for: first)
            let apex = CGPoint(x: first.center.x + 0.28 * (second.center.x - first.center.x), y: capY - 8)
            var time: TimeInterval = 0
            var samples: [(CGPoint, TimeInterval)] = [(first.center, 0)]
            appendSegment(from: first.center, to: apex, steps: 6, into: &samples, time: &time)
            appendSegment(from: apex, to: second.center, steps: 7, into: &samples, time: &time)
            var cursor = second.center
            for nextLetter in letters.dropFirst(2) {
                let nextKey = try keyCap(named: nextLetter, in: view)
                appendSegment(from: cursor, to: nextKey.center, steps: 8, into: &samples, time: &time)
                cursor = nextKey.center
            }
            samples.append((cursor, time + 0.016))
            let (decoded, _) = try decodePrepared(samples: samples, originKey: first, in: view, engine: engine)
            let shown = try #require(
                SwipeSuggestions(candidates: decoded, casing: .capitalized, includeUncasedCurrent: true)
            )
            #expect(shown.current == word, "fast flick \(word) decoded as \(decoded.prefix(5))")
        }

        let keyT = try keyCap(named: "t", in: view)
        let keyO = try keyCap(named: "o", in: view)
        let topKeyMinY = view.keyViews.first?.first?.frame.minY ?? 0
        let rowHeight = view.keyViews.first?.first?.frame.height ?? 44
        let upperO = CGPoint(x: keyO.center.x, y: topKeyMinY + 0.24 * rowHeight)
        let apexTo = CGPoint(
            x: keyT.center.x + 0.28 * (keyO.center.x - keyT.center.x),
            y: view.swipeUpCapY(for: keyT) - 6
        )
        var time: TimeInterval = 0
        var samplesTo: [(CGPoint, TimeInterval)] = [(keyT.center, 0)]
        appendSegment(from: keyT.center, to: apexTo, steps: 6, into: &samplesTo, time: &time)
        appendSegment(from: apexTo, to: upperO, steps: 7, into: &samplesTo, time: &time)
        samplesTo.append((CGPoint(x: upperO.x + 2, y: upperO.y + 1), time + 0.01))
        let (decodedTo, _) = try decodePrepared(samples: samplesTo, originKey: keyT, in: view, engine: engine)
        #expect(decodedTo.first == "to", "upper-half To decoded as \(decodedTo.prefix(5))")
    }

    @Test func curvedSingleLetterLiftGrazeReturnsSingleCapitalLetter() throws {
        let view = makeKeyboard()
        let topKeyMinY = view.keyViews.first?.first?.frame.minY ?? 0
        for letter in ["i", "q", "a"] {
            let key = try keyCap(named: letter, in: view)
            let capY = view.swipeUpCapY(for: key)
            let direction: CGFloat = key.center.x + key.bounds.width < view.bounds.width - 12 ? 1 : -1
            let grazeX = key.center.x + direction * key.bounds.width * 0.9
            let samples: [(CGPoint, TimeInterval)] = [
                (key.center, 0.0),
                (CGPoint(x: key.center.x, y: capY - 8), 0.08),
                (CGPoint(x: grazeX, y: topKeyMinY + 2.0), 0.14),
            ]
            var tracking = KeyboardView.SwipeTracking(
                touch: ObjectIdentifier(UIView()), origin: key.center, originKey: key, startTime: 0, samples: samples
            )
            tracking.capitalizedBySwipeUp = true
            let job = view.prepareSwipeJob(samples: samples, tracking: tracking)
            #expect(job.singleLetter == letter)
        }
    }
}

extension SwipeUpExcisionCornerCaseTests {
    @Test func collinearVerticalDiveWithRowOneDecelerationPreservesSecondLetter() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeKeyboard()

        for word in ["Bed", "Before"] {
            let letters = word.lowercased().map(String.init)
            let first = try keyCap(named: letters[0], in: view)
            let second = try keyCap(named: letters[1], in: view)
            let third = try keyCap(named: letters[2], in: view)
            let apexY = view.swipeUpCapY(for: first) - 8
            let launchApex = CGPoint(x: first.center.x, y: apexY)
            let diveApex = CGPoint(x: second.center.x, y: apexY)
            var time: TimeInterval = 0
            var samples: [(CGPoint, TimeInterval)] = [(first.center, 0)]
            appendSegment(
                from: first.center, to: launchApex, steps: 6, stepDuration: 0.008, into: &samples, time: &time
            )
            appendSegment(
                from: launchApex, to: diveApex, steps: 5, stepDuration: 0.008, into: &samples, time: &time
            )
            // Fast drop onto Row-0 `e`, intentional deceleration/dwell, then straight down to `d`/`f`.
            appendSegment(from: diveApex, to: second.center, steps: 5, stepDuration: 0.007, into: &samples, time: &time)
            for _ in 0 ..< 4 {
                time += 0.012
                samples.append((CGPoint(x: second.center.x, y: second.center.y + 1), time))
            }
            appendSegment(
                from: second.center, to: third.center, steps: 5, stepDuration: 0.008, into: &samples, time: &time
            )
            var cursor = third.center
            for nextLetter in letters.dropFirst(3) {
                let nextKey = try keyCap(named: nextLetter, in: view)
                appendSegment(from: cursor, to: nextKey.center, steps: 8, into: &samples, time: &time)
                cursor = nextKey.center
            }
            samples.append((cursor, time + 0.016))
            let (decoded, _) = try decodePrepared(samples: samples, originKey: first, in: view, engine: engine)
            let shown = try #require(
                SwipeSuggestions(candidates: decoded, casing: .capitalized, includeUncasedCurrent: true)
            )
            #expect(shown.current == word, "velocity knee \(word) decoded as \(decoded.prefix(5))")
        }
    }

    @Test func uniformSpeedCollinearFlyoverSkipsRowOne() throws {
        let lexicon = try #require(TestModels.sharedLexicon)
        let engine = try #require(TestModels.engine(lexicon: lexicon, contextModel: TestModels.sharedNGram))
        let view = makeKeyboard()
        let keyB = try keyCap(named: "b", in: view)
        let keyA = try keyCap(named: "a", in: view)
        let keyD = try keyCap(named: "d", in: view)
        let apexYBad = view.swipeUpCapY(for: keyB) - 8
        let launchBad = CGPoint(x: keyB.center.x, y: apexYBad)
        let diveBad = CGPoint(x: keyA.center.x, y: apexYBad)
        var timeBad: TimeInterval = 0
        var samplesBad: [(CGPoint, TimeInterval)] = [(keyB.center, 0)]
        appendSegment(
            from: keyB.center, to: launchBad, steps: 6, stepDuration: 0.008, into: &samplesBad, time: &timeBad
        )
        appendSegment(
            from: launchBad, to: diveBad, steps: 5, stepDuration: 0.008, into: &samplesBad, time: &timeBad
        )
        appendSegment(
            from: diveBad, to: keyA.center, steps: 10, stepDuration: 0.008, into: &samplesBad, time: &timeBad
        )
        appendSegment(
            from: keyA.center, to: keyD.center, steps: 10, stepDuration: 0.008, into: &samplesBad, time: &timeBad
        )
        samplesBad.append((keyD.center, timeBad + 0.016))
        let (decodedBad, _) = try decodePrepared(samples: samplesBad, originKey: keyB, in: view, engine: engine)
        let shownBad = try #require(
            SwipeSuggestions(candidates: decodedBad, casing: .capitalized, includeUncasedCurrent: true)
        )
        #expect(shownBad.current == "Bad", "flyover Bad decoded as \(decodedBad.prefix(5))")
    }
}
