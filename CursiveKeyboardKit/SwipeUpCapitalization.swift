import AudioToolbox
import UIKit

/// Excursion detection and path excision for Swype-style swipe-up capitalization (`docs/roadmap.md` §5.1).
///
/// Starting on the first letter, dragging above the top key row into the suggestions bar and continuing
/// through the rest of the word capitalizes that word's first letter while keeping its lowercase form in
/// the bar. Lifting immediately above the top row inserts the single capital letter.
nonisolated enum SwipeUpCapitalization {
    /// Result of preparing a capitalized swipe's samples for decoding.
    enum PreparedSwipe: Equatable {
        case singleLetter(String)
        case word([(CGPoint, TimeInterval)])

        static func == (lhs: PreparedSwipe, rhs: PreparedSwipe) -> Bool {
            switch (lhs, rhs) {
            case let (.singleLetter(left), .singleLetter(right)):
                return left == right
            case let (.word(left), .word(right)):
                guard left.count == right.count else { return false }
                return zip(left, right).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            default:
                return false
            }
        }
    }

    private static let minOriginDwell: TimeInterval = 0.035
    private static let minBridgeDuration: TimeInterval = 0.035
    private static let maxBridgeDuration: TimeInterval = 0.11
    private static let kneeCosThreshold: CGFloat = 0.88
    private static let originHitMargin: CGFloat = 4
    private static let firstKeyDriftMultiplier: CGFloat = 1.5

    /// Y threshold (in `KeyboardView` coordinates) that a swipe must reach above the top key row
    /// to trigger swipe-up capitalization, clamped inside the suggestions bar.
    static func capY(topKeyMinY: CGFloat, rowHeight: CGFloat, topBarHeight: CGFloat = 40) -> CGFloat {
        let depth = min(max(0.7 * rowHeight - topKeyMinY, 16), topBarHeight - 6)
        return -depth
    }

    /// Whether the finger can still trigger swipe-up capitalization at `point`.
    /// Disables the trigger once the finger travels sideways away from the starting letter on the keys,
    /// preventing accidental capitalization from mid-word top-row overshoots.
    static func allowsTrigger(
        at point: CGPoint, originX: CGFloat, keyWidth: CGFloat, topKeyMinY: CGFloat
    ) -> Bool {
        if point.y >= topKeyMinY, abs(point.x - originX) > firstKeyDriftMultiplier * keyWidth {
            return false
        }
        return true
    }

    /// Laid-out keyboard geometry needed to trim and bridge an upward excursion.
    struct Geometry: Sendable {
        let originFrame: CGRect
        let originLetter: String?
        let topKeyMinY: CGFloat
        let topRowMidY: CGFloat
        var capY: CGFloat = -22
        var keyWidth: CGFloat = 36
        var rowHeight: CGFloat = 44
    }

    /// Classifies a gesture-capitalized stroke as a single capital letter or a word path with the
    /// off-keyboard excursion excised so the swipe encoder sees a clean `L1 → L2` trajectory.
    static func prepare(
        samples: [(CGPoint, TimeInterval)],
        geometry: Geometry,
        allCaps: Bool = false,
        visitsOtherKeyAfter: (Int) -> Bool
    ) -> PreparedSwipe {
        guard let firstPeak = samples.firstIndex(where: { $0.0.y <= geometry.capY })
            ?? samples.firstIndex(where: { $0.0.y < geometry.topKeyMinY })
        else { return .word(samples) }

        let excursionStart = samples[..<firstPeak].lastIndex { $0.0.y >= geometry.topKeyMinY } ?? 0
        let endPeak = allCaps
            ? finalPeakIndex(in: samples, firstPeak: firstPeak, originX: geometry.originFrame.midX, geometry: geometry)
            : firstPeak
        guard endPeak + 1 < samples.count,
              let firstReentry = samples[(endPeak + 1)...].firstIndex(where: { $0.0.y >= geometry.topKeyMinY }),
              isMultiKeyContinuation(
                  samples: samples, firstReentry: firstReentry, geometry: geometry,
                  visitsOtherKeyAfter: visitsOtherKeyAfter
              )
        else {
            return geometry.originLetter.map(PreparedSwipe.singleLetter) ?? .word(samples)
        }

        let originBounds = geometry.originFrame.insetBy(dx: -originHitMargin, dy: -originHitMargin)
        let launchIndex = samples[...excursionStart].lastIndex { originBounds.contains($0.0) } ?? 0
        let apexPoint = samples[excursionStart ... firstReentry].min { $0.0.y < $1.0.y }?.0
            ?? samples[endPeak].0
        let landingIndex = findLandingIndex(
            samples: samples, firstReentry: firstReentry, apexPoint: apexPoint, geometry: geometry
        )
        return .word(buildBridgedPath(
            samples: samples, launchIndex: launchIndex, landingIndex: landingIndex, geometry: geometry
        ))
    }

    private static func isMultiKeyContinuation(
        samples: [(CGPoint, TimeInterval)],
        firstReentry: Int,
        geometry: Geometry,
        visitsOtherKeyAfter: (Int) -> Bool
    ) -> Bool {
        guard visitsOtherKeyAfter(firstReentry), let last = samples.last else { return false }
        let post = samples[firstReentry...]
        let maxY = post.map(\.0.y).max() ?? last.0.y
        let chord = hypot(last.0.x - samples[firstReentry].0.x, last.0.y - samples[firstReentry].0.y)
        return maxY >= geometry.topKeyMinY + 0.18 * geometry.rowHeight || chord >= 0.55 * geometry.keyWidth
    }

    private static func findLandingIndex(
        samples: [(CGPoint, TimeInterval)],
        firstReentry: Int,
        apexPoint: CGPoint,
        geometry: Geometry
    ) -> Int {
        let keyWidth = max(geometry.keyWidth, 1)
        let lastPoint = samples[samples.count - 1].0
        var endClusterStart = samples.count - 1
        while endClusterStart > firstReentry,
              hypot(samples[endClusterStart - 1].0.x - lastPoint.x,
                    samples[endClusterStart - 1].0.y - lastPoint.y) <= 0.35 * keyWidth
        {
            endClusterStart -= 1
        }
        let minStep = 0.45 * keyWidth
        for index in firstReentry ..< endClusterStart {
            guard let ahead = ((index + 1) ..< samples.count).first(where: {
                hypot(samples[$0].0.x - samples[index].0.x, samples[$0].0.y - samples[index].0.y) >= minStep
            }) else { break }
            let inX = samples[index].0.x - apexPoint.x
            let inY = samples[index].0.y - apexPoint.y
            let outX = samples[ahead].0.x - samples[index].0.x
            let outY = samples[ahead].0.y - samples[index].0.y
            let inNorm = hypot(inX, inY)
            let outNorm = hypot(outX, outY)
            guard inNorm > 1e-3, outNorm > 1e-3 else { continue }
            let cosine = (inX * outX + inY * outY) / (inNorm * outNorm)
            if cosine < kneeCosThreshold || outY < -1 {
                return kneeVertex(
                    samples: samples, range: index ... min(ahead, endClusterStart),
                    from: apexPoint, to: samples[ahead].0
                )
            }
        }
        if let velocityKnee = findRowOneVelocityKnee(
            samples: samples, firstReentry: firstReentry, endClusterStart: endClusterStart, geometry: geometry
        ) {
            return velocityKnee
        }
        if min(geometry.originFrame.midY, lastPoint.y) > geometry.topRowMidY + 0.30 * geometry.rowHeight {
            return endClusterStart
        }
        let capTargetY = min(geometry.topRowMidY, samples[endClusterStart].0.y)
        var landing = firstReentry
        while landing < endClusterStart, samples[landing].0.y < capTargetY {
            landing += 1
        }
        return landing
    }

    private static func kneeVertex(
        samples: [(CGPoint, TimeInterval)],
        range: ClosedRange<Int>,
        from start: CGPoint,
        to end: CGPoint
    ) -> Int {
        let segX = end.x - start.x
        let segY = end.y - start.y
        let segLen = hypot(segX, segY)
        guard segLen > 1e-3 else { return range.lowerBound }
        var bestIndex = range.lowerBound
        var bestDist: CGFloat = -1
        for index in range {
            let point = samples[index].0
            let cross = abs(segX * (start.y - point.y) - (start.x - point.x) * segY)
            let dist = cross / segLen
            if dist > bestDist {
                bestDist = dist
                bestIndex = index
            }
        }
        return bestIndex
    }

    private static func buildBridgedPath(
        samples: [(CGPoint, TimeInterval)],
        launchIndex: Int,
        landingIndex: Int,
        geometry: Geometry
    ) -> [(CGPoint, TimeInterval)] {
        let minY = geometry.topKeyMinY
        var result: [(CGPoint, TimeInterval)] = []
        result.reserveCapacity(launchIndex + 8 + (samples.count - landingIndex))
        for index in 0 ... launchIndex {
            let point = samples[index].0
            result.append((CGPoint(x: point.x, y: max(minY, point.y)), samples[index].1))
        }
        var currentTime = result[result.count - 1].1
        let launchPoint = result[result.count - 1].0
        if currentTime - result[0].1 < minOriginDwell {
            currentTime = result[0].1 + minOriginDwell
            result.append((launchPoint, currentTime))
        }
        let landingRaw = samples[landingIndex].0
        let landingPoint = CGPoint(x: landingRaw.x, y: max(minY, landingRaw.y))
        let chord = hypot(landingPoint.x - launchPoint.x, landingPoint.y - launchPoint.y)
        let bridgeDuration = min(
            maxBridgeDuration, max(minBridgeDuration, 0.025 + 0.020 * (chord / max(geometry.keyWidth, 1)))
        )
        let bridgeSteps = max(1, Int((bridgeDuration * 60).rounded()))
        for step in 1 ..< bridgeSteps {
            let fraction = CGFloat(step) / CGFloat(bridgeSteps)
            let point = CGPoint(
                x: launchPoint.x + (landingPoint.x - launchPoint.x) * fraction,
                y: launchPoint.y + (landingPoint.y - launchPoint.y) * fraction
            )
            result.append((point, currentTime + bridgeDuration * TimeInterval(fraction)))
        }
        let landingStart = currentTime + bridgeDuration
        let timeShift = samples[landingIndex].1 - landingStart
        for index in landingIndex ..< samples.count {
            let sample = samples[index]
            let clamped = CGPoint(x: sample.0.x, y: max(minY, sample.0.y))
            result.append((clamped, sample.1 - timeShift))
        }
        return result
    }
}

extension KeyboardView {
    private var topKeyMinY: CGFloat {
        keyViews.first?.first?.frame.minY ?? 0
    }

    private var topRowMidY: CGFloat {
        keyViews.first?.first?.frame.midY ?? 20
    }

    private var topRowHeight: CGFloat {
        keyViews.first?.first?.frame.height ?? 44
    }

    func swipeUpCapY(for originKey: KeyCapView) -> CGFloat {
        let rowHeight = max(topRowHeight, originKey.bounds.height)
        return SwipeUpCapitalization.capY(
            topKeyMinY: topKeyMinY, rowHeight: rowHeight, topBarHeight: Self.topBarHeight
        )
    }

    func updateSwipeUpCapitalization(_ tracking: inout SwipeTracking, with new: [(CGPoint, TimeInterval)]) {
        guard language.script.hasCase, settings.swipeUpToCapitalize, currentLayer == .letters, !tracking.isTwoThumbs
        else { return }
        let capY = swipeUpCapY(for: tracking.originKey)
        let keyWidth = tracking.originKey.bounds.width
        let minY = topKeyMinY
        for (point, _) in new {
            if tracking.allCapsBySwipeUp { break }
            if !tracking.capitalizedBySwipeUp {
                guard tracking.canTriggerSwipeUpCap else { break }
                if point.y <= capY {
                    tracking.capitalizedBySwipeUp = true
                    tracking.swipeUpLoopPoints = [point]
                    playSwipeUpCapitalizeTap()
                } else if !SwipeUpCapitalization.allowsTrigger(
                    at: point, originX: tracking.origin.x, keyWidth: keyWidth, topKeyMinY: minY
                ) {
                    tracking.canTriggerSwipeUpCap = false
                }
            } else {
                updateAllCapsState(&tracking, at: point, capY: capY, keyWidth: keyWidth, minY: minY)
            }
        }
    }

    private func updateAllCapsState(
        _ tracking: inout SwipeTracking, at point: CGPoint, capY: CGFloat, keyWidth: CGFloat, minY: CGFloat
    ) {
        if point.y < minY {
            if tracking.swipeUpReturnedToKeys, tracking.canTriggerSwipeUpCap, point.y <= capY {
                tracking.allCapsBySwipeUp = true
                playSwipeUpCapitalizeTap()
            } else if !tracking.swipeUpReturnedToKeys {
                SwipeUpCapitalization.appendLoopSample(point, to: &tracking.swipeUpLoopPoints, keyWidth: keyWidth)
                if SwipeUpCapitalization.detectsLoop(in: tracking.swipeUpLoopPoints, keyWidth: keyWidth) {
                    tracking.allCapsBySwipeUp = true
                    playSwipeUpCapitalizeTap()
                }
            }
        } else {
            tracking.swipeUpReturnedToKeys = true
            tracking.swipeUpLoopPoints.removeAll(keepingCapacity: false)
            if !SwipeUpCapitalization.allowsTrigger(
                at: point, originX: tracking.origin.x, keyWidth: keyWidth, topKeyMinY: minY
            ) {
                tracking.canTriggerSwipeUpCap = false
            }
        }
    }

    private func playSwipeUpCapitalizeTap() {
        swipeUpHapticCount += 1
        if settings.keyHapticsEnabled {
            AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
        }
    }

    func prepareSwipeJob(
        samples: [(CGPoint, TimeInterval)], tracking: SwipeTracking
    ) -> (path: SwipePath, singleLetter: String?) {
        let isTwoThumbs = tracking.isTwoThumbs || !tracking.hops.isEmpty
        if tracking.capitalizedBySwipeUp {
            let originLetter: String? = if case let .character(char) = tracking.originKey.spec.action {
                char
            } else {
                nil
            }
            let capY = swipeUpCapY(for: tracking.originKey)
            let prepared = SwipeUpCapitalization.prepare(
                samples: samples,
                geometry: .init(
                    originFrame: tracking.originKey.frame,
                    originLetter: originLetter,
                    topKeyMinY: topKeyMinY,
                    topRowMidY: topRowMidY,
                    capY: capY,
                    keyWidth: tracking.originKey.bounds.width,
                    rowHeight: topRowHeight
                ),
                allCaps: tracking.allCapsBySwipeUp
            ) { startIndex in
                samples[startIndex...].contains { point, _ in
                    if let hit = key(at: point) { return hit !== tracking.originKey }
                    return false
                }
            }
            switch prepared {
            case let .singleLetter(letter):
                var path = normalizedPath(
                    modelSamples(samples, hops: tracking.hops), startTime: tracking.startTime
                )
                path.isTwoThumbs = isTwoThumbs
                path.capitalizesFirstLetter = true
                return (path, letter)
            case let .word(excised):
                var path = normalizedPath(
                    modelSamples(excised, hops: tracking.hops), startTime: tracking.startTime
                )
                path.isTwoThumbs = isTwoThumbs
                path.capitalizesFirstLetter = true
                path.capitalizesAllLetters = tracking.allCapsBySwipeUp
                return (path, nil)
            }
        }
        var path = normalizedPath(modelSamples(samples, hops: tracking.hops), startTime: tracking.startTime)
        path.isTwoThumbs = isTwoThumbs
        return (path, nil)
    }
}
