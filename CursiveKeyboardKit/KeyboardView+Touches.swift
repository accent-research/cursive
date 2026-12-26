import AudioToolbox
import UIKit

public extension KeyboardView {
    // MARK: - Touch handling

    /// How far a finger may drift and still count as holding still.
    internal static let holdSlop: CGFloat = 10
    /// Scaled by `tapDriftThreshold` so tremor tolerance applies consistently to holds and space drags.
    internal var effectiveHoldSlop: CGFloat {
        Self.holdSlop * CGFloat(settings.tapDriftThreshold)
    }

    /// The key whose (gap-expanded) area contains the point, else the nearest key center.
    /// Nil beside the one-handed keyboard (that strip has its own buttons).
    internal func key(at point: CGPoint) -> KeyCapView? {
        let all = keyViews.flatMap(\.self)
        if splitShift != nil {
            // Split: the keys or nothing (the gap between the halves types nothing).
            return all.first { $0.frame.insetBy(dx: -3, dy: -6).contains(point) }
        }
        let area = keyArea
        guard point.x >= area.minX - 6, point.x <= area.maxX + 6 else { return nil }
        if let hit = all.first(where: { $0.frame.insetBy(dx: -3, dy: -6).contains(point) }) {
            return hit
        }
        return all.min { lhs, rhs in
            distanceSquared(lhs.center, point) < distanceSquared(rhs.center, point)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        purgeEndedTouches()
        for touch in touches {
            touchRecords[ObjectIdentifier(touch)] = TouchRecord(touch: touch)
        }
        // Long presses only count for a finger that lands on an otherwise untouched keyboard,
        // so a pop-up never opens mid-typing or mid-swipe. Any new finger cancels a pending one.
        let keyboardWasIdle = activeTouches.isEmpty && touches.count == 1
        if keyboardWasIdle {
            delegate?.keyboardViewWillBeginInteraction(self)
        }
        // Split keyboard: a thumb on the other half may continue the word under way (unsplit
        // ones too, with Keys → Two-thumb swiping).
        if touches.count == 1, let touch = touches.first, joinSwipe(touch) {
            return
        }
        cancelHold()
        // Likewise a new finger ends a would-be swipe (a swipe already under way carries on).
        if swipeTracking?.isSwiping == false {
            swipeTracking = nil
        }
        for touch in touches {
            let point = touch.location(in: self)
            guard let key = key(at: point) else { continue }
            press(key, by: touch, at: point, with: event, keyboardWasIdle: keyboardWasIdle)
        }
    }

    /// A finger lands on a key: it shows pressed, clicks, and starts what that key does.
    private func press(
        _ key: KeyCapView, by touch: UITouch, at point: CGPoint, with event: UIEvent?, keyboardWasIdle: Bool
    ) {
        let id = ObjectIdentifier(touch)
        activeTouches[id] = key
        key.isPressed = true
        UIDevice.current.playInputClick()
        // Once per finger landing, so a swipe taps once at its start, not on every key it
        // crosses.
        if settings.keyHapticsEnabled {
            AudioServicesPlaySystemSound(KeyboardSettings.keyTapSoundID)
        }
        switch key.spec.action {
        case .backspace:
            beginBackspaceHold(
                touch: id, origin: point, time: touch.timestamp, key: key,
                canReinterpretAsSwipe: keyboardWasIdle && currentLayer == .letters
            )
        case .nextKeyboard:
            if let event {
                delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
            }
        case .space:
            spaceDrag = SpaceDrag(touch: id, anchor: point, last: point)
            if keyboardWasIdle {
                startHold(touch: id, at: point)
            }
        case .emoji:
            if keyboardWasIdle {
                startHold(touch: id, at: point)
            }
        case .switchLayer(.numbers):
            if keyboardWasIdle, currentLayer == .letters, settings.stickyNumbers {
                startHold(touch: id, at: point)
            }
        case let .character(char):
            if keyboardWasIdle, holdOpensPopup(for: char) {
                startHold(touch: id, at: point)
            }
            // The number pad swipes too: its start, knees and end type (`DigitSwipe`).
            // Zhuyin (Bopomofo) and 12-key Japanese Kana are tap/flick-composed rather than swiped.
            if keyboardWasIdle, currentLayer == .letters, letterLayout == .japaneseKana {
                beginKanaFlickIfNeeded(id: id, at: point, on: key, char: char)
            } else if keyboardWasIdle,
                      (currentLayer == .letters && letterLayout != .zhuyin
                          && letterLayout != .japaneseKana && letterLayout != .devanagariInScript
                          && letterLayout != .thaiKedmanee)
                      || currentLayer == .digits
            {
                beginSwipeTracking(touch, on: key)
            }
        default:
            break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        // A tap tracks the key under the finger, so sliding off a key before lifting types the
        // key you end on, until the finger has gone far enough to count as a swipe.
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            cancelHoldIfDrifted(id: id, to: point)
            if popupTouch == id {
                updateHeld(at: point)
                continue
            }
            if spaceDrag?.touch == id {
                updateSpaceDrag(to: point)
                continue
            }
            if swipeTracking?.others[id] != nil || swipeTracking?.pendingJoin?.id == id {
                trackOtherThumb(touch, with: event)
                if swipeTracking?.isSwiping == true {
                    continue
                }
            }
            if swipeTracking?.touch == id, swipeTracking?.isTouchDown == true, trackSwipe(touch, with: event) {
                continue
            }
            if updateKanaFlick(id: id, at: point) || updateBackspaceHold(id: id, touch: touch, with: event) {
                continue
            }
            if activeTouches[id]?.spec.action == .nextKeyboard, let event {
                delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
                continue
            }
            guard let current = activeTouches[id], current.spec.action != .backspace,
                  current.spec.action != .nextKeyboard,
                  let key = key(at: point), key !== current else { continue }
            if holdCandidate?.touch == id {
                cancelHold()
            }
            current.isPressed = false
            key.isPressed = true
            activeTouches[id] = key
        }
    }

    private func cancelHoldIfDrifted(id: ObjectIdentifier, to point: CGPoint) {
        let slop = effectiveHoldSlop
        guard let hold = holdCandidate, hold.touch == id,
              distanceSquared(point, hold.origin) > slop * slop
        else { return }
        cancelHold()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            touchRecords.removeValue(forKey: id)
            if holdCandidate?.touch == id {
                cancelHold()
            }
            if finishKanaFlick(id: id, at: touch.location(in: self)) {
                continue
            }
            if liftThumb(touch) {
                continue
            }
            if let tracking = swipeTracking, tracking.touch == id {
                swipeTracking = nil
                if tracking.isSwiping {
                    activeTouches.removeValue(forKey: id)?.isPressed = false
                    finishSwipe(tracking, lastTouch: touch)
                    continue
                }
                if let key = activeTouches[id], tryFinishSoftShortSwipe(tracking, endKey: key, lastTouch: touch) {
                    activeTouches.removeValue(forKey: id)?.isPressed = false
                    continue
                }
            }
            guard let key = activeTouches.removeValue(forKey: id) else { continue }
            key.isPressed = false
            release(key, by: touch, with: event)
        }
    }

    /// A finger lifts from a key it didn't swipe from: the key types, or ends what it started.
    private func release(_ key: KeyCapView, by touch: UITouch, with event: UIEvent?) {
        let id = ObjectIdentifier(touch)
        if popupTouch == id {
            let choice = releaseHeld(at: touch.location(in: self))
            dismissPopup()
            if let choice {
                trigger(.character(choice))
            }
            return
        }
        if let drag = spaceDrag, drag.touch == id {
            spaceDrag = nil
            if drag.isMovingCursor {
                setCursorMode(false)
                return
            }
        }
        switch key.spec.action {
        case .backspace:
            stopRepeat()
        case .nextKeyboard:
            // The system input-mode list wants every touch phase (tap switches, hold shows the list).
            if let event {
                delegate?.keyboardViewNextKeyboard(self, from: self, with: event)
            }
        default:
            trigger(key.spec.action, at: touch.location(in: self))
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent?) {
        for touch in touches {
            touchRecords.removeValue(forKey: ObjectIdentifier(touch))
            activeTouches.removeValue(forKey: ObjectIdentifier(touch))?.isPressed = false
        }
        stopRepeat()
        cancelHold()
        dismissPopup()
        endPreviews()
        if swipeTracking?.previewed == true {
            delegate?.keyboardView(self, previewSwipe: nil)
        }
        swipeTracking = nil
        cancelKanaFlick()
        trailView.clear()
        if spaceDrag?.isMovingCursor == true {
            setCursorMode(false)
        }
        spaceDrag = nil
    }

    /// A touch iOS has ended or cancelled without telling us would count as a finger still
    /// down, so every later touch would look like a second finger and never start a swipe.
    /// Clear any such touch before a new one starts.
    func purgeEndedTouches() {
        for (id, record) in touchRecords {
            let phase = record.touch?.phase
            guard phase == nil || phase == .ended || phase == .cancelled else { continue }
            touchRecords.removeValue(forKey: id)
            purgeGestureState(for: id)
        }
    }

    private func purgeGestureState(for id: ObjectIdentifier) {
        activeTouches.removeValue(forKey: id)?.isPressed = false
        if swipeTracking?.touch == id {
            endPreviews()
            if swipeTracking?.previewed == true {
                delegate?.keyboardView(self, previewSwipe: nil)
            }
            swipeTracking = nil
            trailView.clear()
        } else {
            swipeTracking?.others.removeValue(forKey: id)
            if swipeTracking?.pendingJoin?.id == id {
                swipeTracking?.pendingJoin = nil
            }
        }
        if popupTouch == id {
            dismissPopup()
        }
        if kanaFlickTracking?.touch == id {
            cancelKanaFlick()
        }
        if spaceDrag?.touch == id {
            if spaceDrag?.isMovingCursor == true {
                setCursorMode(false)
            }
            spaceDrag = nil
        }
        if holdCandidate?.touch == id {
            cancelHold()
        }
        if backspaceHold?.touch == id {
            stopRepeat()
        }
    }
}
