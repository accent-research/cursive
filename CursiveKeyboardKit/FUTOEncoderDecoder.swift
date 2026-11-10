import ExecuTorch
import Foundation

/// SPIKE (2026-11-10): runs FUTO Swipe's encoder (`honorable_sturgeon`, ExecuTorch + XNNPACK)
/// and greedy-decodes its CTC output. Exists to measure binary size, latency and memory in
/// the keyboard extension; the real decoder adds our own trie-constrained beam search (see
/// `docs/design-notes.md` → "Swipe capture and decoder feasibility").
///
/// The model weights are under the FUTO Model Weights License 1.0 (attribution required).
///
/// Not thread-safe (ExecuTorch's `Module` isn't): call from one thread only, which today is
/// the main thread via `KeyboardView`.
public final class FUTOEncoderDecoder: SwipeDecoder, @unchecked Sendable {
    /// Timings of the most recent `decode`, in milliseconds.
    public struct Timing: Sendable {
        public var preprocess: Double
        public var inference: Double
        public var postprocess: Double
        public var total: Double { preprocess + inference + postprocess }
    }

    static let pointCount = 64
    static let maxKeys = 64

    private let module: Module
    public private(set) var lastTiming: Timing?

    /// Loads the encoder (memory-mapped). Returns nil if the file is missing or won't load.
    public init?(encoderPath: String) {
        guard FileManager.default.fileExists(atPath: encoderPath) else { return nil }
        module = Module(filePath: encoderPath, loadMode: .mmap)
        do {
            try module.load("forward")
        } catch {
            return nil
        }
    }

    public func decode(_ path: SwipePath, keys: [SwipeKey]) -> [String] {
        let start = ProcessInfo.processInfo.systemUptime
        let letters = keys.sorted { $0.label < $1.label }
        guard path.points.count > 1, !letters.isEmpty, letters.count <= Self.maxKeys,
              let frame = LetterFrame(keys: letters)
        else { return [] }

        // Inputs: [1, 2, 64] path, [1, 64, 2] key centres, [1, 64] mask.
        let resampled = Self.resample(path.points.map { frame.map(x: $0.x, y: $0.y, time: $0.time) })
        var features = [Float](repeating: 0, count: 2 * Self.pointCount)
        for (index, point) in resampled.enumerated() {
            features[index] = Float(point.x)
            features[Self.pointCount + index] = Float(point.y)
        }
        var keyCentres = [Float](repeating: 0, count: Self.maxKeys * 2)
        var mask = [Bool](repeating: false, count: Self.maxKeys)
        for (index, key) in letters.enumerated() {
            let centre = frame.map(x: key.center.x, y: key.center.y, time: 0)
            keyCentres[index * 2] = Float(centre.x)
            keyCentres[index * 2 + 1] = Float(centre.y)
            mask[index] = true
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
            return []
        }
        let afterInference = ProcessInfo.processInfo.systemUptime

        guard let emissions: Tensor<Float> = outputs.first?.tensor(), emissions.shape.count == 3 else {
            return []
        }
        let word = Self.greedyCTC(emissions.scalars(), steps: emissions.shape[1], classes: emissions.shape[2])
            .compactMap { $0 < letters.count ? letters[$0].label : nil }
            .joined()
        let end = ProcessInfo.processInfo.systemUptime
        lastTiming = Timing(
            preprocess: (afterPreprocess - start) * 1000,
            inference: (afterInference - afterPreprocess) * 1000,
            postprocess: (end - afterInference) * 1000
        )
        return word.isEmpty ? [] : [word]
    }

    /// Per-step argmax, repeats merged, blank (the last class) dropped.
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
struct LetterFrame {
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
