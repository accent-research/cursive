import CoreML
import Foundation

/// Candidate-relative swipe reranker (`T2.3b`, `training/cursive_train/rerank_export.py`,
/// installed by `scripts/export-cursive-reranker.sh`). Scores up to 16 unique key-slot
/// candidates together from strictly SE(2)-invariant forced-CTC alignment and chord-geometry
/// features:
/// - `letter_feats` `[16, 24, 14]` float32
/// - `letter_mask`  `[16, 24]` float32 (`1.0` valid, `0.0` padded)
/// - `cand_feats`   `[16, 6]` float32
/// → `scores` `[16]` float32.
///
/// Serialised by `runLock`; runs `.cpuOnly` by default because per-call Neural Engine dispatch
/// overhead outweighs compute for a 206.5K-parameter model.
public final nonisolated class CoreMLSwipeReranker: @unchecked Sendable {
    public static let candidateSlots = 16
    public static let maxLetters = 24
    public static let letterFeatureCount = 14
    public static let candidateFeatureCount = 6

    private let model: MLModel
    private let runLock = NSLock()
    public let computeUnits: MLComputeUnits
    public let beta: Double

    private let letterFeats: MLMultiArray
    private let letterMask: MLMultiArray
    private let candFeats: MLMultiArray

    /// Loads a compiled `.mlmodelc` reranker. Nil if missing or invalid.
    public init?(compiledModelURL url: URL, computeUnits: MLComputeUnits = .cpuOnly) {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let letterShape: [NSNumber] = [
            NSNumber(value: Self.candidateSlots),
            NSNumber(value: Self.maxLetters),
            NSNumber(value: Self.letterFeatureCount),
        ]
        let maskShape: [NSNumber] = [
            NSNumber(value: Self.candidateSlots),
            NSNumber(value: Self.maxLetters),
        ]
        let candShape: [NSNumber] = [
            NSNumber(value: Self.candidateSlots),
            NSNumber(value: Self.candidateFeatureCount),
        ]
        guard let model = try? MLModel(contentsOf: url, configuration: configuration),
              let letterFeats = try? MLMultiArray(shape: letterShape, dataType: .float32),
              let letterMask = try? MLMultiArray(shape: maskShape, dataType: .float32),
              let candFeats = try? MLMultiArray(shape: candShape, dataType: .float32)
        else { return nil }
        self.model = model
        self.computeUnits = computeUnits
        let meta = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        self.beta = meta?["beta"].flatMap(Double.init) ?? 1.0
        self.letterFeats = letterFeats
        self.letterMask = letterMask
        self.candFeats = candFeats

        // Warm up once at load so the first finished swipe avoids Core ML plan init latency.
        _ = run(
            letterFeats: [Float](repeating: 0, count: Self.candidateSlots * Self.maxLetters * Self.letterFeatureCount),
            letterMask: [Float](repeating: 1, count: Self.candidateSlots * Self.maxLetters),
            candFeats: [Float](repeating: 0, count: Self.candidateSlots * Self.candidateFeatureCount)
        )
    }

    func run(letterFeats values: [Float], letterMask maskValues: [Float], candFeats candValues: [Float]) -> [Float]? {
        let letterCount = Self.candidateSlots * Self.maxLetters * Self.letterFeatureCount
        let maskCount = Self.candidateSlots * Self.maxLetters
        let candCount = Self.candidateSlots * Self.candidateFeatureCount
        guard values.count == letterCount, maskValues.count == maskCount, candValues.count == candCount else {
            return nil
        }
        runLock.lock()
        defer { runLock.unlock() }
        fill(letterFeats, values)
        fill(letterMask, maskValues)
        fill(candFeats, candValues)
        guard let input = try? MLDictionaryFeatureProvider(dictionary: [
            "letter_feats": MLFeatureValue(multiArray: letterFeats),
            "letter_mask": MLFeatureValue(multiArray: letterMask),
            "cand_feats": MLFeatureValue(multiArray: candFeats),
        ]), let output = try? model.prediction(from: input),
        let scores = output.featureValue(for: "scores")?.multiArrayValue,
        scores.shape.count >= 1
        else { return nil }
        return Self.read(scores)
    }

    private static func read(_ scores: MLMultiArray) -> [Float] {
        let stride = scores.strides[scores.strides.count - 1].intValue
        let count = min(Self.candidateSlots, scores.shape[scores.shape.count - 1].intValue)
        var out = [Float](repeating: 0, count: Self.candidateSlots)
        switch scores.dataType {
        case .float32:
            scores.withUnsafeBufferPointer(ofType: Float.self) { buffer in
                for index in 0 ..< count {
                    out[index] = buffer[index * stride]
                }
            }
        case .float16:
            scores.withUnsafeBufferPointer(ofType: Float16.self) { buffer in
                for index in 0 ..< count {
                    out[index] = Float(buffer[index * stride])
                }
            }
        default:
            for index in 0 ..< count {
                out[index] = scores[index * stride].floatValue
            }
        }
        return out
    }

    private func fill(_ array: MLMultiArray, _ values: [Float]) {
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for (index, value) in values.enumerated() {
                buffer[index] = value
            }
        }
    }
}
