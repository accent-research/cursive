import UIKit

/// Swipe capture. A finger that lands on a letter (letters layer, keyboard otherwise
/// untouched) is recorded from the start. It stays a tap until it has moved more than one
/// key width from where it landed *and* is over a different key; then it becomes a swipe:
/// the key un-presses, the trail appears, and on lift the path goes to `swipeDecoder`
/// instead of typing a key. Short slides keep the tap behaviour (the key you end on types).
extension KeyboardView {
    /// A finger that may turn into a swipe: it landed on a letter on an otherwise untouched
    /// keyboard. Its path is recorded from the start; `isSwiping` flips once it travels far
    /// enough.
    struct SwipeTracking {
        let touch: ObjectIdentifier
        let origin: CGPoint
        let originKey: KeyCapView
        let startTime: TimeInterval
        var samples: [(CGPoint, TimeInterval)]
        var isSwiping = false
        /// When the last live preview was decoded, and whether one was shown.
        var lastPreview: TimeInterval = 0
        var previewed = false
        /// The context words, read once per swipe for previews.
        var context: [String]?
    }

    /// Time between previews while swiping. A decode takes ~8 ms on the iPhone 14 Pro Max and
    /// runs on the main thread (the decoder isn't thread-safe), so about every sixth frame.
    static let previewInterval: TimeInterval = 0.1

    func beginSwipeTracking(_ touch: UITouch, on key: KeyCapView) {
        let point = touch.location(in: self)
        swipeTracking = SwipeTracking(
            touch: ObjectIdentifier(touch),
            origin: point,
            originKey: key,
            startTime: touch.timestamp,
            samples: [(point, touch.timestamp)]
        )
    }

    /// Records the touch's new samples. Returns true once the touch is a swipe, so the caller
    /// skips tap tracking.
    func trackSwipe(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard var tracking = swipeTracking else { return false }
        // Coalesced touches give the full sampling rate, not just one point per frame.
        let new = (event?.coalescedTouches(for: touch) ?? [touch]).map {
            ($0.location(in: self), $0.timestamp)
        }
        tracking.samples.append(contentsOf: new)
        if tracking.isSwiping {
            trailView.add(new)
        } else if isSwipe(tracking, at: touch.location(in: self)) {
            tracking.isSwiping = true
            cancelHold()
            activeTouches[tracking.touch]?.isPressed = false
            trailView.add(tracking.samples, newStroke: true)
        }
        if tracking.isSwiping, settings.liveSwipePreview,
           touch.timestamp - tracking.lastPreview >= Self.previewInterval
        {
            tracking.lastPreview = touch.timestamp
            let context = tracking.context ?? delegate?.keyboardViewSwipeContext(self) ?? []
            tracking.context = context
            let path = normalizedPath(tracking.samples, startTime: tracking.startTime)
            let candidates = swipeDecoder.preview(path, keys: swipeKeys(), context: context)
            tracking.previewed = true
            swipeTracking = tracking
            delegate?.keyboardView(self, previewSwipe: candidates)
        }
        swipeTracking = tracking
        return tracking.isSwiping
    }

    private func isSwipe(_ tracking: SwipeTracking, at point: CGPoint) -> Bool {
        let threshold = tracking.originKey.bounds.width
        guard distanceSquared(point, tracking.origin) > threshold * threshold else { return false }
        return key(at: point).map { $0 !== tracking.originKey } ?? false
    }

    func finishSwipe(_ tracking: SwipeTracking, lastTouch: UITouch) {
        var samples = tracking.samples
        let end = lastTouch.location(in: self)
        if samples.last?.0 != end {
            samples.append((end, lastTouch.timestamp))
        }
        let path = normalizedPath(samples, startTime: tracking.startTime)
        let context = delegate?.keyboardViewSwipeContext(self) ?? []
        let candidates = swipeDecoder.decode(path, keys: swipeKeys(), context: context)
        delegate?.keyboardView(self, didSwipe: path, candidates: candidates)
    }

    func normalizedPath(_ samples: [(CGPoint, TimeInterval)], startTime: TimeInterval) -> SwipePath {
        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        let points = samples.map { point, time in
            let x = splitShift?.unsplit(point.x) ?? point.x
            return SwipePoint(x: x / width, y: point.y / height, time: max(0, time - startTime))
        }
        return SwipePath(points: points, width: bounds.width, height: bounds.height)
    }

    /// The letter keys of the current layer, frames normalised like `SwipePath`.
    func swipeKeys() -> [SwipeKey] {
        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        return keyViews.joined().compactMap { view in
            guard case let .character(char) = view.spec.action else { return nil }
            var frame = view.frame
            if let shift = splitShift {
                // Where the key was before the split, like the path (`normalizedPath`).
                frame.origin.x = shift.unsplit(frame.midX) - frame.width / 2
            }
            return SwipeKey(
                label: char,
                frame: CGRect(
                    x: frame.minX / width, y: frame.minY / height,
                    width: frame.width / width, height: frame.height / height
                )
            )
        }
    }
}

extension KeyboardView {
    /// The swipe trail, in the theme's colours and the app's trail settings.
    func makeTrailView() -> SwipeTrailView {
        let view = SwipeTrailView(color: theme.swipeTrail)
        view.apply(settings)
        return view
    }
}
