@testable import CursiveKeyboardKit
import Testing
import UIKit

/// Synthetic `UITouch` test double driving `KeyboardView` through real `touchesBegan`,
/// `touchesMoved`, `touchesEnded`, and `touchesCancelled` paths (roadmap §6.5).
final class SyntheticTouch: UITouch {
    var point: CGPoint
    var previousPoint: CGPoint
    var customPhase: UITouch.Phase = .began
    var customTimestamp: TimeInterval

    init(at point: CGPoint, time: TimeInterval = 0) {
        self.point = point
        self.previousPoint = point
        self.customTimestamp = time
        super.init()
    }

    override var phase: UITouch.Phase {
        customPhase
    }

    override var timestamp: TimeInterval {
        customTimestamp
    }

    override func location(in _: UIView?) -> CGPoint {
        point
    }

    override func previousLocation(in _: UIView?) -> CGPoint {
        previousPoint
    }
}

@MainActor
extension KeyboardHarness {
    func keyView(for action: KeyAction) -> KeyCapView? {
        controller.keyboardView.keyViews.joined().first { $0.spec.action == action }
    }

    @discardableResult
    func beginTouch(at point: CGPoint, time: TimeInterval = 0) -> SyntheticTouch {
        let touch = SyntheticTouch(at: point, time: time)
        controller.keyboardView.touchesBegan([touch], with: nil)
        return touch
    }

    func moveTouch(_ touch: SyntheticTouch, to point: CGPoint, time: TimeInterval = 0) {
        touch.previousPoint = touch.point
        touch.point = point
        touch.customPhase = .moved
        touch.customTimestamp = time
        controller.keyboardView.touchesMoved([touch], with: nil)
    }

    func endTouch(
        _ touch: SyntheticTouch,
        at point: CGPoint? = nil,
        time: TimeInterval = 0,
        notifyTextDidChange: Bool = true
    ) {
        if let point {
            touch.previousPoint = touch.point
            touch.point = point
        }
        touch.customPhase = .ended
        touch.customTimestamp = time
        controller.keyboardView.touchesEnded([touch], with: nil)
        controller.keyboardView.layoutIfNeeded()
        if notifyTextDidChange {
            controller.textDidChange(nil)
        }
        controller.flushBarWork()
    }

    func cancelTouch(_ touch: SyntheticTouch) {
        touch.customPhase = .cancelled
        controller.keyboardView.touchesCancelled([touch], with: nil)
        controller.flushBarWork()
    }

    func touchTap(_ action: KeyAction, time: TimeInterval = 0) throws {
        let cap = try #require(keyView(for: action))
        let touch = beginTouch(at: cap.center, time: time)
        endTouch(touch, at: cap.center, time: time + 0.04, notifyTextDidChange: !action.keepsTextUnchanged)
    }
}
