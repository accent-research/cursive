import CursiveKeyboardKit
import UIKit

/// Accessibility contrast, transparency, and spoken correction announcements (`docs/roadmap.md` §5.2).
extension KeyboardViewController {
    var isHighContrastEnabled: Bool {
        #if DEBUG
            if let override = testEnvironment?.highContrastOverride {
                return override
            }
        #endif
        return traitCollection.accessibilityContrast == .high || UIAccessibility.isDarkerSystemColorsEnabled
    }

    var isReduceTransparencyEnabled: Bool {
        #if DEBUG
            if let override = testEnvironment?.reduceTransparencyOverride {
                return override
            }
        #endif
        return UIAccessibility.isReduceTransparencyEnabled
    }

    @objc func accessibilityDisplayDidChange() {
        updateTheme()
    }

    /// Announces an automatic word replacement to VoiceOver while never speaking typed content
    /// in private, blind, sensitive, or autocorrection-disabled fields.
    func announceCorrection(from original: String, to replacement: String) {
        guard !hidesTypedText, original != replacement else { return }
        #if DEBUG
            testEnvironment?.announcements.append(replacement)
        #endif
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: replacement)
        }
    }
}
