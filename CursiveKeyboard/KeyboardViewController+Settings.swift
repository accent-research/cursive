import CursiveKeyboardKit
import UIKit

/// The app's settings in the keyboard: read from the shared file, and picked up again when
/// the app changes them (split from `KeyboardViewController.swift`).
extension KeyboardViewController {
    /// Reads the app's settings (read-only: the keyboard can't write to the App Group with
    /// Full Access off) from the shared file, which is never stale.
    func reloadSettings() {
        settingsStatThrottle.reset()
        _ = refreshSystemAccessibilityIfChanged(force: true, apply: false)
        #if DEBUG
            if let testEnvironment {
                keyboardView.settings = testEnvironment.settings
                applyActiveLanguage(resolvedActiveLanguage())
                applyHand()
                applyLetterLayout()
                if testEnvironment.systemAccessibilityURL != nil {
                    updateTheme()
                }
                applyLearningSettings()
                updateSettingsButton()
                return
            }
        #endif
        let document = currentDocumentIdentifier
        let stamp = KeyboardSettings.sharedFileModificationDate()
        let consumedInitial = document == settingsDocument && stamp == settingsStamp && initialSettings != nil
        if let initialSettings, consumedInitial {
            self.initialSettings = nil
            keyboardView.settings = initialSettings
        } else {
            initialSettings = nil
            settingsDocument = document
            settingsStamp = stamp
            keyboardView.settings = KeyboardSettings.loadShared()
            themeLibrary = ThemeLibrary.loadShared()
        }
        applyActiveLanguage(resolvedActiveLanguage())
        applyHand()
        applyLetterLayout()
        updateTheme()
        reloadPersonalDictionaryIfChanged()
        applyLearningSettings()
        updateSettingsButton() // private mode's eye, now that the field is known
        StartupSignposts.mark("settings loaded")
    }

    /// Cold start: the app's themes and settings once, before the first styling, so the keys
    /// don't come up in the default theme and layout only to be rebuilt a moment later
    /// (`viewWillAppear`'s `reloadSettings`). Unit tests keep their own settings.
    func loadInitialSettings() {
        _ = refreshSystemAccessibilityIfChanged(force: true, apply: false)
        #if DEBUG
            guard testEnvironment == nil else { return }
        #endif
        themeLibrary = ThemeLibrary.loadShared()
        theme = themeLibrary.theme(isDark: traitCollection.userInterfaceStyle == .dark)
            .adaptedForAccessibility(
                highContrast: isHighContrastEnabled, reduceTransparency: isReduceTransparencyEnabled
            )
        let settings = KeyboardSettings.loadShared()
        initialSettings = settings
        keyboardView.settings = settings
        let initialLanguage = resolvedActiveLanguage()
        activeLanguage = initialLanguage
        keyboardView.language = initialLanguage
        keyboardView.letterLayout = settings.layout(for: initialLanguage)
        settingsDocument = currentDocumentIdentifier
        settingsStamp = KeyboardSettings.sharedFileModificationDate()
    }

    /// The text field's identifier, or nil when the host gives none. UIKit declares
    /// `documentIdentifier` as a non-optional `UUID`, but Safari's private windows return nil,
    /// and reading it the Swift way then traps (device crash reports, 2026-11-11). Read it
    /// through Objective-C, where nil is allowed.
    var currentDocumentIdentifier: UUID? {
        let proxy = textDocumentProxy as NSObjectProtocol
        let selector = NSSelectorFromString("documentIdentifier")
        guard proxy.responds(to: selector) else { return nil }
        return proxy.perform(selector)?.takeUnretainedValue() as? UUID
    }

    /// Picks up settings changed in the app while the keyboard stayed open: when the text
    /// field changes or the app has rewritten the settings file since we read it.
    func refreshSettingsIfChanged() {
        #if DEBUG
            if let testEnvironment {
                if testEnvironment.systemAccessibilityURL != nil,
                   settingsStatThrottle.shouldCheck(force: false)
                {
                    _ = refreshSystemAccessibilityIfChanged()
                }
                return
            }
        #endif
        let documentChanged = currentDocumentIdentifier != settingsDocument
        // The file's `stat()` is throttled (roadmap §2.2): keystrokes in the same field don't
        // hit the disk, but a new field forces a check (and records it).
        guard settingsStatThrottle.shouldCheck(force: documentChanged) else { return }
        _ = refreshSystemAccessibilityIfChanged()
        if documentChanged || KeyboardSettings.sharedFileModificationDate() != settingsStamp {
            reloadSettings()
        } else {
            reloadPersonalDictionaryIfChanged()
        }
    }
}

// MARK: - The iPhone Duo's inner screen

extension KeyboardViewController {
    /// The app's choice for the Duo's inner screen in this orientation.
    func wideScreenKeys(isLandscape: Bool) -> WideScreenKeys {
        isLandscape ? keyboardView.settings.wideScreenKeys : keyboardView.settings.wideScreenPortraitKeys
    }

    /// What the split button's choice on the Duo is made against: the orientation and its
    /// setting, so a choice made in one orientation doesn't carry to the other.
    var wideSplitBasis: String {
        isWideLandscape ? "wide:" + keyboardView.settings.wideScreenKeys.rawValue
            : "wideportrait:" + keyboardView.settings.wideScreenPortraitKeys.rawValue
    }
}
