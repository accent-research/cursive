import CursiveKeyboardKit
import Observation
import SwiftUI

/// App-side authentication state for gating word-list viewing, searching, exporting, disabling
/// the lock, and resetting settings while `KeyboardSettings.lockWordLists` is enabled.
@Observable
final class WordListLockController {
    private let authenticator: any WordListAuthenticating
    var isUnlocked = false
    var isAuthenticating = false
    var alertMessage: String?

    init(authenticator: any WordListAuthenticating = SystemWordListAuthenticator()) {
        self.authenticator = authenticator
    }

    func isLocked(settings: KeyboardSettings) -> Bool {
        settings.lockWordLists && !isUnlocked
    }

    /// Only re-lock when entering the background so transient `.inactive` states (such as the
    /// Face ID HUD) don't immediately re-lock a freshly unlocked session.
    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .background {
            isUnlocked = false
        }
    }

    /// Returns the new `lockWordLists` value to persist, or `nil` if the change was blocked or cancelled.
    func authorizeLockChange(_ enabled: Bool, settings _: KeyboardSettings) async -> Bool? {
        if enabled {
            guard authenticator.canAuthenticate() else {
                alertMessage = String(
                    localized: "Set a passcode in iOS Settings first to lock your word lists.",
                    bundle: AppStrings.bundle
                )
                return nil
            }
            isUnlocked = false
            return true
        }
        guard authenticator.canAuthenticate() else {
            isUnlocked = false
            return false
        }
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let reason = String(
            localized: "Authenticate to turn off Lock word lists.",
            bundle: AppStrings.bundle
        )
        let result = await authenticator.authenticate(reason: reason)
        if result == .authenticated {
            isUnlocked = false
            return false
        }
        return nil
    }

    func unlockWordLists() async -> Bool {
        guard authenticator.canAuthenticate() else {
            alertMessage = String(
                localized: "Set a passcode in iOS Settings first to lock your word lists.",
                bundle: AppStrings.bundle
            )
            return false
        }
        guard !isAuthenticating else { return isUnlocked }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let reason = String(localized: "Unlock your Cursive word lists.", bundle: AppStrings.bundle)
        let result = await authenticator.authenticate(reason: reason)
        switch result {
        case .authenticated:
            isUnlocked = true
            return true
        case .unavailable:
            alertMessage = String(
                localized: "Couldn't verify with Face ID or passcode.",
                bundle: AppStrings.bundle
            )
            return false
        case .passcodeNotSet:
            alertMessage = String(
                localized: "Set a passcode in iOS Settings first to lock your word lists.",
                bundle: AppStrings.bundle
            )
            return false
        case .cancelled:
            return false
        }
    }

    func authorizeSettingsReset(settings: KeyboardSettings) async -> Bool {
        guard settings.lockWordLists, authenticator.canAuthenticate() else { return true }
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let reason = String(
            localized: "Authenticate to reset Cursive settings.",
            bundle: AppStrings.bundle
        )
        let result = await authenticator.authenticate(reason: reason)
        if result == .authenticated {
            isUnlocked = false
            return true
        }
        return false
    }
}
