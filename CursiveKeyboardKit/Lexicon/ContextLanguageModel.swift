import Accelerate
import ExecuTorch
import Foundation

/// FUTO Swipe's context language model (`chosen_planarian`, FUTO Model Weights License 1.0):
/// given the words before the cursor, how likely each candidate is as the next word. Used to
/// rerank swipe candidates (its/it's, were/we're) and, later, for next-word suggestions.
///
/// Interface (undocumented by FUTO; found by probing the exported program, 2026-11-10):
/// - `forward(tokens [1,16] int64, hashes [1,16,2] int64) → [1,16,16]`: a causal model over
///   the last 16 tokens, right-aligned, 0 = padding. Token id = line in `vocab.txt` + 1. The
///   hash input only matters for out-of-vocabulary tokens; we don't know FUTO's hash, so
///   the context starts after the last unknown word.
/// - `get_embeddings() → [E (32768×16), b (32768), …]`: the next-word logit of token id i is
///   h · E[i] + b[i], with h the output at the last position.
/// Candidates outside the 32,767-word vocabulary get `unknownLogProb`.
///
/// Not thread-safe (ExecuTorch's `Module` isn't): use from one thread.
public final nonisolated class ContextLanguageModel: @unchecked Sendable {
    static let contextLength = 16
    static let dimension = 16

    /// Log probability for candidates the model has no token for.
    var unknownLogProb: Float = -12

    private let module: Module
    private let ids: [String: Int]
    private let embeddings: [Float] // vocabSize × dimension
    private let biases: [Float]
    private let vocabSize: Int
    private var cache: (context: [Int], logProbs: [Float])?

    public init?(modelPath: String, vocabularyPath: String) {
        guard let text = try? String(contentsOfFile: vocabularyPath, encoding: .utf8) else { return nil }
        let module = Module(filePath: modelPath, loadMode: .mmap)
        guard (try? module.load("forward")) != nil,
              let tables = try? module.execute("get_embeddings", []),
              tables.count >= 2,
              let embeddingTensor: Tensor<Float> = tables[0].tensor(),
              let biasTensor: Tensor<Float> = tables[1].tensor()
        else { return nil }
        let embeddings = embeddingTensor.scalars()
        let biases = biasTensor.scalars()
        guard biases.count > 1, embeddings.count == biases.count * Self.dimension else { return nil }

        var ids: [String: Int] = [:]
        for (line, word) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let id = line + 1
            guard id < biases.count, !word.isEmpty else { continue }
            let word = String(word)
            if ids[word] == nil {
                ids[word] = id
            }
        }
        self.module = module
        self.ids = ids
        self.embeddings = embeddings
        self.biases = biases
        vocabSize = biases.count
    }

    /// The token id for a word: exact, else lowercased, else capitalised.
    func id(for word: String) -> Int? {
        if let id = ids[word] {
            return id
        }
        let lower = word.lowercased()
        if let id = ids[lower] {
            return id
        }
        return ids[lower.prefix(1).uppercased() + lower.dropFirst()]
    }

    /// log P(word | context) for each candidate.
    public func logProbabilities(of candidates: [String], after context: [String]) -> [Float]? {
        guard let logProbs = nextWordLogProbs(tokens: tokens(for: context)) else { return nil }
        return candidates.map { word in id(for: word).map { logProbs[$0] } ?? unknownLogProb }
    }

    /// Token ids for the context. Only words after the last one the model doesn't know are
    /// used: without FUTO's hash for unknown words, a gap mid-sentence confuses it more than
    /// a shorter context does.
    func tokens(for context: [String]) -> [Int] {
        var tokens: [Int] = []
        for word in context.suffix(Self.contextLength) {
            if let id = id(for: word) {
                tokens.append(id)
            } else {
                tokens.removeAll()
            }
        }
        return tokens
    }

    /// The most likely next words (for suggestions).
    public func predictions(after context: [String], limit: Int) -> [String] {
        guard let logProbs = nextWordLogProbs(tokens: tokens(for: context)) else { return [] }
        var words = [String](repeating: "", count: vocabSize)
        for (word, id) in ids where words[id].isEmpty {
            words[id] = word
        }
        return logProbs.indices.dropFirst()
            .sorted { logProbs[$0] > logProbs[$1] }
            .prefix(limit)
            .map { words[$0] }
    }

    private func nextWordLogProbs(tokens: [Int]) -> [Float]? {
        if let cache, cache.context == tokens {
            return cache.logProbs
        }
        var input = [Int64](repeating: 0, count: Self.contextLength)
        for (index, token) in tokens.enumerated() {
            input[Self.contextLength - tokens.count + index] = Int64(token)
        }
        let hashes = [Int64](repeating: 0, count: Self.contextLength * 2)
        guard let outputs = try? module.forward(
            Tensor<Int64>(input, shape: [1, Self.contextLength]),
            Tensor<Int64>(hashes, shape: [1, Self.contextLength, 2])
        ), let hiddenTensor: Tensor<Float> = outputs.first?.tensor() else { return nil }
        let hidden = Array(hiddenTensor.scalars().suffix(Self.dimension))
        guard hidden.count == Self.dimension else { return nil }

        // logits = E · h + b, then log-softmax (padding id 0 excluded).
        var logits = [Float](repeating: 0, count: vocabSize)
        embeddings.withUnsafeBufferPointer { matrix in
            hidden.withUnsafeBufferPointer { vector in
                logits.withUnsafeMutableBufferPointer { result in
                    guard let matrix = matrix.baseAddress, let vector = vector.baseAddress,
                          let result = result.baseAddress else { return }
                    vDSP_mmul(matrix, 1, vector, 1, result, 1, vDSP_Length(vocabSize), 1, vDSP_Length(Self.dimension))
                }
            }
        }
        vDSP.add(logits, biases, result: &logits)
        logits[0] = -.infinity
        let peak = logits.max() ?? 0
        var sum: Float = 0
        for value in logits where value > -.infinity {
            sum += exp(value - peak)
        }
        let normaliser = peak + log(sum)
        let logProbs = logits.map { $0 - normaliser }
        cache = (tokens, logProbs)
        return logProbs
    }
}
