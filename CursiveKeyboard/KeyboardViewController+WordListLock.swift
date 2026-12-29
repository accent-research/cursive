import CursiveKeyboardKit
import Foundation
import UIKit

/// Ephemeral lock state and `LocalAuthentication` flow for the keyboard panel's learned-word lists.
extension KeyboardViewController {
    struct PanelWordListLock {
        var isUnlocked = false
        var isAuthenticating = false
        var notice: String?
    }

    private static let authCarryOverInterval: TimeInterval = 20
    /// One-shot RAM-only grace window when the host app briefly dismisses the keyboard while the
    /// full-screen Face ID / passcode sheet is active and authentication succeeds.
    static var authCarryOverUntil: Date?

    var wordListAuthenticator: any WordListAuthenticating {
        #if DEBUG
            if let auth = testEnvironment?.wordListAuthenticator {
                return auth
            }
        #endif
        return SystemWordListAuthenticator()
    }

    var arePanelWordListsLocked: Bool {
        keyboardView.settings.lockWordLists && !panelWordListLock.isUnlocked
    }

    func preparePanelLockOnOpen() {
        panelWordListLock.notice = nil
        if let until = Self.authCarryOverUntil, Date() < until {
            panelWordListLock.isUnlocked = true
        } else {
            panelWordListLock.isUnlocked = false
        }
        Self.authCarryOverUntil = nil
    }

    func resetPanelWordListLock(sessionEnding: Bool) {
        panelWordListLock.notice = nil
        panelWordListLock.isUnlocked = false
        if !sessionEnding || !panelWordListLock.isAuthenticating {
            Self.authCarryOverUntil = nil
        }
    }

    func unlockPanelWordLists() {
        guard !panelWordListLock.isAuthenticating else { return }
        panelWordListLock.isAuthenticating = true
        panelWordListLock.notice = nil
        let authenticator = wordListAuthenticator
        let reason = String(localized: "Unlock your learned words.", bundle: KeyboardKitStrings.bundle)
        Task { @MainActor [weak self] in
            let result = await authenticator.authenticate(reason: reason)
            self?.finishPanelUnlock(result)
        }
    }

    private func finishPanelUnlock(_ result: WordListAuthResult) {
        panelWordListLock.isAuthenticating = false
        switch result {
        case .authenticated:
            if isOnScreen, panelIfLoaded?.isHidden == false {
                panelWordListLock.isUnlocked = true
                refreshPanel()
                panel.showWordsPage()
            } else {
                Self.authCarryOverUntil = Date().addingTimeInterval(Self.authCarryOverInterval)
            }
        case .cancelled:
            break
        case .passcodeNotSet:
            panelWordListLock.notice = String(
                localized: """
                    Set a passcode in iOS Settings to unlock word lists, or turn off Lock word lists \
                    in the Cursive app.
                    """,
                bundle: KeyboardKitStrings.bundle
            )
            refreshPanel()
        case .unavailable:
            panelWordListLock.notice = String(
                localized: """
                    Couldn't verify with Face ID or passcode here. To view learned words, turn off \
                    Lock word lists in the Cursive app.
                    """,
                bundle: KeyboardKitStrings.bundle
            )
            refreshPanel()
        }
    }
}
