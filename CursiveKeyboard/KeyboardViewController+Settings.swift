import CursiveKeyboardKit
import UIKit

/// The app's settings in the keyboard: read from the shared file, and picked up again when
/// the app changes them (split from `KeyboardViewController.swift`).
extension KeyboardViewController {
    /// Reads the app's settings (read-only: the keyboard can't write to the App Group with
    /// Full Access off) from the shared file, which is never stale.
    func reloadSettings() {
        #if DEBUG
            if let testEnvironment {
                keyboardView.settings = testEnvironment.settings
                applyHand()
                applyLetterLayout()
                applyLearningSettings()
                updateSettingsButton()
                return
            }
        #endif
        settingsDocument = currentDocumentIdentifier
        settingsStamp = KeyboardSettings.sharedFileModificationDate()
        keyboardView.settings = KeyboardSettings.loadShared()
        applyHand()
        applyLetterLayout()
        themeLibrary = ThemeLibrary.loadShared()
        updateTheme()
        reloadPersonalDictionaryIfChanged()
        applyLearningSettings()
        updateSettingsButton() // private mode's eye, now that the field is known
        StartupSignposts.mark("settings loaded")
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
            if testEnvironment != nil {
                return
            }
        #endif
        if currentDocumentIdentifier != settingsDocument
            || KeyboardSettings.sharedFileModificationDate() != settingsStamp
        {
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
