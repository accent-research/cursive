@testable import CursiveKeyboardKit
import Foundation
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct BackgroundIOStressTests {
    @Test func forgetBeforeColdLoadPreventsResurrectionFromDisk() throws {
        let fixture = AsyncIOFixture()
        fixture.seedLearningDisk(
            words: ["secret": 4, "keep": 2],
            pairs: [.init(previous: "my", word: "secret", count: 3),
                    .init(previous: "my", word: "keep", count: 2)]
        )

        let words = LearnedWords(directory: fixture.dir, loadFromDisk: false)
        let phrases = LearnedPhrases(directory: fixture.dir, loadFromDisk: false)
        words.forget("secret", inBackground: true)
        phrases.forget("secret")
        phrases.save(inBackground: true)

        words.finishLoadingSnapshot(LearnedWords.loadSnapshot(from: words.fileURL))
        phrases.finishLoadingCounts(LearnedPhrases.loadCounts(from: phrases.fileURL))
        words.save(inBackground: false)
        phrases.save(inBackground: false)

        let diskWords = LearnedWords(directory: fixture.dir)
        let diskPhrases = LearnedPhrases(directory: fixture.dir)
        #expect(diskWords.count(of: "secret") == 0)
        #expect(diskWords.count(of: "keep") == 2)
        #expect(diskPhrases.count(of: "secret", after: "my") == 0)
        #expect(diskPhrases.count(of: "keep", after: "my") == 2)
    }

    @Test func coalescedAppGroupReloadSurvivesFirstControllerDeallocation() async throws {
        let fixture = AsyncIOFixture(loadFromDisk: true)
        let startStamp = Date(timeIntervalSince1970: 1_700_000_000)
        try fixture.writePersonalWords(["alpha"], timestamp: startStamp)
        let gate = AsyncGate()
        fixture.state.onAfterAppGroupReload = { await gate.enterAndWait() }

        var controller1: KeyboardViewController? = fixture.makeController()
        weak let weakOne = controller1
        let controller2 = fixture.makeController()
        controller1?.reloadAppGroupDictionariesAsync()
        await gate.waitUntilEntered()

        try fixture.writePersonalWords(["alpha", "beta"], timestamp: startStamp.addingTimeInterval(2))
        controller2.reloadAppGroupDictionariesAsync()
        controller1 = nil
        #expect(weakOne == nil)

        fixture.state.onAfterAppGroupReload = nil
        await gate.open()
        try await waitUntil {
            !fixture.state.isReloadingAppGroupDictionaries
                && !fixture.state.needsAppGroupReload
                && fixture.state.learnedWords.personalWords == ["alpha", "beta"]
        }
    }

    @Test func coalescedAppGroupReloadCompletesWhenAllControllersDeallocate() async throws {
        let fixture = AsyncIOFixture(loadFromDisk: true)
        let startStamp = Date(timeIntervalSince1970: 1_700_000_000)
        try fixture.writePersonalWords(["alpha"], timestamp: startStamp)
        let gate = AsyncGate()
        fixture.state.onAfterAppGroupReload = { await gate.enterAndWait() }

        var controller1: KeyboardViewController? = fixture.makeController()
        weak let weakOne = controller1
        var controller2: KeyboardViewController? = fixture.makeController()
        weak let weakTwo = controller2
        controller1?.reloadAppGroupDictionariesAsync()
        await gate.waitUntilEntered()

        try fixture.writePersonalWords(["alpha", "beta"], timestamp: startStamp.addingTimeInterval(2))
        controller2?.reloadAppGroupDictionariesAsync()
        controller1 = nil
        controller2 = nil
        #expect(weakOne == nil)
        #expect(weakTwo == nil)

        fixture.state.onAfterAppGroupReload = nil
        await gate.open()
        try await waitUntil {
            !fixture.state.isReloadingAppGroupDictionaries
                && !fixture.state.needsAppGroupReload
                && fixture.state.learnedWords.personalWords == ["alpha", "beta"]
        }
    }

    @Test func endSessionBackgroundSaveDuringColdLoadPreservesBothOldAndNewData() async throws {
        let fixture = AsyncIOFixture()
        fixture.seedLearningDisk(words: ["prior": 3])
        let gate = AsyncGate()
        fixture.state.onBeforeLearningLoad = { await gate.enterAndWait() }
        let controller = fixture.makeController()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.viewDidAppear(false)

        await gate.waitUntilEntered()
        fixture.state.learnedWords.record("fresh")
        fixture.state.learnedPhrases.record("world", after: "hello")
        controller.endSession()

        let midDisk = LearnedWords(directory: fixture.dir)
        #expect(midDisk.count(of: "prior") == 3)
        #expect(midDisk.count(of: "fresh") == 0)

        await gate.open()
        try await waitUntil { fixture.state.didLoadLearningStores && !fixture.state.isLoadingLearningStores }
        fixture.state.learnedWords.save(inBackground: false)
        fixture.state.learnedPhrases.save(inBackground: false)

        let diskWords = LearnedWords(directory: fixture.dir)
        let diskPhrases = LearnedPhrases(directory: fixture.dir)
        #expect(diskWords.count(of: "prior") == 3)
        #expect(diskWords.count(of: "fresh") == 1)
        #expect(diskPhrases.count(of: "world", after: "hello") == 1)
    }

    @Test func staleInFlightRetroWorkIsDroppedAfterDiscardPendingBarWork() throws {
        let fixture = AsyncIOFixture(loadFromDisk: true)
        let controller = fixture.makeController(text: "sned me ")
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        let generation = controller.retroGeneration
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        controller.retroWork.queue.async {
            started.signal()
            proceed.wait()
            controller.retroWork.store(.init(
                original: "sned", replacement: "send", middle: " me",
                atSentenceStart: false, generation: generation
            ))
        }
        started.wait()
        controller.discardPendingBarWork()
        proceed.signal()
        controller.retroWork.queue.sync {}
        controller.applyRetroactiveCorrection()

        #expect(controller.textDocumentProxy.documentContextBeforeInput == "sned me ")
    }

    @Test func concurrentInterleavingStressMaintainsExactCountsAndValidJSON() async throws {
        let baseStamp = Date(timeIntervalSince1970: 1_700_000_100)
        for iteration in 0 ..< 25 {
            try await runSingleStressCycle(iteration: iteration, baseStamp: baseStamp)
        }
        try runRapidAlternatingSaveStress()
    }

    private func runSingleStressCycle(iteration: Int, baseStamp: Date) async throws {
        let fixture = AsyncIOFixture()
        fixture.seedLearningDisk(
            words: ["legacy": 10, "deletedword": 2],
            pairs: [.init(previous: "legacy", word: "pair", count: 5)],
            personalSeen: ["kept", "deletedword"]
        )
        try fixture.writePersonalWords(["kept"], timestamp: baseStamp)
        let primary = fixture.makeController()
        let secondary = fixture.makeController()

        primary.startLearningLoadIfNeeded()
        primary.reloadAppGroupDictionariesAsync()
        fixture.state.learnedWords.record("added")
        fixture.state.learnedWords.save(inBackground: true)
        let updatedStamp = baseStamp.addingTimeInterval(Double(iteration + 2))
        try fixture.writePersonalWords(["kept", "extra"], timestamp: updatedStamp)
        secondary.reloadAppGroupDictionariesAsync()
        fixture.state.learnedWords.record("added", weight: 2)
        if iteration.isMultiple(of: 2) {
            primary.endSession()
        } else {
            fixture.state.learnedWords.save(inBackground: true)
        }

        try await waitUntil {
            fixture.state.didLoadLearningStores
                && !fixture.state.isLoadingLearningStores
                && !fixture.state.isReloadingAppGroupDictionaries
                && !fixture.state.needsAppGroupReload
        }
        fixture.state.learnedWords.save(inBackground: false)
        fixture.state.learnedPhrases.save(inBackground: false)

        let diskWords = LearnedWords(directory: fixture.dir)
        let diskPhrases = LearnedPhrases(directory: fixture.dir)
        #expect(diskWords.count(of: "legacy") == 10)
        #expect(diskWords.count(of: "added") == 3)
        #expect(diskWords.count(of: "deletedword") == 0)
        #expect(fixture.state.learnedWords.personalWords == ["kept", "extra"])
        #expect(diskPhrases.count(of: "pair", after: "legacy") == 5)
    }

    private func runRapidAlternatingSaveStress() throws {
        let fixture = AsyncIOFixture(loadFromDisk: true)
        let words = fixture.state.learnedWords
        let phrases = fixture.state.learnedPhrases
        for step in 0 ..< 100 {
            words.record("stressword")
            phrases.record("second", after: "first")
            words.save(inBackground: true)
            phrases.save(inBackground: true)
            if step.isMultiple(of: 10) {
                words.save(inBackground: false)
                phrases.save(inBackground: false)
            }
        }
        words.save(inBackground: false)
        phrases.save(inBackground: false)
        #expect(LearnedWords(directory: fixture.dir).count(of: "stressword") == 100)
        #expect(LearnedPhrases(directory: fixture.dir).count(of: "second", after: "first") == 100)
    }
}
