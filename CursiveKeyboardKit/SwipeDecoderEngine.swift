import CoreML
import Foundation

/// The swipe decoder: Cursive's encoder (`CoreMLSwipeEncoder`, trained in `training/` from
/// FUTO's public swipe data) turns the path into per-step letter probabilities,
/// `CTCBeamSearch` finds the lexicon words that fit them, and the n-gram context model
/// (`NGramModel`) reranks those by the words before the cursor. See `docs/design-notes.md`
/// and `docs/training-plan.md`.
///
/// Not thread-safe: call `decode` from one thread only, which today is the main thread via
/// `KeyboardView`. The one exception is `reencode`, for training in the background: every
/// use of the encoder is behind `encoderLock`.
public final nonisolated class SwipeDecoderEngine: SwipeDecoder, @unchecked Sendable {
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
    }

    static let pointCount = 64
    static let maxKeys = 64
    /// Candidates kept from the search for reranking, and how many are returned.
    static let searchLimit = 16
    static let resultLimit = 5

    /// The encoder; swapped under `encoderLock` (`replaceEncoder`) when the compute-unit setting
    /// changes. Read it with the lock held.
    var encoder: CoreMLSwipeEncoder

    /// The same model loaded for other compute units (`KeyboardSettings.neuralEngineEnabled`).
    public func replaceEncoder(_ new: CoreMLSwipeEncoder) {
        encoderLock.withLock { encoder = new }
    }

    /// The current encoder's compute units.
    public var encoderComputeUnits: MLComputeUnits {
        encoderLock.withLock { encoder.computeUnits }
    }
    let encoderLock = NSLock()
    /// The encoder's key inputs from the last swipe (layout-dependent, so the same until the
    /// layout changes), for `reencode`. Guarded by `encoderLock`.
    var keyInputs: KeyInputs?

    public let lexicon: Lexicon
    /// Ranks candidates by the words before them (sentence starts included), and makes the
    /// bar's next-word predictions. Nil: no context (the table wasn't built).
    public let contextModel: NGramModel?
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
    /// The ranking weights "Adapt to my swiping" fitted to this user (nil: the defaults). Only
    /// set while learning is in use.
    public var personalWeights: SwipeTuner.Result?
    /// Step 2: where this user's swipes pass relative to the keys, taken out of new swipes
    /// before the encoder reads them (nil: none). Only set while learning is in use.
    public var touchCalibration: TouchCalibration? {
        get { encoderLock.withLock { calibration } }
        set { encoderLock.withLock { calibration = newValue } }
    }

    var calibration: TouchCalibration?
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

    public init(encoder: CoreMLSwipeEncoder, lexicon: Lexicon, contextModel: NGramModel?) {
        self.encoder = encoder
        self.lexicon = lexicon
        self.contextModel = contextModel
        search = CTCBeamSearch(lexicon: lexicon, parameters: .encoderOnly)
    }

    public func decode(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        run(path, keys: keys, context: context, recording: true)
    }

    public func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        run(path, keys: keys, context: context, recording: false)
    }

    /// `recording`: keep the swipe's sample and timing (a finished swipe, not a preview).
    private func run(_ path: SwipePath, keys: [SwipeKey], context: [String], recording: Bool) -> [String] {
        let recordsSamples = recording && recordsSamples
        let signpost = SwipeSignposts.begin()
        var timing = Timing(preprocess: 0, inference: 0, search: 0, context: 0)
        guard let emissions = encode(path, keys: keys, timing: &timing) else {
            SwipeSignposts.end(signpost, timing: timing, encoder: "failed", context: "none")
            return []
        }
        let sampleEmissions = recordsSamples ? emissions.lettersAndBlank : []

        // The n-gram model scores sentence starts too, so context is used whenever it's loaded.
        let useContext = contextModel != nil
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
        applyPersonalAdjustments(to: &candidates)
        candidates.sort { $0.score > $1.score }
        candidates = Array(candidates.prefix(Self.searchLimit))
        let contextStart = ProcessInfo.processInfo.systemUptime
        timing.search = (contextStart - searchStart) * 1000

        var sampleCandidates = recordsSamples ? candidates.map { sampleCandidate($0) } : []
        if useContext, let contextModel, !candidates.isEmpty {
            let scores = contextModel.logProbabilities(of: candidates.map(\.spelling), after: context)
            for index in candidates.indices {
                candidates[index].score += search.parameters.alpha * ContextScore.swipeScore(Double(scores[index]))
                if recordsSamples {
                    sampleCandidates[index].contextLogProb = Double(scores[index])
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
        if recording {
            lastTiming = timing
        }
        SwipeSignposts.end(signpost, timing: timing, encoder: "cursive", context: useContext ? "ngram" : "none")
        if recording {
            lastSample = recordsSamples
                ? sample(sampleCandidates, usedContext: useContext, emissions: emissions, letters: sampleEmissions) : nil
        }

        var seen = Set<String>()
        return Array(candidates.map(\.spelling).filter { seen.insert($0).inserted }.prefix(Self.resultLimit))
    }

    /// Replaces the personal dictionary's words and rebuilds its lexicon (a few thousand
    /// words at most: milliseconds). Call when the app has changed the list.
    public func setPersonalWords(_ words: [String]) {
        personalWords = Set(words)
        // Words the main lexicon already has are boosted there (`boostUses`); searching them
        // twice filled candidate slots with duplicates (device data, 2026-11-11).
        let missing = words.filter { !LearnedWords.isKnown($0, in: lexicon) }
        personalLexicon = missing.isEmpty ? nil : (try? LexiconBuilder.build(
            missing.map { LexiconBuilder.Word(spelling: $0, count: 1) },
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
        // The letters only: the encoder knows nothing of punctuation keys (Dvorak's ' , .).
        let letters = keys.filter { $0.label.count == 1 && ("a" ... "z").contains($0.label) }
            .sorted { $0.label < $1.label }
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
        var letterCentres = [SIMD2<Double>?](repeating: nil, count: LexiconFormat.alphabetSize)
        for (letter, cls) in letterClass.enumerated() {
            if let cls {
                letterCentres[letter] = SIMD2(Double(keyCentres[cls * 2]), Double(keyCentres[cls * 2 + 1]))
            }
        }
        let inputs = KeyInputs(centres: keyCentres, mask: mask, letterClass: letterClass, letterCentres: letterCentres)
        let afterPreprocess = ProcessInfo.processInfo.systemUptime

        let output = encoderLock.withLock {
            keyInputs = inputs
            let input = calibration?.apply(to: features, keyCentres: letterCentres) ?? features
            return runEncoder(input, inputs)
        }
        timing.preprocess = (afterPreprocess - start) * 1000
        timing.inference = (ProcessInfo.processInfo.systemUptime - afterPreprocess) * 1000
        guard let output else { return nil }
        return Emissions(
            logProbs: output.logProbs, steps: output.steps, classes: output.classes,
            letterClass: letterClass, blankClass: output.classes - 1, features: features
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

/// Maps our key-area coordinates into the frame FUTO's encoder was trained on, by matching the
/// letter keys' centres. QWERTY-shaped layouts: the three letter rows span y 1/6…5/6 and the
/// widest row's end keys sit at x 0.05…0.95 (FUTO's `qwerty.json`). The five-row grid
/// (KASROZ, ClearFlow): columns at x 0.1875…0.8125 and rows at y 0.1…0.9, as in their
/// `kasroz.json`. x and y are scaled separately, so a narrower or taller keyboard reads the same.
nonisolated struct LetterFrame {
    let originX: Double
    let xScale: Double
    let originY: Double
    let yScale: Double
    let target: (minX: Double, minY: Double)

    init?(keys: [SwipeKey]) {
        let centres = keys.filter { $0.label.count == 1 && ("a" ... "z").contains($0.label) }.map(\.center)
        guard let minX = centres.map(\.x).min(), let maxX = centres.map(\.x).max(),
              let minY = centres.map(\.y).min(), let maxY = centres.map(\.y).max(),
              maxX > minX, maxY > minY
        else { return nil }
        let rows = Set(centres.map { ($0.y * 1000).rounded() }).count
        let target = rows >= 5
            ? (minX: 0.1875, maxX: 0.8125, minY: 0.1, maxY: 0.9)
            : (minX: 0.05, maxX: 0.95, minY: 1.0 / 6.0, maxY: 5.0 / 6.0)
        originX = Double(minX)
        xScale = (target.maxX - target.minX) / Double(maxX - minX)
        originY = Double(minY)
        yScale = (target.maxY - target.minY) / Double(maxY - minY)
        self.target = (target.minX, target.minY)
    }

    func map(x: Double, y: Double, time: Double) -> SwipePoint {
        SwipePoint(x: target.minX + (x - originX) * xScale, y: target.minY + (y - originY) * yScale, time: time)
    }
}
