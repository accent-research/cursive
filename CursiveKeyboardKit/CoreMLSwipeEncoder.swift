import CoreML
import Foundation

/// Cursive's own swipe encoder through Core ML (`training/cursive_train/export_coreml.py`,
/// installed by `scripts/export-cursive-encoder.sh`). Same interface as FUTO's encoder:
/// `path` [1, 2, 64] (x row then y row, in the letter frame), `keys` [1, 64, 2] (key centres),
/// `mask` [1, 64] (1 for a key slot in use) → `log_probs` [1, 32, 65] (key slots, then blank).
/// Experimental: used by `FUTOSwipeDecoder` when `KeyboardSettings.coreMLEncoderEnabled` is on.
///
/// Not thread-safe by itself: `FUTOSwipeDecoder` calls it with `encoderLock` held.
public final nonisolated class CoreMLSwipeEncoder: @unchecked Sendable {
    private let model: MLModel
    private let path: MLMultiArray
    private let keys: MLMultiArray
    private let mask: MLMultiArray

    /// Loads a compiled model (`.mlmodelc`). Nil if it's missing or won't load.
    public init?(compiledModelURL url: URL, computeUnits: MLComputeUnits = .all) {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        guard let model = try? MLModel(contentsOf: url, configuration: configuration),
              let path = try? MLMultiArray(shape: [1, 2, 64], dataType: .float32),
              let keys = try? MLMultiArray(shape: [1, 64, 2], dataType: .float32),
              let mask = try? MLMultiArray(shape: [1, 64], dataType: .float32)
        else { return nil }
        self.model = model
        self.path = path
        self.keys = keys
        self.mask = mask
    }

    /// One swipe: `features` 64 x then 64 y, `centres` 64 × (x, y), `used` per key slot.
    func run(features: [Float], centres: [Float], used: [Bool]) -> (logProbs: [Float], steps: Int, classes: Int)? {
        guard features.count == 128, centres.count == 128, used.count == 64 else { return nil }
        fill(path, features)
        fill(keys, centres)
        fill(mask, used.map { $0 ? 1 : 0 })
        guard let input = try? MLDictionaryFeatureProvider(dictionary: [
            "path": MLFeatureValue(multiArray: path), "keys": MLFeatureValue(multiArray: keys),
            "mask": MLFeatureValue(multiArray: mask),
        ]), let output = try? model.prediction(from: input),
            let logProbs = output.featureValue(for: "log_probs")?.multiArrayValue,
            logProbs.shape.count == 3
        else { return nil }
        let steps = logProbs.shape[1].intValue, classes = logProbs.shape[2].intValue
        var values = [Float](repeating: 0, count: steps * classes)
        if logProbs.dataType == .float32 {
            logProbs.withUnsafeBufferPointer(ofType: Float.self) { buffer in
                for index in values.indices {
                    values[index] = buffer[index]
                }
            }
        } else {
            for index in values.indices {
                values[index] = logProbs[index].floatValue
            }
        }
        return (values, steps, classes)
    }

    private func fill(_ array: MLMultiArray, _ values: [Float]) {
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for (index, value) in values.enumerated() {
                buffer[index] = value
            }
        }
    }
}
