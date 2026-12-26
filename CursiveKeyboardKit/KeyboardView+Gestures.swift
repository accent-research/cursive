import AudioToolbox
import UIKit

extension KeyboardView {
    struct HoldCandidate {
        let touch: ObjectIdentifier
        let origin: CGPoint
        /// When the finger landed (`systemUptime`).
        var start = ProcessInfo.processInfo.systemUptime
        /// A late timer already waited once for queued touches.
        var waited = false
    }

    /// How late the long-press timer may fire before it waits for queued touches first.
    static let lateHoldTolerance: TimeInterval = 0.03

    /// A key held long enough for its alternatives (see `showPopup`).
    struct HeldKey {
        let key: KeyCapView
        /// What letting go on the key types.
        let release: String
    }

    struct SpaceDrag {
        let touch: ObjectIdentifier
        var anchor: CGPoint
        var last: CGPoint
        var isMovingCursor = false
    }

    func distanceSquared(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        let dx = first.x - second.x
        let dy = first.y - second.y
        return dx * dx + dy * dy
    }

    // MARK: Long press

    func startHold(touch: ObjectIdentifier, at point: CGPoint) {
        holdCandidate = HoldCandidate(touch: touch, origin: point)
        holdTimer = Timer.scheduledTimer(withTimeInterval: settings.longPressDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.holdFired()
            }
        }
    }

    func cancelHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdCandidate = nil
    }

    func holdFired() {
        guard let hold = holdCandidate, let key = activeTouches[hold.touch] else { return }
        // A timer that fires late ran after the main thread was busy (a word just went in,
        // the bar updating), possibly ahead of touch moves queued behind it: the finger may
        // already be swiping. Wait a moment for those moves; one cancels the hold (user report,
        // 2026-11-19: swipes stalled at random until the finger lifted).
        let late = ProcessInfo.processInfo.systemUptime - hold.start - settings.longPressDelay
        if late > Self.lateHoldTolerance, !hold.waited {
            holdCandidate?.waited = true
            holdTimer?.invalidate()
            holdTimer = Timer
                .scheduledTimer(withTimeInterval: Self.lateHoldTolerance, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.holdFired()
                    }
                }
            return
        }
        cancelHold()
        switch key.spec.action {
        case .space:
            if var drag = spaceDrag, drag.touch == hold.touch, !drag.isMovingCursor {
                drag.isMovingCursor = true
                drag.anchor = drag.last
                spaceDrag = drag
                setCursorMode(true)
            }
        case let .character(char):
            showPopup(for: key, character: char, touch: hold.touch, fingerX: hold.origin.x)
        case .emoji:
            // Holding the emoji key opens math (user, 2026-11-19), or on math goes back to 123;
            // letting go then types nothing.
            activeTouches.removeValue(forKey: hold.touch)?.isPressed = false
            trigger(.switchLayer(currentLayer == .math ? .numbers : .math))
        case .switchLayer(.numbers):
            activeTouches.removeValue(forKey: hold.touch)?.isPressed = false
            send { [weak self] in
                guard let view = self else { return }
                view.delegate?.keyboardViewLockNumbers(view)
            }
        default:
            break
        }
    }

    /// A key held still: letting go on it types its secondary (`KeyboardLayout.secondary`),
    /// or itself if it has none;
    /// any accents appear above it, chosen only by moving the finger up into them; letting
    /// go anywhere else types nothing (user, 2026-11-12: a held "l" rolled into "ł" too
    /// easily). `fingerX` is unused now, kept for the call sites.
    func showPopup(for key: KeyCapView, character: String, touch: ObjectIdentifier, fingerX _: CGFloat) {
        guard holdOpensPopup(for: character) else { return }
        // A finger choosing from a pop-up is no longer a possible swipe.
        swipeTracking = nil
        let symbol = KeyboardLayout.secondary(for: character, layer: currentLayer, letters: letterLayout)
        heldKey = HeldKey(key: key, release: symbol ?? character)
        key.heldText = symbol
        popupTouch = touch
        // Above the key: the symbol letting go types (highlighted while the finger is on the
        // key), then any accents.
        guard let cells = KeyboardLayout.popupCharacters(
            for: character, layer: currentLayer, letters: letterLayout, language: language
        )
        else { return }
        let shifted = currentLayer == .letters && shiftState != .off
        // Above the key, starting over it and running right; if that would run off the right
        // edge, starting over it and running left instead, so the first cells stay near the
        // finger. Above the top row it may cover the suggestions bar (`popupHeadroom`), but
        // no further.
        let maxCellWidth = max(20, (bounds.width - 12) / CGFloat(max(cells.count, 1)))
        let cellSize = CGSize(width: min(key.bounds.width, maxCellWidth), height: key.bounds.height)
        let width = CGFloat(cells.count) * cellSize.width + 8
        let isRightToLeft = key.frame.minX - 4 + width > bounds.maxX - 2
        let popup = VariantPopupView(
            variants: cells, shifted: shifted, cellSize: cellSize, theme: theme,
            isRightToLeft: isRightToLeft
        )
        popup.keyIndex = symbol == nil ? nil : 0
        popup.isOnKey = true
        var frame = popup.frame
        frame.origin.x = isRightToLeft
            ? min(key.frame.maxX + 4, bounds.maxX - 2) - frame.width
            : key.frame.minX - 4
        frame.origin.x = min(max(frame.origin.x, 2), bounds.maxX - frame.width - 2)
        frame.origin.y = max(key.frame.minY - frame.height - 4, -popupHeadroom + 2)
        popup.frame = frame
        addSubview(popup)
        self.popup = popup
    }

    /// The held finger moved: an accent is chosen while it's inside the pop-up; the key looks
    /// pressed while letting go there would type its symbol.
    func updateHeld(at point: CGPoint) {
        if let popup, popup.frame.contains(point) {
            popup.select(atX: convert(point, to: popup).x)
        } else {
            popup?.deselect()
        }
        let onKey = popup?.selectedVariant == nil && heldKeyArea(contains: point)
        heldKey?.key.isPressed = onKey
        popup?.isOnKey = onKey
    }

    /// What letting go of the held key at `point` types: the chosen accent, the key's symbol
    /// (or its own character) if still on the key, or nothing.
    func releaseHeld(at point: CGPoint) -> String? {
        updateHeld(at: point)
        return popup?.selectedVariant ?? (heldKeyArea(contains: point) ? heldKey?.release : nil)
    }

    /// The held key, plus the gaps around it (a finger resting on the edge still counts).
    private func heldKeyArea(contains point: CGPoint) -> Bool {
        heldKey.map { $0.key.frame.insetBy(dx: -3, dy: -3).contains(point) } ?? false
    }

    func dismissPopup() {
        // `updateHeld` may have pressed it again while working out the release.
        heldKey?.key.isPressed = false
        popup?.removeFromSuperview()
        popup = nil
        popupTouch = nil
        heldKey?.key.heldText = nil
        heldKey = nil
    }

    // MARK: Space-bar cursor

    /// Dragging on the space bar (or holding it) moves the cursor left or right instead of
    /// typing a space.
    func updateSpaceDrag(to point: CGPoint) {
        guard var drag = spaceDrag else { return }
        drag.last = point
        defer { spaceDrag = drag }
        if !drag.isMovingCursor {
            let slop = effectiveHoldSlop
            guard distanceSquared(point, drag.anchor) > slop * slop else { return }
            cancelHold()
            drag.isMovingCursor = true
            drag.anchor = point
            setCursorMode(true)
            return
        }
        // Horizontal only: the text proxy has no layout, so up/down can't work reliably.
        let step = CGFloat(settings.spaceCursorStep)
        let columns = Int((point.x - drag.anchor.x) / step)
        if columns != 0 {
            send { [weak self] in
                guard let self else { return }
                delegate?.keyboardView(self, moveCursorBy: columns)
            }
            drag.anchor.x += CGFloat(columns) * step
        }
    }

    func setCursorMode(_ isOn: Bool) {
        keyViews.flatMap(\.self).forEach { $0.isContentDimmed = isOn }
    }

    // MARK: Backspace repeat

    /// Max window from `⌫` touch-down to drag-off to allow reinterpreting as a swipe (§6.1b).
    static let backspaceSwipeReinterpretWindow: TimeInterval = 0.25

    struct BackspaceHold {
        var touch: ObjectIdentifier?
        var origin: CGPoint = .zero
        var startUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
        weak var key: KeyCapView?
        var canReinterpretAsSwipe = false
        var samples: [(CGPoint, TimeInterval)] = []
        var didRepeat = false
    }

    func beginBackspaceHold(
        touch: ObjectIdentifier? = nil, origin: CGPoint = .zero, time: TimeInterval = 0,
        key: KeyCapView? = nil, canReinterpretAsSwipe: Bool = false
    ) {
        stopRepeat()
        let now = ProcessInfo.processInfo.systemUptime
        backspaceHold = BackspaceHold(
            touch: touch, origin: origin, startUptime: now, key: key,
            canReinterpretAsSwipe: canReinterpretAsSwipe,
            samples: touch == nil ? [] : [(origin, time)]
        )
        send { [weak self] in
            guard let view = self else { return }
            view.delegate?.keyboardViewWillBeginBackspaceHold(view)
        }
        trigger(.backspace)
        startRepeat()
    }

    func startRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatStart = ProcessInfo.processInfo.systemUptime
        repeatNextTick = repeatStart + backspaceRepeat.firstTick
        scheduleNextRepeat()
    }

    /// One-shot timers, because the word rate accelerates. Each tick is scheduled against
    /// its ideal time rather than "interval after the last one fired", so small timer delays
    /// don't add up and the achieved rate matches the setting.
    func scheduleNextRepeat() {
        let now = ProcessInfo.processInfo.systemUptime
        // If we've fallen well behind (main thread was busy), resync instead of bursting.
        if now - repeatNextTick > 0.1 {
            repeatNextTick = now
        }
        repeatTimer = Timer.scheduledTimer(
            withTimeInterval: max(0, repeatNextTick - now), repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fireNextRepeatTick()
            }
        }
    }

    func fireNextRepeatTick() {
        if backspaceHold?.didRepeat == false {
            backspaceHold?.didRepeat = true
            send { [weak self] in
                guard let view = self else { return }
                view.delegate?.keyboardViewDidBeginRepeatingBackspace(view)
            }
        }
        let tick = backspaceRepeat.tick(held: repeatNextTick - repeatStart)
        switch tick.unit {
        case .character:
            trigger(.backspace)
        case .word:
            send { [weak self] in
                // Named, so SwiftFormat leaves the receiver alone (Swift needs it here).
                guard let view = self else { return }
                view.delegate?.keyboardViewDeleteWord(view)
            }
            playWordDeleteTap()
        }
        repeatNextTick += tick.next
        if repeatTimer != nil {
            scheduleNextRepeat()
        }
    }

    /// Cancels an active backspace hold if the finger drifts past `tapDriftThreshold` outside `⌫`,
    /// and buffers coalesced samples for fast drag-off swipe reinterpretation (§6.1b).
    func updateBackspaceHold(id: ObjectIdentifier, touch: UITouch, with event: UIEvent?) -> Bool {
        guard var hold = backspaceHold, hold.touch == id else { return false }
        let new = (event?.coalescedTouches(for: touch) ?? [touch]).map { ($0.location(in: self), $0.timestamp) }
        hold.samples.append(contentsOf: new)
        backspaceHold = hold
        guard let point = new.last?.0,
              backspaceDriftExceedsThreshold(from: hold.origin, to: point, key: hold.key)
        else { return true }
        activeTouches.removeValue(forKey: id)?.isPressed = false
        stopRepeat(abortedByDragOff: true)
        startReinterpretedSwipeIfEligible(id: id, hold: hold)
        return true
    }

    private func startReinterpretedSwipeIfEligible(id: ObjectIdentifier, hold: BackspaceHold) {
        let elapsed = ProcessInfo.processInfo.systemUptime - hold.startUptime
        guard !hold.didRepeat, hold.canReinterpretAsSwipe, currentLayer == .letters,
              letterLayout != .zhuyin, letterLayout != .japaneseKana, letterLayout != .devanagariInScript,
              letterLayout != .thaiKedmanee,
              elapsed <= Self.backspaceSwipeReinterpretWindow,
              delegate?.keyboardViewCanReinterpretBackspaceAsSwipe(self) ?? true
        else { return }
        guard let entry = hold.samples.enumerated().first(where: { _, sample in
            guard let candidate = key(at: sample.0), case .character = candidate.spec.action else { return false }
            return true
        }), let entryKey = key(at: entry.element.0) else { return }
        var tracking = SwipeTracking(
            touch: id, origin: entry.element.0, originKey: entryKey, startTime: entry.element.1,
            samples: Array(hold.samples[entry.offset...]),
            canTriggerSwipeUpCap: false, reinterpretsBackspaceHold: true
        )
        if tracking.samples.dropFirst().contains(where: { isSwipe(tracking, at: $0.0) }) {
            becomeSwipe(&tracking)
        }
        swipeTracking = tracking
        if tracking.isSwiping, let latest = tracking.samples.last?.1 {
            previewIfDue(at: latest)
        }
    }

    func backspaceDriftExceedsThreshold(from origin: CGPoint, to point: CGPoint, key: KeyCapView?) -> Bool {
        if let key, key.frame.insetBy(dx: -6, dy: -6).contains(point) {
            return false
        }
        if let key, self.key(at: point) === key {
            return false
        }
        let size = key?.bounds.size ?? .zero
        let shortest = min(size.width, size.height)
        let baseUnit = shortest > 0 ? shortest : 32
        let threshold = baseUnit * CGFloat(settings.tapDriftThreshold)
        return distanceSquared(origin, point) > threshold * threshold
    }

    /// A tap for each word a held backspace deletes (user, 2026-11-14), when key vibration is
    /// on; at most one per `minimumTapInterval`, so the fastest word rate (30 a second) stays
    /// separate taps rather than a buzz.
    func playWordDeleteTap() {
        guard settings.keyHapticsEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRepeatTap >= Self.minimumTapInterval else { return }
        lastRepeatTap = now
        AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
    }

    static let minimumTapInterval: TimeInterval = 0.05

    func stopRepeat(abortedByDragOff: Bool = false) {
        repeatTimer?.invalidate()
        repeatTimer = nil
        guard let hold = backspaceHold else { return }
        backspaceHold = nil
        let showUndo = hold.didRepeat || abortedByDragOff
        send { [weak self] in
            guard let view = self else { return }
            view.delegate?.keyboardViewDidEndBackspaceHold(view, showUndo: showUndo)
        }
    }

    /// A backspace outside the keys (the emoji picker's) held down: the same as the key, one
    /// delete at once, then the repeat the app's settings set (user report, 2026-11-19).
    public func holdBackspace() {
        UIDevice.current.playInputClick()
        if settings.keyHapticsEnabled {
            AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
        }
        beginBackspaceHold()
    }

    /// That backspace let go.
    public func releaseBackspace() {
        stopRepeat()
    }
}
