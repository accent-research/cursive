import UIKit

/// 4-way flick gesture tracking for the 12-key Japanese Kana layout (`.japaneseKana`).
extension KeyboardView {
    struct KanaFlickTracking {
        var touch: ObjectIdentifier
        let origin: CGPoint
        let baseKey: String
        let keyCap: KeyCapView
    }

    func beginKanaFlickIfNeeded(id: ObjectIdentifier, at point: CGPoint, on key: KeyCapView, char: String) {
        guard currentLayer == .letters, letterLayout == .japaneseKana,
              JapaneseKanaFlick.variants(for: char) != nil
        else { return }
        kanaFlickTracking = KanaFlickTracking(touch: id, origin: point, baseKey: char, keyCap: key)
    }

    func updateKanaFlick(id: ObjectIdentifier, at point: CGPoint) -> Bool {
        guard let flick = kanaFlickTracking, flick.touch == id else { return false }
        let dir = JapaneseKanaFlick.direction(dx: point.x - flick.origin.x, dy: point.y - flick.origin.y)
        if dir != .center, holdCandidate?.touch == id {
            cancelHold()
        }
        return dir != .center
    }

    func finishKanaFlick(id: ObjectIdentifier, at point: CGPoint) -> Bool {
        guard let flick = kanaFlickTracking, flick.touch == id else { return false }
        kanaFlickTracking = nil
        let dir = JapaneseKanaFlick.direction(dx: point.x - flick.origin.x, dy: point.y - flick.origin.y)
        if dir == .center {
            lastActionWasKanaFlick = false
            return false
        }
        activeTouches.removeValue(forKey: id)?.isPressed = false
        flick.keyCap.isPressed = false
        let resolved = JapaneseKanaFlick.character(for: flick.baseKey, direction: dir)
        lastActionWasKanaFlick = true
        defer { lastActionWasKanaFlick = false }
        trigger(.character(resolved), at: point)
        return true
    }

    func cancelKanaFlick() {
        kanaFlickTracking = nil
        lastActionWasKanaFlick = false
    }
}
