import AudioToolbox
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
        /// The finger whose movement the path follows (the moving thumb, with two).
        var touch: ObjectIdentifier
        let origin: CGPoint
        let originKey: KeyCapView
        let startTime: TimeInterval
        var samples: [(CGPoint, TimeInterval)]
        var isSwiping = false
        /// Split keyboard, two thumbs (user, 2026-11-14): other fingers in the same word, each
        /// with where it was when it landed or last gave up the path. One takes the path over
        /// once it moves `handoffSlop` from there.
        var others: [ObjectIdentifier: CGPoint] = [:]
        /// A second thumb has joined this word.
        var isTwoThumbs = false
        /// The finger in `touch` is still down.
        var isTouchDown = true
        /// Where the leading thumb was when it took the lead.
        var leaderStart: CGPoint?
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
        beginSwipeTracking(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp, on: key)
    }

    func beginSwipeTracking(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval, on key: KeyCapView) {
        swipeTracking = SwipeTracking(touch: id, origin: point, originKey: key, startTime: time, samples: [(point, time)])
    }

    /// Records the touch's new samples. Returns true once the touch is a swipe, so the caller
    /// skips tap tracking.
    func trackSwipe(_ touch: UITouch, with event: UIEvent?) -> Bool {
        // Coalesced touches give the full sampling rate, not just one point per frame.
        let new = (event?.coalescedTouches(for: touch) ?? [touch]).map {
            ($0.location(in: self), $0.timestamp)
        }
        return trackSwipe(new)
    }

    /// `trackSwipe` with the samples already read (tests drive this).
    func trackSwipe(_ new: [(CGPoint, TimeInterval)]) -> Bool {
        guard var tracking = swipeTracking, let latest = new.last else { return false }
        tracking.samples.append(contentsOf: new)
        if tracking.isSwiping {
            trailView.add(new)
        } else if isSwipe(tracking, at: latest.0) {
            becomeSwipe(&tracking)
        }
        swipeTracking = tracking
        previewIfDue(at: latest.1)
        return tracking.isSwiping
    }

    /// Live preview: the words the swipe would give now, every `previewInterval`.
    func previewIfDue(at time: TimeInterval) {
        guard var tracking = swipeTracking, tracking.isSwiping, settings.liveSwipePreview,
              time - tracking.lastPreview >= Self.previewInterval
        else { return }
        tracking.lastPreview = time
        let context = tracking.context ?? delegate?.keyboardViewSwipeContext(self) ?? []
        tracking.context = context
        tracking.previewed = true
        swipeTracking = tracking
        let path = normalizedPath(tracking.samples, startTime: tracking.startTime)
        let candidates = swipeDecoder.preview(path, keys: swipeKeys(), context: context)
        delegate?.keyboardView(self, previewSwipe: candidates)
    }

    private func isSwipe(_ tracking: SwipeTracking, at point: CGPoint) -> Bool {
        if tracking.isTwoThumbs {
            // Two thumbs on a split keyboard: any real movement makes it a swipe.
            let start = tracking.leaderStart ?? tracking.origin
            return distanceSquared(point, start) > Self.handoffSlop * Self.handoffSlop
        }
        let threshold = tracking.originKey.bounds.width
        guard distanceSquared(point, tracking.origin) > threshold * threshold else { return false }
        return key(at: point).map { $0 !== tracking.originKey } ?? false
    }

    func finishSwipe(_ tracking: SwipeTracking, lastTouch: UITouch?) {
        var samples = tracking.samples
        if let lastTouch {
            let end = lastTouch.location(in: self)
            if samples.last?.0 != end {
                samples.append((end, lastTouch.timestamp))
            }
        }
        let path = normalizedPath(samples, startTime: tracking.startTime)
        let context = delegate?.keyboardViewSwipeContext(self) ?? []
        let candidates = swipeDecoder.decode(path, keys: swipeKeys(), context: context)
        delegate?.keyboardView(self, didSwipe: path, candidates: candidates)
    }

    // MARK: - Two thumbs on the split keyboard

    /// How far a resting thumb moves before it takes the path over.
    static let handoffSlop: CGFloat = 8

    /// Which half of the split keyboard a point is on.
    private func isLeftHalf(_ point: CGPoint) -> Bool {
        if let fold = foldGap {
            return point.x < fold.midX
        }
        return point.x < (splitShift.map { $0.mid + $0.left / 2 + $0.right / 2 } ?? bounds.midX)
    }

    /// A finger landing on a letter on the other half while a word is under way joins it: its
    /// key goes into the path at once and it leads until the other thumb moves. Two quick taps
    /// that overlap (rolling between thumbs) stay taps: nothing becomes a swipe until a thumb
    /// moves. Returns true if the finger joined.
    func joinSwipe(_ touch: UITouch) -> Bool {
        joinSwipe(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
    }

    func joinSwipe(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval) -> Bool {
        // Split keyboards, and the iPhone Duo partly folded (the fold splits the keys).
        guard splitShift != nil || foldGap != nil, currentLayer == .letters, var tracking = swipeTracking,
              tracking.isTouchDown || !tracking.others.isEmpty
        else { return false }
        guard let key = key(at: point), case .character = key.spec.action,
              let last = tracking.samples.last?.0, isLeftHalf(point) != isLeftHalf(last)
        else { return false }
        cancelHold()
        if tracking.isTouchDown {
            tracking.others[tracking.touch] = last
        }
        tracking.touch = id
        tracking.isTouchDown = true
        tracking.isTwoThumbs = true
        tracking.leaderStart = point
        tracking.samples.append((point, time))
        if tracking.isSwiping {
            trailView.add([(point, time)], newStroke: true)
        } else {
            activeTouches[id] = key
            key.isPressed = true
        }
        swipeTracking = tracking
        previewIfDue(at: time)
        UIDevice.current.playInputClick()
        if settings.keyHapticsEnabled {
            AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
        }
        return true
    }

    /// A resting thumb in a two-thumb word moved: once it's gone `handoffSlop`, it leads, and
    /// the path goes on from where it is (not back through the key it rested on).
    func trackOtherThumb(_ touch: UITouch, with _: UIEvent?) {
        trackOtherThumb(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
    }

    func trackOtherThumb(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval) {
        guard var tracking = swipeTracking, let anchor = tracking.others[id] else { return }
        guard distanceSquared(point, anchor) > Self.handoffSlop * Self.handoffSlop else { return }
        if tracking.isTouchDown, let last = tracking.samples.last?.0 {
            tracking.others[tracking.touch] = last
        }
        tracking.others.removeValue(forKey: id)
        tracking.touch = id
        tracking.isTouchDown = true
        tracking.leaderStart = point
        tracking.samples.append((point, time))
        if !tracking.isSwiping {
            becomeSwipe(&tracking)
        } else {
            trailView.add([(point, time)], newStroke: true)
        }
        swipeTracking = tracking
        previewIfDue(at: time)
    }

    /// The word turns into a swipe: keys let go, the trail starts.
    func becomeSwipe(_ tracking: inout SwipeTracking) {
        tracking.isSwiping = true
        cancelHold()
        for id in [tracking.touch] + Array(tracking.others.keys) {
            activeTouches[id]?.isPressed = false
        }
        trailView.add(tracking.samples, newStroke: true)
    }

    /// A finger of a two-thumb word lifted. Returns true if that's handled here (no tap).
    /// While it's a swipe, the word ends when the last thumb lifts. Before, a lifted thumb
    /// types its key like a tap and the other carries on alone.
    func liftThumb(_ touch: UITouch) -> Bool {
        liftThumb(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
    }

    func liftThumb(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval) -> Bool {
        guard var tracking = swipeTracking, tracking.isTwoThumbs,
              tracking.touch == id || tracking.others[id] != nil
        else { return false }
        let isLeader = tracking.touch == id && tracking.isTouchDown
        if isLeader {
            tracking.isTouchDown = false
        } else {
            tracking.others.removeValue(forKey: id)
        }
        guard tracking.isSwiping else {
            // Rolling taps: this one types; the other thumb goes on as a fresh finger.
            if isLeader, let (other, anchor) = tracking.others.first {
                tracking.touch = other
                tracking.isTouchDown = true
                tracking.others.removeValue(forKey: other)
                tracking.samples = [(anchor, time)]
            }
            swipeTracking = tracking.isTouchDown || !tracking.others.isEmpty ? tracking : nil
            return false
        }
        activeTouches.removeValue(forKey: id)?.isPressed = false
        if isLeader, tracking.samples.last?.0 != point {
            tracking.samples.append((point, time))
        }
        if tracking.isTouchDown || !tracking.others.isEmpty {
            swipeTracking = tracking
        } else {
            swipeTracking = nil
            finishSwipe(tracking, lastTouch: nil)
        }
        return true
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
