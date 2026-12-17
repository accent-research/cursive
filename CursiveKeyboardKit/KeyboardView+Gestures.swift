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
        guard let cells = KeyboardLayout.popupCharacters(for: character, layer: currentLayer, letters: letterLayout)
        else { return }
        let shifted = currentLayer == .letters && shiftState != .off
        // Above the key, starting over it and running right; if that would run off the right
        // edge, starting over it and running left instead, so the first cells stay near the
        // finger. Above the top row it may cover the suggestions bar (`popupHeadroom`), but
        // no further.
        let width = CGFloat(cells.count) * key.bounds.width + 8
        let isRightToLeft = key.frame.minX - 4 + width > bounds.maxX - 2
        let popup = VariantPopupView(
            variants: cells, shifted: shifted, cellSize: key.bounds.size, theme: theme,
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

    func startRepeat() {
        stopRepeat()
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
                guard let self else { return }
                let tick = self.backspaceRepeat.tick(held: self.repeatNextTick - self.repeatStart)
                switch tick.unit {
                case .character:
                    self.trigger(.backspace)
                case .word:
                    self.didDeleteWordInHold = true
                    self.send { [weak self] in
                        // Named, so SwiftFormat leaves the receiver alone (Swift needs it here).
                        guard let view = self else { return }
                        view.delegate?.keyboardViewDeleteWord(view)
                    }
                    self.playWordDeleteTap()
                }
                self.repeatNextTick += tick.next
                self.scheduleNextRepeat()
            }
        }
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

    func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        if didDeleteWordInHold {
            didDeleteWordInHold = false
            delegate?.keyboardViewDidEndDeletingWords(self)
        }
    }

    /// A backspace outside the keys (the emoji picker's) held down: the same as the key, one
    /// delete at once, then the repeat the app's settings set (user report, 2026-11-19).
    public func holdBackspace() {
        UIDevice.current.playInputClick()
        if settings.keyHapticsEnabled {
            AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
        }
        trigger(.backspace)
        startRepeat()
    }

    /// That backspace let go.
    public func releaseBackspace() {
        stopRepeat()
    }
}
