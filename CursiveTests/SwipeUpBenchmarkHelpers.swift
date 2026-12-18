@testable import CursiveKeyboardKit
import Foundation
import UIKit

/// Synthetic upward-tick grafting, coordinate inverse mapping, and legacy `1.0` reference
/// excision used by `SwipeUpBenchmarkTests`.
nonisolated enum SwipeUpBenchmarkHelpers {
    struct RawPoint: Decodable {
        let x: Double
        let y: Double
        let t: Double
    }

    struct DualFingerFlag: Decodable {
        let isSet: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let flag = try? container.decode(Bool.self) {
                isSet = flag
            } else {
                isSet = try container.decode(Int.self) != 0
            }
        }
    }

    struct RawRecord: Decodable {
        let word: String
        let sentence: String?
        let wordIdx: Int?
        let layout: String?
        let language: String?
        let distance: Double?
        let dualFinger: DualFingerFlag?
        let data: [RawPoint]
    }

    enum TickRegime: String, CaseIterable {
        case natural
        case fastFlick
    }

    struct TickGeometry {
        let kL2: Int
        let originKey: KeyCapView
        let capY: CGFloat
        let topKeyMinY: CGFloat
        let regime: TickRegime
    }

    struct BenchCase {
        let word: String
        let context: [String]
        let secondLetterRow: Int
        let isTwoLetter: Bool
        let originKey: KeyCapView
        let baseline: [(CGPoint, TimeInterval)]
        let naturalTick: [(CGPoint, TimeInterval)]
        let fastFlickTick: [(CGPoint, TimeInterval)]
    }

    /// Faithful copy of Cursive `1.0` / `1.1` (`topRowMidY` cutoff + `20 ms` jump) for A/B testing.
    static func legacyPrepare(
        samples: [(CGPoint, TimeInterval)],
        geometry: SwipeUpCapitalization.Geometry,
        visitsOtherKeyAfter: (Int) -> Bool
    ) -> SwipeUpCapitalization.PreparedSwipe {
        guard let firstAbove = samples.firstIndex(where: { $0.0.y < geometry.topKeyMinY }) else {
            return .word(samples)
        }
        guard let firstReentry = samples[(firstAbove + 1)...].firstIndex(where: { $0.0.y >= geometry.topKeyMinY }),
              visitsOtherKeyAfter(firstReentry)
        else {
            return geometry.originLetter.map(SwipeUpCapitalization.PreparedSwipe.singleLetter) ?? .word(samples)
        }
        let originBounds = geometry.originFrame.insetBy(dx: -4, dy: -4)
        let launchIndex = samples[..<firstAbove].lastIndex { originBounds.contains($0.0) } ?? 0
        var reentryIndex = firstReentry
        while reentryIndex + 1 < samples.count, samples[reentryIndex].0.y < geometry.topRowMidY {
            reentryIndex += 1
        }
        var bridged = Array(samples[0 ... launchIndex])
        let saved = max(0, samples[reentryIndex].1 - samples[launchIndex].1 - 0.02)
        for (point, time) in samples[reentryIndex...] {
            bridged.append((point, time - saved))
        }
        return .word(bridged)
    }

    static func asciiLetters(for word: String) -> [String]? {
        let letters = word.lowercased().filter(\.isLetter).map(String.init)
        guard letters.count >= 2,
              letters.allSatisfy({ $0.count == 1 && ("a" ... "z").contains($0) })
        else { return nil }
        return letters
    }

    static func contextWords(from record: RawRecord) -> [String] {
        guard let sentence = record.sentence, let index = record.wordIdx, index > 0 else { return [] }
        let prefix = sentence.replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace).prefix(index).joined(separator: " ")
        return SwipeContext.words(before: prefix.isEmpty ? "" : prefix + " ")
    }

    @MainActor
    static func mapToKeyboardView(
        _ rawPoints: [RawPoint], frame: LetterFrame, bounds: CGRect
    ) -> [(CGPoint, TimeInterval)] {
        guard let firstTime = rawPoints.first?.t else { return [] }
        return rawPoints.map { raw in
            let normX = frame.originX + (raw.x - frame.target.minX) / frame.xScale
            let normY = frame.originY + (raw.y - frame.target.minY) / frame.yScale
            let point = CGPoint(x: normX * bounds.width, y: normY * bounds.height)
            return (point, max(0, (raw.t - firstTime) / 1000.0))
        }
    }

    static func secondLetterIndex(
        samples: [(CGPoint, TimeInterval)],
        letters: [String],
        centers: [String: CGPoint],
        keyWidth: CGFloat
    ) -> Int? {
        guard samples.count >= 4, letters.count >= 2,
              let center1 = centers[letters[0]],
              let center2 = centers[letters[1]]
        else { return nil }
        if letters.count == 2 {
            guard let lastPoint = samples.last?.0 else { return nil }
            let threshold = 0.40 * keyWidth
            if let hit = samples.firstIndex(where: { hypot($0.0.x - lastPoint.x, $0.0.y - lastPoint.y) <= threshold }),
               hit >= 1, hit < samples.count - 1
            {
                return hit
            }
            return max(1, samples.count / 2)
        }
        guard let center3 = centers[letters[2]] else { return nil }
        let upperBound = min(samples.count - 2, max(3, Int(Double(samples.count) * 0.60)))
        guard upperBound >= 2 else { return nil }
        let departure = (1 ..< upperBound).first {
            hypot(samples[$0].0.x - center1.x, samples[$0].0.y - center1.y) >= 0.45 * keyWidth
        } ?? 1
        var searchEnd = upperBound
        if letters[2] != letters[1],
           let hitL3 = (departure ..< upperBound).first(where: {
               hypot(samples[$0].0.x - center3.x, samples[$0].0.y - center3.y) <= 0.45 * keyWidth
           }),
           hitL3 > departure
        {
            searchEnd = hitL3
        }
        guard departure < searchEnd else { return departure }
        var bestIndex = departure
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for index in departure ... searchEnd {
            let dist = hypot(samples[index].0.x - center2.x, samples[index].0.y - center2.y)
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = index
            }
        }
        return bestIndex
    }

    @MainActor
    static func makeTickTrajectory(
        samples: [(CGPoint, TimeInterval)],
        tickGeometry: TickGeometry
    ) -> [(CGPoint, TimeInterval)] {
        let step: TimeInterval = 1.0 / 120.0
        let kL2 = tickGeometry.kL2
        var prefix: [(CGPoint, TimeInterval)] = []
        let startPoint = samples[0].0
        if tickGeometry.regime == .natural {
            for sample in samples[..<kL2] where sample.1 - samples[0].1 <= 0.030 {
                prefix.append((sample.0, sample.1 - samples[0].1))
                if prefix.count >= 4 { break }
            }
        }
        if prefix.isEmpty {
            prefix.append((startPoint, 0))
        }
        var currentTime = prefix.last?.1 ?? 0
        let launchPoint = prefix.last?.0 ?? startPoint
        let targetPoint = samples[kL2].0
        if tickGeometry.regime == .fastFlick, tickGeometry.originKey.frame.minY <= tickGeometry.topKeyMinY + 4 {
            currentTime += step
            prefix.append((CGPoint(x: launchPoint.x, y: tickGeometry.topKeyMinY - 1.5), currentTime))
            currentTime += step
            prefix.append((CGPoint(x: launchPoint.x + 2, y: tickGeometry.topKeyMinY + 2.0), currentTime))
        }
        let apexOffsetRatio: CGFloat = tickGeometry.regime == .natural ? 0.28 : 0.38
        let apexY = tickGeometry.regime == .natural ? tickGeometry.capY - 8 : tickGeometry.capY - 6
        let apex = CGPoint(x: launchPoint.x + apexOffsetRatio * (targetPoint.x - launchPoint.x), y: apexY)
        let fromPoint = prefix.last?.0 ?? launchPoint
        appendLine(from: fromPoint, to: apex, count: 7, time: &currentTime, into: &prefix)
        appendLine(from: apex, to: targetPoint, count: 8, time: &currentTime, into: &prefix)
        let baseTime = samples[kL2].1
        let originHeight = tickGeometry.originKey.frame.height
        for sample in samples[(kL2 + 1)...] {
            var point = sample.0
            if tickGeometry.regime == .fastFlick, targetPoint.y <= originHeight + tickGeometry.topKeyMinY,
               samples.count - kL2 <= 4, point.y < tickGeometry.topKeyMinY + 0.28 * originHeight
            {
                point.y = tickGeometry.topKeyMinY + 0.26 * originHeight
            }
            prefix.append((point, currentTime + max(0.001, sample.1 - baseTime)))
        }
        return prefix
    }

    private static func appendLine(
        from start: CGPoint,
        to end: CGPoint,
        count: Int,
        time: inout TimeInterval,
        into output: inout [(CGPoint, TimeInterval)]
    ) {
        let stepDuration: TimeInterval = 1.0 / 120.0
        for index in 1 ... count {
            time += stepDuration
            let fraction = CGFloat(index) / CGFloat(count)
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            output.append((point, time))
        }
    }
}
