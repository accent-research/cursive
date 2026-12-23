import AudioToolbox
import UIKit

extension KeyboardView {
    // MARK: - Two thumbs on the split keyboard

    /// How far the leading thumb moves before a two-thumb word becomes a swipe.
    static let handoffSlop: CGFloat = 8

    /// How far a resting thumb must be from where it rested before it takes the path over
    /// (user report, 2026-11-15: wobble past the old 8 pt while hunting for a letter flipped
    /// the lead back and forth, and each flip added a jump across the middle). About half a
    /// key: farther than a resting thumb wobbles, nearer than the next key.
    static let takeoverDistance: CGFloat = 24
    /// The stretch of a resting thumb's movement checked for wobble.
    static let takeoverWindow: TimeInterval = 0.25
    /// Wobble: the path in the window is more than this many times the ground it covered.
    static let takeoverPathRatio: CGFloat = 2.5

    /// The keys are split (the iPad's or the Duo's Split, or the Duo's fold).
    var isSplit: Bool {
        splitShift != nil || foldGap != nil
    }

    /// Unsplit layouts: how still the leading thumb must be when another lands for that one to
    /// join at once (displacement over `restWindow`, or no movement reported for `restGap`;
    /// iOS reports a moving finger every 8 ms or so); a moving one makes it a `PendingJoin`.
    static let restDistance: CGFloat = 8
    static let restWindow: TimeInterval = 0.05
    static let restGap: TimeInterval = 0.03
    /// Unsplit layouts: how far (in key widths) a joining finger must land from the leading
    /// thumb. Two thumbs aren't side by side; a finger of the same hand might be.
    static let joinSpacing: CGFloat = 1.5

    /// Which half of the split keyboard a point is on.
    func isLeftHalf(_ point: CGPoint) -> Bool {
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
        // Split keyboards, and the iPhone Duo partly folded (the fold splits the keys); unsplit
        // ones with Keys → Two-thumb swiping on.
        guard isSplit || twoThumbsUnsplit, currentLayer == .letters, let tracking = swipeTracking,
              tracking.isSwiping || !tracking.reinterpretsBackspaceHold,
              tracking.isTouchDown || !tracking.others.isEmpty,
              let key = key(at: point), case .character = key.spec.action,
              let last = tracking.samples.last?.0
        else { return false }
        if isSplit {
            guard isLeftHalf(point) != isLeftHalf(last) else { return false }
        } else {
            // Unsplit (user, 2026-11-16): only a touch clearly on a key's face, well away from
            // the leading thumb, and only one waiting at a time.
            guard tracking.pendingJoin == nil, key.frame.contains(point),
                  distance(point, last) >= Self.joinSpacing * key.bounds.width
            else { return false }
            if tracking.isSwiping, tracking.isTouchDown, !isResting(tracking, at: time) {
                // Mid-swipe with the leading thumb moving: a thumb joining or a brush; wait.
                var waiting = tracking
                waiting.pendingJoin = PendingJoin(id: id, point: point, time: time, samples: [(point, time)])
                swipeTracking = waiting
                return true
            }
        }
        join(id: id, at: point, time: time, key: key)
        return true
    }

    /// Whether the leading thumb is still: nothing reported for `restGap`, or within
    /// `restDistance` over the last `restWindow` (only its stretch since it took the lead).
    func isResting(_ tracking: SwipeTracking, at time: TimeInterval) -> Bool {
        let stretch = tracking.samples[(tracking.hops.last ?? 0)...]
        guard let (current, latest) = stretch.last, time - latest < Self.restGap else { return true }
        return stretch.allSatisfy { time - $0.1 > Self.restWindow || distance($0.0, current) <= Self.restDistance }
    }

    /// A finger joins the word under way: its key goes into the path and it leads.
    func join(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval, key: KeyCapView) {
        guard var tracking = swipeTracking else { return }
        tracking.pendingJoin = nil
        let last = tracking.samples.last?.0 ?? point
        cancelHold()
        if tracking.isTouchDown {
            tracking.others[tracking.touch] = last
            tracking.otherSamples[tracking.touch] = nil
        }
        tracking.touch = id
        tracking.isTouchDown = true
        tracking.isTwoThumbs = true
        tracking.leaderStart = point
        tracking.hops.append(tracking.samples.count)
        tracking.samples.append((point, time))
        if tracking.isSwiping {
            if !reducesMotion {
                trailView.add([(point, time)], newStroke: true)
            }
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
    }

    /// A waiting finger (`PendingJoin`) joins: its key goes in where the path is now (the
    /// leading thumb's stroke since it landed stays before it), then where it has moved to.
    func commitPendingJoin(at time: TimeInterval) {
        guard let pending = swipeTracking?.pendingJoin, let key = key(at: pending.point) else {
            swipeTracking?.pendingJoin = nil
            return
        }
        let start = max(time, swipeTracking?.samples.last?.1 ?? time)
        join(id: pending.id, at: pending.point, time: start, key: key)
        if let current = pending.samples.last, current.0 != pending.point {
            _ = trackSwipe([(current.0, max(current.1, start))])
        }
    }

    /// A resting thumb in a two-thumb word moved: once it has really moved away (`takesOver`),
    /// it leads, and the path goes on from where it is (not back through the key it rested on).
    func trackOtherThumb(_ touch: UITouch, with _: UIEvent?) {
        trackOtherThumb(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
    }

    func trackOtherThumb(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval) {
        if var pending = swipeTracking?.pendingJoin, pending.id == id {
            // A waiting finger joins once it moves on like a thumb (not a wobble or a slide of
            // a brush shorter than `takeoverDistance`).
            pending.samples = pending.samples.filter { time - $0.1 <= Self.takeoverWindow } + [(point, time)]
            swipeTracking?.pendingJoin = pending
            if Self.takesOver(pending.samples, from: pending.point) {
                commitPendingJoin(at: time)
            }
            return
        }
        guard var tracking = swipeTracking, let anchor = tracking.others[id] else { return }
        var recent = (tracking.otherSamples[id] ?? []).filter { time - $0.1 <= Self.takeoverWindow }
        recent.append((point, time))
        guard Self.takesOver(recent, from: anchor) else {
            tracking.otherSamples[id] = recent
            swipeTracking = tracking
            return
        }
        if tracking.isTouchDown, let last = tracking.samples.last?.0 {
            tracking.others[tracking.touch] = last
            tracking.otherSamples[tracking.touch] = nil
        }
        tracking.others.removeValue(forKey: id)
        tracking.otherSamples[id] = nil
        tracking.touch = id
        tracking.isTouchDown = true
        // Unsplit, whether it's a swipe is measured from where the thumb rested.
        tracking.leaderStart = isSplit ? point : anchor
        tracking.hops.append(tracking.samples.count)
        tracking.samples.append((point, time))
        if !tracking.isSwiping {
            if isSplit || isSwipe(tracking, at: point) {
                becomeSwipe(&tracking)
            }
        } else if !reducesMotion {
            trailView.add([(point, time)], newStroke: true)
        }
        swipeTracking = tracking
        previewIfDue(at: time)
    }

    /// Whether a resting thumb takes the lead: it's at least `takeoverDistance` from where it
    /// rested, its recent movement isn't a wobble (path no more than `takeoverPathRatio` times
    /// the ground covered, or half the distance from rest for a thumb that has arrived).
    /// `recent` ends with the current point. No lock-out after a switch (2026-11-17: one held
    /// back fast words like "they" and "pens", and these two checks already stop flip-flops).
    static func takesOver(_ recent: [(CGPoint, TimeInterval)], from anchor: CGPoint) -> Bool {
        guard let point = recent.last?.0 else { return false }
        let away = distance(point, anchor)
        guard away >= takeoverDistance else { return false }
        let start = recent.count > 1 ? recent[0].0 : anchor
        var path: CGFloat = recent.count > 1 ? 0 : away
        for (previous, next) in zip(recent, recent.dropFirst()) {
            path += distance(previous.0, next.0)
        }
        return path <= takeoverPathRatio * max(distance(point, start), away / 2)
    }

    func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        Self.distance(first, second)
    }

    static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }

    /// The word turns into a swipe: keys let go, the trail starts.
    func becomeSwipe(_ tracking: inout SwipeTracking) {
        if tracking.reinterpretsBackspaceHold {
            tracking.reinterpretsBackspaceHold = false
            send { [weak self] in
                guard let view = self else { return }
                view.delegate?.keyboardViewRestoreAbortedBackspaceForSwipe(view)
            }
        }
        tracking.isSwiping = true
        cancelHold()
        for id in [tracking.touch] + Array(tracking.others.keys) {
            activeTouches[id]?.isPressed = false
        }
        if !reducesMotion {
            trailView.add(tracking.samples, newStroke: true)
        }
    }

    /// A finger of a two-thumb word lifted. Returns true if that's handled here (no tap).
    /// While it's a swipe, the word ends when the last thumb lifts. Before, a lifted thumb
    /// types its key like a tap and the other carries on alone.
    func liftThumb(_ touch: UITouch) -> Bool {
        liftThumb(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp)
    }

    /// A lift while a finger waits to join (`PendingJoin`): the waiting finger lifting was a
    /// brush (returns true: handled); the leading thumb lifting lets it join first.
    private func liftWithPendingJoin(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval) -> Bool {
        guard let pending = swipeTracking?.pendingJoin else { return false }
        if pending.id == id {
            // It lifted before joining: a brush. Nothing typed, nothing in the path.
            swipeTracking?.pendingJoin = nil
            return true
        }
        if swipeTracking?.touch == id, swipeTracking?.isTouchDown == true {
            // The leading thumb lifts while it's down: it takes the word over.
            if swipeTracking?.samples.last?.0 != point {
                swipeTracking?.samples.append((point, time))
            }
            commitPendingJoin(at: time)
        }
        return false
    }

    /// Rolling taps: the other thumb, still down, goes on as a fresh finger.
    private func handOverToOtherThumb(_ tracking: inout SwipeTracking, at time: TimeInterval) {
        guard let (other, anchor) = tracking.others.first else { return }
        tracking.touch = other
        tracking.isTouchDown = true
        tracking.others.removeValue(forKey: other)
        tracking.samples = [(anchor, time)]
        tracking.hops = []
        if !isSplit {
            tracking.leaderStart = anchor
        }
    }

    func liftThumb(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval) -> Bool {
        if liftWithPendingJoin(id: id, at: point, time: time) {
            return true
        }
        guard var tracking = swipeTracking, tracking.isTwoThumbs,
              tracking.touch == id || tracking.others[id] != nil
        else { return false }
        let isLeader = tracking.touch == id && tracking.isTouchDown
        if isLeader {
            tracking.isTouchDown = false
        } else {
            tracking.others.removeValue(forKey: id)
            tracking.otherSamples[id] = nil
        }
        guard tracking.isSwiping else {
            // Rolling taps: this one types; the other thumb goes on as a fresh finger.
            if isLeader {
                handOverToOtherThumb(&tracking, at: time)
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

    // MARK: - Hunting for a letter on the split keyboard

    /// The samples the model reads. On split keyboards (user report, 2026-11-15), a thumb
    /// hunting for a letter scribbles in place, and the loops read as extra letters: each hunt
    /// becomes a short pause where the finger leaves it (`SwipeHunts`). On the screen's
    /// path, before `SplitShift.unsplit`, so a hunt by the gap isn't stretched.
    func modelSamples(_ samples: [(CGPoint, TimeInterval)], hops: [Int]) -> [(CGPoint, TimeInterval)] {
        // Unsplit layouts too once a second thumb has joined (`hops`); one thumb's swipes are
        // left as they are.
        guard SwipeHunts.isOn, isSplit || !hops.isEmpty else { return samples }
        return SwipeHunts.collapsing(samples, hops: hops)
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
    /// Cached for the laid-out geometry (invalidated in `rebuild()` and `layoutSubviews()`).
    func swipeKeys() -> [SwipeKey] {
        if let cache = swipeLayoutCache, cache.bounds == bounds {
            return cache.keys
        }
        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        let keys = keyViews.joined().compactMap { view -> SwipeKey? in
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
        swipeLayoutCache = (bounds, keys)
        return keys
    }
}
