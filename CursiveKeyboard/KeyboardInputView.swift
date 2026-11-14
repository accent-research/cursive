import UIKit

/// The keyboard's root view. Adopting `UIInputViewAudioFeedback` is what lets
/// `UIDevice.playInputClick()` make the system key click. The click follows the iPhone's own
/// setting (Settings → Sounds & Haptics → Keyboard Feedback → Sound), so Cursive has no
/// setting of its own. The haptic APIs don't work in a keyboard without Full Access (tested on
/// device 2026-11-09); the optional key tap plays a system sound instead (`KeyHaptics`).
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool {
        true
    }
}
