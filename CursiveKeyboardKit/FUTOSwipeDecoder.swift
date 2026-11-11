import ExecuTorch
import Foundation

/// The swipe decoder: FUTO Swipe's encoder (`honorable_sturgeon`, ExecuTorch + XNNPACK) turns
/// the path into per-step letter probabilities, `CTCBeamSearch` finds the lexicon words that
/// fit them, and the optional `ContextLanguageModel` reranks those by the words before the
/// cursor. See `docs/design-notes.md` → "Swipe capture and decoder feasibility".
///
/// The model weights are under the FUTO Model Weights License 1.0 (attribution required).
///
/// Not thread-safe (ExecuTorch's `Module` isn't): call from one thread only, which today is
/// the main thread via `KeyboardView`.
public final nonisolated class FUTOSwipeDecoder: SwipeDecoder, @unchecked Sendable {
    /// Timings of the most recent `decode`, in milliseconds.
    public struct Timing: Sendable {
        public var preprocess: Double
        public var inference: Double
        public var search: Double
        public var context: Double
        public var total: Double {
            preprocess + inference + search + context
        }
    }

    /// The encoder's output for one swipe.
    struct Emissions {
        /// steps × classes log probabilities, row-major.
        var logProbs: [Float]
        var steps: Int
        var classes: Int
        /// Class index of each letter a–z (nil if the layout has no such key).
        var letterClass: [Int?]
        var blankClass: Int
        /// The encoder's input path: 64 x, then 64 y, in its letter frame.
        var features: [Float]

        /// steps × 27: a–z (−∞ for a missing key), then blank.
        var lettersAndBlank: [Float] {
            var result: [Float] = []
            result.reserveCapacity(steps * 27)
            for step in 0 ..< steps {
                let row = step * classes
                for cls in letterClass {
                    result.append(cls.map { logProbs[row + $0] } ?? -.infinity)
                }
                result.append(logProbs[row + blankClass])
            }
            return result
        }
    }

    static let pointCount = 64
    static let maxKeys = 64
    /// Candidates kept from the search for reranking, and how many are returned.
    static let searchLimit = 16
    static let resultLimit = 5

    private let module: Module
    public let lexicon: Lexicon
    public let contextModel: ContextLanguageModel?
    /// What the user has taught the keyboard (nil: no personalisation, e.g. learning off).
    public var learnedWords: LearnedWords? {
        didSet { refreshLearnedWords() }
    }

    /// Learned words the main lexicon lacks, searched alongside it.
    private(set) var learnedLexicon: Lexicon?

    /// The personal dictionary (see `PersonalDictionary`). Used whatever the learning
    /// settings: it's part of the dictionary, not learned from typing.
    public private(set) var personalWords: Set<String> = []
    /// Score taken off each word the user wants to see less of: `demotedPenalty` for
    /// manually demoted words (`LearnedWords.demoted`, applied in private mode too, a
    /// deliberate choice) and a graded penalty for rejected ones
    /// (`LearnedWords.rejectionPenalties`, only while learning is in use). Kept swipeable.
    public var demotionPenalties: [String: Double] = [:]
    /// About a factor of 20 in likelihood: a demoted word still wins when the swipe clearly
    /// spells it, but loses close calls.
    public static let demotedPenalty = 3.0
    private(set) var personalLexicon: Lexicon?

    /// The dictionaries tap-typing suggestions and corrections search: the main one, the
    /// personal dictionary, and learned words while they're in use.
    public var lexiconsForTyping: [Lexicon] {
        [lexicon] + [personalLexicon, learnedLexicon].compactMap(\.self)
    }

    /// The extra lexicons a swipe is searched in, next to the main one.
    private var extraLexicons: [Lexicon] {
        [personalLexicon, learnedLexicon].compactMap(\.self)
    }

    /// Score bonus per learned use, on a log scale: weight · ln(1 + uses).
    static let learnedBoost = 0.4
    /// Frequency (0–255) given to learned words the main lexicon doesn't have: mid-range,
    /// so they compete without drowning common words.
    static let learnedWordFrequency: UInt8 = 120
    /// Personal-dictionary words get the same frequency, and at least the boost of a word
    /// used `LearnedWords.newWordThreshold` times, like a word added with the bar's Add
    /// button (device-tested 2026-11-10).
    static let personalWordFrequency: UInt8 = 120
    var search: CTCBeamSearch
    /// See `CTCBeamSearch.Parameters.doubleLetterPenalty`.
    var doubleLetterPenalty: Float? = CTCBeamSearch.Parameters.encoderOnly.doubleLetterPenalty
    /// See `CTCBeamSearch.Parameters.capitalizedPenalty`.
    var capitalizedPenalty = CTCBeamSearch.Parameters.encoderOnly.capitalizedPenalty
    public private(set) var lastTiming: Timing?
    /// The ranking weights "Learn from my swipes" fitted to this user (nil: FUTO's). Only
    /// set while learning is in use.
    public var personalWeights: SwipeTuner.Result?
    /// The most recent swipe as a learning sample (labelled with the top candidate; the
    /// keyboard relabels it with the word the user keeps). Kept only while
    /// `recordsSamples` is on.
    public private(set) var lastSample: SwipeSample?
    public var recordsSamples = false {
        didSet {
            if !recordsSamples {
                lastSample = nil
            }
        }
    }

    /// Loads the encoder (memory-mapped). Returns nil if the file is missing or won't load.
    public init?(encoderPath: String, lexicon: Lexicon, contextModel: ContextLanguageModel?) {
        guard FileManager.default.fileExists(atPath: encoderPath) else { return nil }
        module = Module(filePath: encoderPath, loadMode: .mmap)
        do {
            try module.load("forward")
        } catch {
            return nil
        }
        self.lexicon = lexicon
        self.contextModel = contextModel
        search = CTCBeamSearch(lexicon: lexicon, parameters: .encoderOnly)
    }

    public func decode(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        var timing = Timing(preprocess: 0, inference: 0, search: 0, context: 0)
        guard let emissions = encode(path, keys: keys, timing: &timing) else { return [] }

        // The context model only helps with context: given none it predicts mid-sentence
        // words, not sentence starts. Without usable context, use FUTO's encoder-only weights.
        let contextTokens = contextModel?.tokens(for: context) ?? []
        let useContext = !contextTokens.isEmpty
        search.parameters = useContext ? .withContextModel : .encoderOnly
        search.parameters.doubleLetterPenalty = doubleLetterPenalty
        search.parameters.capitalizedPenalty = capitalizedPenalty
        if let weights = personalWeights?.weights(usingContext: useContext) {
            search.parameters = weights.applied(to: search.parameters)
        }

        let searchStart = ProcessInfo.processInfo.systemUptime
        var candidates = search.search(
            logProbs: emissions.logProbs, steps: emissions.steps, classes: emissions.classes,
            letterClass: emissions.letterClass, blankClass: emissions.blankClass, limit: Self.searchLimit
        )
        for extra in extraLexicons {
            let extraSearch = CTCBeamSearch(lexicon: extra, parameters: search.parameters)
            candidates += extraSearch.search(
                logProbs: emissions.logProbs, steps: emissions.steps, classes: emissions.classes,
                letterClass: emissions.letterClass, blankClass: emissions.blankClass, limit: Self.searchLimit
            )
        }
        for index in candidates.indices {
            let uses = boostUses(of: candidates[index].spelling)
            if uses > 0 {
                candidates[index].score += Self.learnedBoost * log1p(Double(uses))
            }
            if let penalty = demotionPenalties[candidates[index].spelling] {
                candidates[index].score -= penalty
            }
        }
        candidates.sort { $0.score > $1.score }
        candidates = Array(candidates.prefix(Self.searchLimit))
        let contextStart = ProcessInfo.processInfo.systemUptime
        timing.search = (contextStart - searchStart) * 1000

        var sampleCandidates = recordsSamples ? candidates.map { sampleCandidate($0) } : []
        if useContext, let contextModel, !candidates.isEmpty,
           let lmLogProbs = contextModel.logProbabilities(of: candidates.map(\.spelling), after: context)
        {
            for index in candidates.indices {
                candidates[index].score += search.parameters.alpha * Double(lmLogProbs[index])
                if recordsSamples {
                    sampleCandidates[index].contextLogProb = Double(lmLogProbs[index])
                }
            }
            // One order for both, so the samples line up with the candidates.
            let order = candidates.indices.sorted { candidates[$0].score > candidates[$1].score }
            candidates = order.map { candidates[$0] }
            if recordsSamples {
                sampleCandidates = order.map { sampleCandidates[$0] }
            }
        }
        timing.context = (ProcessInfo.processInfo.systemUptime - contextStart) * 1000
        lastTiming = timing
        lastSample = recordsSamples && !sampleCandidates.isEmpty ? SwipeSample(
            date: Date(), usedContext: useContext, candidates: sampleCandidates, label: 0,
            emissions: SwipeSample.pack(emissions.lettersAndBlank), steps: emissions.steps,
            points: SwipeSample.pack(emissions.features)
        ) : nil

        var seen = Set<String>()
        return Array(candidates.map(\.spelling).filter { seen.insert($0).inserted }.prefix(Self.resultLimit))
    }

    /// A candidate as a learning sample: its score split into the parts tuning weighs and the
    /// rest (`adjustment`).
    private func sampleCandidate(_ candidate: CTCBeamSearch.Candidate) -> SwipeSample.Candidate {
        var sample = SwipeSample.Candidate(
            spelling: candidate.spelling, frequency: candidate.frequency, keyLength: candidate.keyLength,
            ctcLogProb: candidate.ctcLogProb, adjustment: 0, contextLogProb: nil
        )
        sample.adjustment = candidate.score - sample.score(with: SwipeWeights(search.parameters), usingContext: false)
        return sample
    }

    /// Uses that boost a candidate: its learned count (while learning is in use), and at
    /// least the new-word threshold for a personal-dictionary word.
    func boostUses(of spelling: String) -> Int {
        let learned = learnedWords?.count(of: spelling) ?? 0
        return personalWords.contains(spelling) ? max(learned, LearnedWords.newWordThreshold) : learned
    }

    /// Replaces the personal dictionary's words and rebuilds its lexicon (a few thousand
    /// words at most: milliseconds). Call when the app has changed the list.
    public func setPersonalWords(_ words: [String]) {
        personalWords = Set(words)
        personalLexicon = words.isEmpty ? nil : (try? LexiconBuilder.build(
            words.map { LexiconBuilder.Word(spelling: $0, count: 1) },
            fixedFrequency: Self.personalWordFrequency
        ))
        .flatMap { Lexicon(data: $0) }
    }

    /// Rebuilds the small lexicon of learned new words. Call after learning changes which
    /// words pass `LearnedWords.newWordThreshold` (cheap: a few hundred words at most).
    public func refreshLearnedWords() {
        guard let learnedWords else {
            learnedLexicon = nil
            return
        }
        let words = learnedWords.newWords(notIn: lexicon).map { LexiconBuilder.Word(spelling: $0, count: 1) }
        learnedLexicon = words.isEmpty ? nil : (try? LexiconBuilder.build(
            words,
            fixedFrequency: Self.learnedWordFrequency
        ))
        .flatMap { Lexicon(data: $0) }
    }

    /// Runs the encoder: inputs are the path resampled to 64 points `[1,2,64]`, the key
    /// centres `[1,64,2]` and a mask `[1,64]`; the first output is `[1,32,65]` log
    /// probabilities over the keys (in the order given) plus blank.
    func encode(_ path: SwipePath, keys: [SwipeKey]) -> Emissions? {
        var timing = Timing(preprocess: 0, inference: 0, search: 0, context: 0)
        return encode(path, keys: keys, timing: &timing)
    }

    func encode(_ path: SwipePath, keys: [SwipeKey], timing: inout Timing) -> Emissions? {
        let start = ProcessInfo.processInfo.systemUptime
        let letters = keys.sorted { $0.label < $1.label }
        guard path.points.count > 1, !letters.isEmpty, letters.count <= Self.maxKeys,
              let frame = LetterFrame(keys: letters)
        else { return nil }

        let resampled = Self.resample(path.points.map { frame.map(x: $0.x, y: $0.y, time: $0.time) })
        var features = [Float](repeating: 0, count: 2 * Self.pointCount)
        for (index, point) in resampled.enumerated() {
            features[index] = Float(point.x)
            features[Self.pointCount + index] = Float(point.y)
        }
        var keyCentres = [Float](repeating: 0, count: Self.maxKeys * 2)
        var mask = [Bool](repeating: false, count: Self.maxKeys)
        var letterClass = [Int?](repeating: nil, count: LexiconFormat.alphabetSize)
        for (index, key) in letters.enumerated() {
            let centre = frame.map(x: key.center.x, y: key.center.y, time: 0)
            keyCentres[index * 2] = Float(centre.x)
            keyCentres[index * 2 + 1] = Float(centre.y)
            mask[index] = true
            if let scalar = key.label.unicodeScalars.first, key.label.unicodeScalars.count == 1,
               ("a" ... "z").contains(scalar)
            {
                letterClass[Int(scalar.value - 97)] = index
            }
        }
        let afterPreprocess = ProcessInfo.processInfo.systemUptime

        let outputs: [Value]
        do {
            outputs = try module.forward(
                Tensor<Float>(features, shape: [1, 2, Self.pointCount]),
                Tensor<Float>(keyCentres, shape: [1, Self.maxKeys, 2]),
                Tensor<Bool>(mask, shape: [1, Self.maxKeys])
            )
        } catch {
            return nil
        }
        timing.preprocess = (afterPreprocess - start) * 1000
        timing.inference = (ProcessInfo.processInfo.systemUptime - afterPreprocess) * 1000

        guard let emissions: Tensor<Float> = outputs.first?.tensor(), emissions.shape.count == 3 else {
            return nil
        }
        let classes = emissions.shape[2]
        return Emissions(
            logProbs: emissions.scalars(), steps: emissions.shape[1], classes: classes,
            letterClass: letterClass, blankClass: classes - 1, features: features
        )
    }

    /// Per-step argmax, repeats merged, blank (the last class) dropped. Kept as a debugging
    /// aid: it shows what the encoder sees without the lexicon.
    static func greedyCTC(_ logProbs: [Float], steps: Int, classes: Int) -> [Int] {
        var result: [Int] = []
        var previous = -1
        for step in 0 ..< steps {
            let row = logProbs[(step * classes) ..< ((step + 1) * classes)]
            guard let best = row.indices.max(by: { row[$0] < row[$1] }) else { continue }
            let label = best - step * classes
            if label != previous, label != classes - 1 {
                result.append(label)
            }
            previous = label
        }
        return result
    }

    /// FUTO's preprocessing: resample to 60 Hz by time, then to 64 evenly spaced samples.
    static func resample(_ points: [SwipePoint]) -> [SwipePoint] {
        guard let first = points.first, let last = points.last else { return [] }
        var series = points
        let duration = (last.time - first.time) * 1000
        if duration > 1e-3 {
            let count = max(2, Int((duration / (1000.0 / 60.0)).rounded()) + 1)
            series = (0 ..< count).map { index in
                let time = first.time + (last.time - first.time) * Double(index) / Double(count - 1)
                return interpolate(points, at: time)
            }
        }
        return (0 ..< pointCount).map { index in
            let position = Double(series.count - 1) * Double(index) / Double(pointCount - 1)
            let lower = Int(position)
            let upper = min(lower + 1, series.count - 1)
            let fraction = position - Double(lower)
            return SwipePoint(
                x: series[lower].x + (series[upper].x - series[lower].x) * fraction,
                y: series[lower].y + (series[upper].y - series[lower].y) * fraction,
                time: 0
            )
        }
    }

    private static func interpolate(_ points: [SwipePoint], at time: Double) -> SwipePoint {
        guard let next = points.firstIndex(where: { $0.time >= time }) else { return points[points.count - 1] }
        guard next > 0 else { return points[0] }
        let lhs = points[next - 1]
        let rhs = points[next]
        let span = rhs.time - lhs.time
        let fraction = span > 0 ? (time - lhs.time) / span : 0
        return SwipePoint(x: lhs.x + (rhs.x - lhs.x) * fraction, y: lhs.y + (rhs.y - lhs.y) * fraction, time: time)
    }
}

/// Maps our key-area coordinates into the frame FUTO's encoder was trained on: the three
/// letter rows span y 0…1 (row centres at 1/6, 1/2, 5/6) and Q…P centres sit at x 0.05…0.95.
nonisolated struct LetterFrame {
    let originX: Double
    let xScale: Double
    let originY: Double
    let yScale: Double

    init?(keys: [SwipeKey]) {
        func centre(_ label: String) -> CGPoint? {
            keys.first { $0.label == label }?.center
        }
        guard let keyQ = centre("q"), let keyP = centre("p"), let keyZ = centre("z"),
              keyP.x > keyQ.x, keyZ.y > keyQ.y
        else { return nil }
        originX = keyQ.x
        xScale = 0.9 / (keyP.x - keyQ.x)
        originY = keyQ.y
        yScale = (2.0 / 3.0) / (keyZ.y - keyQ.y)
    }

    func map(x: Double, y: Double, time: Double) -> SwipePoint {
        SwipePoint(x: 0.05 + (x - originX) * xScale, y: 1.0 / 6.0 + (y - originY) * yScale, time: time)
    }
}
