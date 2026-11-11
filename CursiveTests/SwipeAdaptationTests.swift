@testable import CursiveKeyboardKit
import Foundation
import Testing

/// Steps 2–3 of "Adapt to my swiping": CTC scoring, touch calibration, the output adapter,
/// and the held-out check that decides whether they're used.
struct SwipeAdaptationTests {
    // MARK: - Synthetic keyboard and encoder

    /// QWERTY a–z centres in the encoder's letter frame.
    static let keyCentres: [SIMD2<Double>?] = {
        var centres = [SIMD2<Double>?](repeating: nil, count: 26)
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let starts = [0.05, 0.1, 0.2]
        for (row, letters) in rows.enumerated() {
            for (index, char) in letters.enumerated() {
                centres[letterIndex(char)] = SIMD2(starts[row] + 0.1 * Double(index), (1 + 2 * Double(row)) / 6)
            }
        }
        return centres
    }()

    static func letterIndex(_ char: Character) -> Int {
        Int(char.asciiValue ?? 97) - 97
    }

    static func centre(_ char: Character) -> SIMD2<Double> {
        keyCentres[letterIndex(char)] ?? .zero
    }

    /// 64 points through the word's keys, shifted by `offset` keys, as 64 x then 64 y.
    static func path(_ word: String, offset: SIMD2<Double> = .zero) -> [Float] {
        let shift = offset * TouchCalibration.keySize
        let centres = word.map { centre($0) + shift }
        var xValues: [Float] = []
        var yValues: [Float] = []
        for index in 0 ..< 64 {
            let position = Double(index) / 63 * Double(centres.count - 1)
            let lower = min(Int(position), centres.count - 1)
            let upper = min(lower + 1, centres.count - 1)
            let fraction = position - Double(lower)
            let point = centres[lower] + (centres[upper] - centres[lower]) * fraction
            xValues.append(Float(point.x))
            yValues.append(Float(point.y))
        }
        return xValues + yValues
    }

    /// A stand-in for the encoder: each of 32 steps looks at every other point and emits the
    /// keys near it (Gaussian, about a key wide) or blank.
    static func fakeEncode(_ points: [Float]) -> [Float]? {
        var emissions: [Float] = []
        for step in 0 ..< 32 {
            let point = SIMD2(Double(points[step * 2]), Double(points[64 + step * 2]))
            var weights = keyCentres.map { centre -> Double in
                guard let centre else { return 0 }
                let keys = (point - centre) / TouchCalibration.keySize
                return exp(-(keys.x * keys.x + keys.y * keys.y) / (2 * 0.3 * 0.3))
            }
            weights.append(0.5)
            let total = weights.reduce(0, +)
            emissions += weights.map { Float(log(max($0 / total, 1e-12))) }
        }
        return emissions
    }

    /// Each letter replaced by its right-hand neighbour (what a swipe shifted right reads as).
    static func shiftedRight(_ word: String) -> String {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        return String(word.map { char in
            for row in rows {
                if let index = row.firstIndex(of: char), row.index(after: index) < row.endIndex {
                    return row[row.index(after: index)]
                }
            }
            return char
        })
    }

    static func sample(_ word: String, offset: SIMD2<Double>, rival: String, at seconds: Double) -> SwipeSample {
        let candidate = { (spelling: String) in
            SwipeSample.Candidate(
                spelling: spelling, frequency: 100, keyLength: spelling.count, ctcLogProb: 0, adjustment: 0,
                contextLogProb: nil
            )
        }
        return SwipeSample(
            date: Date(timeIntervalSince1970: seconds), usedContext: false,
            candidates: [candidate(rival), candidate(word)], label: 1,
            emissions: Data(), steps: 32, points: SwipeSample.pack(path(word, offset: offset))
        )
    }

    static let words = [
        "dog", "sand", "fish", "cart", "game", "wade", "vast", "seat", "dart", "card", "fast", "sweat", "rug", "tide",
        "wish", "bath", "cord", "drum", "gift", "hats", "jade", "kite", "lamp", "milk", "nest", "pond", "quit", "rock",
        "salt", "tusk", "vine", "wasp", "yard", "zinc", "brag", "clam", "drip", "frog", "grip", "harp",
    ]

    /// Swipes of each word in turn; how many land in the held-out set.
    static func samples(count: Int, offset: SIMD2<Double>) -> (samples: [SwipeSample], heldOut: Int) {
        let samples = (0 ..< count).map { index in
            let word = words[index % words.count]
            return sample(word, offset: offset, rival: shiftedRight(word), at: Double(index))
        }
        return (samples, samples.count { SwipePersonalizer.isHeldOut($0.labelSpelling ?? "") })
    }

    // MARK: - CTC scoring

    /// Every path over {a, b, blank} that collapses to "ab", summed directly.
    @Test func forwardMatchesBruteForce() {
        let steps = 5
        var generator = SystemRandomNumberGenerator()
        var emissions = [Float](repeating: -8, count: steps * 27)
        for step in 0 ..< steps {
            for cls in [0, 1, 26] {
                emissions[step * 27 + cls] = Float.random(in: -3 ... -0.1, using: &generator)
            }
        }
        var brute: Float = -.infinity
        for code in 0 ..< 243 {
            var symbols: [Int] = []
            var rest = code
            for _ in 0 ..< steps {
                symbols.append([0, 1, 26][rest % 3])
                rest /= 3
            }
            var collapsed: [Int] = []
            var previous = -1
            for symbol in symbols {
                if symbol != previous, symbol != 26 {
                    collapsed.append(symbol)
                }
                previous = symbol
            }
            guard collapsed == [0, 1] else { continue }
            let score = symbols.enumerated().reduce(Float(0)) { $0 + emissions[$1.offset * 27 + $1.element] }
            brute = logAdd(brute, score)
        }
        let forward = CTCScoring.forward([0, 1], emissions, steps: steps)
        #expect(abs(forward - brute) < 1e-4)
    }

    @Test func gradientMatchesFiniteDifferences() throws {
        let steps = 6
        let emissions = (0 ..< steps * 27).map { Float(-1 - 0.37 * Double($0 % 11)) }
        let (base, gradient) = try #require(CTCScoring.logProbabilityAndGradient(
            of: "toot", emissions: emissions, steps: steps
        ))
        for index in [19 * 1, 27 + 14, 2 * 27 + 26, 3 * 27 + 19, 5 * 27 + 14] {
            var bumped = emissions
            bumped[index] += 1e-2
            let after = try #require(CTCScoring.logProbability(of: "toot", emissions: bumped, steps: steps))
            #expect(abs((after - base) / 1e-2 - gradient[index]) < 2e-2, "index \(index)")
        }
    }

    @Test func doubleLetterCanComeFromOneEmission() throws {
        // h, e, l, o each emitted once: strict CTC can't make "hello", the merged reading can.
        var emissions = [Float](repeating: -12, count: 4 * 27)
        for (step, letter) in [7, 4, 11, 14].enumerated() {
            emissions[step * 27 + letter] = 0
        }
        let hello = try #require(CTCScoring.logProbability(of: "hello", emissions: emissions, steps: 4))
        let helo = try #require(CTCScoring.logProbability(of: "helo", emissions: emissions, steps: 4))
        #expect(abs(hello - (helo + CTCScoring.doubleLetterPenalty)) < 0.01)
    }

    // MARK: - Touch calibration

    @Test func calibrationLearnsASystematicOffset() {
        let offset = SIMD2(0.3, 0.2) // keys: right and down
        let examples = (0 ..< 60).map { (
            Self.path(Self.words[$0 % Self.words.count], offset: offset),
            Self.words[$0 % Self.words.count]
        ) }
        let calibration = TouchCalibration.fit(examples, keyCentres: Self.keyCentres)
        let mean = calibration.meanOffset
        #expect(abs(mean.x - 0.3) < 0.1, "x \(mean.x)")
        #expect(abs(mean.y - 0.2) < 0.1, "y \(mean.y)")
        // Applying it moves a shifted path most of the way back.
        let corrected = calibration.apply(to: Self.path("dog", offset: offset), keyCentres: Self.keyCentres)
        let start = SIMD2(Double(corrected[0]), Double(corrected[64]))
        #expect(TouchCalibration.keyLength(start - Self.centre("d")) < 0.15)
    }

    @Test func calibrationWithoutDataChangesNothing() {
        let path = Self.path("dog", offset: SIMD2(0.2, 0))
        #expect(TouchCalibration.identity.apply(to: path, keyCentres: Self.keyCentres) == path)
        #expect(TouchCalibration.fit([], keyCentres: Self.keyCentres) == TouchCalibration.identity)
    }

    // MARK: - Output adapter

    @Test func adapterLearnsAConsistentConfusion() {
        /// The encoder reads this user's "o" as "i" ("cot" comes out as "cit").
        func emissions(_ letters: String) -> [Float] {
            var result: [Float] = []
            for char in letters {
                var row = [Float](repeating: log(0.01), count: 27)
                row[char == "_" ? 26 : Self.letterIndex(char)] = log(0.7)
                result += row
            }
            return result
        }
        let pairs = [("cot", "cit"), ("pot", "pit"), ("lot", "lit"), ("hot", "hit"), ("tot", "tit")]
        let examples = (0 ..< 60).map { index -> SwipeReplay.Example in
            let (word, misread) = pairs[index % pairs.count]
            let read = "_" + misread.map { "\($0)_" }.joined()
            return SwipeReplay.Example(
                emissions: emissions(read), steps: read.count,
                candidates: [misread, word].map { SwipeReplay.Candidate(spelling: $0, divisor: 1, fixed: 0) },
                label: 1
            )
        }
        #expect(examples.allSatisfy { !$0.isCorrect() })
        let adapter = OutputAdapter.train(examples)
        let adapted = examples.map { example in
            var copy = example
            copy.emissions = adapter.apply(to: example.emissions, steps: example.steps)
            return copy
        }
        #expect(adapted.allSatisfy { $0.isCorrect() })
        #expect(adapter.distanceFromIdentity > 0)
    }

    @Test func identityAdapterOnlyRenormalises() {
        let emissions: [Float] = (0 ..< 27).map { log(1.0 / 27) + Float($0 == 3 ? 0 : 0) }
        let adapted = OutputAdapter.identity.apply(to: emissions, steps: 1)
        for index in 0 ..< 27 {
            #expect(abs(adapted[index] - emissions[index]) < 1e-5)
        }
        #expect(OutputAdapter.identity.distanceFromIdentity == 0)
    }
}

/// The held-out check that decides whether steps 2–3 are kept.
extension SwipeAdaptationTests {
    // MARK: - End to end (held-out check)

    @Test func calibrationIsKeptWhenItFixesHeldOutSwipes() throws {
        // Swipes land 0.6 keys right of each key, so the plain reading is the shifted word.
        let (samples, heldOut) = Self.samples(count: 200, offset: SIMD2(0.6, 0))
        let outcome = try #require(SwipePersonalizer.run(
            samples, tuning: nil, keyCentres: Self.keyCentres, encode: Self.fakeEncode
        ))
        #expect(outcome.heldOutCount == heldOut)
        #expect((outcome.heldOutWords ?? 0) >= 5)
        #expect(outcome.heldOutCorrectPlain < heldOut / 3)
        #expect(outcome.heldOutCorrectCalibrated > outcome.heldOutCorrectPlain + heldOut / 2)
        #expect(outcome.calibration != nil)
        #expect(outcome.calibrationMeanOffset[0] > 0.3)
        #expect(outcome.formatVersion == SwipePersonalizer.formatVersion)
    }

    @Test func heldOutSwipesAreOfUnseenWords() {
        let (samples, _) = Self.samples(count: 200, offset: .zero)
        let (training, heldOut) = SwipePersonalizer.split(samples)
        let trainingWords = Set(training.compactMap(\.labelSpelling))
        #expect(!heldOut.isEmpty)
        #expect(heldOut.allSatisfy { !trainingWords.contains($0.labelSpelling ?? "") })
    }

    @Test func nothingIsKeptWhenSwipesAreAlreadyRight() throws {
        let (samples, heldOut) = Self.samples(count: 160, offset: .zero)
        let outcome = try #require(SwipePersonalizer.run(
            samples, tuning: nil, keyCentres: Self.keyCentres, encode: Self.fakeEncode
        ))
        #expect(outcome.heldOutCorrectPlain >= heldOut * 9 / 10)
        #expect(outcome.calibration == nil)
        #expect(outcome.adapter == nil)
        #expect(SwipePersonalizer.run(
            Array(samples.prefix(99)),
            tuning: nil,
            keyCentres: Self.keyCentres,
            encode: Self.fakeEncode
        ) == nil)
    }

    @Test func letterCorrectionsWaitForEnoughData() throws {
        let (samples, _) = Self.samples(count: 200, offset: SIMD2(0.6, 0))
        let outcome = try #require(SwipePersonalizer.run(
            samples, tuning: nil, keyCentres: Self.keyCentres, encode: Self.fakeEncode
        ))
        #expect(outcome.adapterTrained == false)
        #expect(outcome.adapter == nil)
        #expect(outcome.distinctWords == Self.words.count)
    }

    @Test func nothingIsKeptWithTooFewDifferentWords() throws {
        // A repeated test sentence: plenty of swipes, but too few words to check on.
        let sentence = ["the", "quick", "brown", "fox", "jumps", "over", "lazy", "dog"]
        let samples = (0 ..< 160).map { index in
            let word = sentence[index % sentence.count]
            return Self.sample(word, offset: SIMD2(0.6, 0), rival: Self.shiftedRight(word), at: Double(index))
        }
        let outcome = try #require(SwipePersonalizer.run(
            samples, tuning: nil, keyCentres: Self.keyCentres, encode: Self.fakeEncode
        ))
        #expect((outcome.heldOutWords ?? 0) < 5)
        #expect(outcome.calibration == nil)
        #expect(outcome.adapter == nil)
    }

    @Test func adapterThatHarmsCleanSwipesIsCaught() {
        // Swaps r and t outright: clean swipes of words with either letter get much worse.
        var weights = OutputAdapter.identity.weights
        for (input, output) in [(17, 19), (19, 17)] {
            weights[output * 27 + output] = 0
            weights[output * 27 + input] = 1
        }
        let harmful = OutputAdapter(weights: weights, bias: OutputAdapter.identity.bias)
        let loss = SwipePersonalizer.cleanSwipeLoss(of: harmful, keyCentres: Self.keyCentres, encode: Self.fakeEncode)
        #expect(loss.loss > SwipePersonalizer.maxCleanSwipeLoss)
        let none = SwipePersonalizer.cleanSwipeLoss(of: .identity, keyCentres: Self.keyCentres, encode: Self.fakeEncode)
        #expect(none.loss < 0.1)
    }
}
