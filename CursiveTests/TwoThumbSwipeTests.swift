@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Two thumbs on the split keyboard (user, 2026-11-14): a thumb landing on the other half
/// joins the word, the moving thumb leads, and overlapping quick taps stay taps.
@MainActor
struct TwoThumbSwipeTests {
    final class Recorder: KeyboardViewDelegate {
        var swipes: [SwipePath] = []
        var candidates: [[String]] = []
        var taps: [KeyAction] = []
        func keyboardView(_: KeyboardView, didTrigger action: KeyAction) {
            taps.append(action)
        }

        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
            swipes.append(path)
            self.candidates.append(candidates)
        }

        func keyboardViewSwipeContext(_: KeyboardView) -> [String] {
            []
        }
    }

    /// Stand-ins for two fingers, kept alive so their identifiers differ.
    private let leftFinger = NSObject()
    private let rightFinger = NSObject()
    private var left: ObjectIdentifier {
        ObjectIdentifier(leftFinger)
    }

    private var right: ObjectIdentifier {
        ObjectIdentifier(rightFinger)
    }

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
        let key = { (letter: String) in view.letterKey(letter) }
        return (view, recorder, key)
    }

    @Test func aWordAcrossBothThumbsIsOneSwipe() throws {
        let (view, recorder, key) = try setUp()
        // "the": left thumb rests on t, right thumb lands on h, left slides from t to e.
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(view.joinSwipe(id: right, at: key("h").center, time: 0.1))
        // A wobble doesn't take the lead (2026-11-15: half a key, `takeoverDistance`)…
        view.trackOtherThumb(id: left, at: key("t").center.applying(.init(translationX: -12, y: 0)), time: 0.3)
        #expect(view.swipeTracking?.isSwiping == false)
        #expect(view.swipeTracking?.touch == right)
        // …moving on towards "e" does.
        view.trackOtherThumb(id: left, at: key("t").center.applying(.init(translationX: -30, y: 0)), time: 0.32)
        #expect(view.swipeTracking?.isSwiping == true)
        #expect(view.trackSwipe([(key("e").center, 0.4)]))
        #expect(view.liftThumb(id: left, at: key("e").center, time: 0.45))
        #expect(recorder.swipes.isEmpty, "the right thumb is still down")
        #expect(view.liftThumb(id: right, at: key("h").center, time: 0.5))
        let path = try #require(recorder.swipes.first)
        // Unsplit, the path goes t → h → (back left) → e, all within the keys' block.
        let xPositions = path.points.map { $0.x * 1080 }
        let block = KeyboardView.splitBlockWidth
        #expect(xPositions.allSatisfy { $0 >= (1080 - block) / 2 - 1 && $0 <= (1080 + block) / 2 + 1 })
        #expect(xPositions[1] > xPositions[0], "h is right of t")
        #expect(try #require(xPositions.last) < xPositions[1], "then back left to e")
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

    // MARK: - Two thumbs on full-width layouts (user, 2026-11-16: the iPhone Duo's outer screen)

    /// The iPhone keyboard at full width (no split), two-thumb swiping on or off.
    private func setUpFullWidth(width: CGFloat = 440, twoThumbs: Bool = true) -> (
        KeyboardView, Recorder, (String) -> KeyCapView
    ) {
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
        let key = { (letter: String) in view.letterKey(letter) }
        return (view, recorder, key)
    }

    /// A finger lifting as `touchesEnded` handles it: a two-thumb lift, else the swipe's end.
    private func lift(_ view: KeyboardView, _ finger: ObjectIdentifier, at point: CGPoint, time: TimeInterval) {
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
    private func stroke(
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
        let (view, recorder, key) = setUpFullWidth()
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
        let (view, _, key) = setUpFullWidth(twoThumbs: false)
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
        let (view, recorder, key) = setUpFullWidth()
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
        let (view, recorder, key) = setUpFullWidth()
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
        let (view, recorder, key) = setUpFullWidth()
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
        let (view, recorder, key) = setUpFullWidth()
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
        let (view, _, key) = setUpFullWidth()
        view.beginSwipeTracking(id: left, at: key("t").center, time: 0, on: key("t"))
        #expect(!view.joinSwipe(id: right, at: key("y").center, time: 0.1), "next key over")
        let gap = CGPoint(x: (key("o").frame.maxX + key("p").frame.minX) / 2, y: key("o").center.y)
        #expect(!view.joinSwipe(id: right, at: gap, time: 0.1), "between keys")
    }

    /// Two-thumb words through the real model on the full-width iPhone keyboard (440 pt, the
    /// iPhone 14 Pro Max) and the Duo's outer screen (466 pt): keys and path as on screen.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: [440, 466] as [CGFloat])
    func twoThumbWordsReadOnTheFullWidthKeyboard(width: CGFloat) throws {
        let (view, recorder, _) = setUpFullWidth(width: width)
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

    // MARK: - Scribbling while hunting for a letter (user report, 2026-11-15)

    /// The keyboard as built into the app, decoding with the real model. Nil when the model or
    /// dictionary isn't installed (they're fetched by scripts).
    private func realDecoder() -> SwipeDecoderEngine? {
        guard let appex = TestModels.appex,
              let lexicon = Lexicon(contentsOf: appex.appending(path: "en-US.lexicon"))
        else { return nil }
        return TestModels.engine(lexicon: lexicon)
    }

    /// How often the recorded path changes halves (in the model's unsplit coordinates).
    private func sideChanges(_ view: KeyboardView, _ recorder: Recorder) throws -> Int {
        let path = try #require(recorder.swipes.first)
        let mid = try #require(view.splitShift).mid
        let sides = path.points.map { $0.x * view.bounds.width >= mid }
        return zip(sides, sides.dropFirst()).filter { $0 != $1 }.count
    }

    /// "keyboard" came out as "kleptocracies" (user, 2026-11-15): two thumbs on the split
    /// keyboard, a moment hunting for "b" with the thumb scribbling in place, and the resting
    /// thumb wobbling meanwhile. Each wobble past the old 8 pt took the lead and every switch
    /// added a jump across the middle.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: 1 ... 6 as ClosedRange<UInt64>)
    func scribblingWhileHuntingForALetterKeepsTheWord(seed: UInt64) throws {
        let (view, recorder, _) = try setUp()
        view.swipeDecoder = try #require(realDecoder())
        var driver = TwoThumbDriver(view: view, fingers: (left, right), seed: seed)
        driver.jitter = 10
        driver.scribble = .init(letterIndex: 3, radius: 10, duration: 0.6)
        driver.swipe("keyboard")
        // k | e | y b o | a r d: three jumps between the halves, no more.
        #expect(try sideChanges(view, recorder) == 3, "seed \(seed)")
        let words = try #require(recorder.candidates.first)
        #expect(words.first == "keyboard", "seed \(seed): \(words.prefix(3))")
    }

    /// The idle thumb wobbling alone (no hunt) mustn't change the word either.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: 1 ... 4 as ClosedRange<UInt64>)
    func aWobblingRestingThumbDoesntTakeTheLead(seed: UInt64) throws {
        let (view, recorder, _) = try setUp()
        view.swipeDecoder = try #require(realDecoder())
        var driver = TwoThumbDriver(view: view, fingers: (left, right), seed: seed)
        driver.jitter = 10
        driver.dwell = 0.3
        driver.swipe("keyboard")
        // k | e | y b o | a r d: three jumps between the halves, no more.
        #expect(try sideChanges(view, recorder) == 3, "seed \(seed)")
        let words = try #require(recorder.candidates.first)
        #expect(words.first == "keyboard", "seed \(seed): \(words.prefix(3))")
    }

    /// A hunt (small loops in one place for a while) becomes a short pause where the finger
    /// leaves it; ordinary strokes, and loops split by a jump between thumbs, are left alone.
    @Test func aHuntCollapsesToAPause() throws {
        var samples: [(CGPoint, TimeInterval)] = [(CGPoint(x: 0, y: 100), 0), (CGPoint(x: 100, y: 100), 0.1)]
        for step in 1 ... 60 {
            let angle = 2 * Double.pi * 3 * Double(step) / 60
            let point = CGPoint(x: 100 + 10 * (cos(angle) - 1), y: 100 + 10 * sin(angle))
            samples.append((point, 0.1 + Double(step) * 0.01))
        }
        samples.append((CGPoint(x: 200, y: 100), 0.8))
        let collapsed = SwipeHunts.collapsing(samples, hops: [])
        #expect(collapsed.count < 6)
        let end = try #require(collapsed.last)
        #expect(end.0 == CGPoint(x: 200, y: 100))
        #expect(abs(end.1 - (0.8 - 0.6 + SwipeHunts.dwell)) < 0.02, "the hunt's time is taken out")
        // The same loops cut by jumps between thumbs: short stretches, each too short, kept.
        #expect(SwipeHunts.collapsing(samples, hops: [22, 42]).count == samples.count)
        // A straight stroke is untouched.
        let line = (0 ... 50).map { (CGPoint(x: Double($0) * 4, y: 100), Double($0) * 0.01) }
        #expect(SwipeHunts.collapsing(line, hops: []).map(\.0) == line.map(\.0))
    }

    /// Only on split keyboards.
    @Test func huntsCollapseOnlyWhenSplit() throws {
        let (view, _, _) = try setUp()
        let loops = (0 ... 60).map { step in
            let angle = 2 * Double.pi * 3 * Double(step) / 60
            return (CGPoint(x: 100 + 10 * cos(angle), y: 100 + 10 * sin(angle)), Double(step) * 0.01)
        }
        #expect(view.modelSamples(loops, hops: []).count < loops.count)
        view.padKeyWidth = .fullWidth
        view.layoutIfNeeded()
        #expect(view.modelSamples(loops, hops: []).count == loops.count)
    }

    /// Short words with several switches ("shit" struggled on 0.2.1) still read.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: ["shit", "this", "then", "they", "what", "right"])
    func shortWordsWithSeveralSwitches(word: String) throws {
        let (view, recorder, _) = try setUp()
        view.swipeDecoder = try #require(realDecoder())
        var driver = TwoThumbDriver(view: view, fingers: (left, right), seed: 1)
        driver.jitter = 3
        driver.swipe(word)
        let words = try #require(recorder.candidates.first)
        #expect(words.prefix(3).contains(word), "\(words.prefix(3))")
    }

    /// The synthetic two-thumb experiment (decisions.md, 2026-11-14): the most frequent words
    /// that need both thumbs, swiped with both, through the real model. Prints the counts;
    /// fails only well below the measured rate.
    /// Also on the full-width iPhone keyboard (440 pt) and the Duo's outer screen (466 pt),
    /// two-thumb swiping on (2026-11-16); floors apply to the split keyboard only.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: [nil, 440, 466] as [CGFloat?])
    func syntheticTwoThumbExperiment(fullWidth: CGFloat?) throws {
        let (view, recorder, key) = try fullWidth.map { setUpFullWidth(width: $0) } ?? setUp()
        let appex = try #require(TestModels.appex)
        let lexicon = try #require(Lexicon(contentsOf: appex.appending(path: "en-US.lexicon")))
        view.swipeDecoder = try #require(TestModels.engine(lexicon: lexicon))
        let isLeft = { (letter: Character) in key(String(letter)).center.x < view.bounds.midX }
        var seen = Set<String>()
        // Words that need both thumbs and where one of them moves (otherwise they're taps).
        let moves = { (word: String) in
            [true, false].contains { side in
                let letters = word.filter { isLeft($0) == side }
                return zip(letters, letters.dropFirst()).contains { $0 != $1 }
            }
        }
        let words = lexicon.allEntries().sorted { $0.frequency > $1.frequency }.map(\.spelling).filter { word in
            word.count >= 2 && word.allSatisfy { ("a" ... "z").contains($0) } && seen.insert(word).inserted
                && Set(word.map(isLeft)).count == 2 && moves(word)
        }.prefix(226)
        defer { SwipeHunts.isOn = true }
        struct Variant {
            var name: String
            var jitter: CGFloat
            var hunt = false
            var collapse = true
        }
        let variants = [
            Variant(name: "clean", jitter: 0), Variant(name: "wobble 6 pt", jitter: 6),
            Variant(name: "wobble 10 pt", jitter: 10), Variant(name: "hunt", jitter: 3, hunt: true),
            Variant(name: "hunt, not collapsed", jitter: 3, hunt: true, collapse: false),
            Variant(name: "wobble 10 pt + hunt", jitter: 10, hunt: true),
            Variant(name: "wobble 10 pt + hunt, not collapsed", jitter: 10, hunt: true, collapse: false),
        ]
        for variant in variants {
            let name = variant.name
            SwipeHunts.isOn = variant.collapse
            var top1 = 0
            var top3 = 0
            var misses: [String] = []
            for (index, word) in words.enumerated() {
                recorder.candidates = []
                var driver = TwoThumbDriver(view: view, fingers: (left, right), seed: UInt64(index + 1))
                driver.jitter = variant.jitter
                if variant.hunt {
                    driver.scribble = .init(letterIndex: word.count / 2, radius: 10, duration: 0.5)
                }
                driver.swipe(word)
                let read = recorder.candidates.first ?? []
                top1 += read.first == word ? 1 : 0
                top3 += read.prefix(3).contains(word) ? 1 : 0
                if read.first != word, misses.count < 30 {
                    misses.append("\(word)→\(read.first ?? "-")")
                }
            }
            let counts = "top-1 \(top1)/\(words.count), top-3 \(top3)/\(words.count)"
            let layout = fullWidth.map { "full width \(Int($0)) pt" } ?? "split"
            print("TWO-THUMB \(layout) \(name): \(counts); \(misses.joined(separator: " "))")
            // Floors a little under the rates measured on 2026-11-17 (209 clean, 218 with
            // wobble and hunts; 204 and 184 before the takeover hysteresis).
            if name == "clean" || name == "wobble 10 pt + hunt" {
                #expect(top1 >= words.count * 88 / 100, "\(name)")
            }
        }
    }
}

/// Synthesises a two-thumb word on the split keyboard, feeding `KeyboardView` the way its touch
/// handlers do: the first letter's thumb starts the word, the other lands on its first letter
/// (`joinSwipe`), and moves go to `trackOtherThumb` or `trackSwipe` as in `touchesMoved`.
/// Thumbs travel at `speed`, sampled at 120 Hz; the idle thumb wobbles up to `jitter`.
@MainActor
struct TwoThumbDriver {
    struct Scribble {
        /// The letter hunted for: the thumb arrives off it and loops before settling on it.
        var letterIndex: Int
        var radius: CGFloat
        var duration: TimeInterval
    }

    let view: KeyboardView
    let fingers: (left: ObjectIdentifier, right: ObjectIdentifier)
    var jitter: CGFloat = 0
    var scribble: Scribble?
    /// A pause on each letter before moving on (both thumbs idle).
    var dwell: TimeInterval = 0.02
    var speed: CGFloat = 700
    static let tick: TimeInterval = 1.0 / 120

    private var rng: SplitMix
    private var time: TimeInterval = 0
    private var rest: [Bool: CGPoint] = [:]
    private var wobble: [Bool: CGVector] = [:]
    private var leader = true

    init(view: KeyboardView, fingers: (ObjectIdentifier, ObjectIdentifier), seed: UInt64) {
        self.view = view
        self.fingers = fingers
        rng = SplitMix(state: seed)
    }

    private func id(_ isLeft: Bool) -> ObjectIdentifier {
        isLeft ? fingers.left : fingers.right
    }

    private static func key(_ letter: Character, in view: KeyboardView) -> KeyCapView? {
        view.keyViews.joined().first { $0.spec.action == .character(String(letter)) }
    }

    private func centre(_ letter: Character) -> CGPoint {
        Self.key(letter, in: view)?.center ?? .zero
    }

    /// Where a thumb is now: its resting point plus its wobble.
    private func position(_ isLeft: Bool) -> CGPoint {
        let point = rest[isLeft] ?? .zero
        let offset = wobble[isLeft] ?? .zero
        return CGPoint(x: point.x + offset.dx, y: point.y + offset.dy)
    }

    /// The touch handlers' dispatch for a moved finger (`KeyboardView.touchesMoved`).
    private func move(_ isLeft: Bool, to point: CGPoint) {
        let finger = id(isLeft)
        if view.swipeTracking?.others[finger] != nil || view.swipeTracking?.pendingJoin?.id == finger {
            view.trackOtherThumb(id: finger, at: point, time: time)
            if view.swipeTracking?.isSwiping == true {
                return
            }
        }
        if view.swipeTracking?.touch == finger, view.swipeTracking?.isTouchDown == true {
            _ = view.trackSwipe([(point, time)])
        }
    }

    /// One tick: the moving thumb goes to `point`, every other thumb down wobbles.
    private mutating func tick(moving: Bool?, to point: CGPoint?) {
        time += Self.tick
        if let moving, let point {
            rest[moving] = point
            wobble[moving] = .zero
            move(moving, to: point)
        }
        for side in rest.keys where side != moving && jitter > 0 {
            var offset = wobble[side] ?? .zero
            offset.dx += CGFloat(rng.uniform(-1.5 ... 1.5))
            offset.dy += CGFloat(rng.uniform(-1.5 ... 1.5))
            let length = hypot(offset.dx, offset.dy)
            if length > jitter {
                offset.dx *= jitter / length
                offset.dy *= jitter / length
            }
            wobble[side] = offset
            move(side, to: position(side))
        }
    }

    private mutating func travel(_ side: Bool, to target: CGPoint) {
        let start = position(side)
        let steps = max(2, Int((hypot(target.x - start.x, target.y - start.y) / speed / Self.tick).rounded(.up)))
        for step in 1 ... steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            // Eased like a real stroke: slow at both ends.
            let eased = fraction * fraction * (3 - 2 * fraction)
            let point = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
            tick(moving: side, to: point)
        }
    }

    private mutating func pause(_ duration: TimeInterval) {
        for _ in 0 ..< Int((duration / Self.tick).rounded()) {
            tick(moving: nil, to: nil)
        }
    }

    /// Hunting: arrive off the key, loop around while drifting onto it.
    private mutating func hunt(_ side: Bool, for target: CGPoint, _ scribble: Scribble) {
        let off = CGPoint(x: target.x - 1.4 * scribble.radius, y: target.y + scribble.radius)
        travel(side, to: off)
        let steps = Int((scribble.duration / Self.tick).rounded())
        let loops = 3.0
        for step in 1 ... steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let centre = CGPoint(x: off.x + (target.x - off.x) * fraction, y: off.y + (target.y - off.y) * fraction)
            let angle = 2 * .pi * loops * Double(fraction)
            tick(moving: side, to: CGPoint(
                x: centre.x + scribble.radius * (cos(angle) - 1), y: centre.y + scribble.radius * sin(angle)
            ))
        }
    }

    mutating func swipe(_ word: String) {
        let letters = Array(word)
        let view = view
        let isLeft = { (letter: Character) in
            (Self.key(letter, in: view)?.center.x ?? 0) < view.bounds.midX
        }
        let first = letters[0]
        leader = isLeft(first)
        rest[leader] = centre(first)
        guard let firstKey = Self.key(first, in: view) else { return }
        view.beginSwipeTracking(id: id(leader), at: centre(first), time: time, on: firstKey)
        pause(dwell)
        for (index, letter) in letters.enumerated().dropFirst() {
            let side = isLeft(letter)
            let target = centre(letter)
            if rest[side] == nil {
                // The other thumb's first letter: it lands there.
                time += 0.05
                rest[side] = target
                _ = view.joinSwipe(id: id(side), at: target, time: time)
            } else if let scribble, scribble.letterIndex == index {
                hunt(side, for: target, scribble)
            } else {
                travel(side, to: target)
            }
            leader = side
            pause(dwell)
        }
        // Lift: the last letter's thumb, then the other.
        time += Self.tick
        lift(leader)
        if rest[!leader] != nil {
            time += Self.tick
            lift(!leader)
        }
    }

    /// A thumb lifting as `KeyboardView.touchesEnded` handles it: a two-thumb lift, else the
    /// end of the swipe it leads.
    private func lift(_ side: Bool) {
        let finger = id(side)
        if view.liftThumb(id: finger, at: position(side), time: time) {
            return
        }
        if let tracking = view.swipeTracking, tracking.touch == finger, tracking.isSwiping {
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
        }
    }
}

/// A small seeded generator, so synthetic swipes are the same on every run.
struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func uniform(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * Double(next() >> 11) / Double(1 << 53)
    }
}
