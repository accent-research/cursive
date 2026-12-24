import CoreGraphics
import Foundation

nonisolated extension SwipeUpCapitalization {
    /// Detects an intentional deceleration / dwell over a Row-0 second letter during a collinear
    /// vertical swipe-up dive (`docs/roadmap.md` §5.3.1), while ignoring uniform-speed flyovers.
    static func findRowOneVelocityKnee(
        samples: [(CGPoint, TimeInterval)],
        firstReentry: Int,
        endClusterStart: Int,
        geometry: Geometry
    ) -> Int? {
        let keyWidth = max(geometry.keyWidth, 1)
        let rowOneBottom = geometry.topKeyMinY + geometry.rowHeight
        let originOnRowOne = geometry.originFrame.midY <= rowOneBottom
        guard firstReentry < endClusterStart else { return nil }
        guard samples[firstReentry ... endClusterStart].contains(where: { $0.0.y > rowOneBottom }) else {
            return nil
        }

        var bestIndex: Int?
        var minSpeed = CGFloat.greatestFiniteMagnitude
        for index in firstReentry ..< endClusterStart {
            let point = samples[index].0
            guard point.y >= geometry.topKeyMinY, point.y <= rowOneBottom else { continue }
            if originOnRowOne, abs(point.x - geometry.originFrame.midX) < 0.55 * keyWidth { continue }
            guard let speed = localSpeed(in: samples, at: index) else { continue }
            if speed < minSpeed {
                minSpeed = speed
                bestIndex = index
            }
        }
        guard let minIndex = bestIndex else { return nil }

        let approachStart = max(1, firstReentry - 2)
        let approachSpeed = (approachStart ... minIndex).compactMap { localSpeed(in: samples, at: $0) }.max() ?? 0
        let departPoint = samples[minIndex].0
        let departUpper = min(samples.count - 2, endClusterStart)
        let departSpeed = (minIndex ... departUpper)
            .filter { hypot(samples[$0].0.x - departPoint.x, samples[$0].0.y - departPoint.y) >= 0.35 * keyWidth }
            .compactMap { localSpeed(in: samples, at: $0) }.max() ?? 0
        guard departSpeed > 0 else { return nil }

        let dwell = localDwell(in: samples, around: minIndex, radius: 0.30 * keyWidth)
        let referenceMin = min(approachSpeed, departSpeed)
        let referenceMax = max(approachSpeed, departSpeed)
        if minSpeed <= 0.48 * referenceMin || (dwell >= 0.024 && minSpeed <= 0.65 * referenceMax) {
            return minIndex
        }
        return nil
    }

    private static func localSpeed(in samples: [(CGPoint, TimeInterval)], at index: Int) -> CGFloat? {
        guard index > 0, index + 1 < samples.count else { return nil }
        for offset in [1, 2] {
            let low = max(0, index - offset)
            let high = min(samples.count - 1, index + offset)
            let elapsed = samples[high].1 - samples[low].1
            if elapsed >= 0.004 {
                let dx = samples[high].0.x - samples[low].0.x
                let dy = samples[high].0.y - samples[low].0.y
                return hypot(dx, dy) / CGFloat(elapsed)
            }
        }
        return nil
    }

    private static func localDwell(
        in samples: [(CGPoint, TimeInterval)], around index: Int, radius: CGFloat
    ) -> TimeInterval {
        let anchor = samples[index].0
        var low = index
        while low > 0, hypot(samples[low - 1].0.x - anchor.x, samples[low - 1].0.y - anchor.y) <= radius {
            low -= 1
        }
        var high = index
        while high + 1 < samples.count,
              hypot(samples[high + 1].0.x - anchor.x, samples[high + 1].0.y - anchor.y) <= radius
        {
            high += 1
        }
        return max(0, samples[high].1 - samples[low].1)
    }
}
