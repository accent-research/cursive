import CoreML
import Foundation

extension SwipeDecoderEngine {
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

    static func interpolate(_ points: [SwipePoint], at time: Double) -> SwipePoint {
        guard let next = points.firstIndex(where: { $0.time >= time }) else { return points[points.count - 1] }
        guard next > 0 else { return points[0] }
        let lhs = points[next - 1]
        let rhs = points[next]
        let span = rhs.time - lhs.time
        let fraction = span > 0 ? (time - lhs.time) / span : 0
        return SwipePoint(x: lhs.x + (rhs.x - lhs.x) * fraction, y: lhs.y + (rhs.y - lhs.y) * fraction, time: time)
    }
}
