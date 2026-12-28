import CoreGraphics
import Foundation

/// Gesture-capitalization excursion style prepended to a demo swipe trajectory.
enum SwipeGestureKind: Sendable, Equatable {
    case normal
    case swipeUpCapitalize
    case loopAllCaps
}

/// Bounds of the suggestion bar and keyboard horizontal span for swipe-up / loop excursions.
struct SwipeExcursionGeometry: Sendable, Equatable {
    let barMinY: CGFloat
    let barMaxY: CGFloat
    let boardMinX: CGFloat
    let boardMaxX: CGFloat
}

extension HumanSwipePath {
    /// Generates `[HumanSwipeSample]` through key `centres` scaled to `keySize`, optionally
    /// prepending a swipe-up capitalization or double-loop `ALL CAPS` excursion in the bar.
    static func generate(
        through centres: [CGPoint],
        keySize: CGSize,
        seed: UInt64,
        parameters: HumanSwipeParameters = .default,
        gesture: SwipeGestureKind,
        excursion: SwipeExcursionGeometry?
    ) -> [HumanSwipeSample] {
        let base = generate(through: centres, keySize: keySize, seed: seed, parameters: parameters)
        guard gesture != .normal, let excursion, let origin = centres.first else {
            return base
        }
        let nextCentre = centres.count >= 2 ? centres[1] : nil
        let keyWidth = max(keySize.width, 1)
        let targetX = excursionTargetX(
            origin: origin, nextCentre: nextCentre, keyWidth: keyWidth, excursion: excursion
        )
        let prefix = gesture == .swipeUpCapitalize
            ? buildSwipeUpExcursion(from: origin, targetX: targetX, excursion: excursion)
            : buildLoopExcursion(from: origin, targetX: targetX, keyWidth: keyWidth, excursion: excursion)
        guard let lastPrefixTime = prefix.last?.time else { return base }
        let shifted = base.dropFirst().map {
            HumanSwipeSample(point: $0.point, time: lastPrefixTime + max($0.time, 0.035))
        }
        return prefix + shifted
    }

    private static func excursionTargetX(
        origin: CGPoint,
        nextCentre: CGPoint?,
        keyWidth: CGFloat,
        excursion: SwipeExcursionGeometry
    ) -> CGFloat {
        guard let nextCentre, abs(nextCentre.x - origin.x) < 0.35 * keyWidth, nextCentre.y > origin.y else {
            return origin.x
        }
        let preferredShift = origin.x < (excursion.boardMinX + excursion.boardMaxX) / 2
            ? 0.45 * keyWidth : -0.45 * keyWidth
        return min(max(origin.x + preferredShift, excursion.boardMinX + 8), excursion.boardMaxX - 8)
    }

    private static func buildSwipeUpExcursion(
        from origin: CGPoint,
        targetX: CGFloat,
        excursion: SwipeExcursionGeometry
    ) -> [HumanSwipeSample] {
        let apex = CGPoint(x: targetX, y: excursion.barMinY + 5)
        var samples = [
            HumanSwipeSample(point: origin, time: 0),
            HumanSwipeSample(point: origin, time: 0.055),
        ]
        var elapsed: TimeInterval = 0.055
        appendLinearSegment(from: origin, to: apex, elapsed: &elapsed, into: &samples)
        appendLinearSegment(from: apex, to: origin, elapsed: &elapsed, into: &samples)
        return samples
    }

    private static func buildLoopExcursion(
        from origin: CGPoint,
        targetX: CGFloat,
        keyWidth: CGFloat,
        excursion: SwipeExcursionGeometry
    ) -> [HumanSwipeSample] {
        let radiusX = max(0.28 * keyWidth, 15)
        let radiusY: CGFloat = 15
        let loopCenterY = excursion.barMinY + 20
        let loopCenterX = min(max(targetX, excursion.boardMinX + radiusX + 6), excursion.boardMaxX - radiusX - 6)
        let entry = CGPoint(x: loopCenterX, y: excursion.barMinY + 5)
        var samples = [
            HumanSwipeSample(point: origin, time: 0),
            HumanSwipeSample(point: origin, time: 0.055),
        ]
        var elapsed: TimeInterval = 0.055
        appendLinearSegment(from: origin, to: entry, elapsed: &elapsed, into: &samples)
        let loopSteps = 20
        let totalAngle = 2.7 * Double.pi
        for step in 1 ... loopSteps {
            let theta = -0.5 * Double.pi + totalAngle * Double(step) / Double(loopSteps)
            elapsed += 0.025
            samples.append(HumanSwipeSample(
                point: CGPoint(
                    x: loopCenterX + radiusX * CGFloat(cos(theta)),
                    y: loopCenterY + radiusY * CGFloat(sin(theta))
                ),
                time: elapsed
            ))
        }
        if let exit = samples.last?.point {
            appendLinearSegment(from: exit, to: origin, elapsed: &elapsed, into: &samples)
        }
        return samples
    }

    private static func appendLinearSegment(
        from start: CGPoint,
        to end: CGPoint,
        elapsed: inout TimeInterval,
        into samples: inout [HumanSwipeSample]
    ) {
        let steps = 5
        let stepTime: TimeInterval = 0.022
        for step in 1 ... steps {
            let frac = CGFloat(step) / CGFloat(steps)
            elapsed += stepTime
            samples.append(HumanSwipeSample(
                point: CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac),
                time: elapsed
            ))
        }
    }
}
