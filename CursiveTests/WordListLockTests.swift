@testable import Cursive
@testable import CursiveKeyboard
@testable import CursiveKeyboardKit
import Foundation
import SwiftUI
import Testing
import UIKit

private final class StubWordListAuthenticator: WordListAuthenticating, @unchecked Sendable {
    var available: Bool
    var nextResult: WordListAuthResult
    private(set) var callCount = 0

    init(available: Bool = true, nextResult: WordListAuthResult = .authenticated) {
        self.available = available
        self.nextResult = nextResult
    }

    func canAuthenticate() -> Bool { available }

    func authenticate(reason _: String) async -> WordListAuthResult {
        callCount += 1
        return nextResult
    }
}

private final class DeferredWordListAuthenticator: WordListAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WordListAuthResult, Never>?

    func canAuthenticate() -> Bool { true }

    func authenticate(reason _: String) async -> WordListAuthResult {
        await withCheckedContinuation { cont in
            lock.lock()
            continuation = cont
            lock.unlock()
        }
    }

    func resume(with result: WordListAuthResult) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }
}

@MainActor
struct WordListLockTests {
    private func makeController(
        lockWordLists: Bool,
        authenticator: any WordListAuthenticating
    ) -> (KeyboardViewController, KeyboardTestEnvironment) {
        var settings = KeyboardSettings()
        settings.lockWordLists = lockWordLists
        let field = FakeTextField()
        let learned = LearnedWords(
            directory: FileManager.default.temporaryDirectory.appending(path: "lock-test-\(UUID().uuidString)")
        )
        learned.addDeliberately("secretword")
        learned.record("waitingword", weight: 1, lexicon: nil)
        learned.demote("demotedword")
        let env = KeyboardTestEnvironment(field: field, settings: settings, lexicon: nil, learnedWords: learned)
        env.wordListAuthenticator = authenticator
        let controller = KeyboardViewController()
        controller.testEnvironment = env
        controller.loadViewIfNeeded()
        controller.isOnScreen = true
        controller.reloadSettings()
        KeyboardViewController.authCarryOverUntil = nil
        return (controller, env)
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0 ..< 50 {
            if condition() { return }
            await Task.yield()
        }
    }

    @Test func lockedPanelHidesCountsAndWordsWhileKeepingMainActionsAccessible() throws {
        let auth = StubWordListAuthenticator(nextResult: .cancelled)
        let (controller, _) = makeController(lockWordLists: true, authenticator: auth)
        controller.showPanel()
        let panel = controller.panel
        let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)

        #expect(panel.state.wordListsLocked)
        #expect(panel.state.learnedWords.isEmpty)
        #expect(panel.state.notYetSwipeable.isEmpty)
        #expect(panel.state.addedNotInPersonalDictionary.isEmpty)
        #expect(panel.state.demotedWords.isEmpty)
        #expect(panel.state.hasStoredLearnedData)
        #expect(panel.sections == [.learning, .wordsLink, .deleteAll])

        let wordsCell = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 1))
        #expect(wordsCell.detailTextLabel?.text == String(localized: "Locked", bundle: KeyboardKitStrings.bundle))
        #expect(wordsCell.accessibilityIdentifier == "learnedWordsLink")

        let deleteCell = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 2))
        #expect(deleteCell.accessibilityIdentifier == "deleteLearned")

        let privacyCell = panel.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(privacyCell.accessoryView is UISwitch)
    }

    @Test func unlockOutcomesHandleCancelledUnavailablePasscodeNotSetAndAuthenticated() async throws {
        let auth = StubWordListAuthenticator(nextResult: .cancelled)
        let (controller, _) = makeController(lockWordLists: true, authenticator: auth)
        controller.showPanel()
        let panel = controller.panel
        let table = try #require(panel.subviews.compactMap { $0 as? UITableView }.first)

        // Cancelled stays locked on main page.
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        await waitUntil { auth.callCount == 1 && !controller.panelWordListLock.isAuthenticating }
        #expect(panel.state.wordListsLocked)
        #expect(panel.page == .main)
        #expect(panel.state.wordListsLockNotice == nil)

        // Passcode not set fails closed with inline notice.
        auth.nextResult = .passcodeNotSet
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        await waitUntil { auth.callCount == 2 && !controller.panelWordListLock.isAuthenticating }
        #expect(panel.state.wordListsLocked)
        #expect(panel.page == .main)
        #expect(panel.state.wordListsLockNotice?.contains("passcode") == true)

        // Unavailable fails closed with inline notice.
        auth.nextResult = .unavailable
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        await waitUntil { auth.callCount == 3 && !controller.panelWordListLock.isAuthenticating }
        #expect(panel.state.wordListsLocked)
        #expect(panel.page == .main)
        #expect(panel.state.wordListsLockNotice != nil)

        // Authenticated unlocks, populates word lists, and opens Learned words page.
        auth.nextResult = .authenticated
        panel.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
        await waitUntil { auth.callCount == 4 && !controller.panelWordListLock.isAuthenticating }
        #expect(!panel.state.wordListsLocked)
        #expect(panel.page == .words)
        #expect(panel.state.learnedWords.contains { $0.word == "secretword" })

        // Closing panel re-locks immediately.
        controller.handlePanel(.close)
        #expect(!controller.panelWordListLock.isUnlocked)
        controller.showPanel()
        #expect(panel.state.wordListsLocked)
        #expect(panel.page == .main)
    }

    @Test func endSessionMidAuthGrantsOneShotCarryOver() async {
        let auth = DeferredWordListAuthenticator()
        let (controller, _) = makeController(lockWordLists: true, authenticator: auth)
        controller.showPanel()
        controller.unlockPanelWordLists()
        await Task.yield()

        controller.endSession()
        auth.resume(with: .authenticated)
        await waitUntil { KeyboardViewController.authCarryOverUntil != nil }

        controller.isOnScreen = true
        controller.showPanel()
        #expect(!controller.panel.state.wordListsLocked)
        #expect(KeyboardViewController.authCarryOverUntil == nil)

        // Subsequent close + reopen requires authentication again.
        controller.handlePanel(.close)
        controller.showPanel()
        #expect(controller.panel.state.wordListsLocked)
    }

    @Test func appControllerEnforcesAuthForEnableDisableUnlockResetAndBackground() async {
        let auth = StubWordListAuthenticator(available: false, nextResult: .cancelled)
        let lock = WordListLockController(authenticator: auth)
        var settings = KeyboardSettings()

        // Enabling without a device passcode fails and shows alert.
        let blocked = await lock.authorizeLockChange(true, settings: settings)
        #expect(blocked == nil)
        #expect(lock.alertMessage != nil)

        // Enabling with passcode available succeeds and starts locked.
        auth.available = true
        lock.alertMessage = nil
        let enabled = await lock.authorizeLockChange(true, settings: settings)
        #expect(enabled == true)
        settings.lockWordLists = true
        #expect(lock.isLocked(settings: settings))

        // Unlocking on cancel stays locked; unlocking on auth unlocks.
        auth.nextResult = .cancelled
        #expect(await !lock.unlockWordLists())
        #expect(lock.isLocked(settings: settings))

        auth.nextResult = .authenticated
        #expect(await lock.unlockWordLists())
        #expect(!lock.isLocked(settings: settings))

        // Transient .inactive preserves unlock; .background re-locks immediately.
        lock.handleScenePhase(.inactive)
        #expect(!lock.isLocked(settings: settings))
        lock.handleScenePhase(.background)
        #expect(lock.isLocked(settings: settings))

        // Disabling and resetting settings require authentication when locked.
        auth.nextResult = .cancelled
        #expect(await lock.authorizeLockChange(false, settings: settings) == nil)
        #expect(await !lock.authorizeSettingsReset(settings: settings))

        auth.nextResult = .authenticated
        #expect(await lock.authorizeSettingsReset(settings: settings))
        #expect(await lock.authorizeLockChange(false, settings: settings) == false)
    }
}
