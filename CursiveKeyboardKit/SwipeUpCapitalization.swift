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

    private static let excursionBridgeDuration: TimeInterval = 0.02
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
    }

    /// Classifies a gesture-capitalized stroke as a single capital letter or a word path with the
    /// off-keyboard excursion excised so the swipe encoder sees a clean key-to-key trajectory.
    static func prepare(
        samples: [(CGPoint, TimeInterval)],
        geometry: Geometry,
        visitsOtherKeyAfter: (Int) -> Bool
    ) -> PreparedSwipe {
        guard let firstAbove = samples.firstIndex(where: { $0.0.y < geometry.topKeyMinY }) else {
            return .word(samples)
        }
        guard let firstReentry = samples[(firstAbove + 1)...].firstIndex(where: { $0.0.y >= geometry.topKeyMinY }),
              visitsOtherKeyAfter(firstReentry)
        else {
            return geometry.originLetter.map(PreparedSwipe.singleLetter) ?? .word(samples)
        }

        let originBounds = geometry.originFrame.insetBy(dx: -originHitMargin, dy: -originHitMargin)
        let launchIndex = samples[..<firstAbove].lastIndex { originBounds.contains($0.0) } ?? 0

        var reentryIndex = firstReentry
        while reentryIndex + 1 < samples.count, samples[reentryIndex].0.y < geometry.topRowMidY {
            reentryIndex += 1
        }

        var bridged = Array(samples[0 ... launchIndex])
        let saved = max(0, samples[reentryIndex].1 - samples[launchIndex].1 - excursionBridgeDuration)
        for (point, time) in samples[reentryIndex...] {
            bridged.append((point, time - saved))
        }
        return .word(bridged)
    }
}

extension KeyboardView {
    private var topKeyMinY: CGFloat {
        keyViews.first?.first?.frame.minY ?? 0
    }

    private var topRowMidY: CGFloat {
        keyViews.first?.first?.frame.midY ?? 20
    }

    func swipeUpCapY(for originKey: KeyCapView) -> CGFloat {
        let rowHeight = max(keyViews.first?.first?.frame.height ?? 0, originKey.bounds.height)
        return SwipeUpCapitalization.capY(
            topKeyMinY: topKeyMinY, rowHeight: rowHeight, topBarHeight: Self.topBarHeight
        )
    }

    func updateSwipeUpCapitalization(_ tracking: inout SwipeTracking, with new: [(CGPoint, TimeInterval)]) {
        guard settings.swipeUpToCapitalize, currentLayer == .letters, !tracking.isTwoThumbs else { return }
        let capY = swipeUpCapY(for: tracking.originKey)
        let keyWidth = tracking.originKey.bounds.width
        let minY = topKeyMinY
        for (point, _) in new {
            if tracking.capitalizedBySwipeUp || !tracking.canTriggerSwipeUpCap { break }
            if point.y <= capY {
                tracking.capitalizedBySwipeUp = true
                playSwipeUpCapitalizeTap()
            } else if !SwipeUpCapitalization.allowsTrigger(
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
            let prepared = SwipeUpCapitalization.prepare(
                samples: samples,
                geometry: .init(
                    originFrame: tracking.originKey.frame,
                    originLetter: originLetter,
                    topKeyMinY: topKeyMinY,
                    topRowMidY: topRowMidY
                )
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
                return (path, nil)
            }
        }
        var path = normalizedPath(modelSamples(samples, hops: tracking.hops), startTime: tracking.startTime)
        path.isTwoThumbs = isTwoThumbs
        return (path, nil)
    }
}
