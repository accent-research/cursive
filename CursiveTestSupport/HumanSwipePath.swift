import CoreGraphics
import Foundation

/// Tunable motor-control parameters for generating human-like demo swipe trajectories.
///
/// The timing constants (`fittsIntercept`, `fittsSlope`) match the calibrated QWERTY values in
/// `training/data/synth/params.json`, while scatter and corner cutting are kept tighter than raw
/// hurried human swipes so App Store demo words remain crisp and reliably decoded across devices.
struct HumanSwipeParameters: Sendable, Equatable {
    var fittsIntercept: Double = 0.02
    var fittsSlope: Double = 0.08
    var paceScale: Double = 0.76
    var targetScatter: CGFloat = 0.16
    var maxScatter: CGFloat = 0.25
    var endScatterScale: CGFloat = 0.65
    var cornerCut: CGFloat = 0.32
    var maxCornerCut: CGFloat = 0.22
    var twoLetterBow: CGFloat = 0.14
    var passThroughSpeed: Double = 0.72
    var segmentDurationJitter: Double = 0.08
    var touchDownSettle: TimeInterval = 0.04
    var liftUpSettle: TimeInterval = 0.025
    /// Waypoints stay `>= 1/28 s` apart so `testmanagerd`'s 60 Hz tick quantization never
    /// truncates inter-event deltas to zero; `SwipeTrailView` smooths between them.
    var sampleRateHz: Double = 28

    static let `default` = HumanSwipeParameters()
    static let screenshot: HumanSwipeParameters = {
        var params = HumanSwipeParameters()
        params.paceScale = 0.85
        return params
    }()
}

/// A synthesized touch sample at offset `time` seconds from touch-down.
struct HumanSwipeSample: Sendable, Equatable {
    let point: CGPoint
    let time: TimeInterval
}

/// Press durations and inter-tap gap for a double-space sentence period.
struct DoubleSpaceTiming: Sendable, Equatable {
    let press1: TimeInterval
    let gap: TimeInterval
    let press2: TimeInterval
}

/// Deterministic 64-bit SplitMix64 generator used so demo trajectories never vary randomly across runs.
private struct HumanSwipeRNG: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    mutating func nextUnit() -> Double {
        Double(nextUInt64() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    mutating func nextSigned() -> Double {
        nextUnit() * 2.0 - 1.0
    }

    mutating func nextGaussian() -> Double {
        let firstUnit = max(nextUnit(), 1e-12)
        let secondUnit = nextUnit()
        return sqrt(-2.0 * log(firstUnit)) * cos(2.0 * .pi * secondUnit)
    }
}

/// Generates human-paced swipe trajectories with Fitts' law timing, angle-aware C¹ speed
/// modulation, bounded corner cutting, and centripetal Catmull-Rom curves.
enum HumanSwipePath {
    private static let minSegmentDuration: TimeInterval = 0.072
    private static let minKeyDimension: CGFloat = 1

    /// Stable FNV-1a seed from `word` and its `occurrence` index in a demo run.
    static func seed(for word: String, occurrence: Int = 0) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in word.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        hash ^= UInt64(bitPattern: Int64(occurrence)) &+ 0x9E37_79B9_7F4A_7C15
        hash &*= 0x0000_0100_0000_01B3
        return hash
    }

    /// Generates `[HumanSwipeSample]` through key `centres` scaled to `keySize`.
    static func generate(
        through centres: [CGPoint],
        keySize: CGSize,
        seed: UInt64,
        parameters: HumanSwipeParameters = .default
    ) -> [HumanSwipeSample] {
        guard let firstCentre = centres.first else { return [] }
        let keyWidth = max(keySize.width, minKeyDimension)
        let keyHeight = max(keySize.height, minKeyDimension)
        let expanded = expandDoubledLetters(centres, keyWidth: keyWidth, keyHeight: keyHeight)
        if expanded.count == 1 {
            return [
                HumanSwipeSample(point: firstCentre, time: 0),
                HumanSwipeSample(
                    point: CGPoint(x: firstCentre.x + 0.08 * keyWidth, y: firstCentre.y - 0.04 * keyHeight),
                    time: parameters.touchDownSettle + 0.06
                ),
            ]
        }

        var rng = HumanSwipeRNG(seed: seed)
        let scattered = applyTargetScatter(
            expanded, keyWidth: keyWidth, keyHeight: keyHeight, parameters: parameters, rng: &rng
        )
        let targets = applyCornerCutting(scattered, keyWidth: keyWidth, parameters: parameters)
        let durations = segmentDurations(
            for: targets, keyWidth: keyWidth, keyHeight: keyHeight, parameters: parameters, rng: &rng
        )
        let slopes = cornerSlopes(
            for: targets, durations: durations, passThroughSpeed: parameters.passThroughSpeed
        )
        let bow = twoLetterBowOffset(
            targets: targets, keyWidth: keyWidth, keyHeight: keyHeight, parameters: parameters, rng: &rng
        )
        return sampleSegments(
            targets: targets,
            durations: durations,
            slopes: slopes,
            bow: bow,
            parameters: parameters
        )
    }

    /// Natural pause after swiping a word, slightly longer after long words or sentence endings.
    static func wordPause(after word: String, endOfSentence: Bool, seed: UInt64) -> TimeInterval {
        var rng = HumanSwipeRNG(seed: seed ^ 0xA5A5_5A5A_1234_5678)
        if endOfSentence {
            return 0.38 + rng.nextSigned() * 0.06
        }
        let base = 0.18 + min(Double(word.count), 10) * 0.008
        return max(0.10, base + rng.nextSigned() * 0.035)
    }

    /// Double-space period tap durations and inter-tap gap with subtle organic variation.
    static func doubleSpaceTiming(seed: UInt64) -> DoubleSpaceTiming {
        var rng = HumanSwipeRNG(seed: seed ^ 0x55AA_55AA_8765_4321)
        let press1 = max(0.035, 0.055 + rng.nextSigned() * 0.012)
        let gap = max(0.075, 0.10 + rng.nextSigned() * 0.012)
        let press2 = max(0.035, 0.055 + rng.nextSigned() * 0.012)
        return DoubleSpaceTiming(press1: press1, gap: gap, press2: press2)
    }

    private static func sampleSegments(
        targets: [CGPoint],
        durations: [TimeInterval],
        slopes: [(start: Double, end: Double)],
        bow: CGPoint?,
        parameters: HumanSwipeParameters
    ) -> [HumanSwipeSample] {
        let segmentCount = targets.count - 1
        var samples = [HumanSwipeSample(point: targets[0], time: 0)]
        var elapsed = parameters.touchDownSettle
        for segment in 0 ..< segmentCount {
            let duration = durations[segment]
            let steps = max(2, Int((duration * parameters.sampleRateHz).rounded(.down)))
            let (prevPoint, nextPoint) = phantomNeighbors(for: segment, in: targets)
            let startPoint = targets[segment]
            let endPoint = targets[segment + 1]
            let (slopeStart, slopeEnd) = slopes[segment]
            for step in 1 ... steps {
                let tau = Double(step) / Double(steps)
                let progress = CentripetalSpline.progress(tau: tau, slopeStart: slopeStart, slopeEnd: slopeEnd)
                var point = CentripetalSpline.evaluate(
                    prevPoint, startPoint, endPoint, nextPoint, fraction: CGFloat(progress)
                )
                if let bow {
                    let arc = sin(.pi * CGFloat(progress))
                    point = CGPoint(x: point.x + bow.x * arc, y: point.y + bow.y * arc)
                }
                samples.append(HumanSwipeSample(point: point, time: elapsed + tau * duration))
            }
            elapsed += duration
        }
        return samples
    }

    private static func phantomNeighbors(for segment: Int, in targets: [CGPoint]) -> (CGPoint, CGPoint) {
        let lastIndex = targets.count - 1
        let prevPoint = segment > 0
            ? targets[segment - 1]
            : CGPoint(x: 2 * targets[0].x - targets[1].x, y: 2 * targets[0].y - targets[1].y)
        let nextPoint = segment + 2 < targets.count
            ? targets[segment + 2]
            : CGPoint(
                x: 2 * targets[lastIndex].x - targets[lastIndex - 1].x,
                y: 2 * targets[lastIndex].y - targets[lastIndex - 1].y
            )
        return (prevPoint, nextPoint)
    }

    // MARK: - Trajectory stages

    private static func expandDoubledLetters(
        _ centres: [CGPoint], keyWidth: CGFloat, keyHeight: CGFloat
    ) -> [CGPoint] {
        var expanded: [CGPoint] = []
        expanded.reserveCapacity(centres.count)
        for point in centres {
            if let previous = expanded.last, previous == point {
                expanded.append(CGPoint(x: point.x + 0.18 * keyWidth, y: point.y - 0.18 * keyHeight))
            }
            expanded.append(point)
        }
        return expanded
    }

    private static func applyTargetScatter(
        _ points: [CGPoint],
        keyWidth: CGFloat,
        keyHeight: CGFloat,
        parameters: HumanSwipeParameters,
        rng: inout HumanSwipeRNG
    ) -> [CGPoint] {
        points.enumerated().map { index, point in
            let isEnd = index == 0 || index == points.count - 1
            let sigma = parameters.targetScatter * (isEnd ? parameters.endScatterScale : 1)
            var offsetX = CGFloat(rng.nextGaussian()) * sigma
            var offsetY = CGFloat(rng.nextGaussian()) * sigma
            let magnitude = hypot(offsetX, offsetY)
            if magnitude > parameters.maxScatter, magnitude > 1e-9 {
                let scale = parameters.maxScatter / magnitude
                offsetX *= scale
                offsetY *= scale
            }
            return CGPoint(x: point.x + offsetX * keyWidth, y: point.y + offsetY * keyHeight)
        }
    }

    private static func applyCornerCutting(
        _ targets: [CGPoint], keyWidth: CGFloat, parameters: HumanSwipeParameters
    ) -> [CGPoint] {
        guard targets.count > 2, parameters.cornerCut > 0 else { return targets }
        let pullWeight = parameters.cornerCut / 2
        let maxOffset = parameters.maxCornerCut * keyWidth
        var smoothed = targets
        for idx in 1 ..< targets.count - 1 {
            let midpoint = CGPoint(
                x: (targets[idx - 1].x + targets[idx + 1].x) / 2,
                y: (targets[idx - 1].y + targets[idx + 1].y) / 2
            )
            var pullX = (midpoint.x - targets[idx].x) * pullWeight
            var pullY = (midpoint.y - targets[idx].y) * pullWeight
            let length = hypot(pullX, pullY)
            if length > maxOffset, length > 1e-9 {
                let scale = maxOffset / length
                pullX *= scale
                pullY *= scale
            }
            smoothed[idx] = CGPoint(x: targets[idx].x + pullX, y: targets[idx].y + pullY)
        }
        return smoothed
    }

    private static func segmentDurations(
        for targets: [CGPoint],
        keyWidth: CGFloat,
        keyHeight: CGFloat,
        parameters: HumanSwipeParameters,
        rng: inout HumanSwipeRNG
    ) -> [TimeInterval] {
        (0 ..< targets.count - 1).map { segment in
            let deltaX = (targets[segment + 1].x - targets[segment].x) / keyWidth
            let deltaY = (targets[segment + 1].y - targets[segment].y) / keyHeight
            let keyDistance = Double(hypot(deltaX, deltaY))
            let base = (parameters.fittsIntercept + parameters.fittsSlope * log2(1.0 + keyDistance))
                * parameters.paceScale
            let jitter = 1.0 + rng.nextSigned() * parameters.segmentDurationJitter
            return max(minSegmentDuration, base * jitter)
        }
    }

    private static func cornerSlopes(
        for targets: [CGPoint], durations: [TimeInterval], passThroughSpeed: Double
    ) -> [(start: Double, end: Double)] {
        let segmentCount = durations.count
        var avgSpeed = [Double](repeating: 0, count: segmentCount)
        var unitDir = [CGPoint](repeating: .zero, count: segmentCount)
        for segment in 0 ..< segmentCount {
            let dx = targets[segment + 1].x - targets[segment].x
            let dy = targets[segment + 1].y - targets[segment].y
            let length = hypot(dx, dy)
            avgSpeed[segment] = Double(length) / durations[segment]
            if length > 1e-6 {
                unitDir[segment] = CGPoint(x: dx / length, y: dy / length)
            }
        }

        var cornerSpeeds = [Double](repeating: 0, count: targets.count)
        for vertex in 1 ..< targets.count - 1 {
            let dirIn = unitDir[vertex - 1]
            let dirOut = unitDir[vertex]
            let cosAngle = max(-1.0, min(1.0, Double(dirIn.x * dirOut.x + dirIn.y * dirOut.y)))
            let sharpness = (1.0 - cosAngle) / 2.0
            let limitingSpeed = min(avgSpeed[vertex - 1], avgSpeed[vertex])
            cornerSpeeds[vertex] = max(0, passThroughSpeed * (1.0 - sharpness) * limitingSpeed)
        }

        return (0 ..< segmentCount).map { segment in
            let speed = max(avgSpeed[segment], 1e-6)
            let start = segment == 0 ? 0.0 : min(0.85, max(0.0, cornerSpeeds[segment] / speed))
            let end = segment == segmentCount - 1 ? 0.0 : min(0.85, max(0.0, cornerSpeeds[segment + 1] / speed))
            return (start, end)
        }
    }

    private static func twoLetterBowOffset(
        targets: [CGPoint],
        keyWidth: CGFloat,
        keyHeight: CGFloat,
        parameters: HumanSwipeParameters,
        rng: inout HumanSwipeRNG
    ) -> CGPoint? {
        guard targets.count == 2, parameters.twoLetterBow > 0 else { return nil }
        let dx = targets[1].x - targets[0].x
        let dy = targets[1].y - targets[0].y
        let chordLength = hypot(dx, dy)
        guard chordLength > 1e-3 else { return nil }
        let sign: CGFloat = rng.nextSigned() >= 0 ? 1 : -1
        let scale = CGFloat(0.75 + 0.25 * rng.nextUnit())
        let magnitude = parameters.twoLetterBow * min(keyWidth, keyHeight) * sign * scale
        return CGPoint(x: -dy / chordLength * magnitude, y: dx / chordLength * magnitude)
    }
}

private enum CentripetalSpline {
    static func progress(tau: Double, slopeStart: Double, slopeEnd: Double) -> Double {
        if slopeStart == 0, slopeEnd == 0 {
            let tau2 = tau * tau
            let tau3 = tau2 * tau
            return 10 * tau3 - 15 * tau3 * tau + 6 * tau3 * tau2
        }
        let tau2 = tau * tau
        let tau3 = tau2 * tau
        return (slopeStart + slopeEnd - 2) * tau3 + (3 - 2 * slopeStart - slopeEnd) * tau2 + slopeStart * tau
    }

    /// Centripetal Catmull-Rom interpolation (Barry-Goldman, alpha = 0.5) so sharp turns never overshoot.
    static func evaluate(
        _ prevPoint: CGPoint,
        _ startPoint: CGPoint,
        _ endPoint: CGPoint,
        _ nextPoint: CGPoint,
        fraction: CGFloat
    ) -> CGPoint {
        func knot(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
            max(sqrt(hypot(second.x - first.x, second.y - first.y)), 1e-4)
        }
        func mix(_ first: CGPoint, _ second: CGPoint, _ knotA: CGFloat, _ knotB: CGFloat, _ param: CGFloat) -> CGPoint {
            let weight = (param - knotA) / (knotB - knotA)
            return CGPoint(x: first.x + (second.x - first.x) * weight, y: first.y + (second.y - first.y) * weight)
        }
        let knot0: CGFloat = 0
        let knot1 = knot0 + knot(prevPoint, startPoint)
        let knot2 = knot1 + knot(startPoint, endPoint)
        let knot3 = knot2 + knot(endPoint, nextPoint)
        let param = knot1 + (knot2 - knot1) * fraction
        let arc1 = mix(prevPoint, startPoint, knot0, knot1, param)
        let arc2 = mix(startPoint, endPoint, knot1, knot2, param)
        let arc3 = mix(endPoint, nextPoint, knot2, knot3, param)
        let blend1 = mix(arc1, arc2, knot0, knot2, param)
        let blend2 = mix(arc2, arc3, knot1, knot3, param)
        return mix(blend1, blend2, knot1, knot2, param)
    }
}
