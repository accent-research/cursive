import CoreML
import Foundation
import os

/// The swipe decoder: Cursive's encoder (`CoreMLSwipeEncoder`, trained in `training/` from
/// FUTO's public swipe data) turns the path into per-step letter probabilities,
/// `CTCBeamSearch` finds the lexicon words that fit them, and the n-gram context model
/// (`NGramModel`) reranks those by the words before the cursor. See `docs/design-notes.md`
/// and `docs/training-plan.md`.
///
/// Threads (item 19, 2026-11-18): decodes, previews and every change to the state they read
/// (learned and personal words, demotions, word pairs) run one at a time on `queue`, so live
/// previews can run off the main thread (`KeyboardView.requestPreview`) while the keyboard
/// keeps changing that state from the main thread. Reads from the main thread need no hop:
/// only the main thread starts changes, and it waits for them. Never call `decode`,
/// `preview` or a setter from `queue` itself. The encoder is used behind `encoderLock`.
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
        /// Each letter's key centre a–z in the same frame (nil: no such key).
        var letterCentres: [SwipeTemplate.Point?] = []
    }

    static let pointCount = 64
    static let maxKeys = 64
    /// Candidates kept from the search for reranking, and how many are returned.
    static let searchLimit = 16
    static let resultLimit = 5

    /// The encoder (CPU only: faster than the Neural Engine for this small model on the
    /// iPhone 14 Pro Max, and no Neural Engine compile after a reboot; 2026-11-13). Use it with
    /// `encoderLock` held.
    let encoder: CoreMLSwipeEncoder

    let encoderLock = NSLock()
    /// Serialises decoding with changes to the state it reads (see the type's comment).
    let queue = DispatchQueue(label: "net.willis936.cursive.swipe-decoder", qos: .userInteractive)
    /// Bumped by each `decode` before it queues: a preview running then stops at its next check
    /// instead of making the finished swipe wait (item 19: lift to text went 11 → 18 ms when
    /// the final decode waited for whole previews, 2026-11-18).
    private let decodeCount = OSAllocatedUnfairLock(initialState: 0)

    public let lexicon: Lexicon
    /// Ranks candidates by the words before them (sentence starts included), and makes the
    /// bar's next-word predictions. Nil: no context (the table wasn't built).
    public let contextModel: NGramModel?
    /// What the user has taught the keyboard (nil: no personalisation, e.g. learning off).
    public var learnedWords: LearnedWords? {
        get { storedLearnedWords }
        set { queue.sync { storedLearnedWords = newValue; rebuildLearnedLexicon() } }
    }

    private var storedLearnedWords: LearnedWords?

    /// Learned words the main lexicon lacks, searched alongside it.
    private(set) var learnedLexicon: Lexicon?

    /// The personal dictionary (see `PersonalDictionary`). Used whatever the learning
    /// settings: it's part of the dictionary, not learned from typing.
    public private(set) var personalWords: Set<String> = []
    /// Score taken off each word the user wants to see less of: `demotedPenalty` for
    /// manually demoted words (`LearnedWords.demoted`, applied in private mode too, a
    /// deliberate choice) and a graded penalty for rejected ones
    /// (`LearnedWords.rejectionPenalties`, only while learning is in use). Kept swipeable.
    public var demotionPenalties: [String: Double] {
        get { storedDemotionPenalties }
        set { queue.sync { storedDemotionPenalties = newValue } }
    }

    private var storedDemotionPenalties: [String: Double] = [:]
    /// The user's word pairs in use (empty unless Learn word pairs is on and learning is
    /// active), mixed into the context model's scores.
    public var phraseTable: PhraseTable {
        get { storedPhraseTable }
        set { queue.sync { storedPhraseTable = newValue } }
    }

    private var storedPhraseTable = PhraseTable.empty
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
    /// The last finished swipe's candidates and their scores without the context term (search,
    /// learned boosts and demotions, template), for pair decoding (`revisePair`).
    public internal(set) var lastSwipeScores: [String: Double] = [:]
    /// Rank with the template term (item 23). Off only to compare in tests.
    var usesTemplate = true

    /// TEMPORARY (swipe collection, `SwipeCollection`): keep `lastDetail` for each finished
    /// swipe. Off unless the collection is on.
    public var recordsDetail = false
    /// The last finished swipe's candidates with their score parts, timing and the live
    /// previews before it (nil unless `recordsDetail`).
    public private(set) var lastDetail: Detail?
    private var previewStats = PreviewStats()

    public struct PreviewStats: Sendable {
        public var count = 0
        public var totalMs = 0.0
        public var maxMs = 0.0
    }

    public struct Detail: Sendable {
        public var candidates: [SwipeCollection.Candidate]
        public var alpha: Double
        public var timing: Timing
        public var previews: PreviewStats
    }

    public init(encoder: CoreMLSwipeEncoder, lexicon: Lexicon, contextModel: NGramModel?) {
        self.encoder = encoder
        self.lexicon = lexicon
        self.contextModel = contextModel
        search = CTCBeamSearch(lexicon: lexicon, parameters: .encoderOnly)
    }

    public func decode(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        decodeCount.withLock { $0 += 1 }
        return queue.sync { run(path, keys: keys, context: context, recording: true) }
    }

    public func cancelPreviews() {
        decodeCount.withLock { $0 += 1 }
    }

    /// Gives way to a `decode` that arrives while it runs (returns nothing then).
    public func preview(_ path: SwipePath, keys: [SwipeKey], context: [String]) -> [String] {
        let start = decodeCount.withLock { $0 }
        let counter = decodeCount
        return queue.sync {
            run(path, keys: keys, context: context, recording: false) { counter.withLock { $0 } != start }
        }
    }

    /// `recording`: keep the swipe's timing (a finished swipe, not a preview).
    private func run(
        _ path: SwipePath, keys: [SwipeKey], context: [String], recording: Bool,
        isCancelled: (() -> Bool)? = nil
    ) -> [String] {
        let signpost = SwipeSignposts.begin()
        var timing = Timing(preprocess: 0, inference: 0, search: 0, context: 0)
        if recording {
            lastDetail = nil
            lastSwipeScores = [:]
        }
        if isCancelled?() == true {
            SwipeSignposts.end(signpost, timing: timing, encoder: "cancelled", context: "none")
            return []
        }
        guard let emissions = encode(path, keys: keys, timing: &timing) else {
            SwipeSignposts.end(signpost, timing: timing, encoder: "failed", context: "none")
            return []
        }

        // The n-gram model scores sentence starts too, so context is used whenever it's loaded.
        let useContext = contextModel != nil
        search.parameters = useContext ? .withContextModel : .encoderOnly
        search.parameters.doubleLetterPenalty = doubleLetterPenalty
        search.parameters.capitalizedPenalty = capitalizedPenalty

        let searchStart = ProcessInfo.processInfo.systemUptime
        var candidates = search.search(
            logProbs: emissions.logProbs, steps: emissions.steps, classes: emissions.classes,
            letterClass: emissions.letterClass, blankClass: emissions.blankClass, limit: Self.searchLimit,
            isCancelled: isCancelled
        )
        if isCancelled?() == true {
            SwipeSignposts.end(signpost, timing: timing, encoder: "cancelled", context: "none")
            return []
        }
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
        // The template term (item 23): how well the path follows each word's keys.
        var templates: [Double?] = Array(repeating: nil, count: candidates.count)
        if usesTemplate, !path.isTwoThumbs, let geometry = SwipeTemplate.Geometry(
            features: emissions.features,
            centres: emissions.letterCentres
        ) {
            for index in candidates.indices {
                if let term = geometry.term(for: candidates[index].spelling) {
                    templates[index] = term
                    candidates[index].score += term
                }
            }
        }
        let contextStart = ProcessInfo.processInfo.systemUptime
        timing.search = (contextStart - searchStart) * 1000

        let base = candidates.map(\.score)
        var contextTerms: [Double?] = Array(repeating: nil, count: candidates.count)
        if useContext, let contextModel, !candidates.isEmpty {
            let spellings = candidates.map(\.spelling)
            let scores = phraseTable.blend(
                contextModel.logProbabilities(of: spellings, after: context), of: spellings, after: context
            )
            for index in candidates.indices {
                let term = ContextScore.swipeScore(Double(scores[index]))
                contextTerms[index] = term
                candidates[index].score += search.parameters.alpha * term
            }
        }
        // Sorted with their score parts (a stable order for ties, as before).
        let order = candidates.indices.sorted { candidates[$0].score > candidates[$1].score }
        let parts = order.map { (base[$0], contextTerms[$0], templates[$0]) }
        candidates = order.map { candidates[$0] }
        timing.context = (ProcessInfo.processInfo.systemUptime - contextStart) * 1000
        if recording {
            lastTiming = timing
            // Everything but the context term, per spelling: what pair decoding rescores.
            var swipeScores: [String: Double] = [:]
            for (candidate, part) in zip(candidates, parts) where swipeScores[candidate.spelling] == nil {
                swipeScores[candidate.spelling] = part.0
            }
            lastSwipeScores = swipeScores
            if recordsDetail {
                lastDetail = Detail(
                    candidates: zip(candidates, parts).map { candidate, part in
                        SwipeCollection.Candidate(
                            word: candidate.spelling, frequency: Int(candidate.frequency),
                            keyLength: candidate.keyLength, ctc: candidate.ctcLogProb, base: part.0,
                            template: part.2, lm: part.1, score: candidate.score
                        )
                    },
                    alpha: useContext ? search.parameters.alpha : 0, timing: timing, previews: previewStats
                )
            }
            previewStats = PreviewStats()
        } else {
            previewStats.count += 1
            previewStats.totalMs += timing.total
            previewStats.maxMs = max(previewStats.maxMs, timing.total)
        }
        SwipeSignposts.end(signpost, timing: timing, encoder: "cursive", context: useContext ? "ngram" : "none")

        var seen = Set<String>()
        return Array(candidates.map(\.spelling).filter { seen.insert($0).inserted }.prefix(Self.resultLimit))
    }

    /// Replaces the personal dictionary's words and rebuilds its lexicon (a few thousand
    /// words at most: milliseconds). Call when the app has changed the list.
    public func setPersonalWords(_ words: [String]) {
        queue.sync { rebuildPersonalLexicon(words) }
    }

    private func rebuildPersonalLexicon(_ words: [String]) {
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
        queue.sync { rebuildLearnedLexicon() }
    }

    private func rebuildLearnedLexicon() {
        guard let learnedWords = storedLearnedWords else {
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
        var letterCentres = [SwipeTemplate.Point?](repeating: nil, count: LexiconFormat.alphabetSize)
        for (index, key) in letters.enumerated() {
            let centre = frame.map(x: key.center.x, y: key.center.y, time: 0)
            keyCentres[index * 2] = Float(centre.x)
            keyCentres[index * 2 + 1] = Float(centre.y)
            mask[index] = true
            if let scalar = key.label.unicodeScalars.first, key.label.unicodeScalars.count == 1,
               ("a" ... "z").contains(scalar)
            {
                letterClass[Int(scalar.value - 97)] = index
                letterCentres[Int(scalar.value - 97)] = SwipeTemplate.Point(x: centre.x, y: centre.y)
            }
        }
        let inputs = KeyInputs(centres: keyCentres, mask: mask, letterClass: letterClass)
        let afterPreprocess = ProcessInfo.processInfo.systemUptime

        let output = encoderLock.withLock { runEncoder(features, inputs) }
        timing.preprocess = (afterPreprocess - start) * 1000
        timing.inference = (ProcessInfo.processInfo.systemUptime - afterPreprocess) * 1000
        guard let output else { return nil }
        return Emissions(
            logProbs: output.logProbs, steps: output.steps, classes: output.classes,
            letterClass: letterClass, blankClass: output.classes - 1, features: features,
            letterCentres: letterCentres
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
