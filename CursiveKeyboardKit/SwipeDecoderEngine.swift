import CoreML
import Foundation
import os

/// The swipe decoder: Cursive's encoder (`CoreMLSwipeEncoder`, trained in `training/` from
/// FUTO's public swipe data) turns the path into per-step letter probabilities,
/// `CTCBeamSearch` finds the lexicon words that fit them, and the n-gram context model
/// (`ContextModel`: the n-gram table, blended with the neural model when it's bundled) reranks
/// those by the words before the cursor. See `docs/design-notes.md`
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
    /// Words a finished swipe returns: room for the bar to scroll to more than three (user,
    /// 2026-11-19). The search already finds `searchLimit`; this only keeps more of them.
    static let resultLimit = 12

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
    /// Swapped once the neural model has loaded (the n-gram table alone until then; 2026-11-25),
    /// so it's read under a lock.
    public var contextModel: (any ContextModel)? {
        get { contextLock.withLock { storedContextModel } }
        set { contextLock.withLock { storedContextModel = newValue } }
    }
    private let contextLock = NSLock()
    private var storedContextModel: (any ContextModel)?
    /// Context scores worked out ahead, off the main thread and the decoder's queue.
    private let prepareQueue = DispatchQueue(label: "net.willis936.cursive.context-prepare", qos: .userInitiated)

    /// Scores the next word after `context` in the background, so the swipe or typed word that
    /// follows finds them ready (the neural model's call, ~0.5 ms on the phone, cached).
    public func prepareContext(_ context: [String]) {
        prepareQueue.async { [weak self] in
            self?.contextModel?.prepare(after: context)
        }
    }

    /// Waits for context scores being worked out (tests).
    public func flushPreparedContext() {
        prepareQueue.sync {}
    }
    /// What the user has taught the keyboard (nil: no personalisation, e.g. learning off).
    /// Main thread only: the decoder reads its own copies (`queueLearnedCounts`, the learned
    /// lexicon), handed over in order on `queue` without the main thread waiting (item 19,
    /// 2026-11-19: waiting for a preview there made rare 15 ms stalls before a word went in,
    /// and the decoder read the live object while the main thread changed it).
    public var learnedWords: LearnedWords? {
        get { storedLearnedWords }
        set {
            storedLearnedWords = newValue
            refreshLearnedWords()
        }
    }

    var storedLearnedWords: LearnedWords?
    /// The learned counts the decoder boosts by (read on `queue` only).
    var queueLearnedCounts: [String: Int] = [:]

    /// Learned words the main lexicon lacks, searched alongside it (built on `queue`; read on
    /// either thread, so behind a lock).
    var learnedLexicon: Lexicon? {
        get { learnedLexiconLock.withLock { $0 } }
        set { learnedLexiconLock.withLock { $0 = newValue } }
    }

    private let learnedLexiconLock = OSAllocatedUnfairLock<Lexicon?>(initialState: nil)

    /// The personal dictionary (see `PersonalDictionary`). Used whatever the learning
    /// settings: it's part of the dictionary, not learned from typing.
    public internal(set) var personalWords: Set<String> = []
    /// Score taken off each word the user wants to see less of: `demotedPenalty` for
    /// manually demoted words (`LearnedWords.demoted`, applied in private mode too, a
    /// deliberate choice) and a graded penalty for rejected ones
    /// (`LearnedWords.rejectionPenalties`, only while learning is in use). Kept swipeable.
    /// Main thread; the decoder's copy is `queueDemotionPenalties`.
    public var demotionPenalties: [String: Double] {
        get { storedDemotionPenalties }
        set {
            storedDemotionPenalties = newValue
            queue.async { [self] in queueDemotionPenalties = newValue }
        }
    }

    private var storedDemotionPenalties: [String: Double] = [:]
    var queueDemotionPenalties: [String: Double] = [:]
    /// The user's word pairs in use (empty unless Learn word pairs is on and learning is
    /// active), mixed into the context model's scores. Locked so `barWork` can read it off main.
    public var phraseTable: PhraseTable {
        get { phraseTableLock.withLock { $0 } }
        set {
            phraseTableLock.withLock { $0 = newValue }
            queue.async { [self] in queuePhraseTable = newValue }
        }
    }

    private let phraseTableLock = OSAllocatedUnfairLock<PhraseTable>(initialState: .empty)
    var queuePhraseTable = PhraseTable.empty
    /// Marginal unigram table built from active learned words and the personal dictionary.
    public internal(set) var unigramTable: UserUnigramTable {
        get { unigramTableLock.withLock { $0 } }
        set { unigramTableLock.withLock { $0 = newValue } }
    }

    private let unigramTableLock = OSAllocatedUnfairLock<UserUnigramTable>(initialState: .empty)
    var queueUnigramTable = UserUnigramTable.empty
    /// Ephemeral RAM-only words and pairs from the current field's session (`SessionCache`).
    public var sessionCache: SessionCache {
        get { sessionCacheLock.withLock { $0 } }
        set {
            sessionCacheLock.withLock { $0 = newValue }
            refreshSessionLexicon(newValue)
        }
    }

    private let sessionCacheLock = OSAllocatedUnfairLock<SessionCache>(initialState: .empty)
    var queueSessionCache = SessionCache.empty
    /// Sorted OOV spellings currently built into `sessionLexicon` (read/written on `queue` only).
    var sessionLexiconSpellings: [String] = []
    var sessionLexicon: Lexicon? {
        get { sessionLexiconLock.withLock { $0 } }
        set { sessionLexiconLock.withLock { $0 = newValue } }
    }

    private let sessionLexiconLock = OSAllocatedUnfairLock<Lexicon?>(initialState: nil)
    private let supplementaryLexiconLock = OSAllocatedUnfairLock<Lexicon?>(initialState: nil)
    private let packLexiconsLock = OSAllocatedUnfairLock<[Lexicon]>(initialState: [])
    var packLexicons: [Lexicon] {
        get { packLexiconsLock.withLock { $0 } }
        set { packLexiconsLock.withLock { $0 = newValue } }
    }
    var supplementaryLexicon: Lexicon? {
        get { supplementaryLexiconLock.withLock { $0 } }
        set { supplementaryLexiconLock.withLock { $0 = newValue } }
    }
    /// About a factor of 20 in likelihood: a demoted word still wins when the swipe clearly
    /// spells it, but loses close calls.
    public static let demotedPenalty = 3.0
    var personalLexicon: Lexicon?

    /// Dictionaries of permanently known words (main, enabled dictionary packs, personal,
    /// supplementary, and learned words past `newWordThreshold`), used to tell permanent
    /// words apart from unlearned spellings.
    public var permanentLexicons: [Lexicon] {
        [lexicon] + packLexicons + [personalLexicon, supplementaryLexicon, learnedLexicon].compactMap(\.self)
    }

    /// The dictionaries tap-typing suggestions and corrections search: the permanent ones plus
    /// the current field's ephemeral session words.
    public var lexiconsForTyping: [Lexicon] {
        permanentLexicons + [sessionLexicon].compactMap(\.self)
    }

    /// The extra lexicons a swipe is searched in, next to the main one.
    private var extraLexicons: [Lexicon] {
        packLexicons + [personalLexicon, supplementaryLexicon, learnedLexicon, sessionLexicon].compactMap(\.self)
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

    public init(encoder: CoreMLSwipeEncoder, lexicon: Lexicon, contextModel: (any ContextModel)?) {
        self.encoder = encoder
        self.lexicon = lexicon
        storedContextModel = contextModel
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
        guard var candidates = searchCandidates(emissions, isCancelled: isCancelled) else {
            SwipeSignposts.end(signpost, timing: timing, encoder: "cancelled", context: "none")
            return []
        }
        // The template term (item 23): how well the path follows each word's keys.
        addTemplateTerms(to: &candidates, path: path, emissions: emissions)
        let contextStart = ProcessInfo.processInfo.systemUptime
        timing.search = (contextStart - searchStart) * 1000

        let base = candidates.map(\.score)
        if useContext {
            addContextTerms(to: &candidates, context: context)
        }
        // Sorted with their scores before the context term (a stable order for ties, as before).
        let order = candidates.indices.sorted { candidates[$0].score > candidates[$1].score }
        let bases = order.map { base[$0] }
        candidates = order.map { candidates[$0] }
        timing.context = (ProcessInfo.processInfo.systemUptime - contextStart) * 1000
        if recording {
            record(candidates, bases: bases, timing: timing)
        }
        SwipeSignposts.end(signpost, timing: timing, encoder: "cursive", context: useContext ? "ngram" : "none")

        var seen = Set<String>()
        return Array(candidates.map(\.spelling).filter { seen.insert($0).inserted }.prefix(Self.resultLimit))
    }

    /// The dictionary search, the extra word lists' searches and the user's own adjustments,
    /// best first; nil when cancelled.
    private func searchCandidates(_ emissions: Emissions, isCancelled: (() -> Bool)?) -> [CTCBeamSearch.Candidate]? {
        let output = EncoderOutput(logProbs: emissions.logProbs, steps: emissions.steps, classes: emissions.classes)
        var candidates = search.search(
            output, letterClass: emissions.letterClass, blankClass: emissions.blankClass, limit: Self.searchLimit,
            isCancelled: isCancelled
        )
        if isCancelled?() == true {
            return nil
        }
        for extra in extraLexicons {
            let extraSearch = CTCBeamSearch(lexicon: extra, parameters: search.parameters)
            candidates += extraSearch.search(
                output, letterClass: emissions.letterClass, blankClass: emissions.blankClass, limit: Self.searchLimit
            )
        }
        applyPersonalAdjustments(to: &candidates)
        candidates.sort { $0.score > $1.score }
        return Array(candidates.prefix(Self.searchLimit))
    }

    /// Adds the template term to each candidate's score; returns the terms (nil where none).
    private func addTemplateTerms(
        to candidates: inout [CTCBeamSearch.Candidate], path: SwipePath, emissions: Emissions
    ) {
        guard usesTemplate, !path.isTwoThumbs,
              let geometry = SwipeTemplate.Geometry(features: emissions.features, centres: emissions.letterCentres)
        else { return }
        for index in candidates.indices {
            if let term = geometry.term(for: candidates[index].spelling) {
                candidates[index].score += term
            }
        }
    }

    /// Adds the context model's term (blended with the user's unigram and pair tables) to each
    /// candidate's score.
    private func addContextTerms(to candidates: inout [CTCBeamSearch.Candidate], context: [String]) {
        guard let contextModel, !candidates.isEmpty else { return }
        let spellings = candidates.map(\.spelling)
        let scores = Self.blendPersonalContext(
            model: contextModel, unigrams: queueUnigramTable, phrases: queuePhraseTable,
            session: queueSessionCache, candidates: spellings, after: context
        )
        for index in candidates.indices {
            candidates[index].score += search.parameters.alpha * ContextScore.swipeScore(Double(scores[index]))
        }
    }

    /// A finished swipe's timing and its scores without the context term, for pair decoding.
    private func record(_ candidates: [CTCBeamSearch.Candidate], bases: [Double], timing: Timing) {
        lastTiming = timing
        var swipeScores: [String: Double] = [:]
        for (candidate, base) in zip(candidates, bases) where swipeScores[candidate.spelling] == nil {
            swipeScores[candidate.spelling] = base
        }
        lastSwipeScores = swipeScores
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
