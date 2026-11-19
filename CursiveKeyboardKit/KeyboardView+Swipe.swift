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
        /// When the decode started and ended on its queue, and when its result reached the
        /// main thread (uptime; 0 when decoded on the main thread). For the lift-to-text
        /// breakdown (item 19, 2026-11-19).
        public var decodeStart: TimeInterval = 0
        public var decodeEnd: TimeInterval = 0
        public var onMain: TimeInterval = 0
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
        /// Each keyboard view has its own (a shared one let one view's slow work hold up
        /// another's: in tests, many views at once; 2026-11-18).
        let queue = DispatchQueue(label: "net.willis936.cursive.swipe-preview", qos: .userInteractive)
        var isRunning = false
        var waiting: PreviewJob?
        /// Bumped when a swipe ends or is cancelled, so its late previews are dropped.
        var generation = 0
    }

    struct PreviewJob: Sendable {
        var path: SwipePath
        var keys: [SwipeKey]
        var context: [String]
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

    func requestPreview(_ job: PreviewJob) {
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

    func isSwipe(_ tracking: SwipeTracking, at point: CGPoint) -> Bool {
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
        /// One per keyboard view, like `PreviewQueue.queue`.
        let decodeQueue = DispatchQueue(label: "net.willis936.cursive.swipe-decode", qos: .userInteractive)
        var steps: [OutboxStep] = []
        var isDecoding = false
    }

    struct OutboxDecode {
        var path: SwipePath
        var keys: [SwipeKey]
        var capture: SwipeCapture
    }

    enum OutboxStep {
        case send(() -> Void)
        case decode(OutboxDecode)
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
                    var job = job
                    job.capture.decodeStart = ProcessInfo.processInfo.systemUptime
                    let candidates = decoder.decode(job.path, keys: job.keys, context: context)
                    job.capture.decodeEnd = ProcessInfo.processInfo.systemUptime
                    DispatchQueue.main.async { [weak self, job] in
                        guard let self else { return }
                        var job = job
                        job.capture.onMain = ProcessInfo.processInfo.systemUptime
                        outbox.isDecoding = false
                        finishDecode(job, candidates: candidates)
                        drainOutbox()
                    }
                }
            }
        }
    }

    private func finishDecode(_ job: OutboxDecode, candidates: [String]) {
        lastSwipeCapture = job.capture
        delegate?.keyboardView(self, didSwipe: job.path, candidates: candidates)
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
