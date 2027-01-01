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

    private struct ExtraLetterKey {
        var slot: Int
        var character: Character
        var baseClass: Int?
    }

    private static let peakedAccentThreshold: Float = -1.8

    func encode(_ path: SwipePath, keys: [SwipeKey], timing: inout Timing) -> Emissions? {
        let start = ProcessInfo.processInfo.systemUptime
        let script = lexicon.script
        let primaryKeys = keys.compactMap { key -> (UInt8, SwipeKey)? in
            guard let index = script.primaryKeyIndex(for: key.label) else { return nil }
            return (index, key)
        }.sorted { lhs, rhs in
            lhs.0 != rhs.0 ? lhs.0 < rhs.0 : lhs.1.label < rhs.1.label
        }.map(\.1)
        let extraLetters = keys.filter {
            $0.label.count == 1 && $0.label.first?.isLetter == true && script.primaryKeyIndex(for: $0.label) == nil
        }.sorted { $0.label < $1.label }
        let letters = primaryKeys + extraLetters
        guard path.points.count > 1, !letters.isEmpty, letters.count <= Self.maxKeys,
              let frame = LetterFrame(keys: letters)
        else { return nil }

        let features = Self.pathFeatures(path.points, frame: frame)
        let built = Self.buildKeyInputs(letters: letters, frame: frame, script: script)
        let afterPreprocess = ProcessInfo.processInfo.systemUptime

        let output = encoderLock.withLock { runEncoder(features, built.inputs) }
        timing.preprocess = (afterPreprocess - start) * 1000
        timing.inference = (ProcessInfo.processInfo.systemUptime - afterPreprocess) * 1000
        guard let output else { return nil }
        let folded = Self.foldExtraLetters(
            output: output, letterClass: built.inputs.letterClass, extraKeys: built.extras
        )
        return Emissions(
            logProbs: folded.logProbs, steps: output.steps, classes: output.classes,
            letterClass: built.inputs.letterClass, blankClass: output.classes - 1, features: features,
            letterCentres: built.letterCentres, keyCentres: built.inputs.centres, keyMask: built.inputs.mask,
            peakedAccents: folded.peaked
        )
    }

    private static func pathFeatures(_ points: [SwipePoint], frame: LetterFrame) -> [Float] {
        let resampled = resample(points.map { frame.map(x: $0.x, y: $0.y, time: $0.time) })
        var features = [Float](repeating: 0, count: 2 * pointCount)
        for (index, point) in resampled.enumerated() {
            features[index] = Float(point.x)
            features[pointCount + index] = Float(point.y)
        }
        return features
    }

    private struct BuiltKeyInputs {
        var inputs: KeyInputs
        var letterCentres: [SwipeTemplate.Point?]
        var extras: [ExtraLetterKey]
    }

    private static func buildKeyInputs(
        letters: [SwipeKey], frame: LetterFrame, script: ScriptAlphabet
    ) -> BuiltKeyInputs {
        var keyCentres = [Float](repeating: 0, count: maxKeys * 2)
        var mask = [Bool](repeating: false, count: maxKeys)
        var letterClass = [Int?](repeating: nil, count: script.alphabetSize)
        var letterCentres = [SwipeTemplate.Point?](repeating: nil, count: script.alphabetSize)
        var extras: [ExtraLetterKey] = []
        for (index, key) in letters.enumerated() {
            let centre = frame.map(x: key.center.x, y: key.center.y, time: 0)
            keyCentres[index * 2] = Float(centre.x)
            keyCentres[index * 2 + 1] = Float(centre.y)
            mask[index] = true
            if let primary = script.primaryKeyIndex(for: key.label), letterClass[Int(primary)] == nil {
                letterClass[Int(primary)] = index
                letterCentres[Int(primary)] = SwipeTemplate.Point(x: centre.x, y: centre.y)
            } else if let char = key.label.first {
                let folded = LexiconFormat.key(for: key.label, script: script)
                let baseClass = folded?.count == 1 ? Int(folded?[0] ?? 0) : nil
                if let baseClass, baseClass < script.alphabetSize, letterClass[baseClass] == nil {
                    letterClass[baseClass] = index
                    letterCentres[baseClass] = SwipeTemplate.Point(x: centre.x, y: centre.y)
                }
                extras.append(ExtraLetterKey(slot: index, character: char, baseClass: baseClass))
            }
        }
        if script == .georgian {
            aliasGeorgianShiftedKeys(letterClass: &letterClass, letterCentres: &letterCentres)
        }
        return BuiltKeyInputs(
            inputs: KeyInputs(centres: keyCentres, mask: mask, letterClass: letterClass),
            letterCentres: letterCentres,
            extras: extras
        )
    }

    private static let georgianShiftedPairs: [(base: String, shifted: String)] = [
        ("წ", "ჭ"), ("რ", "ღ"), ("ტ", "თ"), ("ს", "შ"), ("ჯ", "ჟ"), ("ზ", "ძ"), ("ც", "ჩ"),
    ]

    private static func aliasGeorgianShiftedKeys(
        letterClass: inout [Int?],
        letterCentres: inout [SwipeTemplate.Point?]
    ) {
        let script = ScriptAlphabet.georgian
        for pair in georgianShiftedPairs {
            guard let baseIdx = script.primaryKeyIndex(for: pair.base).map(Int.init),
                  let shiftedIdx = script.primaryKeyIndex(for: pair.shifted).map(Int.init),
                  letterClass[shiftedIdx] == nil,
                  let baseSlot = letterClass[baseIdx]
            else { continue }
            letterClass[shiftedIdx] = baseSlot
            letterCentres[shiftedIdx] = letterCentres[baseIdx]
        }
    }

    func applyPeakedAccentBonus(to candidates: inout [CTCBeamSearch.Candidate], peaked: Set<Character>) {
        for index in candidates.indices {
            let lower = candidates[index].spelling.lowercased()
            let hits = peaked.count { lower.contains($0) }
            if hits > 0 {
                candidates[index].score += 0.75 * Double(hits)
            }
        }
    }

    private static func foldExtraLetters(
        output: EncoderOutput, letterClass: [Int?], extraKeys: [ExtraLetterKey]
    ) -> (logProbs: [Float], peaked: Set<Character>) {
        guard !extraKeys.isEmpty else { return (output.logProbs, []) }
        var logProbs = output.logProbs
        var peaked = Set<Character>()
        let classes = output.classes
        for extra in extraKeys {
            var maxProb = -Float.infinity
            let baseSlot = extra.baseClass.flatMap { letterClass[$0] }
            for step in 0 ..< output.steps {
                let offset = step * classes
                let extraProb = logProbs[offset + extra.slot]
                if extraProb > maxProb { maxProb = extraProb }
                if let baseSlot, baseSlot != extra.slot {
                    let baseProb = logProbs[offset + baseSlot]
                    logProbs[offset + baseSlot] = logAdd(baseProb, extraProb)
                }
            }
            if maxProb > peakedAccentThreshold {
                peaked.insert(extra.character)
            }
        }
        return (logProbs, peaked)
    }

    private static func logAdd(_ lhs: Float, _ rhs: Float) -> Float {
        let high = max(lhs, rhs)
        let low = min(lhs, rhs)
        return high + Float(log1p(Double(exp(low - high))))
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
            let spanTotal = last.time - first.time
            series = []
            series.reserveCapacity(count)
            var next = 0
            for index in 0 ..< count {
                let time = first.time + spanTotal * Double(index) / Double(count - 1)
                while next < points.count, points[next].time < time {
                    next += 1
                }
                if next >= points.count {
                    series.append(points[points.count - 1])
                } else if next == 0 {
                    series.append(points[0])
                } else {
                    let lhs = points[next - 1]
                    let rhs = points[next]
                    let span = rhs.time - lhs.time
                    let fraction = span > 0 ? (time - lhs.time) / span : 0
                    series.append(SwipePoint(
                        x: lhs.x + (rhs.x - lhs.x) * fraction,
                        y: lhs.y + (rhs.y - lhs.y) * fraction,
                        time: time
                    ))
                }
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
        let centres = keys.filter { $0.label.count == 1 && $0.label.first?.isLetter == true }.map(\.center)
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
