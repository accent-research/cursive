@testable import CursiveKeyboardKit
import Testing
import UIKit

extension TwoThumbSwipeTests {
    // MARK: - Two thumbs on full-width layouts (user, 2026-11-16: the iPhone Duo's outer screen)

    /// The iPhone keyboard at full width (no split), two-thumb swiping on or off.
    func setUpFullWidth(width: CGFloat = 440, twoThumbs: Bool = true) -> (KeyboardView, Recorder) {
        let view = KeyboardView(theme: .light)
        view.showGlobe = false
        view.frame = CGRect(x: 0, y: 0, width: width, height: 230)
        view.layoutIfNeeded()
        let recorder = Recorder()
        view.delegate = recorder
        var settings = KeyboardSettings.defaults
        settings.liveSwipePreview = false
        settings.twoThumbSwiping = twoThumbs
        view.settings = settings
        return (view, recorder)
    }

    /// A finger lifting as `touchesEnded` handles it: a two-thumb lift, else the swipe's end.
    func lift(_ view: KeyboardView, _ finger: ObjectIdentifier, at point: CGPoint, time: TimeInterval) {
        if view.liftThumb(id: finger, at: point, time: time) {
            return
        }
        if let tracking = view.swipeTracking, tracking.touch == finger {
            view.swipeTracking = nil
            if tracking.isSwiping {
                view.finishSwipe(tracking, lastTouch: nil)
            }
        }
    }

    /// Samples from one point to another at 120 Hz, `speed` pt/s, starting after `time`.
    func stroke(
        from start: CGPoint, to end: CGPoint, after time: TimeInterval, speed: CGFloat = 400
    ) -> [(CGPoint, TimeInterval)] {
        let steps = max(2, Int((hypot(end.x - start.x, end.y - start.y) / speed * 120).rounded(.up)))
        return (1 ... steps).map { step in
            let fraction = CGFloat(step) / CGFloat(steps)
            return (
                CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction),
                time + Double(step) / 120
            )
        }
    }

    /// Before, a second thumb never joined a word on the full-width keyboard.
    @Test func aSecondThumbJoinsOnTheFullWidthKeyboard() throws {
        let (view, recorder) = setUpFullWidth()
        let key = view.letterKey
        // "the": left thumb rests on t, right thumb lands on h, left slides from t to e.
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(view.joinSwipe(id: right, at: key("h").center, time: 0.1))
        #expect(view.swipeTracking?.touch == right)
        #expect(view.swipeTracking?.isSwiping == false)
        for (point, time) in stroke(from: key("t").center, to: key("e").center, after: 0.2) {
            view.trackOtherThumb(id: left, at: point, time: time)
            if view.swipeTracking?.touch == left {
                _ = view.trackSwipe([(point, time)])
            }
        }
        #expect(view.swipeTracking?.isSwiping == true)
        lift(view, left, at: key("e").center, time: 0.5)
        #expect(recorder.swipes.isEmpty, "the right thumb is still down")
        lift(view, right, at: key("h").center, time: 0.55)
        let path = try #require(recorder.swipes.first)
        let xPositions = path.points.map { $0.x * view.bounds.width }
        // As on screen (no un-splitting): t, then h, then back left to e.
        #expect(abs(xPositions[0] - key("t").center.x) < 1)
        #expect(abs(xPositions[1] - key("h").center.x) < 1)
        #expect(try abs(#require(xPositions.last) - key("e").center.x) < 1)
        #expect(recorder.taps.isEmpty)
    }

    /// Off, nothing changes. Unset, it's on only on the Duo's outer screen.
    @Test func notOnTheFullWidthKeyboardWithTheSettingOff() {
        let (view, _) = setUpFullWidth(twoThumbs: false)
        let key = view.letterKey
        view.isDuoOuterScreen = true
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(!view.joinSwipe(id: right, at: key("h").center, time: 0.1))
        view.settings.twoThumbSwiping = nil
        #expect(view.twoThumbsUnsplit)
        view.isDuoOuterScreen = false
        #expect(!view.twoThumbsUnsplit)
    }

    /// The default: on only on the Duo folded (466 × 678 pt, either way up, on an iPhone).
    @Test func onByDefaultOnlyOnTheDuosOuterScreen() {
        let defaults = KeyboardSettings.defaults
        #expect(defaults.twoThumbSwiping == nil)
        let duo = KeyboardSettings.isDuoOuterScreen
        #expect(duo(true, CGSize(width: 466, height: 678)))
        #expect(duo(true, CGSize(width: 678, height: 466)))
        #expect(!duo(false, CGSize(width: 466, height: 678)), "not on an iPad")
        #expect(!duo(true, CGSize(width: 440, height: 956)), "iPhone 14 Pro Max")
        #expect(!duo(true, CGSize(width: 669, height: 951)), "the Duo unfolded")
        #expect(!duo(true, CGSize(width: 466, height: 1000)), "not by width alone")
        #expect(defaults.usesTwoThumbs(isDuoOuterScreen: true))
        #expect(!defaults.usesTwoThumbs(isDuoOuterScreen: false))
        var off = defaults
        off.twoThumbSwiping = false
        #expect(!off.usesTwoThumbs(isDuoOuterScreen: true))
        var enabled = defaults
        enabled.twoThumbSwiping = true
        #expect(enabled.usesTwoThumbs(isDuoOuterScreen: false))
    }

    /// Stored only once chosen; reset to defaults forgets the choice.
    @Test func theChoiceIsStoredOnlyOnceMade() throws {
        let store = try #require(UserDefaults(suiteName: "TwoThumbSwipeTests.\(UUID())"))
        var settings = KeyboardSettings.defaults
        settings.save(to: store)
        #expect(store.object(forKey: KeyboardSettings.BoolKey.twoThumbSwiping) == nil)
        #expect(KeyboardSettings.load(from: store).twoThumbSwiping == nil)
        settings.twoThumbSwiping = false
        settings.save(to: store)
        #expect(KeyboardSettings.load(from: store).twoThumbSwiping == false)
        KeyboardSettings.defaults.save(to: store)
        #expect(KeyboardSettings.load(from: store).twoThumbSwiping == nil)
    }

    /// Two-thumb taps that overlap, and a tap that drifts a little, stay taps.
    @Test func overlappingTapsStayTapsOnTheFullWidthKeyboard() {
        let (view, recorder) = setUpFullWidth()
        let key = view.letterKey
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(view.joinSwipe(id: right, at: key("h").center, time: 0.05))
        // The right thumb drifts 20 pt while both are down: still not a swipe.
        let drifted = key("h").center.applying(.init(translationX: 14, y: 14))
        view.trackOtherThumb(id: right, at: drifted, time: 0.07)
        if view.swipeTracking?.touch == right {
            #expect(!view.trackSwipe([(drifted, 0.07)]))
        }
        #expect(view.swipeTracking?.isSwiping == false)
        #expect(!view.liftThumb(id: left, at: key("t").center, time: 0.08))
        #expect(!view.liftThumb(id: right, at: drifted, time: 0.12))
        #expect(recorder.swipes.isEmpty)
    }

    /// A second finger brushing a key while a one-thumb swipe is under way adds nothing: no
    /// letter in the path and none typed.
    @Test func aBrushMidSwipeAddsNoLetters() throws {
        let (view, recorder) = setUpFullWidth()
        let key = view.letterKey
        view.beginSwipeTracking(id: left, at: key("q").center, time: 0, on: key("q"))
        var time: TimeInterval = 0
        for (point, sampleTime) in stroke(from: key("q").center, to: key("r").center, after: time) {
            _ = view.trackSwipe([(point, sampleTime)])
            time = sampleTime
        }
        #expect(view.swipeTracking?.isSwiping == true)
        // Still moving on towards "t" when another finger brushes "m".
        let onward = stroke(from: key("r").center, to: key("t").center, after: time)
        _ = view.trackSwipe(Array(onward.prefix(3)))
        time = onward[2].1
        // Handled here, or the touch handlers would press "m" and type it on lift.
        #expect(view.joinSwipe(id: right, at: key("m").center, time: time))
        #expect(view.swipeTracking?.isTwoThumbs == false, "not joined yet")
        _ = view.trackSwipe(Array(onward.dropFirst(3).prefix(3)))
        #expect(view.liftThumb(id: right, at: key("m").center, time: onward[5].1))
        _ = view.trackSwipe(Array(onward.dropFirst(6)))
        try lift(view, left, at: key("t").center, time: #require(onward.last?.1) + 0.01)
        let path = try #require(recorder.swipes.first)
        #expect(recorder.swipes.count == 1)
        let mFraction = key("m").center.x / view.bounds.width
        #expect(path.points.allSatisfy { abs($0.x - mFraction) > 0.05 }, "no jump to m")
        #expect(recorder.taps.isEmpty, "m wasn't typed")
    }

    /// A second thumb landing mid-swipe joins once it moves on.
    @Test func aThumbLandingMidSwipeJoinsWhenItMoves() throws {
        let (view, recorder) = setUpFullWidth()
        let key = view.letterKey
        view.beginSwipeTracking(id: left, at: key("q").center, time: 0, on: key("q"))
        let first = stroke(from: key("q").center, to: key("r").center, after: 0)
        _ = view.trackSwipe(first)
        let time = try #require(first.last?.1)
        #expect(view.joinSwipe(id: right, at: key("o").center, time: time))
        #expect(view.swipeTracking?.isTwoThumbs == false)
        _ = view.trackSwipe([(key("r").center.applying(.init(translationX: 5, y: 0)), time + 0.01)])
        for (point, sampleTime) in stroke(from: key("o").center, to: key("l").center, after: time + 0.01) {
            view.trackOtherThumb(id: right, at: point, time: sampleTime)
            if view.swipeTracking?.touch == right {
                _ = view.trackSwipe([(point, sampleTime)])
            }
        }
        #expect(view.swipeTracking?.isTwoThumbs == true)
        #expect(view.swipeTracking?.touch == right)
        lift(view, right, at: key("l").center, time: time + 0.3)
        lift(view, left, at: key("r").center, time: time + 0.31)
        let path = try #require(recorder.swipes.first)
        let oFraction = key("o").center.x / view.bounds.width
        #expect(path.points.contains { abs($0.x - oFraction) < 0.01 }, "o is in the path")
        #expect(recorder.taps.isEmpty)
    }

    /// A second thumb landing mid-swipe joins when the first thumb lifts (handing over).
    @Test func aThumbLandingMidSwipeJoinsWhenTheOtherLifts() throws {
        let (view, recorder) = setUpFullWidth()
        let key = view.letterKey
        view.beginSwipeTracking(id: left, at: key("q").center, time: 0, on: key("q"))
        let first = stroke(from: key("q").center, to: key("r").center, after: 0)
        _ = view.trackSwipe(first)
        let time = try #require(first.last?.1)
        #expect(view.joinSwipe(id: right, at: key("o").center, time: time))
        lift(view, left, at: key("r").center, time: time + 0.02)
        #expect(recorder.swipes.isEmpty, "the word goes on with the right thumb")
        _ = view.trackSwipe(stroke(from: key("o").center, to: key("l").center, after: time + 0.02))
        lift(view, right, at: key("l").center, time: time + 0.3)
        let path = try #require(recorder.swipes.first)
        let oFraction = key("o").center.x / view.bounds.width
        #expect(path.points.contains { abs($0.x - oFraction) < 0.01 }, "o is in the path")
    }

    /// A finger landing next to the swiping one, or off a key's face, doesn't join.
    @Test func aTouchBesideTheSwipingThumbDoesntJoin() {
        let (view, _) = setUpFullWidth()
        let key = view.letterKey
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(!view.joinSwipe(id: right, at: key("y").center, time: 0.1), "next key over")
        let gap = CGPoint(x: (key("o").frame.maxX + key("p").frame.minX) / 2, y: key("o").center.y)
        #expect(!view.joinSwipe(id: right, at: gap, time: 0.1), "between keys")
    }

    /// Two-thumb words through the real model on the full-width iPhone keyboard (440 pt, the
    /// iPhone 14 Pro Max) and the Duo's outer screen (466 pt): keys and path as on screen.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: [440, 466] as [CGFloat])
    func twoThumbWordsReadOnTheFullWidthKeyboard(width: CGFloat) throws {
        let (view, recorder) = setUpFullWidth(width: width)
        view.swipeDecoder = try #require(realDecoder())
        var misses: [String] = []
        let words = ["keyboard", "this", "they", "what", "right", "people", "think", "about"]
        for (index, word) in words.enumerated() {
            recorder.candidates = []
            var driver = TwoThumbDriver(view: view, fingers: (left, right), seed: UInt64(index + 1))
            driver.jitter = 3
            driver.swipe(word)
            let read = recorder.candidates.first ?? []
            if !read.prefix(3).contains(word) {
                misses.append("\(word)→\(read.prefix(3))")
            }
        }
        #expect(misses.isEmpty, "\(misses)")
        #expect(recorder.taps.isEmpty)
    }
}
