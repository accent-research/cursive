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
        /// Disabled once the touch drifts sideways away from the starting key on the keys.
        var canTriggerSwipeUpCap = true
        /// True once the finger has dipped above the top key row from the first letter.
        var capitalizedBySwipeUp = false
        /// True once a loop or double-dip above the top row upgraded the swipe to `ALL CAPS`.
        var allCapsBySwipeUp = false
        var swipeUpReturnedToKeys = false
        var swipeUpLoopPoints: [CGPoint] = []
        /// True while waiting to confirm a drag-off from `⌫` into a real swipe.
        var reinterpretsBackspaceHold = false
    }

    /// Whether the active swipe in progress was capitalized via swipe-up excursion.
    public var isCurrentSwipeCapitalized: Bool {
        swipeTracking?.capitalizedBySwipeUp == true
    }

    /// Whether the active swipe in progress was uppercased via loop or double-dip excursion.
    public var isCurrentSwipeAllCaps: Bool {
        swipeTracking?.allCapsBySwipeUp == true
    }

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
        delegate?.keyboardViewWillBeginInteraction(self)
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
        return trackSwipe(new)
    }

    /// `trackSwipe` with the samples already read (tests drive this).
    func trackSwipe(_ new: [(CGPoint, TimeInterval)]) -> Bool {
        guard var tracking = swipeTracking, let latest = new.last else { return false }
        tracking.samples.append(contentsOf: new)
        updateSwipeUpCapitalization(&tracking, with: new)
        if tracking.isSwiping {
            if !reducesMotion {
                trailView.add(new)
            }
        } else if new.contains(where: { isSwipe(tracking, at: $0.0) }) {
            becomeSwipe(&tracking)
        }
        swipeTracking = tracking
        previewIfDue(at: latest.1)
        return tracking.isSwiping
    }

    /// Live preview: the words the swipe would give now, every `previewInterval`.
    func previewIfDue(at time: TimeInterval) {
        guard var tracking = swipeTracking, tracking.isSwiping, settings.liveSwipePreview, !reducesMotion,
              currentLayer == .letters, time - tracking.lastPreview >= Self.previewInterval
        else { return }
        tracking.lastPreview = time
        let context = tracking.context ?? delegate?.keyboardViewSwipeContext(self) ?? []
        tracking.context = context
        tracking.previewed = true
        swipeTracking = tracking
        let prepared = prepareSwipeJob(samples: tracking.samples, tracking: tracking)
        if let singleLetter = prepared.singleLetter {
            endPreviews()
            delegate?.keyboardView(self, previewSwipe: [singleLetter])
            return
        }
        requestPreview(.init(path: prepared.path, keys: swipeKeys(), context: context))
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
        if generation == previews.generation, swipeTracking?.isSwiping == true, !reducesMotion {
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
                let aspect = SoftShortSwipe.aspectDistance(from: start, to: point, keySize: startKey.bounds.size)
                guard aspect > CGFloat(settings.tapDriftThreshold) else { return false }
                return key(at: point).map { $0 !== startKey } ?? false
            }
            // Two thumbs on a split keyboard: any real movement makes it a swipe.
            return distanceSquared(point, start) > Self.handoffSlop * Self.handoffSlop
        }
        if currentLayer == .letters, language.script.hasCase, settings.swipeUpToCapitalize {
            let triggerHit = tracking.canTriggerSwipeUpCap && point.y <= swipeUpCapY(for: tracking.originKey)
            if tracking.capitalizedBySwipeUp || triggerHit {
                return true
            }
        }
        // The number pad's keys are wide and short (height alone), while letter keys scale
        // orthogonally by width and height so cross-row glides on grid/landscape keys trigger.
        let size = tracking.originKey.bounds.size
        if currentLayer == .digits {
            let threshold = min(size.width, size.height) * CGFloat(settings.tapDriftThreshold)
            guard distanceSquared(point, tracking.origin) > threshold * threshold else { return false }
        } else {
            let aspect = SoftShortSwipe.aspectDistance(from: tracking.origin, to: point, keySize: size)
            guard aspect > CGFloat(settings.tapDriftThreshold) else { return false }
        }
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
        if currentLayer == .digits {
            trailView.finishStroke(reduceMotion: reducesMotion || UIAccessibility.isReduceMotionEnabled)
            finishDigitSwipe(samples.map(\.0))
            return
        }
        trailView.finishStroke(reduceMotion: reducesMotion || UIAccessibility.isReduceMotionEnabled)
        let prepared = prepareSwipeJob(samples: samples, tracking: tracking)
        let keys = swipeKeys()
        endPreviews()
        swipeDecoder.cancelPreviews()
        outbox.steps.append(.decode(.init(path: prepared.path, keys: keys, singleLetter: prepared.singleLetter)))
        drainOutbox()
    }

    /// A swipe on the number pad types the keys at its start, knees and end, in order.
    func finishDigitSwipe(_ points: [CGPoint]) {
        let keySize = keyViews.joined()
            .first { if case .character = $0.spec.action { true } else { false } }?.bounds.size
        let radius = min(keySize?.width ?? 40, keySize?.height ?? 40) / 2
        let typed = DigitSwipe.characters(in: points, radius: radius) { point in
            guard case let .character(char) = key(at: point)?.spec.action else { return nil }
            return char
        }
        for char in typed {
            trigger(.character(char))
        }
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
        var singleLetter: String?
    }

    struct OutboxShortSwipe {
        var path: SwipePath
        var keys: [SwipeKey]
        var startLetter: String
        var endLetter: String
        var fallbackAction: KeyAction
        var fallbackPoint: CGPoint
    }

    enum OutboxStep {
        case send(() -> Void)
        case decode(OutboxDecode)
        case resolveShortSwipe(OutboxShortSwipe)
    }

    /// Sends a key's action to the delegate, after any swipe still being decoded.
    func send(_ action: @escaping () -> Void) {
        outbox.steps.append(.send(action))
        drainOutbox()
    }

    func trigger(_ action: KeyAction, at tapPoint: CGPoint? = nil) {
        send { [weak self] in
            guard let self else { return }
            fireTapTrigger(action, at: tapPoint)
        }
    }

    private func fireTapTrigger(_ action: KeyAction, at tapPoint: CGPoint?) {
        recordTapBeforeTrigger(action, at: tapPoint)
        delegate?.keyboardView(self, didTrigger: action)
        recordTapAfterTrigger(action)
    }

    func drainOutbox() {
        while !outbox.isDecoding, !outbox.steps.isEmpty {
            switch outbox.steps.removeFirst() {
            case let .send(action):
                action()
            case let .decode(job):
                handleDecodeStep(job)
            case let .resolveShortSwipe(job):
                handleShortSwipeStep(job)
            }
        }
    }

    private func handleDecodeStep(_ job: OutboxDecode) {
        if let singleLetter = job.singleLetter {
            finishDecode(job, candidates: [singleLetter])
            return
        }
        let context = delegate?.keyboardViewSwipeContext(self) ?? []
        guard decodesInBackground else {
            finishDecode(job, candidates: swipeDecoder.decode(job.path, keys: job.keys, context: context))
            return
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

    private func handleShortSwipeStep(_ job: OutboxShortSwipe) {
        let context = delegate?.keyboardViewSwipeContext(self) ?? []
        guard decodesInBackground else {
            let candidates = swipeDecoder.resolveShortSwipe(
                job.path, keys: job.keys, startLetter: job.startLetter, endLetter: job.endLetter, context: context
            )
            completeShortSwipe(job, candidates: candidates)
            return
        }
        outbox.isDecoding = true
        let decoder = swipeDecoder
        outbox.decodeQueue.async { [weak self] in
            let candidates = decoder.resolveShortSwipe(
                job.path, keys: job.keys, startLetter: job.startLetter, endLetter: job.endLetter, context: context
            )
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                outbox.isDecoding = false
                completeShortSwipe(job, candidates: candidates)
                drainOutbox()
            }
        }
    }

    private func completeShortSwipe(_ job: OutboxShortSwipe, candidates: [String]?) {
        if let candidates, !candidates.isEmpty {
            finishDecode(.init(path: job.path, keys: job.keys, singleLetter: nil), candidates: candidates)
        } else {
            fireTapTrigger(job.fallbackAction, at: job.fallbackPoint)
        }
    }

    private func finishDecode(_ job: OutboxDecode, candidates: [String]) {
        clearWordTaps()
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
