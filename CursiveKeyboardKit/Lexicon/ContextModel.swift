import CoreML
import Foundation

/// What the keyboard asks of a context model: log P(word | the sentence so far) for candidates,
/// and the likeliest next words. The n-gram table (`NGramModel`) is one; from 0.5 the keyboard uses
/// it blended with a small neural model (`BlendedContextModel`; `docs/training-plan.md` → Neural
/// context model for 0.5).
public protocol ContextModel: AnyObject, Sendable {
    /// One score per candidate (lowercase or not; the model folds case), after `context` (the
    /// sentence's words before the cursor; empty at a sentence start).
    func logProbabilities(of candidates: [String], after context: [String]) -> [Float]
    /// Nil where the model can't use the context.
    func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]?
    func predictions(after context: [String], limit: Int) -> [String]
    /// Likeliest sentence-start words (`<s>`), or empty when unavailable.
    func sentenceStartPredictions(limit: Int) -> [String]
    /// Normalized background unigram log-probability per candidate, or nil where unknown to the
    /// background vocabulary (used by `UserUnigramTable` marginal adaptation).
    func unigramLogProbabilities(of candidates: [String]) -> [Float?]
    /// Fast upper bound and fallback for `contextualLogProbabilities(of: [word], after: context)?.first`,
    /// avoiding a neural forward pass when the model blends an n-gram table with a neural scorer.
    /// Nil when no cheaper upper bound is available.
    func fastUpperBoundLogProbability(of word: String, after context: [String]) -> (upper: Float, fallback: Float)?
    /// Sentence-end log-probability log P(end | context), or nil when unavailable.
    func endOfSentenceLogProbability(after context: [String]) -> Float?
    /// Does the costly part for `context` ahead of time, so the next swipe or typed word after
    /// it finds its scores ready (off the main thread; 2026-11-25). Nothing for the n-gram table.
    func prepare(after context: [String])
    /// Releases the model's cached scores (the keyboard's idle memory; see `endSession`).
    func clearCache()
}

public extension ContextModel {
    func sentenceStartPredictions(limit _: Int) -> [String] { [] }

    func unigramLogProbabilities(of candidates: [String]) -> [Float?] {
        candidates.map { _ in nil }
    }

    func fastUpperBoundLogProbability(of _: String, after _: [String]) -> (upper: Float, fallback: Float)? {
        nil
    }

    func endOfSentenceLogProbability(after _: [String]) -> Float? {
        nil
    }

    func prepare(after _: [String]) {}

    func clearCache() {}
}

extension NGramModel: ContextModel {}

/// The neural context model (Core ML, CPU only, like the swipe encoder): the next word's
/// log-probabilities over its own vocabulary (`vocab.txt` beside the model, the order of its
/// output; ids 0–2 are <pad>, <s> and <unk>), given the current sentence right-aligned in its
/// 16-word window. One call per context, cached: a swipe's candidates, autocorrect's readings
/// and the pair checks after the same words share it.
public final nonisolated class NeuralContextModel: @unchecked Sendable {
    static let pad: Int32 = 0, start: Int32 = 1, unknown: Int32 = 2

    private let model: MLModel
    let vocab: ContextVocab
    private let window: Int
    private let tokens: MLMultiArray
    private let lock = NSLock()
    private var cache: [[Int32]: [Float]] = [:]
    private var order: [[Int32]] = []
    private static let cacheSize = 12

    /// `compiledModelURL`: the `.mlmodelc`; `vocabularyURL`: its word list, one per line (or a
    /// packed `.cvoc` beside it, same words). Nil if either is missing or doesn't load.
    public init?(compiledModelURL url: URL, vocabularyURL: URL, window: Int = 16) {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        guard let model = try? MLModel(contentsOf: url, configuration: configuration),
              let tokens = try? MLMultiArray(shape: [1, NSNumber(value: window)], dataType: .int32),
              let vocab = Self.vocabulary(at: vocabularyURL)
        else { return nil }
        self.model = model
        self.vocab = vocab
        self.window = window
        self.tokens = tokens
    }

    /// The packed `.cvoc` beside `vocabularyURL` when it's there, else the text word list.
    private static func vocabulary(at url: URL) -> ContextVocab? {
        let packed = url.deletingPathExtension().appendingPathExtension("cvoc")
        if FileManager.default.fileExists(atPath: packed.path), let vocab = ContextVocab(contentsOf: packed) {
            return vocab
        }
        return ContextVocab(contentsOf: url)
    }

    func id(of word: String) -> Int32? {
        vocab.id(of: word)
    }

    /// log P(word | context) for each word, nil for words outside the vocabulary; nil overall if
    /// the model failed.
    public func logProbabilities(of words: [String], after context: [String]) -> [Float?]? {
        guard let distribution = distribution(after: context) else { return nil }
        return words.map { word in id(of: word).map { distribution[Int($0)] } }
    }

    /// log P(sentence ends | context) when exported with `end_token` (stored in slot `<s>`).
    public func endOfSentenceLogProbability(after context: [String]) -> Float? {
        guard !context.isEmpty, let distribution = distribution(after: context),
              distribution.count > Int(Self.start)
        else { return nil }
        let score = distribution[Int(Self.start)]
        return score > -50 ? score : nil
    }

    /// The likeliest next words from the neural vocabulary after a non-empty `context`.
    public func predictions(after context: [String], limit: Int) -> [String] {
        guard limit > 0, !context.isEmpty, let distribution = distribution(after: context) else { return [] }
        let startSlot = vocab.firstWordIndex
        let end = min(distribution.count, vocab.count)
        guard end > startSlot else { return [] }
        var top: [(id: Int, score: Float)] = []
        top.reserveCapacity(limit + 1)
        var cutoff = -Float.infinity
        for index in startSlot ..< end where distribution[index] > cutoff && !vocab.isEmptyWord(at: index) {
            let score = distribution[index]
            let slot = top.firstIndex { $0.score < score } ?? top.count
            top.insert((index, score), at: slot)
            if top.count > limit {
                top.removeLast()
            }
            if top.count == limit {
                cutoff = top[limit - 1].score
            }
        }
        return top.map { vocab.word(at: $0.id) }
    }

    /// The next word's log-probabilities after `context`, from the cache or one Core ML call.
    func distribution(after context: [String]) -> [Float]? {
        var sentence = [Self.start] + context.enumerated().map { index, word in
            vocab.tokenID(of: word, isSentenceStart: index == 0 && context.count < window)
        }
        sentence = Array(sentence.suffix(window))
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[sentence] {
            return cached
        }
        let offset = window - sentence.count
        for slot in 0 ..< window {
            tokens[slot] = NSNumber(value: slot < offset ? Self.pad : sentence[slot - offset])
        }
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["tokens": MLFeatureValue(multiArray: tokens)]),
              let output = try? model.prediction(from: input),
              let values = output.featureValue(for: "log_probs")?.multiArrayValue
        else { return nil }
        let distribution = Self.readFloats(from: values)
        cache[sentence] = distribution
        order.append(sentence)
        if order.count > Self.cacheSize {
            cache[order.removeFirst()] = nil
        }
        return distribution
    }

    /// Reads an `MLMultiArray` into a contiguous `[Float]` safely across float32, float16,
    /// double, and non-contiguous (strided) layouts.
    static func readFloats(from array: MLMultiArray) -> [Float] {
        let count = array.count
        guard count > 0 else { return [] }
        if isContiguousRowMajor(array) {
            switch array.dataType {
            case .float32:
                return array.withUnsafeBufferPointer(ofType: Float.self) { Array($0.prefix(count)) }
            case .float16:
                return array.withUnsafeBufferPointer(ofType: Float16.self) { buffer in
                    (0 ..< count).map { Float(buffer[$0]) }
                }
            case .double:
                return array.withUnsafeBufferPointer(ofType: Double.self) { buffer in
                    (0 ..< count).map { Float(buffer[$0]) }
                }
            default:
                break
            }
        }
        return readStridedFloats(from: array)
    }

    private static func isContiguousRowMajor(_ array: MLMultiArray) -> Bool {
        let shape = array.shape
        let strides = array.strides
        guard shape.count == strides.count else { return false }
        var expected = 1
        for axis in stride(from: shape.count - 1, through: 0, by: -1) {
            let dim = shape[axis].intValue
            if dim > 1, strides[axis].intValue != expected {
                return false
            }
            expected *= dim
        }
        return true
    }

    private static func readStridedFloats(from array: MLMultiArray) -> [Float] {
        let dims = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        let count = array.count
        var result = [Float](repeating: 0, count: count)
        var coords = [Int](repeating: 0, count: dims.count)
        let pointer = array.dataPointer
        for outputIndex in 0 ..< count {
            var offset = 0
            for axis in 0 ..< dims.count {
                offset += coords[axis] * strides[axis]
            }
            switch array.dataType {
            case .float32:
                result[outputIndex] = pointer.assumingMemoryBound(to: Float.self)[offset]
            case .float16:
                result[outputIndex] = Float(pointer.assumingMemoryBound(to: Float16.self)[offset])
            case .double:
                result[outputIndex] = Float(pointer.assumingMemoryBound(to: Double.self)[offset])
            default:
                result[outputIndex] = array[outputIndex].floatValue
            }
            for axis in stride(from: dims.count - 1, through: 0, by: -1) {
                coords[axis] += 1
                if coords[axis] < dims[axis] { break }
                coords[axis] = 0
            }
        }
        return result
    }

    /// Releases the cached distributions (up to eight full-vocabulary rows, ~1 MB), so an
    /// idle keyboard doesn't hold them (a memory warning, or the session ending).
    public func clearCache() {
        lock.lock()
        defer { lock.unlock() }
        cache = [:]
        order = []
    }
}

/// A source of next-word scores that can fail per word (outside its vocabulary): the neural
/// model, or a stand-in in tests.
public protocol NextWordScorer: AnyObject, Sendable {
    func logProbabilities(of words: [String], after context: [String]) -> [Float?]?
    func predictions(after context: [String], limit: Int) -> [String]
    /// Likeliest sentence-start words (`<s>`), or empty when unavailable.
    func sentenceStartPredictions(limit: Int) -> [String]
    /// log P(sentence ends | context), or nil when the scorer lacks sentence-end probabilities.
    func endOfSentenceLogProbability(after context: [String]) -> Float?
    /// Releases the scorer's cached scores (the keyboard's idle memory).
    func clearCache()
}

public extension NextWordScorer {
    func predictions(after _: [String], limit _: Int) -> [String] { [] }

    func sentenceStartPredictions(limit _: Int) -> [String] { [] }

    func endOfSentenceLogProbability(after _: [String]) -> Float? { nil }

    func clearCache() {}
}

extension NeuralContextModel: NextWordScorer {}

/// The n-gram table blended log-linearly with a second, neural scorer: (1 − weight) · n-gram +
/// weight · neural (floored), the n-gram score alone for words the neural model doesn't know.
/// Measured with FUTO's model as a yardstick (2026-11-24, `docs/decisions.md`): ranking near misses
/// 79.0 → 82.9 %, swipes +0.1 point, autocorrect about +1 point of typos fixed at equal harm.
public final nonisolated class BlendedContextModel: ContextModel, @unchecked Sendable {
    public let ngram: NGramModel
    public let neural: any NextWordScorer
    public let weight: Float
    static let floor: Float = -14
    /// Candidates drawn from each model before reranking with the blend (2026-11-28: 16 from each
    /// reaches the full-vocabulary blend's top-3 on Enron, Taskmaster and Tatoeba).
    static let predictionPool = 16

    public init(ngram: NGramModel, neural: any NextWordScorer, weight: Float) {
        self.ngram = ngram
        self.neural = neural
        self.weight = weight
    }

    public func logProbabilities(of candidates: [String], after context: [String]) -> [Float] {
        let base = ngram.logProbabilities(of: candidates, after: context)
        guard let other = neural.logProbabilities(of: candidates, after: context) else { return base }
        return zip(base, other).map { ngram, neural in
            neural.map { (1 - weight) * ngram + weight * max($0, Self.floor) } ?? ngram
        }
    }

    public func contextualLogProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        logProbabilities(of: candidates, after: context)
    }

    public func unigramLogProbabilities(of candidates: [String]) -> [Float?] {
        ngram.unigramLogProbabilities(of: candidates)
    }

    public func fastUpperBoundLogProbability(
        of word: String, after context: [String]
    ) -> (upper: Float, fallback: Float)? {
        let ngramScore = ngram.logProbabilities(of: [word], after: context)[0]
        // Neural log-probabilities are <= 0, so the blended score is bounded above by
        // max(ngramScore, (1 - weight) * ngramScore).
        let upper = max(ngramScore, (1 - weight) * ngramScore)
        return (upper: upper, fallback: ngramScore)
    }

    public func endOfSentenceLogProbability(after context: [String]) -> Float? {
        neural.endOfSentenceLogProbability(after: context)
    }

    public func predictions(after context: [String], limit: Int) -> [String] {
        guard limit > 0, !context.isEmpty else { return [] }
        let poolLimit = max(limit * 4, Self.predictionPool)
        let fromNGram = ngram.predictions(after: context, limit: poolLimit)
        let fromNeural = neural.predictions(after: context, limit: poolLimit).map(preferredSpelling)
        var seen = Set<String>()
        let pool = (fromNGram + fromNeural).filter { seen.insert($0.lowercased()).inserted }
        guard !pool.isEmpty else { return [] }
        let scores = logProbabilities(of: pool, after: context)
        let ranked = pool.indices.sorted { lhs, rhs in
            scores[lhs] != scores[rhs] ? scores[lhs] > scores[rhs] : lhs < rhs
        }
        return Array(ranked.prefix(limit).map { pool[$0] })
    }

    func preferredSpelling(_ word: String) -> String {
        guard let lexicon = ngram.lexicon, let index = lexicon.entryIndex(ofLowercased: word),
              let spelling = lexicon.spelling(atEntry: index)
        else { return word }
        return spelling
    }

    /// The neural model's one call for `context`, into its cache.
    public func prepare(after context: [String]) {
        _ = neural.logProbabilities(of: [], after: context)
    }

    /// The neural model's cache goes too (the n-gram table holds none).
    public func clearCache() {
        neural.clearCache()
    }
}
