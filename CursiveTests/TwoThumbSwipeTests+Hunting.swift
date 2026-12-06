@testable import CursiveKeyboardKit
import Testing
import UIKit

extension TwoThumbSwipeTests {
    // MARK: - Scribbling while hunting for a letter (user report, 2026-11-15)

    /// The keyboard as built into the app, decoding with the real model. Nil when the model or
    /// dictionary isn't installed (they're fetched by scripts).
    func realDecoder() -> SwipeDecoderEngine? {
        guard let appex = TestModels.appex,
              let lexicon = Lexicon(contentsOf: appex.appending(path: "en-US.lexicon"))
        else { return nil }
        return TestModels.engine(lexicon: lexicon)
    }

    /// How often the recorded path changes halves (in the model's unsplit coordinates).
    func sideChanges(_ view: KeyboardView, _ recorder: Recorder) throws -> Int {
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
        let (view, recorder) = try setUp()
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
        let (view, recorder) = try setUp()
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
        let (view, _) = try setUp()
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
        let (view, recorder) = try setUp()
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
    /// PR runs get a fast smoke (roadmap 1.2.1): the split keyboard, the first 30 words and
    /// the two asserted variants; the full sweep runs with `CURSIVE_TWOTHUMB_BENCH` set.
    @Test(.enabled(if: TestModels.encoderURL != nil), arguments: [nil, 440, 466] as [CGFloat?])
    func syntheticTwoThumbExperiment(fullWidth: CGFloat?) throws {
        let bench = ProcessInfo.processInfo.environment["CURSIVE_TWOTHUMB_BENCH"] != nil
        guard bench || fullWidth == nil else { return }
        let (view, recorder) = try fullWidth.map { setUpFullWidth(width: $0) } ?? setUp()
        let lexicon = try #require(TestModels.sharedLexicon)
        view.swipeDecoder = try #require(TestModels.engine(lexicon: lexicon))
        let allWords = Self.twoThumbWords(lexicon, view: view)
        let words = bench ? allWords : allWords.prefix(30)
        defer { SwipeHunts.isOn = true }
        for variant in Self.variants(bench: bench) {
            let name = variant.name
            SwipeHunts.isOn = variant.collapse
            let result = run(variant, words: words, view: view, recorder: recorder)
            let (top1, top3, misses) = (result.top1, result.top3, result.misses)
            let counts = "top-1 \(top1)/\(words.count), top-3 \(top3)/\(words.count)"
            let layout = fullWidth.map { "full width \(Int($0)) pt" } ?? "split"
            print("TWO-THUMB \(layout) \(name): \(counts); \(misses.joined(separator: " "))")
            // Floors a little under the rates measured on 2026-11-17 (209 clean, 218 with
            // wobble and hunts; 204 and 184 before the takeover hysteresis); the smoke's
            // 30-word sample gets a little more slack.
            if name == "clean" || name == "wobble 10 pt + hunt" {
                #expect(top1 >= words.count * (bench ? 88 : 85) / 100, "\(name)")
            }
        }
    }

    /// The experiment's ways of swiping: all seven on the full bench, the two asserted ones
    /// for the fast PR smoke.
    static func variants(bench: Bool) -> [ThumbVariant] {
        let all = [
            ThumbVariant(name: "clean", jitter: 0), ThumbVariant(name: "wobble 6 pt", jitter: 6),
            ThumbVariant(name: "wobble 10 pt", jitter: 10), ThumbVariant(name: "hunt", jitter: 3, hunt: true),
            ThumbVariant(name: "hunt, not collapsed", jitter: 3, hunt: true, collapse: false),
            ThumbVariant(name: "wobble 10 pt + hunt", jitter: 10, hunt: true),
            ThumbVariant(name: "wobble 10 pt + hunt, not collapsed", jitter: 10, hunt: true, collapse: false),
        ]
        return bench ? all : all.filter { $0.name == "clean" || $0.name == "wobble 10 pt + hunt" }
    }

    /// One way of swiping in the synthetic two-thumb experiment.
    struct ThumbVariant {
        var name: String
        var jitter: CGFloat
        var hunt = false
        var collapse = true
    }

    /// How one way of swiping did.
    struct ThumbResult {
        var top1: Int
        var top3: Int
        var misses: [String]
    }

    /// The most frequent words that need both thumbs, where one of them moves (otherwise
    /// they're taps).
    static func twoThumbWords(_ lexicon: Lexicon, view: KeyboardView) -> ArraySlice<String> {
        let key = view.letterKey
        let isLeft = { (letter: Character) in key(String(letter)).center.x < view.bounds.midX }
        var seen = Set<String>()
        let moves = { (word: String) in
            [true, false].contains { side in
                let letters = word.filter { isLeft($0) == side }
                return zip(letters, letters.dropFirst()).contains { $0 != $1 }
            }
        }
        return lexicon.allEntries().sorted { $0.frequency > $1.frequency }.map(\.spelling).filter { word in
            word.count >= 2 && word.allSatisfy { ("a" ... "z").contains($0) } && seen.insert(word).inserted
                && Set(word.map(isLeft)).count == 2 && moves(word)
        }.prefix(226)
    }

    /// Swipes every word one way; how many came out first and in the top three, and some misses.
    func run(
        _ variant: ThumbVariant, words: ArraySlice<String>, view: KeyboardView, recorder: Recorder
    ) -> ThumbResult {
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
        return ThumbResult(top1: top1, top3: top3, misses: misses)
    }
}
