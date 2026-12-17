import UIKit

/// Soft tap-vs-short-swipe classification for short strokes (`0.55–1.0` key units) between
/// adjacent keys (`docs/roadmap.md` Priority 5.3b).
nonisolated enum SoftShortSwipe {
    /// Minimum normalized key-aspect displacement for a lift-time soft short-swipe check.
    static let softDistanceFloor: CGFloat = 0.55
    static let minSampleCount = 5
    static let minDuration: TimeInterval = 0.095
    static let maxDuration: TimeInterval = 0.80
    static let minHeadingCosine: CGFloat = 0.50
    static let maxPathDirectnessRatio: CGFloat = 1.8
    static let minTwoLetterFrequency: UInt8 = 164
    static let minThreeLetterFrequency: UInt8 = 175

    /// Geometry and sample summary evaluated when a finger lifts before hitting `isSwipe`.
    struct StrokeInput: Sendable {
        var samples: [(CGPoint, TimeInterval)]
        var originKeyCenter: CGPoint
        var endKeyCenter: CGPoint
        var keySize: CGSize
        var tapDriftThreshold: CGFloat
    }

    /// Distance normalized by key aspect: portrait letter keys scale isotropically by width,
    /// while wide-and-short keys (`ClearFlow`, `KASROZ`, landscape, iPad full-width) scale
    /// vertical travel by key height so cross-row glides (`i → n`) register naturally.
    static func aspectDistance(from origin: CGPoint, to point: CGPoint, keySize: CGSize) -> CGFloat {
        let scaleX = max(keySize.width, 1)
        let scaleY = max(min(keySize.width, keySize.height), 1)
        return hypot((point.x - origin.x) / scaleX, (point.y - origin.y) / scaleY)
    }

    /// Returns true when an unpromoted lift across two distinct keys matches deliberate
    /// short-swipe kinematics rather than a ballistic tap drift.
    static func qualifies(_ input: StrokeInput) -> Bool {
        guard input.samples.count >= minSampleCount,
              let first = input.samples.first,
              let last = input.samples.last
        else { return false }

        let duration = last.1 - first.1
        guard duration >= minDuration, duration <= maxDuration else { return false }

        let minAspect = softDistanceFloor * input.tapDriftThreshold
        let endAspect = aspectDistance(from: first.0, to: last.0, keySize: input.keySize)
        guard endAspect >= minAspect else { return false }

        let dx = last.0.x - first.0.x
        let dy = last.0.y - first.0.y
        let chord = hypot(dx, dy)
        let keyDeltaX = input.endKeyCenter.x - input.originKeyCenter.x
        let keyDeltaY = input.endKeyCenter.y - input.originKeyCenter.y
        let keySpan = hypot(keyDeltaX, keyDeltaY)
        guard chord > 1, keySpan > 1 else { return false }

        let cosHeading = (dx * keyDeltaX + dy * keyDeltaY) / (chord * keySpan)
        guard cosHeading >= minHeadingCosine else { return false }

        var arcLength: CGFloat = 0
        for index in 1 ..< input.samples.count {
            let prev = input.samples[index - 1].0
            let curr = input.samples[index].0
            arcLength += hypot(curr.x - prev.x, curr.y - prev.y)
        }
        return arcLength / chord <= maxPathDirectnessRatio
    }

    static func asciiLetter(for action: KeyAction) -> String? {
        guard case let .character(text) = action, text.count == 1,
              let ascii = text.lowercased().first?.asciiValue,
              ascii >= 97, ascii <= 122
        else { return nil }
        return String(Character(UnicodeScalar(ascii)))
    }
}

@MainActor
extension KeyboardView {
    /// Checks whether a touch lifting before `isSwipe` across `originKey != endKey` should run
    /// lift-time short-swipe resolution with exact tap fallback if no eligible word matches.
    func tryFinishSoftShortSwipe(
        _ tracking: SwipeTracking, endKey: KeyCapView, lastTouch: UITouch?
    ) -> Bool {
        let extra = lastTouch.map { ($0.location(in: self), $0.timestamp) }
        return tryFinishSoftShortSwipe(tracking, endKey: endKey, endSample: extra)
    }

    func tryFinishSoftShortSwipe(
        _ tracking: SwipeTracking,
        endKey: KeyCapView,
        endSample: (CGPoint, TimeInterval)?
    ) -> Bool {
        guard currentLayer == .letters,
              !tracking.isTwoThumbs,
              !tracking.capitalizedBySwipeUp,
              wordTaps.points.isEmpty,
              endKey !== tracking.originKey,
              let startLetter = SoftShortSwipe.asciiLetter(for: tracking.originKey.spec.action),
              let endLetter = SoftShortSwipe.asciiLetter(for: endKey.spec.action),
              startLetter != endLetter
        else { return false }

        var samples = tracking.samples
        if let endSample, samples.last?.0 != endSample.0 {
            samples.append(endSample)
        }
        let input = SoftShortSwipe.StrokeInput(
            samples: samples,
            originKeyCenter: tracking.originKey.center,
            endKeyCenter: endKey.center,
            keySize: tracking.originKey.bounds.size,
            tapDriftThreshold: CGFloat(settings.tapDriftThreshold)
        )
        guard SoftShortSwipe.qualifies(input), let fallbackPoint = samples.last?.0 else {
            return false
        }

        let prepared = prepareSwipeJob(samples: samples, tracking: tracking)
        endPreviews()
        swipeDecoder.cancelPreviews()
        outbox.steps.append(.resolveShortSwipe(.init(
            path: prepared.path,
            keys: swipeKeys(),
            startLetter: startLetter,
            endLetter: endLetter,
            fallbackAction: endKey.spec.action,
            fallbackPoint: fallbackPoint
        )))
        drainOutbox()
        return true
    }
}
