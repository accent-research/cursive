import CoreGraphics
import Foundation

/// Loop and double-dip `ALL CAPS` detection for swipe-up capitalization (`docs/roadmap.md` §5.1).
///
/// While a swipe-up excursion stays above the top key row, a closed loop (`≥ 270°` net signed
/// turning angle with minimum diameter and arc length) upgrades the stroke to `ALL CAPS`.
/// Returning to the starting key and dipping above `capY` a second time before leaving the
/// origin key upgrades it as well.
extension SwipeUpCapitalization {
    private static let loopStepFraction: CGFloat = 0.14
    private static let loopMinAngle: CGFloat = 4.71
    private static let loopMinWidthFraction: CGFloat = 0.30
    private static let loopMinHeightFraction: CGFloat = 0.25
    private static let loopMinArcFraction: CGFloat = 1.6

    static func appendLoopSample(_ point: CGPoint, to points: inout [CGPoint], keyWidth: CGFloat) {
        let minStep = max(keyWidth, 1) * loopStepFraction
        guard let last = points.last else {
            points.append(point)
            return
        }
        if hypot(point.x - last.x, point.y - last.y) >= minStep {
            points.append(point)
        }
    }

    static func detectsLoop(in points: [CGPoint], keyWidth: CGFloat) -> Bool {
        guard points.count >= 5 else { return false }
        let unitWidth = max(keyWidth, 1)
        var minX = points[0].x
        var maxX = points[0].x
        var minY = points[0].y
        var maxY = points[0].y
        var arcLength: CGFloat = 0
        var signedAngle: CGFloat = 0

        for idx in 1 ..< points.count {
            let point = points[idx]
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
            arcLength += hypot(point.x - points[idx - 1].x, point.y - points[idx - 1].y)
        }
        guard (maxX - minX) >= loopMinWidthFraction * unitWidth,
              (maxY - minY) >= loopMinHeightFraction * unitWidth,
              arcLength >= loopMinArcFraction * unitWidth
        else { return false }

        for idx in 1 ..< (points.count - 1) {
            let prevX = points[idx].x - points[idx - 1].x
            let prevY = points[idx].y - points[idx - 1].y
            let currX = points[idx + 1].x - points[idx].x
            let currY = points[idx + 1].y - points[idx].y
            let cross = prevX * currY - prevY * currX
            let dot = prevX * currX + prevY * currY
            signedAngle += atan2(cross, dot)
        }
        return abs(signedAngle) >= loopMinAngle
    }

    static func finalPeakIndex(
        in samples: [(CGPoint, TimeInterval)],
        firstPeak: Int,
        originX: CGFloat,
        geometry: Geometry
    ) -> Int {
        var lastPeak = firstPeak
        for index in (firstPeak + 1) ..< samples.count {
            let point = samples[index].0
            if point.y < geometry.topKeyMinY {
                if point.y <= geometry.capY {
                    lastPeak = index
                }
            } else if !allowsTrigger(
                at: point, originX: originX, keyWidth: geometry.keyWidth, topKeyMinY: geometry.topKeyMinY
            ) {
                break
            }
        }
        return lastPeak
    }
}
