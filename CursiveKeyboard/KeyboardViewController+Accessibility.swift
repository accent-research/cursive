import CursiveKeyboardKit
import UIKit

/// Accessibility display flags, foreground live-sync observers, and spoken announcements
/// (`docs/roadmap.md` §5.2).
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

    var isButtonShapesEnabled: Bool {
        #if DEBUG
            if let override = testEnvironment?.buttonShapesOverride {
                return override
            }
        #endif
        return UIAccessibility.buttonShapesEnabled
    }

    var isDifferentiateWithoutColorEnabled: Bool {
        #if DEBUG
            if let override = testEnvironment?.differentiateWithoutColorOverride {
                return override
            }
        #endif
        return UIAccessibility.shouldDifferentiateWithoutColor
    }

    var isReduceMotionEnabled: Bool {
        #if DEBUG
            if let override = testEnvironment?.reduceMotionOverride {
                return override
            }
        #endif
        return UIAccessibility.isReduceMotionEnabled
    }

    private static let accessibilityObserverNames: [Notification.Name] = [
        UIAccessibility.reduceTransparencyStatusDidChangeNotification,
        UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
        UIAccessibility.buttonShapesEnabledStatusDidChangeNotification,
        UIAccessibility.differentiateWithoutColorDidChangeNotification,
        UIAccessibility.reduceMotionStatusDidChangeNotification,
        .NSExtensionHostWillEnterForeground,
        .NSExtensionHostDidBecomeActive,
        UIApplication.willEnterForegroundNotification,
        UIApplication.didBecomeActiveNotification,
    ]

    func registerAccessibilityObservers() {
        for name in Self.accessibilityObserverNames {
            NotificationCenter.default.addObserver(
                self, selector: #selector(accessibilityDisplayDidChange), name: name, object: nil
            )
        }
    }

    func unregisterAccessibilityObservers() {
        for name in Self.accessibilityObserverNames {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
    }

    @objc func accessibilityDisplayDidChange() {
        updateTheme()
        syncAccessibilityDisplayFlags()
    }

    func syncAccessibilityDisplayFlags() {
        guard isViewLoaded else { return }
        let highContrast = isHighContrastEnabled
        let buttonShapes = isButtonShapesEnabled
        let differentiate = isDifferentiateWithoutColorEnabled
        let reduceMotion = isReduceMotionEnabled
        keyboardView.showsHighContrastBorders = highContrast
        keyboardView.showsButtonShapes = buttonShapes
        keyboardView.differentiatesWithoutColor = differentiate
        keyboardView.reducesMotion = reduceMotion
        suggestionBar.showsButtonShapes = buttonShapes
        suggestionBar.differentiatesWithoutColor = differentiate
        suggestionBar.reducesMotion = reduceMotion
        panelIfLoaded?.showsButtonShapes = buttonShapes
        syncSettingsButtonShapes()
    }

    func syncSettingsButtonShapes() {
        let buttonShapes = isButtonShapesEnabled
        let buttons = [settingsButton, emojiSearchView?.settingsButton, emojiPicker?.settingsButton].compactMap(\.self)
        for button in buttons {
            KeyAccessibility.applyIconButtonShape(to: button, enabled: buttonShapes, theme: theme)
        }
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

    /// Announces a finished swipe's inserted word to VoiceOver while never speaking typed
    /// content in private, blind, sensitive, or autocorrection-disabled fields.
    func announceFinishedSwipe(_ current: String) {
        let spoken = lastPairRevision.map { "\($0.firstRevised.current) \(current)" } ?? current
        guard !hidesTypedText, !spoken.isEmpty else { return }
        #if DEBUG
            testEnvironment?.announcements.append(spoken)
        #endif
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: spoken)
        }
    }
}
