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
        /// once it really moves away from there (`takesOver`).
        var others: [ObjectIdentifier: CGPoint] = [:]
        /// The other fingers' recent samples (the last `takeoverWindow`), to tell a move from
        /// a wobble.
        var otherSamples: [ObjectIdentifier: [(CGPoint, TimeInterval)]] = [:]
        /// Indices in `samples` where a thumb's stretch starts after a jump from the other one.
        var hops: [Int] = []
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
        /// Unsplit layouts: a finger that landed mid-swipe while the leading thumb was moving,
        /// not yet part of the word (`PendingJoin`).
        var pendingJoin: PendingJoin?
        /// When touches last reached the keyboard (uptime), the longest gap between two
        /// deliveries and how many exceeded `longDeliveryGap` (swipe collection).
        var lastDelivery: TimeInterval?
        var maxDeliveryGap: TimeInterval = 0
        var longDeliveryGaps = 0
    }

    /// TEMPORARY (swipe collection): how a finished swipe was captured.
    public struct SwipeCapture: Sendable {
        public var split: Bool
        public var twoThumbs: Bool
        public var touchSamples: Int
        /// Milliseconds.
        public var maxDeliveryGap: Double
        public var longDeliveryGaps: Int
        /// The keys the swipe was decoded with, and the key area's size in points.
        public var keys: [SwipeKey]
        public var width: Double
        public var height: Double
        /// When decoding started (uptime): the finger had just lifted.
        public var liftTime: TimeInterval
    }

    /// Three frames at 120 Hz.
    static let longDeliveryGap: TimeInterval = 0.025

    /// A finger that landed on a letter while a swipe was under way on an unsplit layout and
    /// the leading thumb was moving: a thumb joining, or a brush. It joins once it moves on
    /// (`takesOver`, from where it landed) or the leading thumb lifts while it's down; if it
    /// lifts first it was a brush and adds nothing (no letter in the path, none typed).
    struct PendingJoin {
        let id: ObjectIdentifier
        let point: CGPoint
        let time: TimeInterval
        var samples: [(CGPoint, TimeInterval)]
    }

    /// Time between previews while swiping (a preview took 7 ms at the median and up to ~50 ms
    /// on the iPhone 14 Pro Max, 2026-11-18; it runs off the main thread, `requestPreview`).
    static let previewInterval: TimeInterval = 0.1

    /// Previews run on a background queue so they never hold up touches and the trail (item
    /// 19: on the main thread they left a gap over 25 ms between touch deliveries in 37 % of
    /// swipes, 2026-11-18). One runs at a time; a newer request replaces one still waiting,
    /// and a result arriving after its swipe ended (or for an older swipe) is dropped.
    struct PreviewQueue {
        struct Job: Sendable {
            var path: SwipePath
            var keys: [SwipeKey]
            var context: [String]
        }

        /// Each keyboard view has its own (a shared one let one view's slow work hold up
        /// another's: in tests, many views at once; 2026-11-18).
        let queue = DispatchQueue(label: "net.willis936.cursive.swipe-preview", qos: .userInteractive)
        var isRunning = false
        var waiting: Job?
        /// Bumped when a swipe ends or is cancelled, so its late previews are dropped.
        var generation = 0
    }

    func beginSwipeTracking(_ touch: UITouch, on key: KeyCapView) {
        beginSwipeTracking(id: ObjectIdentifier(touch), at: touch.location(in: self), time: touch.timestamp, on: key)
    }

    func beginSwipeTracking(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval, on key: KeyCapView) {
        swipeTracking = SwipeTracking(
            touch: id,
            origin: point,
            originKey: key,
            startTime: time,
            samples: [(point, time)]
        )
    }

    /// Records the touch's new samples. Returns true once the touch is a swipe, so the caller
    /// skips tap tracking.
    func trackSwipe(_ touch: UITouch, with event: UIEvent?) -> Bool {
        // Coalesced touches give the full sampling rate, not just one point per frame.
        let new = (event?.coalescedTouches(for: touch) ?? [touch]).map {
            ($0.location(in: self), $0.timestamp)
        }
        noteDelivery()
        return trackSwipe(new)
    }

    /// Touches reached the keyboard now: a long gap since the last time means the main thread
    /// was busy (or the system held them back) and the trail stuttered.
    private func noteDelivery() {
        guard var tracking = swipeTracking else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = tracking.lastDelivery, tracking.isSwiping {
            let gap = now - last
            tracking.maxDeliveryGap = max(tracking.maxDeliveryGap, gap)
            if gap > Self.longDeliveryGap {
                tracking.longDeliveryGaps += 1
            }
        }
        tracking.lastDelivery = now
        swipeTracking = tracking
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
        let samples = modelSamples(tracking.samples, hops: tracking.hops)
        var path = normalizedPath(samples, startTime: tracking.startTime)
        path.isTwoThumbs = tracking.isTwoThumbs || !tracking.hops.isEmpty
        requestPreview(.init(path: path, keys: swipeKeys(), context: context))
    }

    func requestPreview(_ job: PreviewQueue.Job) {
        guard !previews.isRunning else {
            previews.waiting = job
            return
        }
        previews.isRunning = true
        let decoder = swipeDecoder
        let generation = previews.generation
        previews.queue.async { [weak self] in
            let candidates = decoder.preview(job.path, keys: job.keys, context: job.context)
            DispatchQueue.main.async { [weak self] in
                self?.previewFinished(candidates, generation: generation)
            }
        }
    }

    private func previewFinished(_ candidates: [String], generation: Int) {
        previews.isRunning = false
        if generation == previews.generation, swipeTracking?.isSwiping == true {
            delegate?.keyboardView(self, previewSwipe: candidates)
        }
        // A newer request (this swipe's, or the next swipe's) waited for this one.
        if let next = previews.waiting {
            previews.waiting = nil
            requestPreview(next)
        }
    }

    /// The swipe ended or was cancelled: previews still waiting or running are dropped.
    func endPreviews() {
        previews.generation += 1
        previews.waiting = nil
    }

    private func isSwipe(_ tracking: SwipeTracking, at point: CGPoint) -> Bool {
        if tracking.isTwoThumbs {
            let start = tracking.leaderStart ?? tracking.origin
            guard isSplit else {
                // Unsplit: as for one thumb (a key's width, onto another key), measured from
                // where the leading thumb landed or rested, so taps that overlap stay taps.
                guard let startKey = key(at: start) else { return false }
                let threshold = startKey.bounds.width
                guard distanceSquared(point, start) > threshold * threshold else { return false }
                return key(at: point).map { $0 !== startKey } ?? false
            }
            // Two thumbs on a split keyboard: any real movement makes it a swipe.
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
        let liftTime = ProcessInfo.processInfo.systemUptime
        var path = normalizedPath(modelSamples(samples, hops: tracking.hops), startTime: tracking.startTime)
        path.isTwoThumbs = tracking.isTwoThumbs || !tracking.hops.isEmpty
        let keys = swipeKeys()
        let capture = SwipeCapture(
            split: isSplit, twoThumbs: tracking.isTwoThumbs, touchSamples: samples.count,
            maxDeliveryGap: tracking.maxDeliveryGap * 1000, longDeliveryGaps: tracking.longDeliveryGaps,
            keys: keys, width: bounds.width, height: bounds.height, liftTime: liftTime
        )
        endPreviews()
        swipeDecoder.cancelPreviews()
        outbox.steps.append(.decode(.init(path: path, keys: keys, capture: capture)))
        drainOutbox()
    }

    // MARK: - Finished swipes off the main thread

    /// What goes to the delegate, in order (item 19, 2026-11-18: the final decode at lift was
    /// the main cause of the keyboard's remaining hitches). With `decodesInBackground`, a
    /// finished swipe is decoded on `decodeQueue`, and keys tapped meanwhile wait here and go
    /// in after its word, in the order they were tapped. The swipe's context is read when its
    /// turn comes, so it includes anything that went in before it.
    struct Outbox {
        struct Decode {
            var path: SwipePath
            var keys: [SwipeKey]
            var capture: SwipeCapture
        }

        enum Step {
            case send(() -> Void)
            case decode(Decode)
        }

        /// One per keyboard view, like `PreviewQueue.queue`.
        let decodeQueue = DispatchQueue(label: "net.willis936.cursive.swipe-decode", qos: .userInteractive)
        var steps: [Step] = []
        var isDecoding = false
    }

    /// Sends a key's action to the delegate, after any swipe still being decoded.
    func send(_ action: @escaping () -> Void) {
        outbox.steps.append(.send(action))
        drainOutbox()
    }

    func trigger(_ action: KeyAction) {
        send { [weak self] in
            guard let self else { return }
            delegate?.keyboardView(self, didTrigger: action)
        }
    }

    func drainOutbox() {
        while !outbox.isDecoding, !outbox.steps.isEmpty {
            switch outbox.steps.removeFirst() {
            case let .send(action):
                action()
            case let .decode(job):
                let context = delegate?.keyboardViewSwipeContext(self) ?? []
                guard decodesInBackground else {
                    finishDecode(job, candidates: swipeDecoder.decode(job.path, keys: job.keys, context: context))
                    continue
                }
                outbox.isDecoding = true
                let decoder = swipeDecoder
                outbox.decodeQueue.async { [weak self] in
                    let candidates = decoder.decode(job.path, keys: job.keys, context: context)
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        outbox.isDecoding = false
                        finishDecode(job, candidates: candidates)
                        drainOutbox()
                    }
                }
            }
        }
    }

    private func finishDecode(_ job: Outbox.Decode, candidates: [String]) {
        lastSwipeCapture = job.capture
        delegate?.keyboardView(self, didSwipe: job.path, candidates: candidates)
    }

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
        // Split keyboards, and the iPhone Duo partly folded (the fold splits the keys); unsplit
        // ones with Keys → Two-thumb swiping on.
        guard isSplit || twoThumbsUnsplit, currentLayer == .letters, let tracking = swipeTracking,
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
    private func isResting(_ tracking: SwipeTracking, at time: TimeInterval) -> Bool {
        let stretch = tracking.samples[(tracking.hops.last ?? 0)...]
        guard let (current, latest) = stretch.last, time - latest < Self.restGap else { return true }
        return stretch.allSatisfy { time - $0.1 > Self.restWindow || distance($0.0, current) <= Self.restDistance }
    }

    /// A finger joins the word under way: its key goes into the path and it leads.
    private func join(id: ObjectIdentifier, at point: CGPoint, time: TimeInterval, key: KeyCapView) {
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
    }

    /// A waiting finger (`PendingJoin`) joins: its key goes in where the path is now (the
    /// leading thumb's stroke since it landed stays before it), then where it has moved to.
    private func commitPendingJoin(at time: TimeInterval) {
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
        } else {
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

    private func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        Self.distance(first, second)
    }

    private static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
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
        if let pending = swipeTracking?.pendingJoin {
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
            if isLeader, let (other, anchor) = tracking.others.first {
                tracking.touch = other
                tracking.isTouchDown = true
                tracking.others.removeValue(forKey: other)
                tracking.samples = [(anchor, time)]
                tracking.hops = []
                if !isSplit {
                    tracking.leaderStart = anchor
                }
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
