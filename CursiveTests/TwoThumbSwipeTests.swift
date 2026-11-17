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
        func keyboardView(_: KeyboardView, didTrigger _: KeyAction) {}
        func keyboardViewNextKeyboard(_: KeyboardView, from _: UIView, with _: UIEvent) {}
        func keyboardViewDeleteWord(_: KeyboardView) {}
        func keyboardView(_: KeyboardView, moveCursorBy _: Int) {}
        func keyboardView(_: KeyboardView, didSwipe path: SwipePath, candidates: [String]) {
            swipes.append(path)
            self.candidates.append(candidates)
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
    @Test(.enabled(if: TestModels.encoderURL != nil))
    func syntheticTwoThumbExperiment() throws {
        let (view, recorder, key) = try setUp()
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
            print("TWO-THUMB \(name): \(counts); \(misses.joined(separator: " "))")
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

    private func id(_ isLeft: Bool) -> ObjectIdentifier { isLeft ? fingers.left : fingers.right }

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
        if view.swipeTracking?.others[finger] != nil {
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
        if !view.liftThumb(id: id(leader), at: position(leader), time: time),
           let tracking = view.swipeTracking, tracking.isSwiping
        {
            view.swipeTracking = nil
            view.finishSwipe(tracking, lastTouch: nil)
        }
        if rest[!leader] != nil {
            time += Self.tick
            _ = view.liftThumb(id: id(!leader), at: position(!leader), time: time)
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
