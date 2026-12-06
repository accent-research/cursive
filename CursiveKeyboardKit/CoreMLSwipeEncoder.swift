import CoreML
import Foundation

/// Cursive's own swipe encoder through Core ML (`training/cursive_train/export_coreml.py`,
/// installed by `scripts/export-cursive-encoder.sh`). Same interface as FUTO's encoder:
/// `path` [1, 2, 64] (x row then y row, in the letter frame), `keys` [1, 64, 2] (key centres),
/// `mask` [1, 64] (1 for a key slot in use) → `log_probs` [1, 32, 65] (key slots, then blank).
/// Experimental: used by `SwipeDecoderEngine` when `KeyboardSettings.coreMLEncoderEnabled` is on.
///
/// Serialised by `runLock`, so one shared instance is safely reusable across tests
/// (roadmap 1.2.2); `SwipeDecoderEngine` also calls it with `encoderLock` held.
public final nonisolated class CoreMLSwipeEncoder: @unchecked Sendable {
    private let model: MLModel
    /// Guards the shared input arrays across `run` calls.
    private let runLock = NSLock()
    /// Where Core ML may run it (`.cpuOnly` or `.all`).
    public let computeUnits: MLComputeUnits
    private let path: MLMultiArray
    private let keys: MLMultiArray
    private let mask: MLMultiArray

    /// Loads a compiled model (`.mlmodelc`). Nil if it's missing or won't load.
    /// CPU only by default. Measured on the iPhone 14 Pro Max (2026-11-13,
    /// `CoreMLComputeUnitTimingTests`): predictions 0.24 ms p50 on the CPU against 0.43 ms with the
    /// Neural Engine (its per-call overhead outweighs the speed-up for a model this small; Core ML's
    /// own plan already kept 85 % on the CPU), and a cold load (compile) of 123 ms against
    /// 520–984 ms with the Neural Engine.
    public init?(compiledModelURL url: URL, computeUnits: MLComputeUnits = .cpuOnly) {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        guard let model = try? MLModel(contentsOf: url, configuration: configuration),
              let path = try? MLMultiArray(shape: [1, 2, 64], dataType: .float32),
              let keys = try? MLMultiArray(shape: [1, 64, 2], dataType: .float32),
              let mask = try? MLMultiArray(shape: [1, 64], dataType: .float32)
        else { return nil }
        self.model = model
        self.computeUnits = computeUnits
        self.path = path
        self.keys = keys
        self.mask = mask
        // Warm up: the first prediction after loading took ~36 ms on the iPhone 14 Pro Max
        // (later ones ~3 ms, 2026-11-13). Pay it here, at load, not on the user's first swipe.
        _ = run(
            features: [Float](repeating: 0.5, count: 128),
            centres: [Float](repeating: 0.5, count: 128),
            used: [Bool](repeating: true, count: 64)
        )
    }

    /// One swipe: `features` 64 x then 64 y, `centres` 64 × (x, y), `used` per key slot.
    func run(features: [Float], centres: [Float], used: [Bool]) -> EncoderOutput? {
        runLock.lock()
        defer { runLock.unlock() }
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
        return Self.read(logProbs)
    }

    /// The model's [1, steps, classes] output as packed rows, read by the array's strides: on
    /// the Neural Engine Core ML can return rows padded for alignment (the simulator's CPU path
    /// is packed, so a flat read passed there and gave garbage on the phone, 2026-11-13).
    static func read(_ logProbs: MLMultiArray) -> EncoderOutput {
        let steps = logProbs.shape[1].intValue, classes = logProbs.shape[2].intValue
        let stepStride = logProbs.strides[1].intValue, classStride = logProbs.strides[2].intValue
        var values = [Float](repeating: 0, count: steps * classes)
        switch logProbs.dataType {
        case .float32:
            logProbs.withUnsafeBufferPointer(ofType: Float.self) { buffer in
                for step in 0 ..< steps {
                    for cls in 0 ..< classes {
                        values[step * classes + cls] = buffer[step * stepStride + cls * classStride]
                    }
                }
            }
        case .float16:
            logProbs.withUnsafeBufferPointer(ofType: Float16.self) { buffer in
                for step in 0 ..< steps {
                    for cls in 0 ..< classes {
                        values[step * classes + cls] = Float(buffer[step * stepStride + cls * classStride])
                    }
                }
            }
        default:
            for step in 0 ..< steps {
                for cls in 0 ..< classes {
                    values[step * classes + cls] = logProbs[[0, step, cls] as [NSNumber]].floatValue
                }
            }
        }
        return EncoderOutput(logProbs: values, steps: steps, classes: classes)
    }

    private func fill(_ array: MLMultiArray, _ values: [Float]) {
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for (index, value) in values.enumerated() {
                buffer[index] = value
            }
        }
    }
}

/// The encoder's output for one swipe: steps × classes log probabilities, row-major.
struct EncoderOutput {
    var logProbs: [Float]
    var steps: Int
    var classes: Int
}
