import UIKit

extension KeyboardView {
    struct HoldCandidate {
        let touch: ObjectIdentifier
        let origin: CGPoint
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
        default:
            break
        }
    }

    func showPopup(for key: KeyCapView, character: String, touch: ObjectIdentifier, fingerX: CGFloat) {
        guard let variants = KeyboardLayout.popupCharacters(for: character, layer: currentLayer) else { return }
        // A finger choosing from a pop-up is no longer a possible swipe.
        swipeTracking = nil
        let shifted = currentLayer == .letters && shiftState != .off
        let popup = VariantPopupView(
            variants: variants, shifted: shifted, cellSize: key.bounds.size, theme: theme
        )
        // First cell sits over the key; shift left if it would run off the edge. Above the
        // top row it may cover the suggestions bar (`popupHeadroom`), but no further.
        var frame = popup.frame
        frame.origin.x = min(key.frame.minX - 4, bounds.maxX - frame.width - 2)
        frame.origin.x = max(frame.origin.x, 2)
        frame.origin.y = max(key.frame.minY - frame.height - 4, -popupHeadroom + 2)
        popup.frame = frame
        addSubview(popup)
        popup.select(atX: fingerX - frame.minX)
        self.popup = popup
        popupTouch = touch
    }

    func dismissPopup() {
        popup?.removeFromSuperview()
        popup = nil
        popupTouch = nil
    }

    // MARK: Space-bar cursor

    /// Dragging on the space bar (or holding it) moves the cursor left or right instead of
    /// typing a space.
    func updateSpaceDrag(to point: CGPoint) {
        guard var drag = spaceDrag else { return }
        drag.last = point
        defer { spaceDrag = drag }
        if !drag.isMovingCursor {
            guard distanceSquared(point, drag.anchor) > Self.holdSlop * Self.holdSlop else { return }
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
            delegate?.keyboardView(self, moveCursorBy: columns)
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
                    self.delegate?.keyboardView(self, didTrigger: .backspace)
                case .word:
                    self.delegate?.keyboardViewDeleteWord(self)
                }
                self.repeatNextTick += tick.next
                self.scheduleNextRepeat()
            }
        }
    }

    func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}
